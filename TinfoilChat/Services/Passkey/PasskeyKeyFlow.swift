//
//  PasskeyKeyFlow.swift
//  TinfoilChat
//
//  High-level passkey + key registry glue. Mirrors the webapp's
//  `services/passkey/passkey-key-storage.ts`.
//
//  The chat service's key registry (`KeyRegistry`, /v1/keys/*) exposes
//  `register`, `add-bundle`, `remove-bundle` and `current` for key
//  management. `current` lists every bundle of the current key, so
//  this layer's contract is:
//
//    - registerNewKeyWithPasskey: create a passkey, or use one the
//      user has (`PasskeySource`), generate a fresh
//      CEK, wrap it under the passkey-PRF KEK, register the key +
//      initial bundle with the registry. Treats the registry's key
//      mismatch refusal as "remote key already exists, fall through
//      to unlock".
//
//    - unlockFromServer: authenticate a passkey against the bundles
//      `current` reports, derive the KEK, unwrap the bundle, and
//      verify the key_id binding before adopting anything.
//
//    - addBundleForCurrentKey: enroll a brand-new passkey, or one the
//      user has, for an existing key (multi-device flow).
//
//  The CEK is held only in memory at the call site until the caller
//  stores it in the Keychain.
//

import ClerkKit
import Foundation
import Security
import TinfoilPasskeyKit

enum PasskeyFlowFailure: String, Sendable {
    case userCancelled
    case prfUnsupported
    case timedOut
    case noRemoteBundle
    case noRemoteKey
    case bundleDecryptFailed
    case registerFailed
    case enclaveUnavailable
    case presentationUnavailable
    case remoteKeyExists
    case keyIdMismatch
    /// Whether the user has a passkey could not be told, so none was made.
    case unknownPasskeys
    /// None of the user's passkeys answered on this device, so nothing was
    /// wrapped under one, and the key the user has is unchanged.
    case noPasskeyOnThisDevice
    /// As `noPasskeyOnThisDevice`, for a new key, which was not registered.
    case noPasskeyOnThisDeviceForNewKey
    /// The passkey made was saved on another device, so it was not used.
    case passkeySavedElsewhere
    /// The registry's bundle for this device's passkey does not open with
    /// it, so it was left as it is.
    case bundleBroken
    /// Another device replaced the key the user chose to start fresh from,
    /// so nothing was replaced.
    case keyChangedElsewhere
}

enum PasskeyFlowResult: Sendable {
    case success(cek: Data, keyIdHex: String, credentialId: String, createdVia: String?)
    case failure(PasskeyFlowFailure, message: String? = nil)
}

struct PasskeyRecoveryCandidates {
    let current: TinfoilWrappedKeyAdapter.CandidateSet
    let credentialIds: [String]

    init(
        bundles: [KeyState.Bundle],
        preferredCredentialId: String?
    ) {
        current = TinfoilWrappedKeyAdapter.partition(
            bundles,
            preferredCredentialId: preferredCredentialId
        )

        var seen = Set<String>()
        credentialIds = current.credentialIds.filter { seen.insert($0).inserted }
    }
}

struct PasskeyUserInfo {
    let userId: String
    let userEmail: String
    let displayName: String
}

/// The passkey a new bundle wraps a key under: one made for it, or one of
/// those the user already has. Every passkey made for the user carries the
/// user's id, so one made while another exists replaces it in the
/// authenticator, and every key wrapped under the one replaced is lost.
enum PasskeySource: Equatable {
    case create
    case existing([String])
    /// One of these passkeys where one answers on this device, and
    /// otherwise one made for the key that the authenticator refuses to
    /// make while it holds any of them.
    case existingOrNew([String])

    /// A key is wrapped under a passkey the user has whenever one is known,
    /// in any workspace. A passkey is made only where every registry that
    /// may wrap a key under one this device does not know was read here:
    /// for a user known to have none, or excluding every one known. Where
    /// that cannot be told, as when the workspaces could not be listed, a
    /// known passkey is the only source, and with none known there is none.
    /// - Parameters:
    ///   - requiredRegistries: The passkeys of the personal key and of each
    ///     listed workspace's key, nil for a registry never read here.
    ///   - otherCredentialIds: The passkeys of other keys read here, as of a
    ///     workspace no longer listed, and of the registry state at hand.
    static func choose(
        localCredentialId: String?,
        requiredRegistries: [[String]?],
        otherCredentialIds: [String],
        workspacesListed: Bool
    ) -> PasskeySource? {
        let known = [localCredentialId].compactMap { $0 } + requiredRegistries.compactMap { $0 }.flatMap { $0 } + otherCredentialIds
        var credentialIds: [String] = []
        for id in known where !credentialIds.contains(id) {
            credentialIds.append(id)
        }
        let everyRegistryRead = workspacesListed && !requiredRegistries.contains(where: { $0 == nil })
        if !credentialIds.isEmpty { return everyRegistryRead ? .existingOrNew(credentialIds) : .existing(credentialIds) }
        return everyRegistryRead ? .create : nil
    }

