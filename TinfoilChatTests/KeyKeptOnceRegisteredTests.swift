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
        let registry = FakeRegistry(state: olderChats)
        registry.refusal = opensNone

        await #expect(throws: CloudKeyAuthorizationError.self) {
            try await CloudKeyAuthorizationStore.applyEnteredKey(keys.generateKey(), keys: keys, registry: registry)
        }

        #expect(keys.getKey() == held)
        #expect(try keys.getAllKeys().primary == held)
        #expect(try keys.getAllKeys().alternatives == [older])
    }

    /// The keys are kept under a keychain service of their own, removed when
    /// the test ends.
    private func makeKeys() throws -> (EncryptionService, UserDefaults, () -> Void) {
        let name = "KeyKeptOnceRegisteredTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let keys = EncryptionService(keychainService: name, defaults: defaults)
        keys.bind(userId: "user-a")
        return (keys, defaults, {
            keys.clearKey()
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
            ] as CFDictionary)
            defaults.removePersistentDomain(forName: name)
        })
    }
}
