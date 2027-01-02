import CryptoKit
import Foundation
import OSLog
import UIKit

/// The settings the harness holds for an account, or this device holds for
/// a signed-in account without cloud sync or a signed-out caller, as a JSON
/// object in the profile's field names. A field left out takes its value
/// from the session's defaults.
typealias ProfileFields = [String: Any]

/// One account's use of the harness: its client, session, content key,
/// quota, settings, and the changes other devices make. A signed-out caller
/// has one too, without an account.
@MainActor
final class HarnessAccount: ObservableObject {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Harness")
    /// The session feature under which the profile keeps the prompt cache
    /// secret; a harness without it refuses a change to it.
    private static let promptCacheSecretFeature = "promptCacheSecret"

    /// Who this device keeps the account's data for: the signed-in user, or
    /// in an organization's workspace, the user in that workspace.
    let userId: String?
    /// The organization whose workspace the account is, or nil for the
    /// user's personal one.
    let workspace: String?
    let client: HarnessClient
    let credentials: HarnessCredentialProvider
    /// The held content key, or nil when none is held. Throws when the key
    /// cannot be read now, as while the device is locked.
    private let keyBytes: @MainActor () throws -> Data?
    private let settings: ProfileStorage

    @Published private(set) var session: HarnessSession?
    /// The settings as stored, under the changes still being saved.
    @Published private(set) var profile: ProfileFields = [:]
    /// The settings of the current storage mode have loaded.
    @Published private(set) var profileReady = false
    /// The content key is unlocked for the harness's stored chats. A
    /// signed-out caller needs no key.
    @Published private(set) var keyReady = false
    @Published private(set) var keyLocked = false
    /// The harness stores this account's chats and settings. Without cloud
    /// sync, and for a signed-out caller, both stay on this device.
    @Published private(set) var cloud: Bool

    /// Whether this account's stored chats may work in its Bunker: only with
    /// cloud sync, and while the session offers both the Bunker and
    /// harness-managed Bunker keys.
    var offersBunker: Bool {
        cloud
            && session?.features.additionalProperties[Constants.Bunker.feature] == true
            && session?.features.additionalProperties[Constants.Bunker.managedKeysFeature] == true
    }

    /// Whether saved prompts keep thinking and reasoning effort overrides:
    /// always on device, and in cloud sync while the harness offers it.
    var supportsPromptPresetReasoning: Bool {
        !cloud || session?.features.additionalProperties[Constants.PromptLibrary.reasoningFeature] == true
    }
    @Published private(set) var error: String?
    /// The account's quota as the session and its runs last reported it.
    @Published private(set) var quota: ChatQuota?
    var rateLimit: HarnessRateLimit? { quota?.limit }
    /// Paying for chat with API credits past the hourly limit, as the
    /// account's chat access last said of it; nil while it says nothing,
    /// as under the limit or where the control plane offers no credits.
    @Published private(set) var credits: ChatCredits?
    /// What the harness holds of the account's chats, projects and
    /// connectors, as a revision that changes when another device changes
    /// them. A harness that keeps no connectors names no revision of them.
    @Published private(set) var chatRevision: String?
    @Published private(set) var projectRevision: String?
    @Published private(set) var connectorRevision: String?
    let syncStatus = CloudSyncStatus()

    private(set) var disposed = false
    private var cloudSync: Bool
    /// Ends requests that read the content key when the key changes.
    private var keyGeneration = 0
    private var profileVersion = 0
    private var profileWrites: Task<Void, Never>?
    /// The save of this device's prompt cache secret to the stored profile
    /// under way, or the last one.
    private(set) var promptCacheSecretSave: Task<Void, Never>?
    private var profileSource: ProfileSource?
    /// A digest of the content key the account was opened with, or its
    /// settings last loaded or were asked for with, empty for no key; nil
    /// once the key changed.
    private var profileKey: Data?
    private var storedProfile: ProfileFields = [:]
    private var unsavedProfile: [ProfileFields] = []
    private var changeTokens: ChangeTokens?
    private var changeWatcher: Task<Void, Never>?
    private var checkingChanges = false
    private var observers: [NSObjectProtocol] = []
    /// The models the last session on this device offered.
    private let keptModels: [Components.Schemas.SessionModel]

    private enum ProfileSource { case cloud, local }

