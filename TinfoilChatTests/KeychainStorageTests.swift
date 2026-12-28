import Foundation
import Security
import Testing
@testable import TinfoilChat

@Suite("Keychain storage")
struct KeychainStorageTests {
    private let localProfile = MemoryKeychain.Item(Constants.Harness.Profile.keychainService, Constants.Harness.Profile.localProfileKey)
    private let previousProfile = MemoryKeychain.Item(Constants.Harness.Profile.keychainService, Constants.Harness.Profile.previousProfileKey)

    @Test func lockedKeychainReadsAsUnavailable() {
        #expect(KeychainError(status: errSecInteractionNotAllowed) == .unavailable)
        #expect(KeychainError(status: errSecAuthFailed) == .failed(errSecAuthFailed))
    }

    @Test func saveReplacesTheStoredItem() throws {
        let service = "sh.tinfoil.tests.\(UUID().uuidString)"
        defer { KeychainHelper.shared.delete(for: "item", service: service) }

        #expect(try KeychainHelper.shared.load(for: "item", service: service) == nil)
        try KeychainHelper.shared.save(Data("first".utf8), for: "item", service: service)
        try KeychainHelper.shared.save(Data("second".utf8), for: "item", service: service)

        #expect(try KeychainHelper.shared.load(for: "item", service: service) == Data("second".utf8))
    }

    @Test func unreadableProfileFailsInsteadOfImportingAgain() throws {
        let keychain = MemoryKeychain()
        keychain.failure = .unavailable
        let (defaults, suiteName) = try previousClientDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let storage = DeviceProfileStorage(keychain: keychain, defaults: defaults)

        #expect(throws: KeychainError.unavailable) { try storage.loadLocalProfile() }
        #expect(keychain.saves == 0)
    }

    @Test func missingProfileImportsThePreviousClientsSettings() throws {
        let keychain = MemoryKeychain()
        let (defaults, suiteName) = try previousClientDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let storage = DeviceProfileStorage(keychain: keychain, defaults: defaults)

        let profile = try storage.loadLocalProfile()

        #expect(profile["selectedModel"] as? String == "gpt-oss-120b")
        #expect(keychain.items[MemoryKeychain.Item(Constants.Harness.Profile.keychainService, Constants.Harness.Profile.localProfileKey)] != nil)
    }

    /// A workspace keeps settings of its own beside the personal ones, which
    /// keep the names they always had, and imports nothing the previous
    /// client kept for the personal workspace.
    @Test func aWorkspaceKeepsItsOwnLocalProfile() throws {
        let keychain = MemoryKeychain()
        let (defaults, suiteName) = try previousClientDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let personal = DeviceProfileStorage(keychain: keychain, defaults: defaults)
        let workspace = DeviceProfileStorage(keychain: keychain, defaults: defaults, workspace: "org_b")

        #expect(try workspace.loadLocalProfile().isEmpty)
        _ = try workspace.saveLocalProfile(["nickname": "Org"], replace: false)
        workspace.pendingProfileMerge = "user-a"

        #expect(try personal.loadLocalProfile()["selectedModel"] as? String == "gpt-oss-120b")
        #expect(try personal.loadLocalProfile()["nickname"] == nil)
        #expect(personal.localProfileChanges().isEmpty)
        #expect(personal.pendingProfileMerge == nil)
        #expect(keychain.items[MemoryKeychain.Item(Constants.Harness.Profile.keychainService, Constants.Harness.Profile.localProfileKey)] != nil)
        #expect(try workspace.loadLocalProfile()["nickname"] as? String == "Org")

        workspace.clearLocalProfile()
        #expect(try workspace.loadLocalProfile().isEmpty)
        #expect(try personal.loadLocalProfile()["selectedModel"] as? String == "gpt-oss-120b")
    }

    @Test func undecodableProfileReadsAsEmptyWithoutAnImport() throws {
        let keychain = MemoryKeychain()
        keychain.items[localProfile] = Data("not json".utf8)
        let (defaults, suiteName) = try previousClientDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(try DeviceProfileStorage(keychain: keychain, defaults: defaults).loadLocalProfile().isEmpty)
        #expect(keychain.saves == 0)
    }

