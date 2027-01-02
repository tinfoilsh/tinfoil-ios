import Foundation
import OSLog

/// The settings this device keeps for the harness: a local profile in the
/// keychain, with its bookkeeping in the defaults, and the models the last
/// session offered, which are no secret, in the defaults too. Each workspace
/// keeps a local profile of its own.
final class DeviceProfileStorage: ProfileStorage {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Harness")

    /// The members of the stored local profile: the install that stored it,
    /// and its fields.
    private static let installMember = "installId"
    private static let profileMember = "profile"

    private let keychain: KeychainStore
    private let defaults: UserDefaults
    private let service = Constants.Harness.Profile.keychainService
    /// The organization whose workspace's settings these are, or nil for the
    /// personal workspace's.
    private let workspace: String?

    init(keychain: KeychainStore = KeychainHelper.shared, defaults: UserDefaults = .standard, workspace: String? = nil) {
        self.keychain = keychain
        self.defaults = defaults
        self.workspace = workspace
    }

    private var localProfileKey: String { ChatWorkspaceStore.scoped(Constants.Harness.Profile.localProfileKey, workspace: workspace) }
    private var localProfileChangesKey: String { ChatWorkspaceStore.scoped(Constants.Harness.Profile.localProfileChangesKey, workspace: workspace) }
    private var localProfileUpgradedKey: String { ChatWorkspaceStore.scoped(Constants.Harness.Profile.localProfileUpgradedKey, workspace: workspace) }
    private var pendingProfileMergeKey: String { ChatWorkspaceStore.scoped(Constants.Harness.Profile.pendingProfileMergeKey, workspace: workspace) }

    /// The first read imports the settings the previous client kept, once,
    /// and removes its profile once the import is kept; afterwards only the
    /// local profile is read. A stored profile that cannot be decoded is
    /// logged and shown as empty, without an import; a keychain that cannot
    /// be read, as while the device is locked, fails the read. Keychain
    /// items outlive the app, so a profile stored by another install, or by
    /// none, is one a deleted install left: it is removed, and read as none.
    func loadLocalProfile() throws -> ProfileFields {
        if let data = try keychain.load(for: localProfileKey, service: service) {
            guard let stored = Self.object(data) else {
                Self.logger.error("The local settings could not be read")
                return [:]
            }
            if stored[Self.installMember] as? String == installId {
                guard let profile = stored[Self.profileMember] as? ProfileFields else {
                    Self.logger.error("The local settings could not be read")
                    return [:]
                }
                return profile
            }
            keychain.delete(for: localProfileKey, service: service)
        }
        // The previous client's settings were the personal workspace's.
        guard workspace == nil else { return [:] }
        let imported = try PreviousClientSettings.profile(keychain: keychain, defaults: defaults)
        if !imported.isEmpty {
            do {
                try write(imported)
                keychain.delete(for: Constants.Harness.Profile.previousProfileKey, service: service)
            } catch {
                Self.logger.error("Failed to keep the imported settings: \(error, privacy: .private)")
            }
        }
        return imported
    }

    func saveLocalProfile(_ patch: ProfileFields, replace: Bool) throws -> ProfileFields {
        var profile = replace ? [:] : try loadLocalProfile()
        profile.merge(patch) { $1 }
        profile = profile.filter { !($0.value is NSNull) }
        try write(profile)
        if !replace {
            let changed = Set(localProfileChanges()).union(patch.keys)
            defaults.set(Array(changed).sorted(), forKey: localProfileChangesKey)
        }
        return profile
    }

    func localProfileChanges() -> [String] {
        defaults.stringArray(forKey: localProfileChangesKey) ?? []
    }

    func clearLocalProfileChanges() {
        defaults.removeObject(forKey: localProfileChangesKey)
    }

    /// Forgets the local profile and its bookkeeping, as when the account is
    /// removed.
    func clearLocalProfile() {
        keychain.delete(for: localProfileKey, service: service)
        if workspace == nil { keychain.delete(for: Constants.Harness.Profile.previousProfileKey, service: service) }
        clearLocalProfileChanges()
        localProfileUpgraded = false
        pendingProfileMerge = nil
    }

    var localProfileUpgraded: Bool {
        get { defaults.bool(forKey: localProfileUpgradedKey) }
        set { defaults.set(newValue, forKey: localProfileUpgradedKey) }
    }