    /// `choose`, with the personal registry and each active workspace's read
    /// now: a passkey another device added since this one last read a
    /// registry is known too, and one that cannot be read keeps any passkey
    /// from being made. Workspaces no longer active count with the passkeys
    /// remembered from their last read.
    /// - Parameters:
    ///   - activeWorkspaces: The workspaces the user has a seat in, nil
    ///     when they could not be listed.
    ///   - bound: The open workspace's registry as just read, which is not
    ///     read again.
    ///   - read: The registry of a workspace, nil for the personal one, or
    ///     nil where it could not be read.
    static func reading(
        localCredentialId: String?,
        activeWorkspaces: [String]?,
        bound: (workspace: String?, state: KeyState)?,
        rememberedCredentialIds: [String],
        read: (String?) async -> KeyState?
    ) async -> PasskeySource? {
        let workspaces: [String?] = [nil] + (activeWorkspaces ?? [])
        var required: [[String]?] = []
        for workspace in workspaces {
            let state: KeyState?
            if let bound, bound.workspace == workspace {
                state = bound.state
            } else {
                state = await read(workspace)
            }
            required.append(state.map { $0.bundles.values.map(\.credentialId).sorted() })
        }
        var others = rememberedCredentialIds
        if let bound, !workspaces.contains(bound.workspace) {
            others += bound.state.bundles.values.map(\.credentialId).sorted()
        }
        return choose(
            localCredentialId: localCredentialId,
            requiredRegistries: required,
            otherCredentialIds: others,
            workspacesListed: activeWorkspaces != nil
        )
    }
}

/// The passkeys each of the user's keys is wrapped under, by the account
/// whose key it is, as this device last read its registry. A key made for
/// one workspace is wrapped under a passkey another already uses. Credential
/// ids are no secret: the key registry lists them.
enum KnownPasskeys {
    static func credentialIds(owner: String, defaults: UserDefaults = .standard) -> [String]? {
        defaults.stringArray(forKey: Constants.StorageKeys.Secret.knownPasskeyCredentialIdsPrefix + owner)
    }

    static func remember(_ state: KeyState, owner: String, defaults: UserDefaults = .standard) {
        let credentialIds = state.bundles.values.map(\.credentialId).sorted()
        defaults.set(credentialIds, forKey: Constants.StorageKeys.Secret.knownPasskeyCredentialIdsPrefix + owner)
    }

    static func forget(owner: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: Constants.StorageKeys.Secret.knownPasskeyCredentialIdsPrefix + owner)
    }
}

/// The passkey ceremonies a key's flows run, which tests stand in for.
@MainActor
protocol PasskeyCeremonies: AnyObject {
    func createAndWrapKey(
        userId: String,
        userEmail: String,
        displayName: String,
        key: Data,
        excludeCredentialIds: [String]
    ) async throws -> CreatedWrappedKey
    func evaluateCredential(
        credentialIds: [String],
        preferredCredentialId: String?,
        immediatelyAvailable: Bool
    ) async throws -> EvaluatedCredential
    func recoverKey(wrappedKeys: [WrappedKey], preferredCredentialId: String?, immediatelyAvailable: Bool) async throws -> RecoveredKey
    func wrapKeyWithPRFResult(key: Data, credentialId: String, prfResult: PRFResult) throws -> WrappedKey
    func unwrapKeyWithPRFResult(wrappedKey: WrappedKey, prfResult: PRFResult) throws -> Data
}

extension PasskeyService: PasskeyCeremonies {}

/// The key registry's calls a key's flows make, which tests stand in for.
@MainActor
protocol KeyRegistryCalls: AnyObject {
    func current() async throws -> KeyState
    func register(key: String, ifMatch: String, createdVia: KeyOrigin, initialBundle: KeyBundleInput?) async throws -> String
    func addBundle(keyId: String, key: String, _ bundle: KeyBundleInput) async throws
    func attachVerifier(keyId: String, key: String, _ bundle: KeyBundleInput) async throws
    func removeBundle(keyId: String, key: String, credentialId: String, removalSecret: String) async throws
    func migrateAll(keys: [String], target: String) async throws
}

extension KeyRegistry: KeyRegistryCalls {}

/// Why a key was not wrapped under a passkey. Only a passkey on this device
/// wraps a key: a passkey on another device, reached through the
/// cross-device (QR) flow, may give other output there than on its own
/// device, and a key wrapped with that output would open only that way.
enum LocalPasskeyRefusal: Error, Equatable {
    /// None of the passkeys asked for answered on this device. Apple ends
    /// an on-device request the same way whether no passkey is here or the
    /// user closed the prompt, so the two are not told apart.
    case noneOnThisDevice
    /// The passkey made was saved on another device.
    case savedElsewhere
}

/// The passkey on this device a key is wrapped under: one made for it, or
/// one of the user's passkeys, as this device answered for it.
private enum LocalPasskey {
    case created(CreatedWrappedKey)
    case asserted(EvaluatedCredential)
}

@MainActor
enum PasskeyKeyFlow {

    // MARK: - Brand-new user: generate + register CEK

