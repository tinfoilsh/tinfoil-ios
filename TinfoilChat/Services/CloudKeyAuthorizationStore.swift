import Foundation
import OSLog

typealias CloudKeySnapshot = (primary: String?, alternatives: [String])

enum CloudKeyAuthorizationError: LocalizedError {
    case validationFailed(String)
    case rollbackFailed(underlying: Error)
    case authorizationUnavailable
    /// The registry refused the key this device held, which is kept but
    /// no longer used.
    case heldKeyRefused

    var errorDescription: String? {
        switch self {
        case .validationFailed(let message):
            return message
        case .rollbackFailed(let underlying):
            return "Failed to restore the previous encryption key: \(underlying.localizedDescription)"
        case .authorizationUnavailable:
            return "Failed to authorize the current encryption key."
        case .heldKeyRefused:
            return CloudKeyPreflightValidator.mismatchMessage
        }
    }
}

/// Puts a key in place only once the registry accepts it, and registers
/// the held key where the registry has none. Whether a key may open the
/// account's chats is read from the registry each time, never kept.
@MainActor
final class CloudKeyAuthorizationStore {
    static let shared = CloudKeyAuthorizationStore()
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Keys")

    private init() {}

    /// Stage a new key in memory, ask the registry to confirm it, and only
    /// then write it to the Keychain. On failure the staged key is dropped
    /// so a key the registry rejects is never persisted locally.
    func applyPrimaryKeyWithValidation(_ key: String) async throws {
        try await Self.applyEnteredKey(key, keys: EncryptionService.shared, registry: KeyRegistry.shared.pinnedToBoundAccount())
    }

    /// Keeps `key`, which the user entered, once it is the registry's key.
    /// Where the account has no key, `key` is registered first: the registry
    /// refuses a key that opens none of the account's older chats, and a key
    /// it refuses is never kept. The key held before stays as it was.
    static func applyEnteredKey(_ key: String, keys: EncryptionService, registry: KeyRegistryCalls) async throws {
        let resetElsewhere: Bool
        do {
            try await keys.setKey(key, persist: false)
            let registered = try await acceptEnteredKey(cek: keys.getKeyBytesOrThrow(), registry: registry)
            resetElsewhere = CloudSyncReset.replaced(keys.storedKeyId(), by: registered)
        } catch {
            keys.discardStagedKeyState()
            throw error
        }

        // The registry holds the key now, so it stays in use even where the
        // Keychain refuses it.
        do {
            try keys.persistCurrentKeyState(retiringReplaced: resetElsewhere)
        } catch {
            logger.error("Failed to store the entered key: \(error, privacy: .private)")
        }
    }

    /// Returns the registry's state as read before `cek` was accepted.
    private static func acceptEnteredKey(cek: Data, registry: KeyRegistryCalls) async throws -> KeyState {
        let current: KeyState
        do {
            current = try await registry.current()
        } catch {
            throw CloudKeyAuthorizationError.validationFailed(CloudKeyPreflightValidator.unknownRemoteStateMessage)
        }
        guard current.keyId == nil else {
            guard current.keyId == (try? ContentKeyBundle.deriveKeyIdHex(cek: cek)) else {
                throw CloudKeyAuthorizationError.validationFailed(CloudKeyPreflightValidator.mismatchMessage)
            }
            return current
        }
        do {
            _ = try await registry.register(
                key: cek.base64EncodedString(),
                ifMatch: KeyRegistry.noKey,
                createdVia: current.hasData ? .recovery : .manual,
                initialBundle: nil
            )
        } catch {
            if await holds(cek, registry: registry) { return current }
            if let error = error as? HarnessError, error.isKeyMismatch {
                throw CloudKeyAuthorizationError.validationFailed(CloudKeyPreflightValidator.mismatchMessage)
            }
            throw error
        }
        return current
    }

    /// The etag of the key the registry holds now, nil where it holds none,
    /// which a start fresh the user then confirms replaces.
    func registeredKeyEtag() async throws -> String? {
        try await KeyRegistry.shared.pinnedToBoundAccount().current().etag
    }

