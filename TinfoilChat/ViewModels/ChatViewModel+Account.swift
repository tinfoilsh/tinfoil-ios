import Foundation
import OSLog
import UIKit

extension ChatViewModel {
    // MARK: - Signing in and out

    /// Signs the account in once the app shows and the identity provider
    /// has confirmed who is signed in. A sign-in of the same account that
    /// is still running loads it.
    func handleSignIn() {
        // An account signing out signs nothing in: the sign-in would undo
        // the teardown's fences.
        guard let userId = currentUserId, !isAccountTeardownInProgress else { return }
        guard isAppPresentationReady, authManager?.isLoading == false else {
            needsSignInWhenPresentationReady = true
            return
        }
        // A key a passkey recovered, or one another device rotated to and
        // this one applied, loads the account again.
        passkeyManager.onRecoveryComplete = { [weak self] in self?.handleSignInUnlessTearingDown() }
        passkeyManager.onKeyRefreshedFromBackup = { [weak self] in Task { @MainActor in self?.handleSignInUnlessTearingDown() } }
        passkeyManager.onHeldKeyRetired = { [weak self] in await self?.clearRetiredKeyData() }
        passkeyManager.onNewKeyNeeded = { [weak self] in self?.askForNewKeyAfterReset() ?? false }
        let workspace = selectedWorkspaceId
        if let activeSignInToken, signInTask != nil,
           accountOperationFence.isCurrent(activeSignInToken, currentUserId: userId, currentWorkspace: workspace) { return }
        signInTask?.cancel()
        let token = accountOperationFence.begin(userId: userId, workspace: workspace)
        activeSignInToken = token
        signInTask = Task { [weak self] in
            await self?.performSignIn(token: token, userId: userId)
        }
    }

    /// A passkey that finished while the account signs out loads nothing:
    /// the sign-in would undo the teardown's fences.
    private func handleSignInUnlessTearingDown() {
        guard !isAccountTeardownInProgress else { return }
        handleSignIn()
    }

    private func isCurrentAccountOperation(_ token: AccountOperationFence.Token, userId: String) -> Bool {
        token.userId == userId && accountOperationFence.isCurrent(token, currentUserId: currentUserId, currentWorkspace: selectedWorkspaceId)
    }

    private func isCurrentSignIn(_ token: AccountOperationFence.Token, userId: String) -> Bool {
        !Task.isCancelled && isCurrentAccountOperation(token, userId: userId)
    }

    /// The token of the sign-in in progress, or a new one for an operation
    /// after it; none while the workspace changes or the account signs out,
    /// as an operation the workspace left began must not go on in another.
    private func currentAccountOperationToken(userId: String) -> AccountOperationFence.Token? {
        guard !isSwitchingWorkspace, !isAccountTeardownInProgress else { return nil }
        let workspace = selectedWorkspaceId
        if let activeSignInToken, accountOperationFence.isCurrent(activeSignInToken, currentUserId: userId, currentWorkspace: workspace) {
            return activeSignInToken
        }
        let token = accountOperationFence.begin(userId: userId, workspace: workspace)
        activeSignInToken = token
        return token
    }

    private func finishSignIn(_ token: AccountOperationFence.Token, userId: String) {
        guard isCurrentSignIn(token, userId: userId) else { return }
        if activeSignInToken == token { activeSignInToken = nil }
        signInTask = nil
        readyForAccountActionsUserId = userId
    }

