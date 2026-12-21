import Foundation
import Security
import Testing
@testable import TinfoilChat

/// A start fresh on another device deletes the rows this iPhone's key
/// sealed. The key is retired: kept for the user to copy, and never used
/// again.
@MainActor
@Suite("Retiring a key a start fresh replaced")
struct CloudSyncResetTests {
    private let userId = "user-a"

    // MARK: - Recognizing a start fresh

    @Test func aKeyAStartFreshReplacedIsRetiredWithTheKeysItReplaced() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let older = keys.generateKey()
        let held = keys.generateKey()
        try await keys.setKey(older)
        try await keys.setKey(held)
        let before = Date()

        let (state, outcome) = try await check(FakeRegistry(state: registered(createdVia: .startFresh)), keys)

        #expect(outcome == .retired)
        #expect(state.keyId == "new")
        #expect(keys.getKey() == nil)
        #expect(!keys.hasEncryptionKey())
        #expect(try keys.getAllKeys().primary == nil)
        #expect(try keys.getAllKeys().alternatives.isEmpty)
        #expect(keys.retiredKeys().map(\.key) == [held, older])
        #expect(keys.retiredKeys().allSatisfy { $0.retiredAt >= before && $0.retiredAt <= Date() })
    }

    /// Only a start fresh deletes what the held key sealed. After any other
    /// change of key, rows it sealed may remain.
    @Test(arguments: [KeyOrigin.passkey.rawValue, KeyOrigin.manual.rawValue, KeyOrigin.recovery.rawValue, "unknown", nil])
    func aKeyReplacedInAnotherWayStays(createdVia: String?) async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        let state = KeyState(keyId: "new", etag: "e", bundles: [:], createdVia: createdVia, createdAt: nil, hasData: true)

        let (_, outcome) = try await check(FakeRegistry(state: state), keys)

        #expect(outcome == .none)
        try expectHeld(held, keys)
    }

    @Test func aKeyStaysWhereTheRegistryHoldsItOrNoKeyOrCannotBeRead() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        let same = try registered(held, by: keys)
        let unregistered = KeyState(keyId: nil, etag: nil, bundles: [:], createdVia: KeyOrigin.startFresh.rawValue, createdAt: nil, hasData: false)
        let unreadable = FakeRegistry(state: registered(createdVia: .startFresh))
        unreadable.readFailure = URLError(.notConnectedToInternet)

        #expect(try await check(FakeRegistry(state: same), keys).outcome == .none)
        #expect(try await check(FakeRegistry(state: unregistered), keys).outcome == .none)
        await #expect(throws: URLError.self) { try await check(unreadable, keys) }

        try expectHeld(held, keys)
    }

    @Test func aKeyStaysWhileThisIPhoneStartsFresh() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)

        let (_, outcome) = try await CloudSyncReset.check(
            registry: FakeRegistry(state: registered(createdVia: .startFresh)), keys: keys, mayRetire: { false }
        )

        #expect(outcome == .none)
        try expectHeld(held, keys)
    }

    /// The registry's answer may be older than a key put in place while it
    /// was on its way, which it must not retire.
    @Test func aKeyPutInPlaceWhileTheRegistryAnsweredStays() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        try await keys.setKey(keys.generateKey())
        let newer = keys.generateKey()
        let registry = InterruptedRegistry(state: registered(createdVia: .startFresh)) { try await keys.setKey(newer) }

        let (_, outcome) = try await check(registry, keys)

        #expect(outcome == .none)
        #expect(keys.getKey() == newer)
        #expect(keys.retiredKeys().isEmpty)
    }

    // MARK: - Keeping the retired key

    /// The held key may be the only one that opens chats from before the
    /// reset, so it leaves its place only once it is kept as retired.
    @Test func aKeyThatCannotBeKeptAsRetiredStaysUntilItCan() async throws {
        let retired = MemoryKeychain()
        let (keys, _, cleanup) = try makeKeys(retired: retired)
        defer { cleanup() }
        let older = keys.generateKey()
        let held = keys.generateKey()
        try await keys.setKey(older)
        try await keys.setKey(held)
        let registry = FakeRegistry(state: registered(createdVia: .startFresh))
        retired.failure = .failed(errSecIO)

        #expect(try await check(registry, keys).outcome == .retirementFailed)
        #expect(keys.getKey() == held)
        #expect(try keys.getAllKeys().alternatives == [older])

        retired.failure = nil
        #expect(try await check(registry, keys).outcome == .retired)
        #expect(keys.retiredKeys().map(\.key) == [held, older])
    }

    /// A recovery that fails puts the keys back as they were, which removes
    /// a key put in the retired one's place but not the retired one.
    @Test func undoingAFailedRecoveryKeepsTheRetiredKey() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        try keys.retireStoredKeys()

        try await keys.setKey(keys.generateKey())
        try keys.replaceKeyBundle(primary: nil, alternatives: [])

        #expect(keys.getKey() == nil)
        #expect(keys.retiredKeys().map(\.key) == [held])
    }

    @Test func aRetiredKeyIsKeptAcrossLaunchesForItsAccountAndWorkspaceOnly() async throws {
        let (keys, name, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        try keys.retireStoredKeys()

        keys.bind(userId: userId, workspace: "org_b")
        #expect(keys.retiredKeys().isEmpty)
        keys.bind(userId: userId)
        #expect(keys.retiredKeys().map(\.key) == [held])
        #expect(accessibility(of: "key_retired", keychainService: name) == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)

        keys.bind(userId: "user-b")
        #expect(keys.retiredKeys().isEmpty)
        keys.bind(userId: userId)
        #expect(keys.retiredKeys().isEmpty)
    }

    @Test func signingOutRemovesRetiredKeysOfEveryWorkspace() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        for workspace in [nil, "org_b", "org_c"] {
            keys.bind(userId: userId, workspace: workspace)
            try await keys.setKey(keys.generateKey())
            try keys.retireStoredKeys()
        }

        #expect(keys.clearKey(workspace: "org_b"))
        keys.bind(userId: userId, workspace: "org_b")
        #expect(keys.retiredKeys().isEmpty)
        keys.bind(userId: userId, workspace: "org_c")
        #expect(keys.retiredKeys().count == 1)

        #expect(keys.clearAllKeys())
        for workspace in [nil, "org_c"] {
            keys.bind(userId: userId, workspace: workspace)
            #expect(keys.retiredKeys().isEmpty)
        }
    }

    @Test func deletingARetiredKeyLeavesTheOthers() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let older = keys.generateKey()
        let held = keys.generateKey()
        try await keys.setKey(older)
        try await keys.setKey(held)
        try keys.retireStoredKeys()

        try keys.deleteRetiredKey(held)
        #expect(keys.retiredKeys().map(\.key) == [older])
        try keys.deleteRetiredKey(older)
        #expect(keys.retiredKeys().isEmpty)
    }

    // MARK: - Never using it again

    /// The harness reseals rows with every key it is sent, so a retired key
    /// is never among them, nor registered again where the account has none.
    @Test func aRetiredKeyIsNeitherSentToResealNorRegistered() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        try await keys.setKey(keys.generateKey())
        _ = try await check(FakeRegistry(state: registered(createdVia: .startFresh)), keys)
        let unregistered = FakeRegistry(state: KeyState(keyId: nil, etag: nil, bundles: [:], createdVia: nil, createdAt: nil, hasData: true))

        try await CloudKeyAuthorizationStore.registerHeldKey(keys: keys, registry: unregistered)
        #expect(unregistered.registrations.isEmpty)
        #expect(unregistered.migrations.isEmpty)
        // A passkey bundle wraps the key these bytes give.
        #expect(throws: EncryptionError.self) { try keys.getKeyBytesOrThrow() }

        let new = keys.generateKey()
        try await keys.setKey(new)
        let registry = FakeRegistry(state: try registered(new, by: keys))
        try await CloudKeyAuthorizationStore.registerHeldKey(keys: keys, registry: registry)
        #expect(registry.migrations == [[try base64(new, keys)]])
    }

    /// The user may enter the new key before the reset was noticed.
    @Test func enteringTheNewKeyRetiresTheOneItReplaced() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        let new = keys.generateKey()
        let registry = FakeRegistry(state: try registered(new, by: keys))

        try await CloudKeyAuthorizationStore.applyEnteredKey(new, keys: keys, registry: registry)
        try await CloudKeyAuthorizationStore.registerHeldKey(keys: keys, registry: registry)

        #expect(keys.getKey() == new)
        #expect(keys.retiredKeys().map(\.key) == [held])
        #expect(registry.migrations == [[try base64(new, keys)]])
    }

    // MARK: - Starting fresh on this iPhone

    @Test func startingFreshHereRetiresTheReplacedKeyOnceTheRegistryTookTheNewOne() async throws {
        let (keys, _, cleanup) = try makeKeys()
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        let new = keys.generateKey()

        await #expect(throws: URLError.self) {
            try await CloudKeyAuthorizationStore.registerStaged(new, retiringReplaced: true, keys: keys, checkAccount: {}) {
                throw URLError(.networkConnectionLost)
            }
        }
        try expectHeld(held, keys)

        try await CloudKeyAuthorizationStore.registerStaged(new, retiringReplaced: true, keys: keys, checkAccount: {}) {
            #expect(keys.retiredKeys().isEmpty)
        }
        #expect(keys.getKey() == new)
        #expect(try keys.getAllKeys().alternatives.isEmpty)
        #expect(keys.retiredKeys().map(\.key) == [held])
    }

    @Test func startingFreshHereNeverDropsAKeyThatCannotBeKeptAsRetired() async throws {
        let retired = MemoryKeychain()
        let (keys, _, cleanup) = try makeKeys(retired: retired)
        defer { cleanup() }
        let held = keys.generateKey()
        try await keys.setKey(held)
        retired.failure = .failed(errSecIO)

        await #expect(throws: KeychainError.self) { try await keys.setKey(keys.generateKey(), retiringReplaced: true) }

        #expect(try keys.getAllKeys().primary == held)
    }

    // MARK: - The app's own flow

    /// The registry's answer as the harness gives it, through the check made
    /// at launch, for a key registered without a passkey.
    @Test func theCheckAtLaunchRetiresTheKeyClearsItsDataAndAsksForTheNewOne() async throws {
        let manager = PasskeyManager.shared
        let keys = EncryptionService.shared
        let workspace = Constants.Workspaces.organizationIdPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let answer = Answers.json(["key_id": "new", "etag": "e", "bundles": [:], "created_via": "start_fresh", "has_data": false])
        let account = account(ScriptedTransport([answer, answer]))
        KeyRegistry.shared.bind(account)
        keys.bind(userId: userId, workspace: workspace)
        manager.bindWorkspace(workspace)
        let enclaveKeyId = ChatWorkspaceStore.scoped(Constants.StorageKeys.Secret.passkeyEnclaveKeyId, workspace: workspace)
        var cleared = 0
        manager.onHeldKeyRetired = { cleared += 1 }
        defer {
            keys.clearKey(workspace: workspace)
            PasskeyManager.forgetWorkspace(workspace)
            manager.onHeldKeyRetired = nil
            manager.bindWorkspace(nil)
            keys.bind(userId: nil)
            KeyRegistry.shared.bind(nil)
        }
        let held = keys.generateKey()
        try await keys.setKey(held)
        UserDefaults.standard.set("old", forKey: enclaveKeyId)

        // This iPhone's own start fresh is not taken for another device's.
        _ = await manager.whileStartingFresh { await manager.resolveKeyMismatchAtLaunch() }
        #expect(keys.getKey() == held)
        #expect(!manager.cloudSyncWasReset)
        #expect(cleared == 0)

        #expect(await manager.resolveKeyMismatchAtLaunch() == .manualRecoveryRequired)
        #expect(keys.getKey() == nil)
        #expect(keys.retiredKeys().map(\.key) == [held])
        #expect(manager.cloudSyncWasReset)
        #expect(cleared == 1)
        #expect(UserDefaults.standard.string(forKey: enclaveKeyId) == nil)
        // It is still told so at the next launch.
        manager.bindWorkspace(nil)
        #expect(!manager.cloudSyncWasReset)
        manager.bindWorkspace(workspace)
        #expect(manager.cloudSyncWasReset)
        withExtendedLifetime(account) {}
    }

    // MARK: - Helpers

    @discardableResult
    private func check(_ registry: KeyRegistryCalls, _ keys: EncryptionService) async throws -> (state: KeyState, outcome: CloudSyncReset.Outcome) {
        try await CloudSyncReset.check(registry: registry, keys: keys, mayRetire: { true })
    }

    private func expectHeld(_ key: String, _ keys: EncryptionService) throws {
        #expect(keys.getKey() == key)
        #expect(keys.hasEncryptionKey())
        #expect(try keys.getAllKeys().primary == key)
        #expect(keys.retiredKeys().isEmpty)
    }

    /// The registry's state once it holds a key this iPhone does not.
    private func registered(createdVia: KeyOrigin) -> KeyState {
        KeyState(keyId: "new", etag: "since", bundles: [:], createdVia: createdVia.rawValue, createdAt: nil, hasData: false)
    }

    /// The registry's state once a start fresh registered `key`, with rows
    /// left to reseal.
    private func registered(_ key: String, by keys: EncryptionService) throws -> KeyState {
        KeyState(
            keyId: try ContentKeyBundle.deriveKeyIdHex(cek: keys.getAlternativeKeyBytes(key)),
            etag: "since", bundles: [:], createdVia: KeyOrigin.startFresh.rawValue, createdAt: nil, hasData: true
        )
    }

    private func base64(_ key: String, _ keys: EncryptionService) throws -> String {
        try keys.getAlternativeKeyBytes(key).base64EncodedString()
    }

    private func makeKeys(retired: KeychainStore = KeychainHelper.shared) throws -> (EncryptionService, String, () -> Void) {
        let name = "CloudSyncResetTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let keys = EncryptionService(keychainService: name, defaults: defaults, retiredKeyStore: retired)
        keys.bind(userId: userId)
        return (keys, name, {
            keys.clearAllKeys()
            defaults.removePersistentDomain(forName: name)
        })
    }

    private func accessibility(of account: String, keychainService: String) -> String? {
        var result: AnyObject?
        SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
        ] as CFDictionary, &result)
        return (result as? [String: Any])?[kSecAttrAccessible as String] as? String
    }

    /// A signed-in account whose requests go to `transport`.
    private func account(_ transport: ScriptedTransport) -> HarnessAccount {
        let credentials = HarnessCredentialProvider(
            identity: { _ in "jwt" },
            chatAccess: ChatAccessCache(controlPlane: NoControlPlane()) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: NoControlPlane())
        )
        let client = HarnessClient(
            credentials: ScriptedCredentials(identities: ["jwt", "jwt"], access: [.success("k"), .success("k")]),
            transport: transport, languages: { [] }
        )
        return HarnessAccount(
            userId: userId, client: client, credentials: credentials, keyBytes: { nil }, settings: MemoryProfileStorage(), cloudSync: true
        )
    }
}

/// A control plane the registry's requests, whose credentials are scripted,
/// never reach.
private struct NoControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        throw URLError(.notConnectedToInternet)
    }
}

/// A registry whose answer comes once `interruption` ran.
@MainActor
private final class InterruptedRegistry: KeyRegistryCalls {
    private let state: KeyState
    private let interruption: () async throws -> Void

    init(state: KeyState, interruption: @escaping () async throws -> Void) {
        self.state = state
        self.interruption = interruption
    }

    func current() async throws -> KeyState {
        try await interruption()
        return state
    }

    func register(key: String, ifMatch: String, createdVia: KeyOrigin, initialBundle: KeyBundleInput?) async throws -> String { "" }
    func addBundle(keyId: String, key: String, _ bundle: KeyBundleInput) async throws {}
    func attachVerifier(keyId: String, key: String, _ bundle: KeyBundleInput) async throws {}
    func removeBundle(keyId: String, key: String, credentialId: String, removalSecret: String) async throws {}
    func migrateAll(keys: [String], target: String) async throws {}
}