    /// - Parameter confirmedEtag: For a start fresh, the etag of the key the
    ///   user confirmed replacing, nil where none was registered then.
    static func registerNewKeyWithPasskey(
        user: PasskeyUserInfo,
        createdVia: KeyOrigin = .passkey,
        source: PasskeySource,
        confirmedEtag: String? = nil,
        ceremonies: PasskeyCeremonies = PasskeyService.shared,
        registry: KeyRegistryCalls? = nil
    ) async -> PasskeyFlowResult {
        // The workspace bound now, whose registry stays this flow's through the passkey prompt.
        let registry = registry ?? KeyRegistry.shared.pinnedToBoundAccount()
        let cek: Data
        do {
            cek = try generateCek()
        } catch {
            return .failure(.registerFailed, message: error.localizedDescription)
        }
        let result = await registerKeyWithPasskey(
            user: user,
            cek: cek,
            createdVia: createdVia,
            source: source,
            confirmedEtag: confirmedEtag,
            ceremonies: ceremonies,
            registry: registry
        )
        if createdVia == .startFresh, case .failure(.remoteKeyExists, let message) = result {
            return .failure(.keyChangedElsewhere, message: message)
        }
        // No key was registered, so no key the user has is in question.
        if createdVia != .startFresh, case .failure(.noPasskeyOnThisDevice, let message) = result {
            return .failure(.noPasskeyOnThisDeviceForNewKey, message: message)
        }
        // A key mismatch means another device won the register race, so the
        // documented contract is to fall through to a normal unlock
        // against whichever key landed (its passkey may already be in
        // this device's iCloud Keychain). Start-fresh is excluded: the
        // user explicitly asked to replace the remote key, and silently
        // adopting it instead would betray that intent.
        if createdVia != .startFresh,
           case .failure(.remoteKeyExists, _) = result {
            return await unlockFromServer()
        }
        return result
    }

    /// Shared core of the two "register the first CEK + initial
    /// bundle" entry points. Creates the passkey, or asks for one the
    /// user has, derives the
    /// key_id, wraps the CEK under the PRF-derived KEK, and calls
    /// `register-key`. The caller decides where the CEK comes from
    /// (freshly generated vs. an existing local one).
    private static func registerKeyWithPasskey(
        user: PasskeyUserInfo,
        cek: Data,
        createdVia: KeyOrigin,
        source: PasskeySource,
        confirmedEtag: String?,
        ceremonies: PasskeyCeremonies,
        registry: KeyRegistryCalls
    ) async -> PasskeyFlowResult {
        guard cek.count == ContentKeyBundle.cekByteCount else {
            return .failure(.registerFailed, message: "CEK is the wrong size")
        }
        // The key is registered with the workspace it was made for, whose
        // registry the caller pinned before the passkey prompt.

        let created: CreatedWrappedKey
        do {
            let passkey = try await localPasskey(for: cek, user: user, source: source, ceremonies: ceremonies)
            created = try wrapped(cek, under: passkey, ceremonies: ceremonies)
        } catch let err {
            return .failure(failureFromPasskeyError(err), message: err.localizedDescription)
        }

        let keyIdHex: String
        do {
            keyIdHex = try ContentKeyBundle.deriveKeyIdHex(cek: cek)
        } catch {
            return .failure(.registerFailed, message: error.localizedDescription)
        }

        // `If-Match: *` is create-only: the registry refuses it whenever a
        // key is registered. A start fresh replaces the key the user
        // confirmed replacing, by its etag, and no other: a key another
        // device registered since makes the registry refuse it.
        let ifMatch = createdVia == .startFresh ? confirmedEtag ?? KeyRegistry.noKey : KeyRegistry.noKey

        do {
            _ = try await registry.register(
                key: cek.base64EncodedString(),
                ifMatch: ifMatch,
                createdVia: createdVia,
                initialBundle: bundleInput(created)
            )
        } catch let err as HarnessError {
            return .failure(failureFromRegistryError(err), message: err.localizedDescription)
        } catch {
            return .failure(.enclaveUnavailable, message: error.localizedDescription)
        }

        return .success(
            cek: cek,
            keyIdHex: keyIdHex,
            credentialId: created.credentialId,
            createdVia: createdVia.rawValue
        )
    }

    // MARK: - Returning user: unlock from server