    /// Opens the account's session, unlocks its content key through a
    /// passkey or the user, and loads its chats.
    private func performSignIn(token: AccountOperationFence.Token, userId: String) async {
        guard isCurrentSignIn(token, userId: userId) else { return }
        bindWorkspaceStorage(userId: userId, workspace: ChatWorkspaceStore.selected(userId: userId))
        isAccountTeardownInProgress = false
        passkeyManager.resumeAccountOperations()
        await openSession()
        guard isCurrentSignIn(token, userId: userId) else { return }
        // The workspaces are listed before a passkey may be set up, as the
        // user's passkey may already wrap their keys.
        await refreshWorkspaces()
        guard isCurrentSignIn(token, userId: userId) else { return }
        // The user chooses a workspace before any of their keys is set up,
        // and the sign-in goes on in the one chosen.
        if asksForWorkspace(userId: userId) {
            showWorkspaceChoice = true
            if activeSignInToken == token { activeSignInToken = nil }
            signInTask = nil
            return
        }
        // Local chats with messages turn the Local tab on, unless the user
        // chose otherwise.
        if canEnableLocalChatsFromHistory {
            SettingsManager.shared.isLocalOnlyModeEnabled = true
        }
        // If no cloud key exists, try passkey recovery before falling back
        if !EncryptionService.shared.hasEncryptionKey() {
            passkeySetupFailure = nil
            let result = await passkeyManager.attemptPasskeyKeyRecovery()
            guard isCurrentSignIn(token, userId: userId) else { return }
            switch result {
            case .success, .newUserSetupDone:
                break
            case .manualSetupRequired:
                cloudSyncOnboardingMode = .setup
                showCloudSyncOnboarding = true
                finishSignIn(token, userId: userId)
                return
            case .manualRecoveryRequired:
                cloudSyncOnboardingMode = .recovery
                showCloudSyncOnboarding = true
                finishSignIn(token, userId: userId)
                return
            case .temporarilyUnavailable:
                needsSignInWhenPresentationReady = true
                finishSignIn(token, userId: userId)
                return
            case .setupFailed(let failure):
                passkeySetupFailure = failure
                finishSignIn(token, userId: userId)
                return
            case .recoveryFailed:
                finishSignIn(token, userId: userId)
                return
            }
        }
        do {
            _ = try await EncryptionService.shared.initialize()
        } catch {
            Self.logger.error("Failed to load the encryption key: \(error, privacy: .public)")
        }
        guard isCurrentSignIn(token, userId: userId) else { return }
        // A local key that mismatches the enclave's registered key can never
        // open the account's chats. Converge silently via passkey when
        // possible; otherwise prompt the user to recover.
        if SettingsManager.shared.isCloudSyncEnabled {
            let mismatch = await passkeyManager.resolveKeyMismatchAtLaunch()
            guard isCurrentSignIn(token, userId: userId) else { return }
            if mismatch == .manualRecoveryRequired {
                cloudSyncOnboardingMode = .recovery
                showCloudSyncOnboarding = true
            }
        }
        await passkeyManager.checkPasskeyStateForExistingKey()
        guard isCurrentSignIn(token, userId: userId) else { return }
        registerHeldKey(token: token, userId: userId)
        await keyChanged()
        guard isCurrentSignIn(token, userId: userId) else { return }
        restoreChatAfterSignIn()
        finishSignIn(token, userId: userId)
    }

    func restoreChatAfterSignIn() {
        // The blank chat can already have a recording or a call in progress.
        guard audioRecordingStartId == nil, !isRecording, !isTranscribing, voiceStatus == nil, voiceSetup == nil else { return }
        restoreStorageTab()
        guard let session, session.open.id == nil, !session.open.temporary, session.open.projectId == nil,
              canUseCurrentChatActions, session.open.local != (activeStorageTab == .local) else { return }
        createNewChat(focusInput: false)
    }

    var canEnableLocalChatsFromHistory: Bool {
        let key = SettingsManager.shared.workspaceKey(Constants.StorageKeys.Settings.localOnlyModeEnabled)
        return UserDefaults.standard.object(forKey: key) == nil
            && session?.list.deviceListed.contains(where: { $0.messageCount > 0 }) == true
    }

    /// Shows the chats of the tab the bound workspace last showed, or its
    /// device chats when it does not sync.
    ///
    /// With sync on, Cloud is the default. The workspace's saved Local
    /// choice applies only while local chats are enabled.
    func restoreStorageTab() {
        let settings = SettingsManager.shared
        guard settings.isCloudSyncEnabled else {
            activeStorageTab = .local
            return
        }
        // The Local tab shown before key recovery is not a saved choice.
        let key = settings.workspaceKey(Constants.StorageKeys.Settings.cloudSyncActiveTab)
        let prefersLocal = UserDefaults.standard.string(forKey: key) == ChatStorageTab.local.rawValue
        activeStorageTab = settings.isLocalOnlyModeEnabled && prefersLocal ? .local : .cloud
    }

