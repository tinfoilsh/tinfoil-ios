import Foundation
import OSLog

extension ChatViewModel {
    // MARK: - Workspaces

    /// Where the workspaces are listed from, made once rather than with each
    /// listing: each one holds a URL session open until the app ends.
    private static let workspaceControlPlane = Result { try URLSessionControlPlane() }

    /// The switcher shows once the user holds a seat in an organization's
    /// workspace, and while one is open.
    var showsWorkspaceSwitcher: Bool {
        currentUserId != nil && (workspace != nil || workspaces.contains(where: \.active))
    }

    /// Premium is offered for sale, as it never is in an organization's
    /// workspace.
    var offersUpgrade: Bool {
        PremiumProjectPolicy.offersUpgrade(workspace: workspace)
    }

    /// The organization whose workspace the user last chose, which the
    /// session opens, or nil for the personal one.
    var selectedWorkspaceId: String? {
        currentUserId.flatMap { ChatWorkspaceStore.selected(userId: $0)?.orgId }
    }

    /// Who the open workspace's data is kept for, which changes as the
    /// account or its workspace does.
    var workspaceOwnerId: String? {
        currentUserId.map { ChatWorkspaceStore.scoped($0, workspace: workspace?.orgId) }
    }

    /// Binds what this device keeps apart for each of the user's
    /// workspaces, before the workspace's session opens: its content key,
    /// cloud sync settings and passkey records.
    func bindWorkspaceStorage(userId: String, workspace: ChatWorkspace?) {
        if let workspace { ChatWorkspaceStore.remember(workspace.orgId, userId: userId) }
        self.workspace = workspace
        EncryptionService.shared.bind(userId: userId, workspace: workspace?.orgId)
        SettingsManager.shared.bindWorkspace(workspace?.orgId)
        passkeyManager.bindWorkspace(workspace?.orgId)
    }

    /// Lists the workspaces the user holds a seat in again. A workspace open
    /// whose seat the list no longer shows active is left; a list that
    /// cannot be read leaves everything as it was.
    func refreshWorkspaces() async {
        guard let userId = currentUserId else { return }
        let listed: [ChatWorkspace]
        do {
            guard let identity = try await ClerkIdentity.token(refresh: false),
                  await ClerkIdentity.userId() == userId else { return }
            listed = try await ChatWorkspaceList.fetch(from: Self.workspaceControlPlane.get(), identity: identity)
        } catch {
            Self.logger.error("Failed to list the workspaces: \(error, privacy: .private)")
            // A passkey may wrap the key of a workspace this list would name.
            if currentUserId == userId { passkeyManager.listedWorkspaces = nil }
            return
        }
        guard currentUserId == userId else { return }
        workspaces = listed
        passkeyManager.listedWorkspaces = listed.map(\.orgId)
        guard let workspace, !isSwitchingWorkspace else { return }
        guard let current = listed.first(where: { $0.orgId == workspace.orgId }), current.active else {
            leaveWorkspaceWithoutSeat(workspace.orgId)
            return
        }
        if current != workspace {
            self.workspace = current
            ChatWorkspaceStore.select(current, userId: userId)
        }
    }

    /// The user is asked which workspace to work in once, while the personal
    /// one is open and they hold a seat in an organization's workspace too.
    func asksForWorkspace(userId: String) -> Bool {
        workspace == nil && workspaces.contains(where: \.active)
            && !ChatWorkspaceStore.hasChosen(userId: userId)
    }

    /// Opens the workspace the user chose when asked, which the waiting
    /// sign-in then goes on in, and records the choice so they are not asked
    /// again.
    func chooseWorkspace(_ chosen: ChatWorkspace?) async {
        guard let userId = currentUserId, showWorkspaceChoice else { return }
        showWorkspaceChoice = false
        guard chosen?.orgId != workspace?.orgId else {
            ChatWorkspaceStore.select(workspace, userId: userId)
            handleSignIn()
            return
        }
        // Opening the workspace records the choice and signs in to it; one
        // that could not be opened leaves the choice unmade, to be asked
        // again.
        await switchWorkspace(to: chosen)
        guard currentUserId == userId, !ChatWorkspaceStore.hasChosen(userId: userId) else { return }
        handleSignIn()
    }

    /// Opens another of the user's workspaces, or the personal one, in place
    /// of the one open, as if another account signed in on this device.
    /// Nothing either workspace keeps here is removed.
    func switchWorkspace(to workspace: ChatWorkspace?) async {
        guard let userId = currentUserId, !isAccountTeardownInProgress, !isSwitchingWorkspace,
              workspace?.orgId != self.workspace?.orgId else { return }
        if let workspace, !workspace.active || !ChatWorkspace.isOrganizationId(workspace.orgId) { return }
        isSwitchingWorkspace = true
        endWorkspaceActivity()
        passkeySetupFailure = nil
        showCloudSyncOnboarding = false
        showWorkspaceChoice = false
        shouldShowKeyImport = false
        showRateLimitPaywall = false
        readyForAccountActionsUserId = nil
        // What the workspace left was doing for its key ends before another
        // workspace's key is bound.
        let signIn = signInTask
        signIn?.cancel()
        signInTask = nil
        activeSignInToken = nil
        accountOperationFence.invalidate()
        let registration = heldKeyRegistrationTask
        registration?.cancel()
        heldKeyRegistrationTask = nil
        await passkeyManager.suspendForWorkspaceSwitch()
        await accountOperationTracker.closeAndWait()
        await signIn?.value
        await registration?.value
        // An account signing out meanwhile keeps its operations closed.
        guard currentUserId == userId, !isAccountTeardownInProgress else {
            finishSwitchingWorkspace()
            return
        }
        accountOperationTracker.reopen()
        ChatWorkspaceStore.select(workspace, userId: userId)
        activeStorageTab = .cloud
        isViewingProjectChat = false
        await openSession()
        finishSwitchingWorkspace()
        guard currentUserId == userId, !isAccountTeardownInProgress else { return }
        handleSignIn()
    }

    /// The switch ends, and a seat refused while it ran leaves the
    /// workspace it was refused for, if that one is open now.
    private func finishSwitchingWorkspace() {
        isSwitchingWorkspace = false
        guard let organization = pendingSeatLoss else { return }
        pendingSeatLoss = nil
        leaveWorkspaceWithoutSeat(organization)
    }

    /// The open workspace's seat is no longer active: the user is told, and
    /// the personal workspace opens in its place. What the workspace keeps
    /// stays, for when the seat returns. A seat refused while the workspace
    /// changes is acted on once the change ends.
    func leaveWorkspaceWithoutSeat(_ organization: String?) {
        guard !isSwitchingWorkspace else {
            pendingSeatLoss = organization
            return
        }
        guard let workspace, workspace.orgId == organization else { return }
        actionFailure = ChatActionFailure(
            title: "Workspace Unavailable",
            message: "Your seat in \(workspace.name) is no longer active, so your personal workspace is open. \(workspace.name)'s chats are kept and return if your seat does."
        )
        Task {
            // Another workspace opened meanwhile is not the one refused.
            if self.workspace?.orgId == organization { await switchWorkspace(to: nil) }
            await refreshWorkspaces()
        }
    }
}