    /// End-to-end "returning user" unlock against the enclave. Wraps
    /// keyCurrent() + unlockWithPasskey() + the key_id binding check
    /// into a single call.
    static func unlockFromServer(
        prefer: String? = nil,
        silent: Bool = false,
        ceremonies: PasskeyCeremonies = PasskeyService.shared,
        registry: KeyRegistryCalls? = nil
    ) async -> PasskeyFlowResult {
        // The workspace bound now, whose registry stays this flow's through the passkey prompt.
        let registry = registry ?? KeyRegistry.shared.pinnedToBoundAccount()
        let state: KeyState
        do {
            state = try await registry.current()
        } catch let err as HarnessError {
            PasskeyDiagnostics.failure("unlock: keyCurrent failed", detail: err.localizedDescription)
            return .failure(failureFromRegistryError(err), message: err.localizedDescription)
        } catch {
            PasskeyDiagnostics.failure("unlock: keyCurrent failed", detail: PasskeyDiagnostics.describe(error))
            return .failure(.enclaveUnavailable, message: error.localizedDescription)
        }

        guard let serverKeyId = state.keyId, !state.bundles.isEmpty else {
            PasskeyDiagnostics.failure(
                "unlock: no remote key or bundles "
                + "(keyId=\(PasskeyDiagnostics.keyIdPrefix(state.keyId)) bundles=\(state.bundles.count))"
            )
            return .failure(.noRemoteKey)
        }

        let candidates = state.bundles.values.sorted { $0.credentialId < $1.credentialId }
        let (result, opened) = await unlockWithPasskey(
            candidates: candidates,
            prefer: prefer,
            silent: silent,
            ceremonies: ceremonies
        )
        guard case .success(let cek, let derivedKeyIdHex, let credentialId, _) = result else {
            if case .failure(let failure, let message) = result {
                PasskeyDiagnostics.failure("unlock: failed (\(failure.rawValue))", detail: message)
            }
            return result
        }

        // §8.6 binding check — the bundle plaintext carries the
        // key_id the ciphertext was wrapped against. The enclave's
        // reported key_id MUST match the derived id, or the bundle
        // is talking about a different key.
        guard derivedKeyIdHex == serverKeyId else {
            let mismatch = "keyId \(PasskeyDiagnostics.keyIdPrefix(derivedKeyIdHex)) "
                + "!= enclave \(PasskeyDiagnostics.keyIdPrefix(serverKeyId))"
            PasskeyDiagnostics.failure("unlock: key id mismatch \(mismatch)")
            return .failure(.keyIdMismatch, message: mismatch)
        }
        if let opened, let bundle = state.bundles.values.first(where: { stores($0, opened.wrappedKey) }) {
            await backfillVerifier(opened.removalVerifierHex, of: bundle, keyIdHex: derivedKeyIdHex, cek: cek, registry: registry)
        }
        return .success(
            cek: cek,
            keyIdHex: derivedKeyIdHex,
            credentialId: credentialId,
            createdVia: state.createdVia
        )
    }

    /// Unlocks the key with any of the user's passkeys, one on another
    /// device too. Its output only unwraps: nothing is wrapped with it. The
    /// bundle it opened gets the removal verifier it lacks, sent to the
    /// registry with the bundle as stored.
    static func recoverFromRegistry(
        state: KeyState,
        prefer: String?,
        immediatelyAvailable: Bool,
        ceremonies: PasskeyCeremonies = PasskeyService.shared,
        registry: KeyRegistryCalls? = nil
    ) async -> PasskeyFlowResult {
        // The workspace bound now, whose registry stays this flow's through the passkey prompt.
        let registry = registry ?? KeyRegistry.shared.pinnedToBoundAccount()
        let candidates = PasskeyRecoveryCandidates(
            bundles: state.bundles.values.sorted { $0.credentialId < $1.credentialId },
            preferredCredentialId: prefer
        )
        PasskeyDiagnostics.step(
            "recovery: keyId=\(PasskeyDiagnostics.keyIdPrefix(state.keyId)) "
            + "bundles=\(state.bundles.count) "
            + "candidates=\(candidates.credentialIds.count) "
            + "preferKnown=\(prefer != nil) silent=\(immediatelyAvailable)"
        )
        guard !candidates.credentialIds.isEmpty else {
            PasskeyDiagnostics.failure("recovery: no candidate passkeys")
            return .failure(.noRemoteBundle)
        }

        let evaluated: EvaluatedCredential
        do {
            evaluated = try await ceremonies.evaluateCredential(
                credentialIds: candidates.credentialIds,
                preferredCredentialId: prefer,
                immediatelyAvailable: immediatelyAvailable
            )
        } catch let err {
            let failure = failureFromPasskeyError(err)
            PasskeyDiagnostics.failure(
                "recovery: ceremony failed (\(failure.rawValue))",
                detail: PasskeyDiagnostics.describe(err)
            )
            return .failure(failure, message: err.localizedDescription)
        }
        PasskeyDiagnostics.step("recovery: ceremony succeeded, resolving asserted credential")

        // Each way a bundle can fail to give the key back says which it
        // was in the result, so the report of the failure does too.
        guard let candidate = candidates.current.current(credentialId: evaluated.credentialId) else {
            let reason = "asserted credential resolved no usable bundle"
            PasskeyDiagnostics.failure("recovery: \(reason)")
            return .failure(.bundleDecryptFailed, message: reason)
        }
        let cek: Data
        do {
            cek = try ceremonies.unwrapKeyWithPRFResult(
                wrappedKey: candidate.wrappedKey,
                prfResult: evaluated.prfResult
            )
        } catch {
            let reason = "bundle unwrap failed"
            let detail = PasskeyDiagnostics.describe(error)
            PasskeyDiagnostics.failure("recovery: \(reason)", detail: detail)
            return .failure(.bundleDecryptFailed, message: "\(reason): \(detail)")
        }
        guard let keyIdHex = validatedKeyId(cek: cek, enclaveKeyId: state.keyId) else {
            return .failure(.bundleDecryptFailed, message: "unwrapped key failed the key id check")
        }
        if let bundle = state.bundles.values.first(where: { stores($0, candidate.wrappedKey) }),
           let verifier = try? removalVerifier(of: candidate.wrappedKey, output: evaluated.prfResult) {
            await backfillVerifier(verifier, of: bundle, keyIdHex: keyIdHex, cek: cek, registry: registry)
        }
        return .success(
            cek: cek,
            keyIdHex: keyIdHex,
            credentialId: evaluated.credentialId,
            createdVia: state.createdVia
        )
    }