    /// The content key was set, recovered or rotated: the account's chats and
    /// settings load again with it. The key the account already read its
    /// settings with changes nothing, so the list and the open chat stay.
    func keyChanged() async {
        guard let session, !session.account.readsHeldKey else { return }
        await loadAgain(session)
    }

    private func loadAgain(_ session: ChatSession) async {
        session.account.invalidateKey()
        session.list.clearCloud()
        if !session.open.onDevice { closeStoredChat(in: session) }
        await session.account.refreshProfile()
        if session.account.keyReady {
            session.list.reload()
            await loadProjects()
        }
    }

    /// A start fresh on another device deleted what the key held here
    /// opened: the settings, chats, projects and search results this device
    /// cached of it are cleared, and an open stored chat is closed. Chats
    /// kept on this device stay.
    func clearRetiredKeyData() async {
        guard let session, !isAccountTeardownInProgress else { return }
        session.account.forgetCloudProfile()
        clearProjectState()
        clearedCloudDataCount += 1
        // Whatever key is read now, the stored data shown is gone: the
        // retired key may be staged again as the user enters it, and an
        // account that last could not read its key seems to read none.
        guard session.account.cloud else { return }
        await loadAgain(session)
    }

    /// Asks for the key a start fresh on another device set up, as signing
    /// in does. Returns whether the user is asked: not while something else
    /// is presented, as one of the two would then be dropped.
    func askForNewKeyAfterReset(isPresenting: Bool = UIApplication.shared.isPresenting) -> Bool {
        if showCloudSyncOnboarding { return cloudSyncOnboardingMode == .recovery }
        guard isAppPresentationReady, !isAccountTeardownInProgress, !isSwitchingWorkspace,
              !isPresenting, !showWorkspaceChoice, !passkeyManager.showPasskeyRecoveryChoice else { return false }
        cloudSyncOnboardingMode = .recovery
        showCloudSyncOnboarding = true
        return true
    }

    /// Ends what the user was doing in the open workspace, as it is left
    /// for another workspace or account.
    func endWorkspaceActivity() {
        speechPlayer.stop()
        cancelMessageEdit()
        cancelAudioRecording()
        clearPendingAttachments()
        returnedDraft = nil
        clearPendingResearchSteers()
        clearProjectState()
    }

    func handleSignOut() async {
        endWorkspaceActivity()
        dictation.reset()
        isAccountTeardownInProgress = true
        signInTask?.cancel()
        signInTask = nil
        activeSignInToken = nil
        heldKeyRegistrationTask?.cancel()
        heldKeyRegistrationTask = nil
        await accountOperationTracker.closeAndWait()
        session?.account.dispose()
        cancelFileDownload()
        session = nil
        EncryptionService.shared.bind(userId: nil)
        SettingsManager.shared.bindWorkspace(nil)
        passkeyManager.bindWorkspace(nil)
        passkeyManager.listedWorkspaces = nil
        workspace = nil
        workspaces = []
        showWorkspaceChoice = false
        passkeySetupFailure = nil
        await passkeyManager.reset()
        activeStorageTab = .cloud
        isViewingProjectChat = false
        readyForAccountActionsUserId = nil
    }

    /// The account's teardown ended: a signed-out session opens.
    func completeAccountTeardown() {
        isAccountTeardownInProgress = false
        accountOperationTracker.reopen()
        Task { await openSession() }
    }

    /// Wipes the chats this device kept for the account signing out.
    func wipeLocalChatsForSignOut() async {
        guard let userId = currentUserId else { return }
        session?.account.dispose()
        session = nil
        Self.wipeDeviceChats(userId: userId)
    }

    /// Removes what this device kept for the account: its chats, cloud
    /// settings, run receipt, prompt cache secret and dictation, and what
    /// older clients kept for it, and all of it for each organization's
    /// workspace opened here, or found to keep data here, as a reinstall or
    /// a removal that failed leaves. A workspace whose data could not all be
    /// removed stays recorded, so the next sign-out removes it.
    static func wipeDeviceChats(userId: String) {
        let workspaces = workspacesOnDevice(userId: userId)
        var unwiped = Set(workspaces.filter { !wipeWorkspace($0, userId: userId) })
        unwiped.formUnion(workspacesKeepingData(userId: userId))
        ChatWorkspaceStore.forget(userId: userId, keeping: unwiped.sorted())
        KnownPasskeys.forget(owner: userId)
        if let directory = try? DeviceThreadStore.directory(userId: userId) {
            try? FileManager.default.removeItem(at: directory)
        }
        DictationStore.wipe(userId: userId)
        DeviceProfileStorage().clearCloudProfileCache(userId: userId)
        LegacyDeviceChats.wipe(userId: userId)
        PromptCacheSecret.forget(userId: userId)
        RunReceiptStore(userId: userId).clear()
        LegacyStoragePurge.purge(userId: userId)
    }