    private struct ChangeTokens: Decodable, Equatable {
        var chats: String
        var profile: String
        var projects: String
        var connectors: String?
    }

    init(
        userId: String?,
        workspace: String? = nil,
        client: HarnessClient,
        credentials: HarnessCredentialProvider,
        keyBytes: @escaping @MainActor () throws -> Data?,
        settings: ProfileStorage,
        cloudSync: Bool
    ) {
        self.userId = userId
        self.workspace = workspace
        self.client = client
        self.credentials = credentials
        self.keyBytes = keyBytes
        self.settings = settings
        self.cloudSync = cloudSync
        keptModels = settings.keptModels
        cloud = userId != nil && cloudSync
        if cloud {
            profile = settings.cloudProfileCache(userId: userId)
            profileKey = heldKeyDigest()
        } else if let local = try? settings.loadLocalProfile() {
            // The settings this device holds show, and turns can use them,
            // before the session loads.
            profileSource = .local
            keyReady = userId == nil
            profileReady = true
            showProfile(local)
        }
    }

    func dispose() {
        disposed = true
        changeWatcher?.cancel()
        changeWatcher = nil
        profileWrites?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        Task { await client.dispose() }
    }

    // MARK: - Content key

    /// The account's content key, base64, which a request about its stored
    /// chats carries. A signed-out caller has none.
    func key() throws -> String? {
        guard !disposed else { throw CancellationError() }
        guard userId != nil else { return nil }
        guard var bytes = try keyBytes() else {
            throw HarnessError(code: HarnessErrorCode.keyRequired, message: "Unlock your encryption key in Settings to continue.", action: .unlock)
        }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        return bytes.base64EncodedString()
    }

    /// The content key changed: requests that read it end, and the settings
    /// load again.
    func invalidateKey() {
        changeTokens = nil
        syncStatus.reset()
        keyGeneration += 1
        profileVersion += 1
        profileKey = nil
        keyReady = false
        keyLocked = false
        profileReady = false
        showProfile(keptProfile())
    }

    /// Clears the cloud profile this device kept, so it no longer shows
    /// once the key changes.
    func forgetCloudProfile() {
        settings.clearCloudProfileCache(userId: userId)
    }

    /// The cloud profile this device kept, shown until the harness's loads
    /// and while the key is refused.
    private func keptProfile() -> ProfileFields {
        cloud ? settings.cloudProfileCache(userId: userId) : [:]
    }

    /// The settings could not load for a reason other than the key, and
    /// load again as the session is refreshed.
    var profileFailed: Bool {
        !profileReady && !keyLocked && error != nil
    }

    /// Early audio input is for the first load only. Once the key changes,
    /// stored chats must wait until their replacement key is accepted.
    var loadingInitialProfile: Bool {
        keyGeneration == 0 && !profileReady && !keyLocked && error == nil
    }

    /// The account was opened, or its settings read, with the content key
    /// this device holds now, so nothing the key opens needs loading again.
    /// Settings this device holds read no key.
    var readsHeldKey: Bool {
        !cloud || profileKey == heldKeyDigest()
    }

    private func heldKeyDigest() -> Data {
        guard var bytes = try? keyBytes() else { return Data() }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        return Data(SHA256.hash(data: bytes))
    }

    // MARK: - Requests

    /// A request's body with the content key, unless the route reads none.
    private func keyed(_ body: some Encodable, keyless: Bool) throws -> JSONObject {
        guard !disposed else { throw CancellationError() }
        var object = try body.jsonObject()
        if !keyless, let key = try key() { object["key"] = key }
        return JSONObject(object)
    }

    private func guardKey(_ generation: Int, keyless: Bool) throws {
        guard !disposed, keyless || generation == keyGeneration else { throw CancellationError() }
    }

    /// An organization's workspace asks nothing about its data before the
    /// harness opened a session naming the workspace, so the data of an
    /// account the harness serves instead is never shown or changed.
    private func confirmWorkspace(before route: HarnessRoute) async throws {
        guard workspace != nil, route != .session, session == nil else { return }
        _ = try await loadedSession()
    }

    /// A session serves the account when it names the account's workspace,
    /// and none for the personal one.
    private func confirmServes(_ session: HarnessSession) throws {
        guard session.user.org == workspace else {
            throw HarnessError(code: HarnessErrorCode.workspaceMismatch, message: "The chat service did not open this workspace.", action: .stop)
        }
    }