    /// Keychain items outlive the app: the settings a deleted install kept
    /// are not the next person's.
    @Test func profileAnotherInstallStoredIsRemoved() throws {
        let keychain = MemoryKeychain()
        let (deleted, deletedSuite) = try makeDefaults()
        let (installed, installedSuite) = try makeDefaults()
        defer {
            deleted.removePersistentDomain(forName: deletedSuite)
            installed.removePersistentDomain(forName: installedSuite)
        }
        _ = try DeviceProfileStorage(keychain: keychain, defaults: deleted).saveLocalProfile(["nickname": "Al"], replace: true)
        #expect(try DeviceProfileStorage(keychain: keychain, defaults: deleted).loadLocalProfile()["nickname"] as? String == "Al")

        #expect(try DeviceProfileStorage(keychain: keychain, defaults: installed).loadLocalProfile().isEmpty)
        #expect(keychain.items[localProfile] == nil)
    }

    @Test func profileStoredWithoutAnInstallIsRemoved() throws {
        let keychain = MemoryKeychain()
        keychain.items[localProfile] = Data(#"{"nickname":"Al"}"#.utf8)
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(try DeviceProfileStorage(keychain: keychain, defaults: defaults).loadLocalProfile().isEmpty)
        #expect(keychain.items[localProfile] == nil)
    }

    @Test func previousClientsProfileIsImportedOnlyWhereItRan() throws {
        let keychain = MemoryKeychain()
        keychain.items[previousProfile] = Data(#"{"nickname":"Al"}"#.utf8)
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(try DeviceProfileStorage(keychain: keychain, defaults: defaults).loadLocalProfile().isEmpty)

        defaults.set(true, forKey: Constants.StorageKeys.Settings.ranOlderVersion)
        #expect(try DeviceProfileStorage(keychain: keychain, defaults: defaults).loadLocalProfile()["nickname"] as? String == "Al")
    }

    @Test func theModelsTheLastSessionOfferedAreKeptUnlessTheyCannotBeRead() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let deprecated = Components.Schemas.SessionModel.BadgesPayloadPayload(
            kind: .init(value1: .deprecated, value2: "deprecated"), label: "Deprecated", tooltip: "Retiring soon"
        )
        let models = [
            Components.Schemas.SessionModel(id: "auto", label: "Auto", shortLabel: "Auto", compactLabel: "Auto", icon: "", description: "", badges: [], deprecated: false, multimodal: true, auto: true),
            Components.Schemas.SessionModel(
                id: "kimi-k3", label: "Kimi K3", shortLabel: "Kimi", compactLabel: "K3", icon: "moonshot.png", description: "Reasons at length",
                badges: [deprecated], reasoning: .init(toggle: true, effort: false, defaultEnabled: true), deprecated: true, multimodal: false
            ),
        ]
        let storage = DeviceProfileStorage(keychain: MemoryKeychain(), defaults: defaults)
        #expect(storage.keptModels.isEmpty)

        storage.keptModels = models

        #expect(DeviceProfileStorage(keychain: MemoryKeychain(), defaults: defaults).keptModels == models)
        defaults.set(Data("not json".utf8), forKey: Constants.Harness.keptModelsKey)
        #expect(storage.keptModels.isEmpty)
    }

    private func previousClientDefaults() throws -> (UserDefaults, String) {
        let (defaults, suiteName) = try makeDefaults()
        defaults.set("gpt-oss-120b", forKey: Constants.StorageKeys.Settings.selectedModel)
        return (defaults, suiteName)
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "KeychainStorageTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }
}

/// Keychain items in memory, by service and key, which fails every request
/// with `failure` when one is set.
final class MemoryKeychain: KeychainStore, @unchecked Sendable {
    struct Item: Hashable {
        let service: String?
        let key: String

        init(_ service: String?, _ key: String) {
            self.service = service
            self.key = key
        }
    }

    var items: [Item: Data] = [:]
    var failure: KeychainError?
    private(set) var saves = 0

    func save(_ data: Data, for key: String, service: String?) throws {
        if let failure { throw failure }
        saves += 1
        items[Item(service, key)] = data
    }

    func load(for key: String, service: String?) throws -> Data? {
        if let failure { throw failure }
        return items[Item(service, key)]
    }

    func delete(for key: String, service: String?) -> Bool {
        guard failure == nil else { return false }
        items[Item(service, key)] = nil
        return true
    }

    func keys(service: String?) throws -> [String] {
        if let failure { throw failure }
        return items.keys.filter { $0.service == service }.map(\.key)
    }
}