    /// Removes what this device kept for an organization's workspace: its
    /// chats, settings, run receipts, prompt cache secret, dictation,
    /// content key and passkey records. Returns whether its chats,
    /// dictation and content key are gone.
    private static func wipeWorkspace(_ workspace: String, userId: String) -> Bool {
        let owner = ChatWorkspaceStore.scoped(userId, workspace: workspace)
        var wiped = true
        // Chats or dictation that cannot be found may still be kept, so the
        // workspace counts as wiped only once they are found gone.
        do {
            try FileManager.default.removeItem(at: DeviceThreadStore.directory(userId: owner))
        } catch {
            Self.logger.error("Failed to remove a workspace's chats: \(error, privacy: .public)")
            wiped = false
        }
        DictationStore.wipe(userId: owner)
        let dictation = try? DictationStore.directory(userId: owner, create: false)
        if dictation.map({ FileManager.default.fileExists(atPath: $0.path) }) ?? true {
            wiped = false
        }
        let settings = DeviceProfileStorage(workspace: workspace)
        settings.clearCloudProfileCache(userId: owner)
        settings.clearLocalProfile()
        PromptCacheSecret.forget(userId: owner)
        KeychainWorkspaceTokenStore(owner: owner).save(nil)
        RunReceiptStore(userId: owner).clear()
        if !EncryptionService.shared.clearKey(workspace: workspace) { wiped = false }
        PasskeyManager.forgetWorkspace(workspace)
        KnownPasskeys.forget(owner: owner)
        let workspaceSettings = [
            Constants.StorageKeys.Settings.cloudSyncEnabled,
            Constants.StorageKeys.Settings.localOnlyModeEnabled,
            Constants.StorageKeys.Settings.cloudSyncActiveTab,
        ]
        for key in workspaceSettings {
            UserDefaults.standard.removeObject(forKey: ChatWorkspaceStore.scoped(key, workspace: workspace))
        }
        return wiped
    }

    /// The organizations whose workspace this device opened for the user,
    /// or keeps data of, which signing out removes.
    static func workspacesOnDevice(userId: String) -> Set<String> {
        Set(ChatWorkspaceStore.opened(userId: userId)).union(workspacesKeepingData(userId: userId))
    }