    func post<T: Decodable>(_ route: HarnessRoute, _ body: some Encodable = EmptyBody(), keyless: Bool = false, threadId: String? = nil) async throws -> T {
        try await confirmWorkspace(before: route)
        let generation = keyGeneration
        let result: T = try await client.post(route, try keyed(body, keyless: keyless), threadId: threadId)
        try guardKey(generation, keyless: keyless)
        return result
    }

    func upload<T: Decodable>(_ route: HarnessRoute, file: Data, fileName: String, mimeType: String, fields: [String: String] = [:], keyless: Bool = false, original: MultipartForm.Original? = nil) async throws -> T {
        try await confirmWorkspace(before: route)
        let generation = keyGeneration
        var fields = fields
        if !keyless, let key = try key() { fields["key"] = key }
        let result: T = try await client.upload(route, file: file, fileName: fileName, mimeType: mimeType, fields: fields, original: original)
        try guardKey(generation, keyless: keyless)
        return result
    }

    func download(_ route: HarnessRoute, _ body: some Encodable, keyless: Bool = false) async throws -> Data {
        try await confirmWorkspace(before: route)
        let generation = keyGeneration
        let data = try await client.download(route, try keyed(body, keyless: keyless))
        try guardKey(generation, keyless: keyless)
        return data
    }

    func streamToFile(
        _ route: HarnessRoute,
        form: MultipartForm,
        named fileName: String,
        keyless: Bool = false
    ) async throws -> ExportedFile {
        try await confirmWorkspace(before: route)
        let generation = keyGeneration
        let response = try await client.download(route, form: form)
        try guardKey(generation, keyless: keyless)
        let writer = Task.detached(priority: .userInitiated) {
            try await ExportedFile.write(response.body, named: fileName)
        }
        let file = try await withTaskCancellationHandler {
            try await writer.value
        } onCancel: {
            writer.cancel()
        }
        do {
            try guardKey(generation, keyless: keyless)
        } catch {
            file.remove()
            throw error
        }
        return file
    }

    /// A request whose answer streams, such as speech.
    func stream(_ route: HarnessRoute, _ body: some Encodable, keyless: Bool = false) async throws -> HarnessResponse {
        try await confirmWorkspace(before: route)
        let generation = keyGeneration
        let response = try await client.stream(route, try keyed(body, keyless: keyless))
        try guardKey(generation, keyless: keyless)
        return response
    }

    /// A run's events. The body carries the content key already when the
    /// chat is stored.
    func events(_ route: HarnessRoute, _ body: some Encodable, threadId: String? = nil, lastEventId: Int? = nil) async throws -> AsyncThrowingStream<Frame, Error> {
        guard !disposed else { throw CancellationError() }
        try await confirmWorkspace(before: route)
        return try await client.events(route, body, threadId: threadId, lastEventId: lastEventId)
    }

    // MARK: - Quota

    // Session and run reports only see this app's activity. Max includes
    // coding agents, so only reportMintedRateLimit can replace its windows.

    /// Shows the quota a session, a run, a refusal or the account's chat
    /// access reported. The harness reports none for a subscriber, whose
    /// quota came with its chat access. A quota of a kind this client does
    /// not know shows none, but leaves the hourly budget the chat access
    /// reported, which the account's runs still spend.
    func reportRateLimit(_ limit: HarnessRateLimit?) {
        guard !disposed, let limit, limit.kind != nil, limit != rateLimit else { return }
        if let quota, !quota.usageWindows.isEmpty { return }
        if !limit.isShown, rateLimit?.kind?.value1 == .hourly { return }
        quota = ChatQuota(limit)
    }

    /// A successful mint may clear the previous quota; a keyless harness
    /// report carries no such authority.
    func reportMintedRateLimit(_ minted: ChatQuota) {
        guard !disposed else { return }
        quota = minted
    }