    /// Make the current (staged or persisted) primary CEK the registry's
    /// key for an explicit "start fresh". When existing cloud data sits
    /// under a different key, the chat service refuses the new key; the
    /// only way past it is registering with created_via=start_fresh,
    /// which atomically drops the old rows and rebinds the user to this
    /// CEK.
    ///
    /// No-op only when the registry's key already IS this CEK (matching
    /// key id) — a prior ceremony that registered it must not be wiped
    /// again. Every other state registers, including an empty remote and
    /// unregistered legacy data: start-fresh still needs the registry's
    /// key, or the chat service refuses every stored chat request under
    /// it. Throws when the registry can't be reached so the caller
    /// surfaces "try again" instead of stranding a local-only key the
    /// registry never accepted.
    ///
    /// - Parameters:
    ///   - confirmedEtag: The etag of the key the user confirmed replacing,
    ///     nil where none was registered then. A key another device
    ///     registered since makes the registry refuse the new one.
    ///   - initialBundle: The key wrapped under this device's passkey, which
    ///     the registry keeps with it, where one answered for it.
    func registerStartFreshKeyIfNeeded(confirmedEtag: String?, initialBundle: KeyBundleInput?) async throws {
        try await Self.registerStartFresh(
            cek: EncryptionService.shared.getKeyBytesOrThrow(),
            confirmedEtag: confirmedEtag,
            initialBundle: initialBundle,
            registry: KeyRegistry.shared.pinnedToBoundAccount()
        )
    }

    static func registerStartFresh(
        cek: Data,
        confirmedEtag: String?,
        initialBundle: KeyBundleInput?,
        registry: KeyRegistryCalls
    ) async throws {
        let current: KeyState
        do {
            current = try await registry.current()
        } catch {
            throw CloudKeyAuthorizationError.validationFailed(
                CloudKeyPreflightValidator.unknownRemoteStateMessage
            )
        }

        if let remoteKeyId = current.keyId,
           let localKeyId = try? ContentKeyBundle.deriveKeyIdHex(cek: cek),
           localKeyId == remoteKeyId {
            return
        }

        do {
            _ = try await registry.register(
                key: cek.base64EncodedString(),
                ifMatch: confirmedEtag ?? KeyRegistry.noKey,
                createdVia: .startFresh,
                initialBundle: initialBundle
            )
        } catch {
            if await holds(cek, registry: registry) { return }
            if let error = error as? HarnessError, error.isKeyMismatch {
                throw CloudKeyAuthorizationError.validationFailed(CloudKeyPreflightValidator.keyChangedElsewhereMessage)
            }
            throw error
        }
    }

    /// Makes the current (staged) key, made here, the account's key, as
    /// the registry's first: one the registry refuses, as when another
    /// device set up a key meanwhile, is never kept or shown.
    func registerNewKey() async throws {
        try await Self.registerNewKey(
            cek: EncryptionService.shared.getKeyBytesOrThrow(),
            registry: KeyRegistry.shared.pinnedToBoundAccount()
        )
    }

    static func registerNewKey(cek: Data, registry: KeyRegistryCalls) async throws {
        do {
            _ = try await registry.register(
                key: cek.base64EncodedString(),
                ifMatch: KeyRegistry.noKey,
                createdVia: .manual,
                initialBundle: nil
            )
        } catch {
            if await holds(cek, registry: registry) { return }
            if let error = error as? HarnessError, error.isKeyMismatch {
                throw CloudKeyAuthorizationError.validationFailed(CloudKeyPreflightValidator.keyExistsElsewhereMessage)
            }
            throw error
        }
    }

    /// Whether the registry holds `key` as the account's key with `bundle`'s
    /// passkey among its bundles. A registry that cannot be read holds none.
    func holds(bundle: KeyBundleInput, ofKey key: String) async -> Bool {
        guard let cek = try? EncryptionService.shared.getAlternativeKeyBytes(key) else { return false }
        return await Self.holds(bundle: bundle, of: cek, registry: KeyRegistry.shared.pinnedToBoundAccount())
    }

    static func holds(bundle: KeyBundleInput, of cek: Data, registry: KeyRegistryCalls) async -> Bool {
        guard let current = try? await registry.current(),
              let keyId = current.keyId, keyId == (try? ContentKeyBundle.deriveKeyIdHex(cek: cek)) else { return false }
        return current.bundles.values.contains { $0.credentialId == bundle.credentialId }
    }

    /// Whether the registry holds `cek` as the account's key, as it may
    /// after a registration that failed only on the way back, or one sent
    /// again after such a failure.
    private static func holds(_ cek: Data, registry: KeyRegistryCalls) async -> Bool {
        guard let keyId = try? await registry.current().keyId else { return false }
        return keyId == (try? ContentKeyBundle.deriveKeyIdHex(cek: cek))
    }

