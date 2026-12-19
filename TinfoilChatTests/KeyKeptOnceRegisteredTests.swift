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
        registry.stateAfterRegistering = try registered(held, by: keys)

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
        registry.stateAfterRegistering = try registered(entered, by: keys)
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

    /// A refusal the Keychain cannot keep holds for as long as the app runs:
    /// the key is not used, and the refusal is tried again at the next.
    @Test func aRefusalTheKeychainCannotKeepHoldsForTheSession() async throws {
        let refusals = FailingRefusedKeys()
        let (keys, _, cleanup) = try makeKeys(refusals: refusals)
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        refusals.failsWrites = true

        #expect(keys.markRefused(held))
        #expect(keys.getKey() == nil)
        keys.bind(userId: "user-a")
        #expect(keys.getKey() == held)
    }

    /// A refused key stored again, as once the registry takes it, has its
    /// refusal cleared first: where that fails, the key is not stored, and
    /// the key stored before stays.
    @Test func aRefusalThatCannotBeClearedLeavesItsKeyUnstored() async throws {
        let refusals = FailingRefusedKeys()
        let (keys, _, cleanup) = try makeKeys(refusals: refusals)
        defer { cleanup() }
        let refused = keys.generateKey()
        let other = keys.generateKey()
        try await keys.setKey(refused)
        #expect(keys.markRefused(refused))
        try await keys.setKey(other)
        refusals.failsWrites = true

        await #expect(throws: EncryptionError.self) { try await keys.setKey(refused) }

        #expect(try keys.getAllKeys().primary == other)
    }

    /// A refusal recorded only for this session, as where the Keychain
    /// cannot keep it, holds though the Keychain keeps an older key's.
    @Test func aRefusalForTheSessionHoldsBesideAnOlderOneTheKeychainKeeps() async throws {
        let refusals = FailingRefusedKeys()
        let (keys, _, cleanup) = try makeKeys(refusals: refusals)
        defer { cleanup() }
        let older = keys.generateKey()
        let held = keys.generateKey()
        try await keys.setKey(older)
        #expect(keys.markRefused(older))
        try await keys.setKey(held)
        refusals.failsWrites = true

        #expect(keys.markRefused(held))

        #expect(keys.getKey() == nil)
    }

    /// A refusal that cannot be read may be the stored key's: the key is
    /// not used, nor another stored in its place, until it can be read.
    @Test func aRefusalThatCannotBeReadKeepsTheKeyFromUse() async throws {
        let refusals = FailingRefusedKeys()
        let (keys, _, cleanup) = try makeKeys(refusals: refusals)
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        refusals.failsReads = true

        #expect(keys.getKey() == nil)
        await #expect(throws: KeychainError.self) { try await keys.setKey(keys.generateKey()) }
        #expect(try keys.getAllKeys().primary == held)
    }

    /// The registry's state once it holds `key`, as `keys` derives its id.
    private func registered(_ key: String, by keys: EncryptionService) throws -> KeyState {
        KeyState(
            keyId: try ContentKeyBundle.deriveKeyIdHex(cek: keys.getAlternativeKeyBytes(key)),
            etag: "since", bundles: [:], createdVia: KeyOrigin.recovery.rawValue, createdAt: nil, hasData: true
        )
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
    /// the test ends, and their refusal in `refusals` where one is given.
    private func makeKeys(refusals: RefusedKeyStore? = nil) throws -> (EncryptionService, String, () -> Void) {
        let name = "KeyKeptOnceRegisteredTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let keys = EncryptionService(keychainService: name, defaults: defaults, refusedKeys: refusals)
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

/// Refusals kept in memory, whose reads or writes fail once `failsReads` or
/// `failsWrites` is set.
private final class FailingRefusedKeys: RefusedKeyStore {
    private var kept: [String: String] = [:]
    var failsReads = false
    var failsWrites = false

    func load(account: String) throws -> String? {
        if failsReads { throw KeychainError.failed(errSecIO) }
        return kept[account]
    }

    func save(_ keyId: String?, account: String) throws {
        if failsWrites { throw EncryptionError.keychainSaveFailed(status: errSecIO) }
        kept[account] = keyId
    }
}