    /// A run's spend comes off the hourly budget the account's chat access
    /// reported, until the access is minted again with the control plane's
    /// count.
    func reportUsage(_ usage: Components.Schemas.RunMetadata.UsagePayload?) {
        guard !disposed, let quota, quota.usageWindows.isEmpty, quota.limit.kind?.value1 == .hourly, let usage else { return }
        var limit = quota.limit
        func spend(_ budget: Components.Schemas.TokenBudget?, _ tokens: Int) -> Components.Schemas.TokenBudget? {
            guard let budget, tokens > 0 else { return budget }
            return Components.Schemas.TokenBudget(max: budget.max, used: budget.used + tokens, remaining: max(0, budget.remaining - tokens))
        }
        limit.inputTokens = spend(limit.inputTokens, usage.promptTokens)
        limit.outputTokens = spend(limit.outputTokens, usage.completionTokens)
        self.quota = ChatQuota(limit)
    }

    // MARK: - API credits

    func reportCredits(_ credits: ChatCredits?) {
        guard !disposed, credits != self.credits else { return }
        self.credits = credits
    }

    /// The user allowed API credits to pay for chat until the hourly limit
    /// resets, on this device and in this workspace.
    func useCredits(until: Date) async throws {
        guard !disposed else { throw CancellationError() }
        try await credentials.allowCredits(until: until)
    }

    /// A run that ended at the hourly limit has the account's chat access
    /// minted again, which says whether API credits can pay past it. One
    /// whose API credits ran out ends the consent to them first.
    func noteQuotaExhausted(_ error: HarnessErrorBody) {
        guard !disposed, userId != nil, error.code == HarnessErrorCode.quotaExhausted,
              error.kind == HarnessQuotaKind.hourly || error.kind == HarnessQuotaKind.credits else { return }
        let credentials = credentials
        let creditsRanOut = error.kind == HarnessQuotaKind.credits
        Task { await credentials.renewChatAccess(creditsRanOut: creditsRanOut) }
    }

    // MARK: - Session

    /// Opens the app: the session, and the settings of the storage mode.
    @discardableResult
    func refresh(credentials renew: Bool = false) async throws -> HarnessSession {
        if renew { await credentials.resetChatAccess() }
        let session: HarnessSession = try await post(.session, keyless: true)
        guard !disposed else { throw CancellationError() }
        try confirmServes(session)
        self.session = session
        settings.keptModels = session.models
        error = nil
        reportRateLimit(session.rateLimit)
        await refreshProfile()
        return session
    }

    /// The session, read now when it has not loaded yet, as when a file is
    /// picked while the app is still opening.
    func loadedSession() async throws -> HarnessSession {
        if let session { return session }
        let loaded: HarnessSession = try await post(.session, keyless: true)
        guard !disposed else { throw CancellationError() }
        try confirmServes(loaded)
        if session == nil {
            session = loaded
            settings.keptModels = loaded.models
            reportRateLimit(loaded.rateLimit)
        }
        return session ?? loaded
    }

    /// The models the session offers, or until it loads those the last
    /// session on this device offered, so the model the user picked shows
    /// as the app opens.
    var models: [Components.Schemas.SessionModel] {
        session?.models ?? keptModels
    }

    // MARK: - Settings

    /// The settings shown: the session's defaults under the profile. A
    /// profile this client cannot read shows the defaults, and is reported.
    var effectiveProfile: Components.Schemas.Profile {
        var fields = (try? session?.profileDefaults.jsonObject()) ?? [:]
        fields.merge(profile) { $1 }
        do {
            return try Components.Schemas.Profile(jsonObject: fields)
        } catch {
            Self.logger.error("The profile could not be read: \(error, privacy: .private)")
            return Components.Schemas.Profile()
        }
    }

    private func showProfile(_ stored: ProfileFields) {
        storedProfile = stored
        var shown = stored
        for unsaved in unsavedProfile { shown.merge(unsaved) { $1 } }
        profile = shown
    }

