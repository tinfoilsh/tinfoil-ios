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

    /// A key is wrapped under a passkey the user has whenever one is known,
    /// in any workspace. A passkey is made only for a user known to have
    /// none: nil when that cannot be told, as when the workspaces could not
    /// be listed, or a registry that may wrap a key under a passkey this
    /// device does not know was never read here.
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
        if !credentialIds.isEmpty { return .existing(credentialIds) }
        guard workspacesListed, !requiredRegistries.contains(where: { $0 == nil }) else { return nil }
        return .create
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

@MainActor
enum PasskeyKeyFlow {

    // MARK: - Brand-new user: generate + register CEK

    static func registerNewKeyWithPasskey(
        user: PasskeyUserInfo,
        createdVia: KeyOrigin = .passkey,
        source: PasskeySource
    ) async -> PasskeyFlowResult {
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
            source: source
        )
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
        source: PasskeySource
    ) async -> PasskeyFlowResult {
        guard cek.count == ContentKeyBundle.cekByteCount else {
            return .failure(.registerFailed, message: "CEK is the wrong size")
        }
        // The key is registered with the workspace it was made for, whose
        // registry stays the one bound now through the passkey prompt.
        let registry = KeyRegistry.shared.pinnedToBoundAccount()

        let created: CreatedWrappedKey
        do {
            created = try await wrap(cek, user: user, source: source)
        } catch let err {
            return .failure(failureFromPasskeyError(err), message: err.localizedDescription)
        }

        let keyIdHex: String
        do {
            keyIdHex = try ContentKeyBundle.deriveKeyIdHex(cek: cek)
        } catch {
            return .failure(.registerFailed, message: error.localizedDescription)
        }

        let bundle = TinfoilWrappedKeyAdapter.bundleBody(created.wrappedKey)

        // `If-Match: *` is create-only: the controlplane rejects it
        // whenever a key row already exists. A start-fresh over an
        // existing key must instead CAS on the current etag so the
        // wipe-and-replace lands (the recovery chooser shows the
        // start-fresh option precisely when a key is registered).
        var ifMatch = KeyRegistry.noKey
        if createdVia == .startFresh {
            do {
                let current = try await registry.current()
                if current.keyId != nil, let etag = current.etag {
                    ifMatch = etag
                }
            } catch {
                // Fall through with '*': correct for the no-key case,
                // and fails closed (key mismatch) when a key actually exists.
            }
        }

        do {
            _ = try await registry.register(
                key: cek.base64EncodedString(),
                ifMatch: ifMatch,
                createdVia: createdVia,
                initialBundle: KeyBundleInput(credentialId: bundle.credentialId, kekIv: bundle.kekIvHex, encryptedKeys: bundle.wrappedKeyHex)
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
    static func unlockFromServer(prefer: String? = nil, silent: Bool = false) async -> PasskeyFlowResult {
        let state: KeyState
        do {
            state = try await KeyRegistry.shared.current()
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
        let result = await unlockWithPasskey(
            candidates: candidates,
            prefer: prefer,
            silent: silent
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
        return .success(
            cek: cek,
            keyIdHex: derivedKeyIdHex,
            credentialId: credentialId,
            createdVia: state.createdVia
        )
    }

    static func recoverFromRegistry(
        state: KeyState,
        prefer: String?,
        immediatelyAvailable: Bool
    ) async -> PasskeyFlowResult {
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
            evaluated = try await PasskeyService.shared.evaluateCredential(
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
            cek = try PasskeyService.shared.unwrapKeyWithPRFResult(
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
    private static func unlockWithPasskey(
        candidates: [KeyState.Bundle],
        prefer: String? = nil,
        silent: Bool = false
    ) async -> PasskeyFlowResult {
        let candidateSet = TinfoilWrappedKeyAdapter.partition(
            candidates,
            preferredCredentialId: prefer
        )
        guard !candidateSet.current.isEmpty else {
            return .failure(.noRemoteBundle)
        }
        let credentialId: String
        let cek: Data
        do {
            let recovered = try await PasskeyService.shared.recoverKey(
                wrappedKeys: candidateSet.current.map(\.wrappedKey),
                preferredCredentialId: prefer,
                immediatelyAvailable: silent
            )
            credentialId = recovered.credentialId
            cek = recovered.key
        } catch let err {
            return .failure(failureFromPasskeyError(err), message: err.localizedDescription)
        }

        let keyIdHex: String
        do {
            keyIdHex = try ContentKeyBundle.deriveKeyIdHex(cek: cek)
        } catch {
            return .failure(.bundleDecryptFailed, message: error.localizedDescription)
        }

        return .success(
            cek: cek,
            keyIdHex: keyIdHex,
            credentialId: credentialId,
            createdVia: nil
        )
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
        source: PasskeySource
    ) async -> PasskeyFlowResult {
        return await registerKeyWithPasskey(
            user: user,
            cek: existingCek,
            createdVia: createdVia,
            source: source
        )
    }

    // MARK: - Multi-device: enroll new passkey for current CEK

    static func addBundleForCurrentKey(
        cek: Data,
        keyIdHex: String,
        user: PasskeyUserInfo,
        source: PasskeySource
    ) async -> PasskeyFlowResult {
        let registry = KeyRegistry.shared.pinnedToBoundAccount()
        let created: CreatedWrappedKey
        do {
            created = try await wrap(cek, user: user, source: source)
        } catch let err {
            return .failure(failureFromPasskeyError(err), message: err.localizedDescription)
        }

        let bundle = TinfoilWrappedKeyAdapter.bundleBody(created.wrappedKey)

        do {
            try await registry.addBundle(
                keyId: keyIdHex,
                key: cek.base64EncodedString(),
                KeyBundleInput(credentialId: bundle.credentialId, kekIv: bundle.kekIvHex, encryptedKeys: bundle.wrappedKeyHex)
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
            createdVia: nil
        )
    }

    /// Revoke a passkey bundle from the current key. Caller still
    /// holds the CEK locally so cloud reads/writes keep working from
    /// other enrolled passkeys. Throws on enclave error so callers
    /// can react to the specific failure (network, auth, no such
    /// bundle, etc.) instead of a yes/no signal.
    static func removeBundleFromCurrentKey(
        cek: Data,
        keyIdHex: String,
        credentialId: String
    ) async throws {
        try await KeyRegistry.shared.pinnedToBoundAccount().removeBundle(keyId: keyIdHex, key: cek.base64EncodedString(), credentialId: credentialId)
    }

    /// Wraps a key under a passkey made for it, or under one of the user's
    /// passkeys, which the user picks.
    private static func wrap(_ cek: Data, user: PasskeyUserInfo, source: PasskeySource) async throws -> CreatedWrappedKey {
        switch source {
        case .create:
            return try await PasskeyService.shared.createAndWrapKey(
                userId: user.userId,
                userEmail: user.userEmail,
                displayName: user.displayName,
                key: cek
            )
        case .existing(let credentialIds):
            let evaluated = try await PasskeyService.shared.evaluateCredential(
                credentialIds: credentialIds,
                immediatelyAvailable: false
            )
            let wrappedKey = try PasskeyService.shared.wrapKeyWithPRFResult(
                key: cek,
                credentialId: evaluated.credentialId,
                prfResult: evaluated.prfResult
            )
            return CreatedWrappedKey(credentialId: evaluated.credentialId, wrappedKey: wrappedKey)
        }
    }

    // MARK: - Mapping

    static func failureFromPasskeyError(_ err: Error) -> PasskeyFlowFailure {
        if let passkeyError = err as? PasskeyError {
            switch passkeyError {
            case .prfNotSupported, .prfOutputMissing:
                return .prfUnsupported
            case .userCancelled:
                return .userCancelled
            case .timedOut:
                return .timedOut
            case .authorizationFailed, .randomGenerationFailed, .invalidBase64url:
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