    var pendingProfileMerge: String? {
        get { defaults.string(forKey: pendingProfileMergeKey) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: pendingProfileMergeKey)
            } else {
                defaults.removeObject(forKey: pendingProfileMergeKey)
            }
        }
    }

    /// The cloud profile last seen, shown until the harness's loads; none
    /// when it cannot be read.
    func cloudProfileCache(userId: String?) -> ProfileFields {
        guard let userId else { return [:] }
        do {
            guard let data = try keychain.load(for: Self.cloudCacheKey(userId), service: service) else { return [:] }
            return Self.object(data) ?? [:]
        } catch {
            Self.logger.error("Failed to read the cloud settings kept on this device: \(error, privacy: .private)")
            return [:]
        }
    }

    func saveCloudProfileCache(_ profile: ProfileFields, userId: String?) {
        guard let userId, let data = Self.data(profile) else { return }
        do {
            try keychain.save(data, for: Self.cloudCacheKey(userId), service: service)
        } catch {
            Self.logger.error("Failed to keep the cloud settings on this device: \(error, privacy: .private)")
        }
    }

    func clearCloudProfileCache(userId: String?) {
        guard let userId else { return }
        keychain.delete(for: Self.cloudCacheKey(userId), service: service)
    }

    /// The models the last session offered; none when they cannot be read,
    /// as once a later protocol changed what a model holds.
    var keptModels: [Components.Schemas.SessionModel] {
        get {
            defaults.data(forKey: Constants.Harness.keptModelsKey)
                .flatMap { try? JSONDecoder().decode([Components.Schemas.SessionModel].self, from: $0) } ?? []
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Constants.Harness.keptModelsKey)
        }
    }

    private static func cloudCacheKey(_ userId: String) -> String {
        Constants.Harness.Profile.cloudProfileCacheKeyPrefix + userId
    }

    private func write(_ profile: ProfileFields) throws {
        let stored: ProfileFields = [Self.installMember: installId, Self.profileMember: profile]
        guard let data = Self.data(stored), (try? keychain.save(data, for: localProfileKey, service: service)) != nil else {
            throw HarnessError(code: HarnessErrorCode.localSaveFailed, message: "Your settings could not be saved on this device.", action: .retry)
        }
    }

    /// This install's id, made on first use and kept in the defaults, which
    /// go with the app.
    private var installId: String {
        if let id = defaults.string(forKey: Constants.Harness.Profile.installIdKey) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Constants.Harness.Profile.installIdKey)
        return id
    }

    private static func object(_ data: Data) -> ProfileFields? {
        (try? JSONSerialization.jsonObject(with: data)) as? ProfileFields
    }

    private static func data(_ profile: ProfileFields) -> Data? {
        try? JSONSerialization.data(withJSONObject: profile, options: [.sortedKeys])
    }
}

/// The settings the previous client kept on this device, in the harness
/// profile's field names: its profile in the keychain, and the settings it
/// kept in the defaults. The harness upgrades them once, and reads only the
/// fields it knows.
enum PreviousClientSettings {
    /// The members of the previous client's profile that are the harness's.
    private static let profileFields = [
        "themeMode", "language", "nickname", "profession", "traits", "additionalContext", "isUsingPersonalization",
        "isUsingCustomPrompt", "customSystemPrompt", "customPromptPresets", "favoritePromptPresetIds", "defaultPromptPresetId",
        "reasoningEffort", "thinkingEnabled", "webSearchAvailable", "piiCheckEnabled", "genUIEnabled", "chatFont",
    ]

    /// Whether the previous client ran in this install, and so kept the
    /// profile the keychain holds. The defaults go with the app while the
    /// keychain outlives it, so a profile found where no older version ran
    /// was left by a deleted install.
    static func ranInThisInstall(defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: Constants.StorageKeys.Settings.ranOlderVersion)
    }

    static func profile(keychain: KeychainStore, defaults: UserDefaults) throws -> ProfileFields {
        var fields: ProfileFields = [:]
        if ranInThisInstall(defaults: defaults),
           let data = try keychain.load(for: Constants.Harness.Profile.previousProfileKey, service: Constants.Harness.Profile.keychainService),
           let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for name in profileFields {
                if let value = stored[name], !(value is NSNull) { fields[name] = value }
            }
            if fields["themeMode"] == nil, let dark = stored["isDarkMode"] as? Bool { fields["themeMode"] = dark ? "dark" : "light" }
        }
        let settings = Constants.StorageKeys.Settings.self
        if let model = defaults.string(forKey: settings.selectedModel) { fields["selectedModel"] = model }
        if let level = defaults.object(forKey: settings.autoIntelligence) { fields["autoIntelligence"] = "\(level)" }
        if let effort = defaults.string(forKey: settings.reasoningEffort) { fields["reasoningEffort"] = effort }
        if defaults.object(forKey: settings.thinkingEnabled) != nil { fields["thinkingEnabled"] = defaults.bool(forKey: settings.thinkingEnabled) }
        // Clients before the web search setting kept one web search toggle
        // for every chat, which new chats start with.
        if defaults.object(forKey: settings.webSearchEnabled) != nil { fields["webSearchEnabled"] = defaults.bool(forKey: settings.webSearchEnabled) }
        if defaults.object(forKey: settings.webSearchAvailable) != nil { fields["webSearchAvailable"] = defaults.bool(forKey: settings.webSearchAvailable) }
        if defaults.object(forKey: settings.piiCheckEnabled) != nil { fields["piiCheckEnabled"] = defaults.bool(forKey: settings.piiCheckEnabled) }
        if defaults.object(forKey: settings.genUIEnabled) != nil { fields["genUIEnabled"] = defaults.bool(forKey: settings.genUIEnabled) }
        // The custom prompt setting older clients mirrored outside the
        // profile, which the harness turns into a saved prompt.
        let prefs = Constants.StorageKeys.UserPrefs.self
        if fields["isUsingCustomPrompt"] == nil, defaults.object(forKey: prefs.customPromptEnabled) != nil {
            fields["isUsingCustomPrompt"] = defaults.bool(forKey: prefs.customPromptEnabled)
        }
        if fields["customSystemPrompt"] == nil, let prompt = defaults.string(forKey: prefs.customSystemPrompt) {
            fields["customSystemPrompt"] = prompt
        }
        return fields
    }
}