    /// Loads the settings of the storage mode. Returns whether they loaded.
    @discardableResult
    func refreshProfile(background: Bool = false) async -> Bool {
        profileVersion += 1
        let version = profileVersion
        if !cloud {
            profileSource = .local
            keyReady = userId == nil
            keyLocked = false
            let local: ProfileFields
            do {
                local = try settings.loadLocalProfile()
            } catch {
                profileReady = false
                self.error = error.localizedDescription
                return false
            }
            profileReady = true
            error = nil
            showProfile(local)
            await upgradeLocalProfile(local, version: version)
            return true
        }
        if !background {
            keyLocked = false
            error = nil
            profileKey = heldKeyDigest()
        }
        do {
            let merging = settings.pendingProfileMerge == userId
            let fields: ProfileFields
            if merging {
                let local = try settings.loadLocalProfile()
                let merged: RawJSON = try await post(.profileMerge, JSONObject(["profile": JSONValue(any: local), "changedFields": JSONValue(any: settings.localProfileChanges())]))
                fields = try Self.object(of: merged)
            } else {
                let loaded: RawJSON = try await post(.profileGet)
                fields = try Self.object(of: loaded)
            }
            guard version == profileVersion else { return false }
            if merging {
                settings.clearLocalProfileChanges()
                settings.pendingProfileMerge = nil
            }
            profileSource = .cloud
            keyReady = true
            keyLocked = false
            profileReady = true
            error = nil
            showProfile(fields)
            settings.saveCloudProfileCache(fields, userId: userId)
            sharePromptCacheSecret()
            return true
        } catch {
            guard !disposed, version == profileVersion else { return false }
            // Only the key's refusal takes the key away; a request that
            // failed for another reason leaves it as it was.
            let keyRefused = (error as? HarnessError).map { $0.code == HarnessErrorCode.keyRequired || $0.code == HarnessErrorCode.keyMismatch } ?? false
            if keyRefused {
                keyReady = false
                keyLocked = true
            }
            if background {
                Self.logger.error("Failed to refresh the profile: \(error, privacy: .private)")
                return false
            }
            profileReady = false
            self.error = error.localizedDescription
            Self.noteAuthenticationRequired(error)
            showProfile(keptProfile())
            return false
        }
    }

    /// The harness upgrades a local profile from what older clients stored,
    /// once. A profile changed while it was upgraded is upgraded on a later
    /// load.
    private func upgradeLocalProfile(_ local: ProfileFields, version: Int) async {
        guard !settings.localProfileUpgraded else { return }
        if !local.isEmpty {
            do {
                let sent = try JSONSerialization.data(withJSONObject: local, options: [.sortedKeys])
                let upgraded: RawJSON = try await post(.profileUpgrade, JSONObject(["profile": JSONValue(any: local)]), keyless: true)
                guard !disposed else { return }
                let current = try JSONSerialization.data(withJSONObject: try settings.loadLocalProfile(), options: [.sortedKeys])
                guard current == sent else { return }
                guard let fields = try Self.object(of: upgraded)["profile"] as? ProfileFields else {
                    throw HarnessError.invalidResponse
                }
                let saved = try settings.saveLocalProfile(fields, replace: true)
                if version == profileVersion { showProfile(saved) }
            } catch {
                guard !disposed else { return }
                report(error)
                return
            }
        }
        settings.localProfileUpgraded = true
    }

    /// Cloud sync was turned on or off. Turning it off keeps the settings the
    /// harness held, as the previous client kept synced settings on the
    /// device.
    func storageModeChanged(cloudSync enabled: Bool) async {
        await profileWrites?.value
        guard !disposed else { return }
        changeTokens = nil
        if !cloud, let userId, enabled { settings.pendingProfileMerge = userId }
        cloudSync = enabled
        cloud = userId != nil && cloudSync
        if !cloud, profileSource == .cloud, profileReady {
            do {
                _ = try settings.saveLocalProfile(profile, replace: true)
                settings.clearLocalProfileChanges()
                settings.localProfileUpgraded = true
            } catch {
                report(error)
            }
        }
        if !cloud {
            settings.pendingProfileMerge = nil
            settings.clearCloudProfileCache(userId: userId)
        }
        invalidateKey()
        await refreshProfile()
    }

    /// A change shows at once. Once saved the view shows the profile the
    /// harness stored under any later changes still being saved; a refused
    /// change is taken back.
    @discardableResult
    func updateProfile(_ patch: ProfileFields) async throws -> ProfileFields {
        try await saveProfile(patch, edits: nil)
    }

