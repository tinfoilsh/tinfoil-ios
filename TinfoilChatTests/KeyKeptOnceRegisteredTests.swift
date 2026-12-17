import Foundation
import Security
import Testing
@testable import TinfoilChat

/// On an account whose chats predate the key registry, the registry refuses
/// a key that opens none of them. A key the user enters is kept only once the
/// registry holds it; a key this iPhone already held is kept but no longer
/// used once refused.
@MainActor
@Suite("Keeping a key only once the registry holds it")
struct KeyKeptOnceRegisteredTests {
    private let olderChats = KeyState(keyId: nil, etag: nil, bundles: [:], createdVia: nil, createdAt: nil, hasData: true)
    private let opensNone = HarnessError(code: HarnessErrorCode.keyMismatch, message: "The key opens none of the account's stored data", action: .unlock)

    @Test func aKeyTheUserEntersIsKeptOnceTheRegistryHoldsIt() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        let entered = keys.generateKey()
        let registry = FakeRegistry(state: olderChats)

        try await CloudKeyAuthorizationStore.applyEnteredKey(entered, keys: keys, registry: registry)

        #expect(registry.registrations.map(\.createdVia) == [.recovery])
        #expect(try keys.getAllKeys().primary == entered)
        #expect(try keys.getAllKeys().alternatives == [held])
    }

    @Test func aKeyTheUserEntersThatTheRegistryRefusesIsNotKept() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let older = keys.generateKey()
        let held = keys.generateKey()
        try await keys.setKey(older)
        try await keys.setKey(held)
        let registry = refusingRegistry()

        await #expect(throws: CloudKeyAuthorizationError.self) {
            try await CloudKeyAuthorizationStore.applyEnteredKey(keys.generateKey(), keys: keys, registry: registry)
        }

        #expect(keys.getKey() == held)
        #expect(try keys.getAllKeys().primary == held)
        #expect(try keys.getAllKeys().alternatives == [older])
    }

    @Test func aHeldKeyTheRegistryRefusesIsKeptWithItsHistoryButNoLongerUsed() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let older = keys.generateKey()
        let held = keys.generateKey()
        try await keys.setKey(older)
        try await keys.setKey(held)
        let registry = refusingRegistry()

        await #expect(throws: CloudKeyAuthorizationError.self) {
            try await CloudKeyAuthorizationStore.registerHeldKey(keys: keys, registry: registry)
        }

        #expect(try keys.getAllKeys().primary == held)
        #expect(try keys.getAllKeys().alternatives == [older])
        #expect(keys.getKey() == nil)
        #expect(!keys.hasEncryptionKey())
        #expect(throws: EncryptionError.self) { try keys.getKeyBytesOrThrow() }
        await #expect(throws: EncryptionError.self) { try await keys.initialize() }
    }

    @Test func aHeldKeyTheRegistryHoldsDespiteARefusalStaysInUse() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        let registry = refusingRegistry()
        registry.stateAfterRegistering = KeyState(
            keyId: try ContentKeyBundle.deriveKeyIdHex(cek: keys.getAlternativeKeyBytes(held)),
            etag: "since", bundles: [:], createdVia: KeyOrigin.recovery.rawValue, createdAt: nil, hasData: true
        )

        try await CloudKeyAuthorizationStore.registerHeldKey(keys: keys, registry: registry)

        #expect(keys.getKey() == held)
        #expect(registry.migrations.count == 1)
    }

    /// The app binds the account's keys again at each launch, which removes
    /// replaced keys held without a key beside them.
    @Test func aHeldKeyTheRegistryRefusedIsNotOfferedAgainAtTheNextLaunch() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let older = keys.generateKey()
        let held = keys.generateKey()
        try await keys.setKey(older)
        try await keys.setKey(held)
        await refuseHeldKey(keys)

        keys.bind(userId: "user-a")
        let nextLaunch = FakeRegistry(state: olderChats)
        try await CloudKeyAuthorizationStore.registerHeldKey(keys: keys, registry: nextLaunch)

        #expect(nextLaunch.reads == 0)
        #expect(nextLaunch.registrations.isEmpty)
        #expect(try keys.getAllKeys().primary == held)
        #expect(try keys.getAllKeys().alternatives == [older])
        #expect(keys.getKey() == nil)
    }

    @Test func aKeyEnteredAfterARefusedOneTakesItsPlaceAndKeepsItAsAnOlderKey() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        await refuseHeldKey(keys)
        let entered = keys.generateKey()

        try await CloudKeyAuthorizationStore.applyEnteredKey(entered, keys: keys, registry: FakeRegistry(state: olderChats))

        #expect(keys.getKey() == entered)
        #expect(keys.hasEncryptionKey())
        #expect(try keys.getAllKeys().alternatives == [held])
    }

    @Test func aRefusedKeyTheRegistryLaterHoldsIsUsedAgain() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        await refuseHeldKey(keys)

        try await CloudKeyAuthorizationStore.applyEnteredKey(held, keys: keys, registry: FakeRegistry(state: olderChats))

        #expect(keys.getKey() == held)
    }

    @Test func forgettingTheKeyForgetsItsRefusal() async throws {
        let (keys, name, cleanup) = try makeKeys()
        defer { cleanup() }
        try await keys.setKey(keys.generateKey())
        await refuseHeldKey(keys)
        #expect(refusalStored(keychainService: name))

        keys.clearKey()

        #expect(!refusalStored(keychainService: name))
    }

    @Test func anEnteredKeyTheRegistryTookThoughItsAnswerWasLostIsKept() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let entered = keys.generateKey()
        let registry = FakeRegistry(state: olderChats)
        registry.stateAfterRegistering = KeyState(
            keyId: try ContentKeyBundle.deriveKeyIdHex(cek: keys.getAlternativeKeyBytes(entered)),
            etag: "since", bundles: [:], createdVia: KeyOrigin.recovery.rawValue, createdAt: nil, hasData: true
        )
        registry.refusal = URLError(.networkConnectionLost)

        try await CloudKeyAuthorizationStore.applyEnteredKey(entered, keys: keys, registry: registry)

        #expect(keys.getKey() == entered)
    }

    /// The Keychain keeps the key after the app is deleted, and so keeps its
    /// refusal; the app's own settings go with it.
    @Test func aRefusalOutlivesTheAppBeingReinstalled() async throws {
        let (keys, name, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        await refuseHeldKey(keys)
        let freshSettings = "\(name).reinstalled"
        let defaults = try #require(UserDefaults(suiteName: freshSettings))
        defer { defaults.removePersistentDomain(forName: freshSettings) }

        let reinstalled = EncryptionService(keychainService: name, defaults: defaults)
        reinstalled.bind(userId: "user-a")

        #expect(try reinstalled.getAllKeys().primary == held)
        #expect(reinstalled.getKey() == nil)
    }

    /// A passkey recovery puts the keys back as they were when the key it
    /// recovered is not the registry's.
    @Test func aRefusedKeyPutBackAfterAFailedRecoveryStaysRefused() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        try await keys.setKey(keys.generateKey())
        try await keys.setKey(keys.generateKey())
        await refuseHeldKey(keys)
        let before = try keys.getAllKeys()

        try await keys.setKey(keys.generateKey())
        try keys.replaceKeyBundle(primary: before.primary, alternatives: before.alternatives)

        #expect(try keys.getAllKeys().primary == before.primary)
        #expect(keys.getKey() == nil)
    }

    @Test func anEnteredKeyTheRegistryHoldsStaysInUseWhereTheKeychainRefusesIt() async throws {
        let name = "KeyKeptOnceRegisteredTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // Bound to no account, the Keychain refuses to store a key.
        let keys = EncryptionService(keychainService: name, defaults: defaults)
        let entered = keys.generateKey()

        try await CloudKeyAuthorizationStore.applyEnteredKey(entered, keys: keys, registry: FakeRegistry(state: olderChats))

        #expect(keys.getKey() == entered)
    }

    /// A registry for an account with older chats that refuses every key,
    /// as one that opens none of them.
    private func refusingRegistry() -> FakeRegistry {
        let registry = FakeRegistry(state: olderChats)
        registry.refusal = opensNone
        return registry
    }

    /// Offers the key `keys` holds to a registry that refuses it, which
    /// must leave the key refused.
    private func refuseHeldKey(_ keys: EncryptionService) async {
        do {
            try await CloudKeyAuthorizationStore.registerHeldKey(keys: keys, registry: refusingRegistry())
            Issue.record("The registry's refusal of the held key was not reported")
        } catch CloudKeyAuthorizationError.heldKeyRefused {
        } catch {
            Issue.record("The held key was not refused but failed with \(error)")
        }
    }

    /// The keys are kept under a keychain service of their own, removed when
    /// the test ends.
    private func makeKeys() throws -> (EncryptionService, String, () -> Void) {
        let name = "KeyKeptOnceRegisteredTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let keys = EncryptionService(keychainService: name, defaults: defaults)
        keys.bind(userId: "user-a")
        return (keys, name, {
            keys.clearKey()
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
            ] as CFDictionary)
            defaults.removePersistentDomain(forName: name)
        })
    }

    /// Whether a refusal is stored under `keychainService`.
    private func refusalStored(keychainService: String) -> Bool {
        SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: "key_refused",
        ] as CFDictionary, nil) == errSecSuccess
    }
}