    /// Derive the key id for an unwrapped CEK and enforce the §8.6
    /// binding check against the enclave's registered key id, logging
    /// any failure. Returns the derived key id hex when it matches.
    private static func validatedKeyId(
        cek: Data,
        enclaveKeyId: String?
    ) -> String? {
        guard let keyIdHex = try? ContentKeyBundle.deriveKeyIdHex(cek: cek) else {
            PasskeyDiagnostics.failure("recovery: bundle key id derivation failed")
            return nil
        }
        guard keyIdHex == enclaveKeyId else {
            PasskeyDiagnostics.failure(
                "recovery: bundle key id mismatch derived=\(PasskeyDiagnostics.keyIdPrefix(keyIdHex)) "
                + "enclave=\(PasskeyDiagnostics.keyIdPrefix(enclaveKeyId))"
            )
            return nil
        }
        return keyIdHex
    }

    /// Recover the user's CEK by re-authenticating their passkey and
    /// unwrapping a candidate bundle. The caller supplies the bundles —
    /// typically from a fresh `keyCurrent()` probe.
    /// Also gives back what the passkey opened, for the backfill of the
    /// bundle's removal verifier.
    private static func unlockWithPasskey(
        candidates: [KeyState.Bundle],
        prefer: String?,
        silent: Bool,
        ceremonies: PasskeyCeremonies
    ) async -> (PasskeyFlowResult, RecoveredKey?) {
        let candidateSet = TinfoilWrappedKeyAdapter.partition(
            candidates,
            preferredCredentialId: prefer
        )
        guard !candidateSet.current.isEmpty else {
            return (.failure(.noRemoteBundle), nil)
        }
        let recovered: RecoveredKey
        do {
            recovered = try await ceremonies.recoverKey(
                wrappedKeys: candidateSet.current.map(\.wrappedKey),
                preferredCredentialId: prefer,
                immediatelyAvailable: silent
            )
        } catch let err {
            return (.failure(failureFromPasskeyError(err), message: err.localizedDescription), nil)
        }

        let keyIdHex: String
        do {
            keyIdHex = try ContentKeyBundle.deriveKeyIdHex(cek: recovered.key)
        } catch {
            return (.failure(.bundleDecryptFailed, message: error.localizedDescription), nil)
        }

        return (.success(
            cek: recovered.key,
            keyIdHex: keyIdHex,
            credentialId: recovered.credentialId,
            createdVia: nil
        ), recovered)
    }

    // MARK: - First-time backup: register the existing local CEK

    /// Back up an already-local CEK to the enclave by creating a
    /// passkey, wrapping the *existing* CEK under that passkey's
    /// PRF-derived KEK, and calling `register-key` with that bundle.
    /// Used by "Add this device to passkey backup" when the enclave
    /// has no key yet but the device already has one — generating a
    /// fresh CEK in that case would silently strand every local
    /// chat sealed under the existing key.
    static func registerExistingKeyWithPasskey(
        existingCek: Data,
        user: PasskeyUserInfo,
        createdVia: KeyOrigin = .recovery,
        source: PasskeySource,
        ceremonies: PasskeyCeremonies = PasskeyService.shared,
        registry: KeyRegistryCalls? = nil
    ) async -> PasskeyFlowResult {
        // The workspace bound now, whose registry stays this flow's through the passkey prompt.
        let registry = registry ?? KeyRegistry.shared.pinnedToBoundAccount()
        return await registerKeyWithPasskey(
            user: user,
            cek: existingCek,
            createdVia: createdVia,
            source: source,
            confirmedEtag: nil,
            ceremonies: ceremonies,
            registry: registry
        )
    }

    // MARK: - Multi-device: enroll new passkey for current CEK