    /// Saved prompts and favorites change by id on the profile as the
    /// harness stores it, so a list this device read before another changed
    /// it, or before the profile loaded, never replaces the stored one.
    @discardableResult
    func editPrompts(_ edits: PromptEdits) async throws -> ProfileFields {
        let patch = edits.applied(to: profile)
        guard cloud else { return try await saveProfile(patch, edits: nil) }
        let features = session?.features.additionalProperties
        if features?["promptPresetEdits"] == true {
            guard features?["promptPresetUpdates"] != true, !edits.update.isEmpty else {
                return try await saveProfile(patch, edits: edits)
            }
            // A chat service without updates takes each changed prompt
            // whole, as this device has it.
            let changed = Set(edits.update.compactMap { $0["id"] as? String })
            var whole = edits
            whole.update = []
            whole.save += (patch["customPromptPresets"] as? [Any] ?? []).compactMap { $0 as? ProfileFields }
                .filter { changed.contains($0["id"] as? String ?? "") }
            return try await saveProfile(patch, edits: whole)
        }
        // A chat service without edits takes whole lists, which only the
        // loaded profile holds.
        guard profileReady else {
            throw HarnessError(code: HarnessErrorCode.profileLoading, message: "Wait for your settings to load, then try again.", action: .wait)
        }
        return try await saveProfile(patch, edits: nil)
    }

    /// Shows and saves a change, sending the harness its fields, or the
    /// prompt edits that make it.
    private func saveProfile(_ patch: ProfileFields, edits: PromptEdits?) async throws -> ProfileFields {
        guard !disposed else { throw CancellationError() }
        let cloud = cloud
        let generation = keyGeneration
        if unsavedProfile.isEmpty { storedProfile = profile }
        unsavedProfile.append(patch)
        showProfile(storedProfile)
        let previous = profileWrites
        let write = Task { [weak self] () -> Result<ProfileFields, Error> in
            await previous?.value
            guard let self else { return .failure(CancellationError()) }
            do {
                try guardKey(generation, keyless: !cloud)
                profileVersion += 1
                let version = profileVersion
                let saved: ProfileFields
                if cloud {
                    let answer: RawJSON = try await post(.profileUpdate, edits?.body ?? JSONObject(["patch": JSONValue(any: patch)]))
                    saved = try Self.object(of: answer)
                } else {
                    saved = try settings.saveLocalProfile(patch, replace: false)
                }
                try guardKey(generation, keyless: !cloud)
                settle(patch)
                // A profile read since this change began answers for it later.
                showProfile(version == profileVersion ? saved : storedProfile.merging(patch) { $1 })
                if cloud { settings.saveCloudProfileCache(storedProfile, userId: userId) }
                return .success(saved)
            } catch {
                settle(patch)
                if !disposed {
                    showProfile(storedProfile)
                    Self.noteAuthenticationRequired(error)
                }
                return .failure(error)
            }
        }
        profileWrites = Task { _ = await write.value }
        return try await write.value.get()
    }

    private func settle(_ patch: ProfileFields) {
        if let index = unsavedProfile.lastIndex(where: { NSDictionary(dictionary: $0) == NSDictionary(dictionary: patch) }) {
            unsavedProfile.remove(at: index)
        }
    }

    private static func object(of raw: RawJSON) throws -> ProfileFields {
        guard let object = try JSONSerialization.jsonObject(with: raw.data) as? [String: Any] else {
            throw HarnessError.invalidResponse
        }
        return object
    }

    // MARK: - Prompt cache

    /// The secret a turn scopes its prompt cache with, read as the turn is
    /// sent: the one the account's devices share, or this device's own while
    /// the stored profile holds none or is not the profile read.
    var promptCacheSecret: String? {
        sharedPromptCacheSecret ?? PromptCacheSecret.secret(userId: userId)
    }

    /// The profile is the one the harness stores for the account, as read
    /// from it with a key it has not refused since; not the settings this
    /// device holds, nor those it kept of an earlier read.
    private var readsStoredProfile: Bool {
        cloud && keyReady && profileReady && profileSource == .cloud
    }

    /// The secret the account's devices share, which only the stored profile
    /// names. A value that has not the form of a secret names none.
    private var sharedPromptCacheSecret: String? {
        guard readsStoredProfile, let secret = profile[PromptCacheSecret.profileField] as? String, PromptCacheSecret.isSecret(secret) else { return nil }
        return secret
    }

    /// The stored profile holds no secret for the account's devices to
    /// share, and the harness that answered it keeps one.
    private var lacksSharedPromptCacheSecret: Bool {
        !disposed && readsStoredProfile && sharedPromptCacheSecret == nil
            && session?.features.additionalProperties[Self.promptCacheSecretFeature] == true
    }

