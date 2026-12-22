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
        try await withKeys { keys, held, older in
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
    }

    /// Only a start fresh deletes what the held key sealed. After any other
    /// change of key, rows it sealed may remain.
    @Test(arguments: [KeyOrigin.passkey.rawValue, KeyOrigin.manual.rawValue, KeyOrigin.recovery.rawValue, "unknown", nil])
    func aKeyReplacedInAnotherWayStays(createdVia: String?) async throws {
        try await withKeys { keys, held, _ in
            let state = KeyState(keyId: "new", etag: "e", bundles: [:], createdVia: createdVia, createdAt: nil, hasData: true)

            let (_, outcome) = try await check(FakeRegistry(state: state), keys)

            #expect(outcome == .none)
            try expectHeld(held, keys)
        }
    }

    @Test func aKeyStaysWhereTheRegistryHoldsItOrNoKeyOrCannotBeRead() async throws {
        try await withKeys { keys, held, _ in
            let same = try registered(held, by: keys)
            let unregistered = KeyState(keyId: nil, etag: nil, bundles: [:], createdVia: KeyOrigin.startFresh.rawValue, createdAt: nil, hasData: false)
            let unreadable = FakeRegistry(state: registered(createdVia: .startFresh))
            unreadable.readFailure = URLError(.notConnectedToInternet)

            #expect(try await check(FakeRegistry(state: same), keys).outcome == .none)
            #expect(try await check(FakeRegistry(state: unregistered), keys).outcome == .none)
            await #expect(throws: URLError.self) { try await check(unreadable, keys) }

            try expectHeld(held, keys)
        }
    }

    @Test func aKeyStaysWhileThisIPhoneStartsFresh() async throws {
        try await withKeys { keys, held, _ in
            let (_, outcome) = try await CloudSyncReset.check(
                registry: FakeRegistry(state: registered(createdVia: .startFresh)), keys: keys, mayRetire: { false }
            )

            #expect(outcome == .none)
            try expectHeld(held, keys)
        }
    }

    /// The registry's answer may be older than a key put in place while it
    /// was on its way, which it must not retire.
    @Test func aKeyPutInPlaceWhileTheRegistryAnsweredStays() async throws {
        try await withKeys { keys, _, _ in
            let newer = keys.generateKey()
            let registry = InterruptedRegistry(state: registered(createdVia: .startFresh)) { try await keys.setKey(newer) }

            let (_, outcome) = try await check(registry, keys)

            #expect(outcome == .none)
            #expect(keys.getKey() == newer)
            #expect(keys.retiredKeys().isEmpty)
        }
    }

    // MARK: - Keeping the retired key

    /// The held key may be the only one that opens chats from before the
    /// reset, so it leaves its place only once it is kept as retired.
    @Test func aKeyThatCannotBeKeptAsRetiredStaysUntilItCan() async throws {
        let retired = MemoryKeychain()
        try await withKeys(retired: retired) { keys, held, older in
            let registry = FakeRegistry(state: registered(createdVia: .startFresh))
            retired.failure = .failed(errSecIO)

            let (_, failed) = try await check(registry, keys)
            #expect(failed == .retirementFailed)
            #expect(keys.getKey() == held)
            #expect(try keys.getAllKeys().alternatives == [older])

            retired.failure = nil
            #expect(try await check(registry, keys).outcome == .retired)
            #expect(keys.retiredKeys().map(\.key) == [held, older])
        }
    }

    /// A recovery that fails puts the keys back as they were, which removes
    /// a key put in the retired one's place but not the retired one.
    @Test func undoingAFailedRecoveryKeepsTheRetiredKey() async throws {
        try await withKeys { keys, held, older in
            try keys.retireStoredKeys()

            try await keys.setKey(keys.generateKey())
            try keys.replaceKeyBundle(primary: nil, alternatives: [])

            #expect(keys.getKey() == nil)
            #expect(keys.retiredKeys().map(\.key) == [held, older])
        }
    }

    @Test func aRetiredKeyIsKeptAcrossLaunchesForItsAccountAndWorkspaceOnly() async throws {
        let name = "CloudSyncResetTests.\(UUID().uuidString)"
        try await withKeys(name: name) { keys, held, older in
            try keys.retireStoredKeys()

            keys.bind(userId: userId, workspace: "org_b")
            #expect(keys.retiredKeys().isEmpty)
            keys.bind(userId: userId)
            #expect(keys.retiredKeys().map(\.key) == [held, older])
            #expect(accessibility(of: "key_retired", keychainService: name) == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)

            keys.bind(userId: "user-b")
            #expect(keys.retiredKeys().isEmpty)
            keys.bind(userId: userId)
            #expect(keys.retiredKeys().isEmpty)
        }
    }

    @Test func signingOutRemovesRetiredKeysOfEveryWorkspace() async throws {
        try await withKeys { keys, _, _ in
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
    }

    /// Signing out warns of retired keys it would remove, those of a
    /// workspace that is not open included.
    @Test func retiredKeysOfAnyWorkspaceAreFoundBeforeSigningOut() async throws {
        try await withKeys { keys, _, _ in
            #expect(!keys.hasRetiredKeysOnDevice)

            keys.bind(userId: userId, workspace: "org_b")
            let replaced = keys.generateKey()
            try await keys.setKey(replaced)
            try keys.retireStoredKeys()
            keys.bind(userId: userId)
            #expect(keys.hasRetiredKeysOnDevice)

            keys.bind(userId: userId, workspace: "org_b")
            try keys.deleteRetiredKey(replaced)
            #expect(!keys.hasRetiredKeysOnDevice)
        }
    }

    @Test func retiredKeysThatCannotBeLookedForCountAsThere() async throws {
        let retired = MemoryKeychain()
        try await withKeys(retired: retired) { keys, _, _ in
            retired.failure = .unavailable

            #expect(keys.hasRetiredKeysOnDevice)
        }
    }

    @Test(arguments: [true, false], [true, false])
    func signingOutWarnsOfRetiredKeysOnlyWhereThereAreSome(hasWorkspaces: Bool, passkeyActive: Bool) {
        func message(_ hasRetiredKeys: Bool) -> String {
            SignOutWarning.message(hasWorkspaces: hasWorkspaces, passkeyActive: passkeyActive, hasRetiredKeys: hasRetiredKeys)
        }

        #expect(message(true).hasPrefix(message(false)))
        #expect(message(true).contains("old keys will also be deleted from this device"))
        #expect(message(true).contains("Settings > Cloud Sync"))
        #expect(!message(false).contains("old keys"))
    }

    @Test func deletingARetiredKeyLeavesTheOthers() async throws {
        try await withKeys { keys, held, older in
            try keys.retireStoredKeys()

            try keys.deleteRetiredKey(held)
            #expect(keys.retiredKeys().map(\.key) == [older])
            try keys.deleteRetiredKey(older)
            #expect(keys.retiredKeys().isEmpty)
        }
    }

    // MARK: - Never using it again

    /// The harness reseals rows with every key it is sent, so a retired key
    /// is never among them, nor registered again where the account has none.
    @Test func aRetiredKeyIsNeitherSentToResealNorRegistered() async throws {
        try await withKeys { keys, _, _ in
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
    }

    /// The user may enter the new key before the reset was noticed.
    @Test func enteringTheNewKeyRetiresTheOneItReplaced() async throws {
        try await withKeys { keys, held, older in
            let new = keys.generateKey()
            let registry = FakeRegistry(state: try registered(new, by: keys))

            try await CloudKeyAuthorizationStore.applyEnteredKey(new, keys: keys, registry: registry)
            try await CloudKeyAuthorizationStore.registerHeldKey(keys: keys, registry: registry)

            #expect(keys.getKey() == new)
            #expect(keys.retiredKeys().map(\.key) == [held, older])
            #expect(registry.migrations == [[try base64(new, keys)]])
        }
    }

    // MARK: - Starting fresh on this iPhone

    @Test func startingFreshHereRetiresTheReplacedKeyOnceTheRegistryTookTheNewOne() async throws {
        try await withKeys { keys, held, older in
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
            #expect(keys.retiredKeys().map(\.key) == [held, older])
        }
    }

    @Test func startingFreshHereNeverDropsAKeyThatCannotBeKeptAsRetired() async throws {
        let retired = MemoryKeychain()
        try await withKeys(retired: retired) { keys, held, _ in
            retired.failure = .failed(errSecIO)

            await #expect(throws: KeychainError.self) { try await keys.setKey(keys.generateKey(), retiringReplaced: true) }

            let stored = try keys.getAllKeys()
            #expect(stored.primary == held)
        }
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

    /// Runs `body` on keys kept under a keychain service of their own, with
    /// a key held in place of an older one, and removes them when it ends.
    private func withKeys(
        name: String = "CloudSyncResetTests.\(UUID().uuidString)",
        retired: KeychainStore = KeychainHelper.shared,
        _ body: (_ keys: EncryptionService, _ held: String, _ older: String) async throws -> Void
    ) async throws {
        let defaults = try #require(UserDefaults(suiteName: name))
        let keys = EncryptionService(keychainService: name, defaults: defaults, retiredKeyStore: retired)
        defer {
            keys.clearAllKeys()
            defaults.removePersistentDomain(forName: name)
        }
        keys.bind(userId: userId)
        let older = keys.generateKey()
        let held = keys.generateKey()
        try await keys.setKey(older)
        try await keys.setKey(held)
        try await body(keys, held, older)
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

/// The checks the app makes, at launch and while it runs, with the
/// registry's answers as the harness gives them. They share the app's own
/// keys and passkey manager, in a workspace of their own, so they run one
/// at a time.
@MainActor
@Suite("Noticing a start fresh made on another device", .serialized)
struct CloudSyncResetNoticeTests {
    private let userId = "user-a"
    private let manager = PasskeyManager.shared
    private let keys = EncryptionService.shared

    @Test func theCheckAtLaunchRetiresTheKeyClearsItsDataAndAsksForTheNewOne() async throws {
        try await withRegistry { registry, workspace in
            let enclaveKeyId = ChatWorkspaceStore.scoped(Constants.StorageKeys.Secret.passkeyEnclaveKeyId, workspace: workspace)
            var cleared = 0
            manager.onHeldKeyRetired = { cleared += 1 }
            let held = keys.generateKey()
            try await keys.setKey(held)
            UserDefaults.standard.set("old", forKey: enclaveKeyId)
            registry.holds("new", createdVia: .startFresh)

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
        }
    }

    /// An account without passkeys has only this check to notice a reset
    /// while the app runs. The user is asked once for each new key, as soon
    /// as they can be.
    @Test func anAccountWithoutPasskeysIsAskedOnceForEachNewKeyWhileTheAppRuns() async throws {
        try await withRegistry { registry, _ in
            let held = try await holdRegisteredKey(registry)
            var asked = 0
            var canAsk = false
            manager.onNewKeyNeeded = {
                asked += 1
                return canAsk
            }
            await manager.checkPasskeyStateForExistingKey()
            try await registry.answers(ticks)
            #expect(asked == 0)
            #expect(keys.getKey() == held)

            // Another sheet is shown, so each check asks again.
            registry.holds("new", createdVia: .startFresh)
            try await until { asked >= 2 }
            #expect(keys.getKey() == nil)
            #expect(keys.retiredKeys().map(\.key) == [held])

            canAsk = true
            let refused = asked
            try await until { asked > refused }
            try await registry.answers(ticks)
            #expect(asked == refused + 1)

            registry.holds("newer", createdVia: .startFresh)
            try await until { asked > refused + 1 }
            try await registry.answers(ticks)
            #expect(asked == refused + 2)
            #expect(!manager.showPasskeyRecoveryChoice)
        }
    }

    /// The check at launch already asked for the key, so the ones that
    /// follow while the app runs do not.
    @Test func aKeyAskedForAtLaunchIsNotAskedForAgainWhileTheAppRuns() async throws {
        try await withRegistry { registry, _ in
            _ = try await holdRegisteredKey(registry)
            var asked = 0
            manager.onNewKeyNeeded = {
                asked += 1
                return true
            }
            registry.holds("new", createdVia: .startFresh)
            #expect(await manager.resolveKeyMismatchAtLaunch() == .manualRecoveryRequired)

            manager.startSyncCheck()
            try await registry.answers(ticks)
            #expect(asked == 0)
        }
    }

    /// The key entered since the reset is the registry's, so the user is
    /// neither asked for it nor told of the reset any more.
    @Test func enteringTheNewKeyEndsTheAsking() async throws {
        try await withRegistry { registry, _ in
            _ = try await holdRegisteredKey(registry)
            var asked = 0
            manager.onNewKeyNeeded = {
                asked += 1
                return false
            }
            await manager.checkPasskeyStateForExistingKey()
            let new = keys.generateKey()
            registry.holds(try id(of: new), createdVia: .startFresh)
            try await until { asked > 0 }

            try await keys.setKey(new)
            try await until { !manager.cloudSyncWasReset }
            let before = asked
            try await registry.answers(ticks)
            #expect(asked == before)
            #expect(keys.getKey() == new)
            #expect(!manager.showPasskeyRecoveryChoice)
        }
    }

    /// Every way to set a key without a passkey ends the reset as the key is
    /// in place, though the registry cannot be read again after.
    @Test(arguments: [CloudKeyActivationMode.recoverExisting, .explicitStartFresh(confirmedEtag: "new"), .newKey])
    func settingTheRegisteredKeyEndsTheResetAtOnce(mode: CloudKeyActivationMode) async throws {
        try await withRegistry { registry, workspace in
            _ = try await holdRegisteredKey(registry)
            let new = keys.generateKey()
            registry.holds(mode == .recoverExisting ? try id(of: new) : "new", createdVia: .startFresh)
            #expect(await manager.resolveKeyMismatchAtLaunch() == .manualRecoveryRequired)
            #expect(manager.cloudSyncWasReset)
            let viewModel = signedInViewModel(workspace: workspace)
            // The one read made to accept a key, before it is in place.
            registry.failsReads(after: mode == .newKey ? 0 : 1)

            try await viewModel.setEncryptionKey(new, mode: mode, workspace: workspace)

            #expect(keys.getKey() == new)
            #expect(!manager.cloudSyncWasReset)
            viewModel.heldKeyRegistrationTask?.cancel()
            await viewModel.heldKeyRegistrationTask?.value
        }
    }

    @Test func aKeyTheRegistryRefusesLeavesTheResetShown() async throws {
        try await withRegistry { registry, workspace in
            let held = try await holdRegisteredKey(registry)
            registry.holds("new", createdVia: .startFresh)
            #expect(await manager.resolveKeyMismatchAtLaunch() == .manualRecoveryRequired)
            let viewModel = signedInViewModel(workspace: workspace)

            await #expect(throws: CloudKeyAuthorizationError.self) {
                try await viewModel.setEncryptionKey(held, workspace: workspace)
            }

            #expect(manager.cloudSyncWasReset)
        }
    }

    @Test func aKeyReplacedInAnotherWayStillShowsTheRecoveryChoice() async throws {
        try await withRegistry { registry, _ in
            let held = try await holdRegisteredKey(registry)
            var asked = 0
            manager.onNewKeyNeeded = {
                asked += 1
                return true
            }
            await manager.checkPasskeyStateForExistingKey()
            registry.holds("new", createdVia: .manual)

            try await until { manager.showPasskeyRecoveryChoice }
            #expect(asked == 0)
            #expect(!manager.cloudSyncWasReset)
            #expect(keys.getKey() == held)
        }
    }

    // MARK: - Helpers

    /// Enough reads of the registry for the periodic check to repeat what
    /// it did.
    private let ticks = 5

    private func id(of key: String) throws -> String {
        try ContentKeyBundle.deriveKeyIdHex(cek: keys.getAlternativeKeyBytes(key))
    }

    /// Holds a key the registry has, with no passkey.
    private func holdRegisteredKey(_ registry: AnsweringRegistry) async throws -> String {
        let held = keys.generateKey()
        try await keys.setKey(held)
        registry.holds(try id(of: held), createdVia: .manual)
        return held
    }

    /// The app's view model for the account, whose session is not open.
    private func signedInViewModel(workspace: String) -> ChatViewModel {
        let account = HarnessAccount(
            userId: nil,
            client: HarnessClient(credentials: AnyCredentials(), transport: AnsweringRegistry(), languages: { [] }),
            credentials: HarnessCredentialProvider(
                identity: { _ in nil },
                chatAccess: ChatAccessCache(controlPlane: NoControlPlane()) { _ in },
                anonymousAccess: AnonymousAccessCache(controlPlane: NoControlPlane())
            ),
            keyBytes: { nil }, settings: MemoryProfileStorage(), cloudSync: false
        )
        let viewModel = ChatViewModel(session: ChatSession(
            account: account, device: DeviceThreadStore(directory: nil), cache: ChatListCache(directory: nil), receipts: nil
        ))
        let auth = AuthManager()
        auth.localUserData = ["id": userId]
        auth.isAuthenticated = true
        viewModel.authManager = auth
        viewModel.workspace = ChatWorkspace(orgId: workspace, name: "Team", slug: nil, active: true)
        return viewModel
    }

    /// Runs `body` on an account of its own, whose registry answers as told,
    /// checking it often.
    private func withRegistry(_ body: (AnsweringRegistry, String) async throws -> Void) async throws {
        let registry = AnsweringRegistry()
        let client = HarnessClient(credentials: AnyCredentials(), transport: registry, languages: { [] })
        let credentials = HarnessCredentialProvider(
            identity: { _ in "jwt" },
            chatAccess: ChatAccessCache(controlPlane: NoControlPlane()) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: NoControlPlane())
        )
        let account = HarnessAccount(
            userId: userId, client: client, credentials: credentials, keyBytes: { nil }, settings: MemoryProfileStorage(), cloudSync: true
        )
        let workspace = Constants.Workspaces.organizationIdPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let interval = manager.syncCheckInterval
        KeyRegistry.shared.bind(account)
        keys.bind(userId: userId, workspace: workspace)
        manager.bindWorkspace(workspace)
        manager.resumeAccountOperations()
        manager.syncCheckInterval = .milliseconds(10)

        var failure: Error?
        do { try await body(registry, workspace) } catch { failure = error }

        await manager.suspendForWorkspaceSwitch()
        manager.syncCheckInterval = interval
        manager.resumeAccountOperations()
        keys.clearKey(workspace: workspace)
        PasskeyManager.forgetWorkspace(workspace)
        manager.bindWorkspace(nil)
        keys.bind(userId: nil)
        KeyRegistry.shared.bind(nil)
        account.dispose()
        if let failure { throw failure }
    }
}

private let waitLimit: Duration = .seconds(5)

/// Waits for what a check in the background leads to.
@MainActor
private func until(_ reached: () -> Bool) async throws {
    let deadline = ContinuousClock.now + waitLimit
    while !reached() {
        try #require(ContinuousClock.now < deadline, "The check did not lead to what was waited for")
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// A harness that answers each read of the registry with the key it holds.
private final class AnsweringRegistry: HarnessTransport, @unchecked Sendable {
    let verifications = AsyncStream<EnclaveVerificationResult> { $0.finish() }
    private let lock = NSLock()
    private var held: [String: Any] = [:]
    private var reads = 0
    private var readsLeft: Int?

    func holds(_ keyId: String, createdVia: KeyOrigin) {
        lock.withLock {
            held = ["key_id": keyId, "etag": keyId, "bundles": [String: Any](), "created_via": createdVia.rawValue, "has_data": false]
        }
    }

    /// Answers `count` more reads, and fails those after.
    func failsReads(after count: Int) {
        lock.withLock { readsLeft = count }
    }

    /// Waits for `count` more reads to be answered.
    @MainActor
    func answers(_ count: Int) async throws {
        let before = lock.withLock { reads }
        try await until { self.lock.withLock { self.reads } > before + count }
    }

    func send(_ request: HarnessRequest) async throws -> HarnessResponse {
        if request.route == .keysRegister { return try Answers.json(["key_id": "registered"])(request) }
        guard request.route == .keysCurrent else {
            Issue.record("unexpected request to \(request.route.rawValue)")
            throw HarnessError.invalidResponse
        }
        let answer = try lock.withLock {
            if let left = readsLeft {
                guard left > 0 else { throw HarnessError.invalidResponse }
                readsLeft = left - 1
            }
            reads += 1
            return Answers.json(held)
        }
        return try answer(request)
    }

    func voiceEndpoint(sessionId: String) async throws -> VoiceEndpoint { throw HarnessError.invalidResponse }
}

private struct AnyCredentials: HarnessCredentials {
    func identity(refresh: Bool) async throws -> String? { "jwt" }
    func anonymousKey(refresh: Bool) async throws -> String { "key" }
    func chatAccess(identity: String, refresh: Bool) async throws -> String { "key" }
    func workspaceGate() async -> String? { nil }
    func forgetWorkspaceGate() async {}
}