    /// The organizations whose workspace keeps data of the user's on this
    /// device, found where each kind of it is kept, whether or not this
    /// device recorded opening the workspace.
    private static func workspacesKeepingData(userId: String) -> Set<String> {
        var owners: [String] = []
        let folders = [
            try? DeviceThreadStore.directory(userId: userId).deletingLastPathComponent(),
            try? DictationStore.directory(userId: userId, create: false).deletingLastPathComponent(),
        ]
        for folder in folders.compactMap({ $0 }) {
            owners += (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        }
        let keychainPrefixes = [Constants.Harness.promptCacheSecretKeyPrefix, Constants.Harness.ChatAccess.workspaceTokenKeyPrefix]
        owners += ((try? KeychainHelper.shared.keys(service: nil)) ?? []).compactMap { owner(of: $0, after: keychainPrefixes) }
        let profileKeys = (try? KeychainHelper.shared.keys(service: Constants.Harness.Profile.keychainService)) ?? []
        owners += profileKeys.compactMap { owner(of: $0, after: [Constants.Harness.Profile.cloudProfileCacheKeyPrefix]) }
        let defaultsPrefixes = [Constants.Harness.runReceiptKeyPrefix, Constants.StorageKeys.Secret.knownPasskeyCredentialIdsPrefix]
        owners += UserDefaults.standard.dictionaryRepresentation().keys.compactMap { owner(of: $0, after: defaultsPrefixes) }
        let userPrefix = userId + Constants.Workspaces.storageSeparator
        var organizations = owners.compactMap { owner in
            owner.hasPrefix(userPrefix) ? String(owner.dropFirst(userPrefix.count)) : nil
        }
        // A workspace's local profile is kept under the workspace alone.
        let localProfilePrefix = Constants.Harness.Profile.localProfileKey + Constants.Workspaces.storageSeparator
        organizations += profileKeys.compactMap { owner(of: $0, after: [localProfilePrefix]) }
        return Set(organizations.filter(ChatWorkspace.isOrganizationId))
    }

    private static func owner(of key: String, after prefixes: [String]) -> String? {
        prefixes.first { key.hasPrefix($0) }.map { String(key.dropFirst($0.count)) }
    }

    /// The account's subscription changed: its chat access is minted again,
    /// and the session read again for what it now offers.
    func subscriptionChanged() {
        guard let session else { return }
        Task {
            do { try await session.account.refresh(credentials: true) } catch { session.account.report(error) }
        }
    }

    /// Stops narration for the account that signed out or changed.
    func invalidateAccountPlayback() {
        stopVoice()
        guard speechPlayer.snapshot.owner != nil else { return }
        speechPlayer.stop()
    }

    func updateModelBasedOnAuthStatus(isAuthenticated: Bool, hasActiveSubscription: Bool) {
        guard let session else { return }
        Task {
            do { try await session.account.refresh(credentials: true) } catch { session.account.report(error) }
            if isAuthenticated { await loadProjects() }
        }
    }

    // MARK: - Legacy rows

    /// A held key the registry does not know becomes the account's, and
    /// rows older keys sealed are resealed under it by the harness. One the
    /// registry refuses is no longer used, and the user is asked for a key.
    func registerHeldKey(token: AccountOperationFence.Token, userId: String) {
        let previousTask = heldKeyRegistrationTask
        previousTask?.cancel()
        heldKeyRegistrationTask = Task { [weak self] in
            await previousTask?.value
            guard let self, isCurrentSignIn(token, userId: userId) else { return }
            do {
                try await CloudKeyAuthorizationStore.shared.registerHeldKeyIfNeeded()
            } catch CloudKeyAuthorizationError.heldKeyRefused {
                guard isCurrentSignIn(token, userId: userId) else { return }
                await keyChanged()
                guard isCurrentSignIn(token, userId: userId) else { return }
                cloudSyncOnboardingMode = .recovery
                showCloudSyncOnboarding = true
                return
            } catch {
                guard !(error is CancellationError) else { return }
                Self.logger.error("Failed to register the held key: \(error, privacy: .public)")
            }
            guard isCurrentSignIn(token, userId: userId) else { return }
            await passkeyManager.refreshBundleState()
        }
    }

    // MARK: - Keys and passkeys

    func getCurrentEncryptionKey() -> String? {
        EncryptionService.shared.getKey()
    }

    /// The keys start freshes replaced, which this device keeps apart.
    func getRetiredKeys() -> [RetiredKey] {
        EncryptionService.shared.retiredKeys()
    }

    func initializeExistingEncryptionKeyIfAvailable() async {
        guard currentUserId != nil, EncryptionService.shared.hasEncryptionKey() else { return }
        let operationTask = Task {
            guard !Task.isCancelled else { return }
            _ = try? await EncryptionService.shared.initialize()
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            operationTask.cancel()
            return
        }
        defer { accountOperationTracker.end(operationToken) }
        await operationTask.value
    }

    /// Sets the content key of the workspace it was entered for, recovering
    /// the workspace's data with it or starting it afresh. A key entered for
    /// a workspace no longer open is set for none.
    func setEncryptionKey(_ key: String, mode: CloudKeyActivationMode = .recoverExisting, workspace operationWorkspace: String?) async throws {
        guard let operationUserId = currentUserId, isCurrentOperation(operationUserId, workspace: operationWorkspace) else {
            throw CancellationError()
        }
        let operationTask = Task {
            try await self.performSetEncryptionKey(key, mode: mode, operationUserId: operationUserId, operationWorkspace: operationWorkspace)
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            operationTask.cancel()
            throw CancellationError()
        }
        defer { accountOperationTracker.end(operationToken) }
        try await operationTask.value
        try ensureCurrentAccount(operationUserId, workspace: operationWorkspace)
        // A v1 user activating their key on a fresh device has legacy cloud
        // data but no registered key. Re-kick migration now that a key is
        // active so adoption happens in-session.
        if let token = currentAccountOperationToken(userId: operationUserId) { registerHeldKey(token: token, userId: operationUserId) }
    }

    private func performSetEncryptionKey(_ key: String, mode: CloudKeyActivationMode, operationUserId: String, operationWorkspace: String?) async throws {
        try Task.checkCancellation()
        do {
            switch mode {
            case .recoverExisting:
                try await CloudKeyAuthorizationStore.shared.applyPrimaryKeyWithValidation(key)
            case .newKey:
                try await registerStagedKey(key, retiringReplaced: false, operationUserId: operationUserId, operationWorkspace: operationWorkspace) {
                    try await CloudKeyAuthorizationStore.shared.registerNewKey()
                }
            case .explicitStartFresh(let confirmedEtag, let initialBundle):
                try await passkeyManager.whileStartingFresh {
                    try await registerStagedKey(key, retiringReplaced: true, operationUserId: operationUserId, operationWorkspace: operationWorkspace) {
                        try await CloudKeyAuthorizationStore.shared.registerStartFreshKeyIfNeeded(
                            confirmedEtag: confirmedEtag,
                            initialBundle: initialBundle
                        )
                    }
                }
            }
            passkeyManager.registeredKeySet(workspace: operationWorkspace)
            try ensureCurrentAccount(operationUserId, workspace: operationWorkspace)
            await keyChanged()
            try ensureCurrentAccount(operationUserId, workspace: operationWorkspace)
            // A key registered here holds this device's passkey bundle or
            // none, which the passkey state follows.
            if mode != .recoverExisting { await passkeyManager.refreshBundleState() }
        } catch {
            guard isCurrentOperation(operationUserId, workspace: operationWorkspace) else { throw CancellationError() }
            throw error
        }
    }

    private func registerStagedKey(
        _ key: String,
        retiringReplaced: Bool,
        operationUserId: String,
        operationWorkspace: String?,
        register: () async throws -> Void
    ) async throws {
        try await CloudKeyAuthorizationStore.registerStaged(
            key,
            retiringReplaced: retiringReplaced,
            keys: EncryptionService.shared,
            checkAccount: { try ensureCurrentAccount(operationUserId, workspace: operationWorkspace) },
            register: register
        )
    }

    func retryPasskeyRecovery() async -> Bool {
        let operationWorkspace = workspace?.orgId
        guard let operationUserId = currentUserId, isCurrentOperation(operationUserId, workspace: operationWorkspace) else {
            PasskeyDiagnostics.failure("retryRecovery: no current user id (sign-in still settling?) or the workspace is changing")
            return false
        }
        let operationTask = Task { [passkeyManager] in
            guard !Task.isCancelled else { return false }
            return await passkeyManager.retryPasskeyRecovery()
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            PasskeyDiagnostics.failure("retryRecovery: rejected, account operation tracker is closed (account transition in progress)")
            operationTask.cancel()
            return false
        }
        defer { accountOperationTracker.end(operationToken) }
        let succeeded = await operationTask.value
        guard isCurrentOperation(operationUserId, workspace: operationWorkspace) else {
            PasskeyDiagnostics.failure("retryRecovery: user or workspace changed mid-operation")
            return false
        }
        if succeeded { await keyChanged() }
        return succeeded
    }

    /// Clears a skipped passkey recovery and runs it again, for the
    /// "unlock" actions of the sidebar, an error card and Settings. A key
    /// that must be set up or recovered by hand opens the onboarding sheet,
    /// as signing in does, and a key the passkey unlocked loads the
    /// account again.
    @discardableResult
    func reattemptPasskeyRecovery() async -> PasskeyRecoveryResult? {
        let operationWorkspace = workspace?.orgId
        guard let operationUserId = currentUserId, isCurrentOperation(operationUserId, workspace: operationWorkspace) else { return nil }
        let operationTask = Task { [passkeyManager] in
            guard !Task.isCancelled else { return PasskeyRecoveryResult.recoveryFailed }
            return await passkeyManager.reenableRecoveryPrompt()
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            operationTask.cancel()
            return nil
        }
        defer { accountOperationTracker.end(operationToken) }
        let result = await operationTask.value
        guard isCurrentOperation(operationUserId, workspace: operationWorkspace) else { return nil }
        switch result {
        case .manualSetupRequired:
            cloudSyncOnboardingMode = .setup
            showCloudSyncOnboarding = true
        case .manualRecoveryRequired:
            cloudSyncOnboardingMode = .recovery
            showCloudSyncOnboarding = true
        case .success, .newUserSetupDone:
            handleSignIn()
        default:
            break
        }
        return result
    }

    func startFreshWithNewKey() async -> PasskeyBackupResult {
        let operationWorkspace = workspace?.orgId
        guard let operationUserId = currentUserId, isCurrentOperation(operationUserId, workspace: operationWorkspace) else {
            return .failure(.registerFailed)
        }
        let operationTask = Task { [passkeyManager] in
            guard !Task.isCancelled else { return PasskeyBackupResult.failure(.userCancelled) }
            return await passkeyManager.startFreshWithNewKey()
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            operationTask.cancel()
            return .failure(.userCancelled)
        }
        defer { accountOperationTracker.end(operationToken) }
        let result = await operationTask.value
        guard isCurrentOperation(operationUserId, workspace: operationWorkspace) else { return .failure(.userCancelled) }
        if case .success = result { await keyChanged() }
        return result
    }

    func retryPasskeySetup() async -> PasskeyRecoveryResult {
        let operationWorkspace = workspace?.orgId
        guard let operationUserId = currentUserId, isCurrentOperation(operationUserId, workspace: operationWorkspace) else { return .recoveryFailed }
        let operationTask = Task { [passkeyManager] in
            guard !Task.isCancelled else { return PasskeyRecoveryResult.recoveryFailed }
            return await passkeyManager.retryPasskeySetup()
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            operationTask.cancel()
            return .recoveryFailed
        }
        defer { accountOperationTracker.end(operationToken) }
        let result = await operationTask.value
        guard isCurrentOperation(operationUserId, workspace: operationWorkspace) else { return .recoveryFailed }
        switch result {
        case .success, .newUserSetupDone:
            if let token = currentAccountOperationToken(userId: operationUserId) { registerHeldKey(token: token, userId: operationUserId) }
            await keyChanged()
        default:
            break
        }
        return result
    }

    @discardableResult
    func createPasskeyBackup() async -> PasskeyBackupResult {
        let operationWorkspace = workspace?.orgId
        guard let operationUserId = currentUserId, isCurrentOperation(operationUserId, workspace: operationWorkspace) else {
            return .failure(.registerFailed)
        }
        let operationTask = Task { [passkeyManager] in
            guard !Task.isCancelled else { return PasskeyBackupResult.failure(.userCancelled) }
            return await passkeyManager.createPasskeyBackup()
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            operationTask.cancel()
            return .failure(.userCancelled)
        }
        defer { accountOperationTracker.end(operationToken) }
        let result = await operationTask.value
        guard isCurrentOperation(operationUserId, workspace: operationWorkspace) else { return .failure(.userCancelled) }
        guard case .success = result else { return result }
        if let token = currentAccountOperationToken(userId: operationUserId) { registerHeldKey(token: token, userId: operationUserId) }
        return .success
    }

    /// The user set a key by hand: the account's data loads with it.
    /// The key is set, which already read the account again; the chat view
    /// only needs a chat to show.
    func resumeAfterManualKeySetup() {
        if currentChat == nil { createNewChat(focusInput: false) }
    }

    private func ensureCurrentAccount(_ userId: String, workspace: String?) throws {
        try Task.checkCancellation()
        guard isCurrentOperation(userId, workspace: workspace) else { throw CancellationError() }
    }

    /// An operation on the account's key goes on only in the workspace it
    /// began in, and none goes on while the workspace changes.
    private func isCurrentOperation(_ userId: String, workspace operationWorkspace: String?) -> Bool {
        currentUserId == userId && workspace?.orgId == operationWorkspace && !isSwitchingWorkspace
    }
}