    /// Saves this device's own secret to a stored profile read without one,
    /// so the account's other devices send it too. Turns sent meanwhile
    /// carry the same secret. A save that fails shows the user nothing, and
    /// is made again when the profile is next read without a secret.
    private func sharePromptCacheSecret() {
        guard lacksSharedPromptCacheSecret else { return }
        promptCacheSecretSave = Task { [weak self] in
            // The account may have left the stored profile since it was
            // read, and the settings this device holds never take the secret.
            guard let self, lacksSharedPromptCacheSecret, let secret = PromptCacheSecret.secret(userId: userId) else { return }
            do {
                try await updateProfile([PromptCacheSecret.profileField: secret])
            } catch {
                guard !disposed, !(error is CancellationError) else { return }
                // Only the refusal's code is logged, as an error may quote
                // the value it refused.
                let code = (error as? HarnessError)?.code ?? String(describing: type(of: error))
                Self.logger.error("Failed to share the prompt cache secret: \(code, privacy: .public)")
            }
        }
    }

    // MARK: - Changes

    /// Polls what the harness holds of the account, so a change another
    /// device made shows here: on a timer, and as the app becomes active.
    func watchChanges() {
        changeWatcher?.cancel()
        changeWatcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Constants.Harness.changePollSeconds))
                guard !Task.isCancelled, let self else { return }
                await self.checkChanges()
            }
        }
        if observers.isEmpty {
            observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { await self?.checkChanges() }
            })
        }
    }

    func checkChanges() async {
        guard !checkingChanges, cloud, keyReady, !disposed, UIApplication.shared.applicationState != .background else { return }
        checkingChanges = true
        defer { checkingChanges = false }
        do {
            var tokens: ChangeTokens = try await post(.changes, keyless: true)
            guard cloud, !disposed else { return }
            if tokens.profile != changeTokens?.profile {
                await profileWrites?.value
                // A profile that could not be read again is asked for on the
                // next check.
                if !(await refreshProfile(background: true)), let known = changeTokens?.profile { tokens.profile = known }
            }
            guard cloud, !disposed else { return }
            changeTokens = tokens
            if tokens.chats != chatRevision { chatRevision = tokens.chats }
            if tokens.projects != projectRevision { projectRevision = tokens.projects }
            if tokens.connectors != connectorRevision { connectorRevision = tokens.connectors }
            syncStatus.reportSynced()
        } catch {
            if !disposed { Self.logger.error("Failed to refresh remote changes: \(error, privacy: .private)") }
            if !disposed, !(error is CancellationError) { syncStatus.reportFailed() }
        }
    }

    // MARK: - Errors

    /// Shows why the harness could not complete a request.
    func report(_ cause: Error) {
        guard !disposed, !(cause is CancellationError) else { return }
        error = cause.localizedDescription
        Self.noteAuthenticationRequired(cause)
    }

    /// An error that asks to sign in again, as of an account whose session
    /// ended, asks for a sign-in, which the app shows. An account refused
    /// with the identity it just renewed is signed in, and its error asks
    /// for none.
    static func noteAuthenticationRequired(_ cause: Error) {
        guard let error = cause as? HarnessError, error.action == .reauthenticate else { return }
        NotificationCenter.default.post(name: .chatAuthenticationRequired, object: nil)
    }

    /// A run the workspace's seat was refused for ends with the refusal,
    /// which leaves the workspace as a refused request does.
    func noteSeatRequired(_ error: HarnessErrorBody) {
        guard workspace != nil, error.code == HarnessErrorCode.seatRequired else { return }
        let client = client
        Task { await client.noteRunRefusal(error) }
    }
}

/// Where this device keeps the settings the harness does not hold for an
/// account: the local profile and what changed in it, whether it was
/// upgraded, a merge into the cloud still pending, and the cloud profile
/// last seen; and the models the last session offered.
protocol ProfileStorage: AnyObject {
    func loadLocalProfile() throws -> ProfileFields
    func saveLocalProfile(_ patch: ProfileFields, replace: Bool) throws -> ProfileFields
    func localProfileChanges() -> [String]
    func clearLocalProfileChanges()
    var localProfileUpgraded: Bool { get set }
    var pendingProfileMerge: String? { get set }
    func cloudProfileCache(userId: String?) -> ProfileFields
    func saveCloudProfileCache(_ profile: ProfileFields, userId: String?)
    func clearCloudProfileCache(userId: String?)
    var keptModels: [Components.Schemas.SessionModel] { get set }
}