    /// Adds a bundle of the current key under this device's passkey. A
    /// passkey whose bundle the registry already holds, as `registered`
    /// lists them, never has one sent again: the registry keeps that
    /// bundle, which this device's passkey opens or which is broken. The
    /// registry is read again once the passkey answers, as another device
    /// may have replaced the key or removed the bundle meanwhile.
    static func addBundleForCurrentKey(
        cek: Data,
        keyIdHex: String,
        user: PasskeyUserInfo,
        source: PasskeySource,
        registered: KeyState,
        ceremonies: PasskeyCeremonies = PasskeyService.shared,
        registry: KeyRegistryCalls? = nil
    ) async -> PasskeyFlowResult {
        // The workspace bound now, whose registry stays this flow's through the passkey prompt.
        let registry = registry ?? KeyRegistry.shared.pinnedToBoundAccount()
        let created: CreatedWrappedKey
        var asserted: EvaluatedCredential?
        do {
            let passkey = try await localPasskey(for: cek, user: user, source: source, ceremonies: ceremonies)
            if case .asserted(let evaluated) = passkey {
                asserted = evaluated
                if let held = registered.bundles.values.first(where: { $0.credentialId == evaluated.credentialId }) {
                    guard opens(held, keyIdHex: keyIdHex, with: evaluated, ceremonies: ceremonies) else {
                        PasskeyDiagnostics.failure("addBundle: this device's passkey does not open its bundle")
                        return .failure(.bundleBroken)
                    }
                    return await confirmHeld(cek: cek, keyIdHex: keyIdHex, credentialId: evaluated.credentialId, registry: registry)
                }
            }
            created = try wrapped(cek, under: passkey, ceremonies: ceremonies)
        } catch let err {
            return .failure(failureFromPasskeyError(err), message: err.localizedDescription)
        }

        do {
            try await registry.addBundle(
                keyId: keyIdHex,
                key: cek.base64EncodedString(),
                bundleInput(created)
            )
        } catch let err as HarnessError where err.code == HarnessErrorCode.bundleExists {
            // Another request stored this passkey's bundle meanwhile. It is
            // never sent again with other bytes: the one stored is done where
            // this device's passkey opens it to this key, and else broken.
            guard let asserted else { return .failure(.bundleBroken) }
            let now: KeyState
            do {
                now = try await registry.current()
            } catch let err as HarnessError {
                return .failure(failureFromRegistryError(err), message: err.localizedDescription)
            } catch {
                return .failure(.enclaveUnavailable, message: error.localizedDescription)
            }
            guard now.keyId == keyIdHex,
                  let stored = now.bundles.values.first(where: { $0.credentialId == asserted.credentialId }),
                  opens(stored, keyIdHex: keyIdHex, with: asserted, ceremonies: ceremonies)
            else { return .failure(.bundleBroken) }
            return .success(cek: cek, keyIdHex: keyIdHex, credentialId: asserted.credentialId, createdVia: nil)
        } catch let err as HarnessError {
            return .failure(failureFromRegistryError(err), message: err.localizedDescription)
        } catch {
            return .failure(.enclaveUnavailable, message: error.localizedDescription)
        }

        return .success(
            cek: cek,
            keyIdHex: keyIdHex,
            credentialId: created.credentialId,
            createdVia: nil
        )
    }

    /// Succeeds where the registry still holds the key `keyIdHex` names with
    /// `credentialId`'s bundle of it.
    private static func confirmHeld(
        cek: Data,
        keyIdHex: String,
        credentialId: String,
        registry: KeyRegistryCalls
    ) async -> PasskeyFlowResult {
        let now: KeyState
        do {
            now = try await registry.current()
        } catch let err as HarnessError {
            return .failure(failureFromRegistryError(err), message: err.localizedDescription)
        } catch {
            return .failure(.enclaveUnavailable, message: error.localizedDescription)
        }
        guard now.keyId == keyIdHex, now.bundles.values.contains(where: { $0.credentialId == credentialId }) else {
            PasskeyDiagnostics.failure("addBundle: the key or this passkey's bundle changed during the prompt")
            return .failure(.keyChangedElsewhere)
        }
        return .success(cek: cek, keyIdHex: keyIdHex, credentialId: credentialId, createdVia: nil)
    }

    /// `cek` wrapped under a passkey on this device from `source`, for a
    /// start fresh to register the key with, or nil where there is none.
    static func bundleUnderLocalPasskey(
        cek: Data,
        user: PasskeyUserInfo,
        source: PasskeySource,
        ceremonies: PasskeyCeremonies = PasskeyService.shared
    ) async -> KeyBundleInput? {
        guard let passkey = try? await localPasskey(for: cek, user: user, source: source, ceremonies: ceremonies),
              let created = try? wrapped(cek, under: passkey, ceremonies: ceremonies)
        else { return nil }
        return bundleInput(created)
    }

    /// Revoke a passkey bundle from the current key. Caller still
    /// holds the CEK locally so cloud reads/writes keep working from
    /// other enrolled passkeys. Throws on enclave error so callers
    /// can react to the specific failure (network, auth, no such
    /// bundle, etc.) instead of a yes/no signal.
    ///
    /// Only the passkey's holder removes its bundle: the passkey, asked of
    /// this device or of another nearby, since whoever holds it is the
    /// proof, opens the bundle here, which gives the removal secret the
    /// registry checks. A bundle without a verifier gets it first, as one
    /// the passkey opened may. Throws `PasskeyBundleRemovalError.passkeyNeeded`
    /// where the passkey that answered does not open the bundle.
    static func removeBundleFromCurrentKey(
        cek: Data,
        keyIdHex: String,
        bundle: KeyState.Bundle,
        ceremonies: PasskeyCeremonies = PasskeyService.shared,
        registry: KeyRegistryCalls? = nil
    ) async throws {
        let registry = registry ?? KeyRegistry.shared.pinnedToBoundAccount()
        guard let wrappedKey = TinfoilWrappedKeyAdapter.partition([bundle], preferredCredentialId: nil).current.first?.wrappedKey else {
            throw PasskeyBundleRemovalError.passkeyNeeded
        }
        let evaluated = try await ceremonies.evaluateCredential(
            credentialIds: [bundle.credentialId],
            preferredCredentialId: bundle.credentialId,
            immediatelyAvailable: false
        )
        let removalSecret: Data
        do {
            guard evaluated.credentialId == bundle.credentialId,
                  opens(bundle, keyIdHex: keyIdHex, with: evaluated, ceremonies: ceremonies)
            else { throw PasskeyBundleRemovalError.passkeyNeeded }
            removalSecret = try deriveRemovalSecret(
                profile: TinfoilPasskeyProfile.current,
                prfOutput: evaluated.prfResult.output,
                wrapped: wrappedKey
            )
        } catch {
            throw PasskeyBundleRemovalError.passkeyNeeded
        }
        let key = cek.base64EncodedString()
        // A bundle the key no longer holds is refused with BUNDLE_NOT_FOUND,
        // which ends the removal as one already done, its secret unsent.
        if !bundle.hasRemovalVerifier {
            try await registry.attachVerifier(keyId: keyIdHex, key: key, KeyBundleInput(
                credentialId: bundle.credentialId,
                kekIv: bundle.kekIv,
                encryptedKeys: bundle.encryptedKeys,
                removalVerifier: try TinfoilPasskeyKit.removalVerifierHex(removalSecret: removalSecret)
            ))
        }
        try await registry.removeBundle(
            keyId: keyIdHex,
            key: key,
            credentialId: bundle.credentialId,
            removalSecret: try removalSecretHex(removalSecret: removalSecret)
        )
    }