    /// Stages `key` in memory so the registry's handshake runs against it
    /// without writing it to the Keychain first, and keeps it only once
    /// `register` has made it the registry's key, so a new key is never
    /// stranded locally while the registry keeps another. Once the registry
    /// holds it, the key stays in use even where the Keychain refuses it, as
    /// it is then shown to be saved.
    static func registerStaged(
        _ key: String,
        retiringReplaced: Bool,
        keys: EncryptionService,
        checkAccount: () throws -> Void,
        register: () async throws -> Void
    ) async throws {
        do {
            try await keys.setKey(key, persist: false)
            try checkAccount()
            try await register()
        } catch {
            keys.discardStagedKeyState()
            throw error
        }
        do {
            try keys.persistCurrentKeyState(retiringReplaced: retiringReplaced)
        } catch {
            logger.error("Failed to store the registered key: \(error, privacy: .private)")
        }
    }

    /// Makes the held key the account's where the registry has none, and
    /// has the harness reseal under it the rows older keys sealed. An
    /// account whose rows predate the registry registers the key as the
    /// one that recovers them; an account without rows, as entered by hand.
    /// The harness reseals only under the registered key, and owns the
    /// resealing once asked. Once no row sealed under another key remains,
    /// the keys the held one replaced are dropped.
    ///
    /// A held key the registry refuses is kept but no longer used, and is
    /// not offered again (`heldKeyRefused`).
    func registerHeldKeyIfNeeded() async throws {
        try await Self.registerHeldKey(keys: EncryptionService.shared, registry: KeyRegistry.shared.pinnedToBoundAccount())
    }

    static func registerHeldKey(keys encryption: EncryptionService, registry: KeyRegistryCalls) async throws {
        let held = try encryption.getAllKeys()
        guard let primary = held.primary, !encryption.isRefused(primary),
              let primaryBytes = try? encryption.getAlternativeKeyBytes(primary) else { return }
        let current = try await registry.current()
        let target = primaryBytes.base64EncodedString()
        if let keyId = current.keyId {
            guard keyId == (try? ContentKeyBundle.deriveKeyIdHex(cek: primaryBytes)) else { return }
            guard current.hasData else {
                if !held.alternatives.isEmpty, try encryption.getAllKeys().primary == primary {
                    try encryption.clearKeyHistory()
                }
                return
            }
        } else {
            do {
                _ = try await registry.register(
                    key: target, ifMatch: KeyRegistry.noKey, createdVia: current.hasData ? .recovery : .manual, initialBundle: nil
                )
            } catch {
                // A registry that holds the key took it, whatever it answered.
                guard await holds(primaryBytes, registry: registry) else {
                    guard let refusal = error as? HarnessError, refusal.isKeyMismatch, encryption.markRefused(primary) else { throw error }
                    throw CloudKeyAuthorizationError.heldKeyRefused
                }
            }
            guard current.hasData else { return }
        }
        // Every key this device holds may have sealed a row.
        var keys = [target]
        for alternative in held.alternatives where alternative != primary {
            guard let bytes = try? encryption.getAlternativeKeyBytes(alternative) else { continue }
            keys.append(bytes.base64EncodedString())
        }
        try await registry.migrateAll(keys: keys, target: target)
    }

    /// Keeps the key just set when the registry accepts it, and otherwise
    /// puts the previous keys back.
    func validateCurrentPrimaryKey(rollingBackTo previousKeys: CloudKeySnapshot) async throws {
        let validation = await CloudKeyPreflightValidator.shared.validateCurrentPrimaryKey()
        guard validation.canWrite else {
            try rollbackToPreviousKeys(previousKeys)
            throw CloudKeyAuthorizationError.validationFailed(
                validation.message ?? CloudKeyPreflightValidator.mismatchMessage
            )
        }
    }

    private func rollbackToPreviousKeys(_ previousKeys: CloudKeySnapshot) throws {
        do {
            try EncryptionService.shared.replaceKeyBundle(
                primary: previousKeys.primary,
                alternatives: previousKeys.alternatives
            )
        } catch let rollbackError {
            EncryptionService.shared.clearKey()
            throw CloudKeyAuthorizationError.rollbackFailed(underlying: rollbackError)
        }
    }
}