    /// The registry's bundle of a key wrapped under a passkey on this
    /// device, with the verifier its removal is checked against and how the
    /// passkey's authenticator was attached.
    private static func bundleInput(_ created: CreatedWrappedKey) -> KeyBundleInput {
        let fields = TinfoilWrappedKeyAdapter.bundleBody(created.wrappedKey)
        return KeyBundleInput(
            credentialId: fields.credentialId,
            kekIv: fields.kekIvHex,
            encryptedKeys: fields.wrappedKeyHex,
            removalVerifier: created.removalVerifierHex,
            authenticatorAttachment: created.authenticatorAttachment.map { .init(value1: $0 == .platform ? .platform : .crossPlatform) }
        )
    }

    /// Whether the registry stores `bundle` as `wrappedKey`, byte for byte.
    private static func stores(_ bundle: KeyState.Bundle, _ wrappedKey: WrappedKey) -> Bool {
        let fields = TinfoilWrappedKeyAdapter.enclaveFields(wrappedKey)
        return bundle.credentialId == fields.credentialId && bundle.kekIv == fields.kekIvHex && bundle.encryptedKeys == fields.wrappedKeyHex
    }

    /// The verifier of `wrappedKey`'s removal secret with `output`, which opens it.
    private static func removalVerifier(of wrappedKey: WrappedKey, output: PRFResult) throws -> String {
        try TinfoilPasskeyKit.removalVerifierHex(removalSecret: deriveRemovalSecret(
            profile: TinfoilPasskeyProfile.current,
            prfOutput: output.output,
            wrapped: wrappedKey
        ))
    }

    /// Gives `bundle`, which this device just opened, the removal verifier it
    /// lacks: sent with the bundle exactly as stored, the registry only
    /// attaches it, and never stores a bundle. A bundle that has one is left
    /// as it is, and a refusal, as for a bundle removed meanwhile, drops the
    /// backfill and leaves the unlock as it was.
    private static func backfillVerifier(
        _ verifierHex: String,
        of bundle: KeyState.Bundle,
        keyIdHex: String,
        cek: Data,
        registry: KeyRegistryCalls
    ) async {
        guard !bundle.hasRemovalVerifier else { return }
        do {
            // A bundle removed while the passkey prompt was open is refused,
            // but read first, none is asked for in vain: the verifier goes
            // only to the same bundle of the same key, still without one.
            let current = try await registry.current()
            guard current.keyId == keyIdHex,
                  current.bundles.values.contains(where: {
                      $0.credentialId == bundle.credentialId && $0.kekIv == bundle.kekIv
                          && $0.encryptedKeys == bundle.encryptedKeys && !$0.hasRemovalVerifier
                  })
            else { return }
            try await registry.attachVerifier(keyId: keyIdHex, key: cek.base64EncodedString(), KeyBundleInput(
                credentialId: bundle.credentialId,
                kekIv: bundle.kekIv,
                encryptedKeys: bundle.encryptedKeys,
                removalVerifier: verifierHex
            ))
        } catch {
            PasskeyDiagnostics.warn("backfill: removal verifier not attached", detail: PasskeyDiagnostics.describe(error))
        }
    }

    /// The passkey on this device `cek` is wrapped under: one made for it,
    /// which a passkey saved on another device is not, or one of the user's
    /// passkeys, asked of this device alone. Throws `LocalPasskeyRefusal`
    /// where no passkey on this device is had.
    private static func localPasskey(
        for cek: Data,
        user: PasskeyUserInfo,
        source: PasskeySource,
        ceremonies: PasskeyCeremonies
    ) async throws -> LocalPasskey {
        switch source {
        case .create:
            return try await newPasskey(for: cek, user: user, excluding: [], ceremonies: ceremonies)
        case .existing(let credentialIds):
            return try await onThisDevice(credentialIds, ceremonies: ceremonies)
        case .existingOrNew(let credentialIds):
            do {
                return try await onThisDevice(credentialIds, ceremonies: ceremonies)
            } catch LocalPasskeyRefusal.noneOnThisDevice {
                return try await newPasskey(for: cek, user: user, excluding: credentialIds, ceremonies: ceremonies)
            }
        }
    }

    /// One of `credentialIds` as this device alone answers for it.
    private static func onThisDevice(_ credentialIds: [String], ceremonies: PasskeyCeremonies) async throws -> LocalPasskey {
        let evaluated: EvaluatedCredential
        do {
            evaluated = try await ceremonies.evaluateCredential(
                credentialIds: credentialIds,
                preferredCredentialId: nil,
                immediatelyAvailable: true
            )
        } catch PasskeyError.userCancelled {
            throw LocalPasskeyRefusal.noneOnThisDevice
        }
        guard evaluated.authenticatorAttachment == .platform else { throw LocalPasskeyRefusal.noneOnThisDevice }
        return .asserted(evaluated)
    }

    /// A passkey made on this device for `cek`, unless the authenticator
    /// holds one of `excluded`: a passkey made for the user replaces any
    /// other of theirs it holds, and every key wrapped under that one. The
    /// one it holds is used instead, as this device answers for it.
    private static func newPasskey(
        for cek: Data,
        user: PasskeyUserInfo,
        excluding excluded: [String],
        ceremonies: PasskeyCeremonies
    ) async throws -> LocalPasskey {
        let created: CreatedWrappedKey
        do {
            created = try await ceremonies.createAndWrapKey(
                userId: user.userId,
                userEmail: user.userEmail,
                displayName: user.displayName,
                key: cek,
                excludeCredentialIds: excluded
            )
        } catch PasskeyError.alreadyRegistered {
            // The authenticator holds one of them, so asked again it answers
            // on this device unless the user closes the prompt, which stays
            // a cancellation rather than "none here".
            let evaluated = try await ceremonies.evaluateCredential(
                credentialIds: excluded,
                preferredCredentialId: nil,
                immediatelyAvailable: true
            )
            guard evaluated.authenticatorAttachment == .platform else { throw LocalPasskeyRefusal.noneOnThisDevice }
            return .asserted(evaluated)
        }
        guard created.authenticatorAttachment == .platform else { throw LocalPasskeyRefusal.savedElsewhere }
        return .created(created)
    }

    /// The key wrapped under this device's `passkey`.
    private static func wrapped(_ cek: Data, under passkey: LocalPasskey, ceremonies: PasskeyCeremonies) throws -> CreatedWrappedKey {
        switch passkey {
        case .created(let created):
            return created
        case .asserted(let evaluated):
            let wrappedKey = try ceremonies.wrapKeyWithPRFResult(
                key: cek,
                credentialId: evaluated.credentialId,
                prfResult: evaluated.prfResult
            )
            return CreatedWrappedKey(
                credentialId: evaluated.credentialId,
                wrappedKey: wrappedKey,
                authenticatorAttachment: evaluated.authenticatorAttachment,
                removalVerifierHex: try removalVerifier(of: wrappedKey, output: evaluated.prfResult)
            )
        }
    }

    /// Whether `bundle` opens with the output `evaluated` gave, to the key `keyIdHex` names.
    private static func opens(
        _ bundle: KeyState.Bundle,
        keyIdHex: String,
        with evaluated: EvaluatedCredential,
        ceremonies: PasskeyCeremonies
    ) -> Bool {
        guard let candidate = TinfoilWrappedKeyAdapter.partition([bundle], preferredCredentialId: nil).current.first,
              let cek = try? ceremonies.unwrapKeyWithPRFResult(wrappedKey: candidate.wrappedKey, prfResult: evaluated.prfResult)
        else { return false }
        return (try? ContentKeyBundle.deriveKeyIdHex(cek: cek)) == keyIdHex
    }

    // MARK: - Mapping

    static func failureFromPasskeyError(_ err: Error) -> PasskeyFlowFailure {
        if let refusal = err as? LocalPasskeyRefusal {
            switch refusal {
            case .noneOnThisDevice:
                return .noPasskeyOnThisDevice
            case .savedElsewhere:
                return .passkeySavedElsewhere
            }
        }
        if let passkeyError = err as? PasskeyError {
            switch passkeyError {
            case .prfNotSupported, .prfOutputMissing:
                return .prfUnsupported
            case .userCancelled:
                return .userCancelled
            case .timedOut:
                return .timedOut
            case .authorizationFailed, .randomGenerationFailed, .invalidBase64url, .alreadyRegistered:
                return .registerFailed
            case .presentationAnchorUnavailable:
                return .presentationUnavailable
            }
        }
        PasskeyDiagnostics.warn(
            "mapping unrecognized passkey error to userCancelled",
            detail: err.localizedDescription
        )
        return .userCancelled
    }

    static func failureFromRegistryError(_ err: HarnessError) -> PasskeyFlowFailure {
        if err.isKeyMismatch { return .remoteKeyExists }
        if err.isRegistryUnavailable { return .enclaveUnavailable }
        return .registerFailed
    }

    private static func generateCek() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: ContentKeyBundle.cekByteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw PasskeyError.randomGenerationFailed
        }
        return Data(bytes)
    }
}
