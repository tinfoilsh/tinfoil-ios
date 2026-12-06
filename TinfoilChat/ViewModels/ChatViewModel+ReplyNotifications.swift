import Foundation

extension ChatViewModel {
    // MARK: - Reply notifications

    /// The run streaming the open stored chat's reply, which the user can be
    /// notified of the end of.
    var notifiableRun: NotifiableRun? {
        session?.notifiableRun
    }

    /// Has the user notified once the reply offered is ready, for the account
    /// and workspace that asked. The notification's tag stands for the chat
    /// on this device alone.
    func requestReplyNotification() {
        guard let setUp = replyNotificationSetUp(askingPermission: true) else { return }
        replyNotificationOffer.request(setUp)
    }

    /// Keeps whether the account always asks to be notified. Turning it on
    /// asks the user to let the app show notifications.
    func setAlwaysNotifyEnabled(_ enabled: Bool) {
        ProfileManager.shared.setAlwaysNotifyEnabled(enabled)
        if enabled { Task { await ReplyNotifications.shared.requestPermission() } }
    }

    /// Sets up the notification of a run of the open chat without asking,
    /// for an account that always asks to be notified, while the app may
    /// show notifications.
    var automaticReplyNotificationSetUp: ReplyNotificationOffer.SetUp? {
        replyNotificationSetUp(askingPermission: false)
    }

    /// The work that has this device notified once a run of the open chat
    /// ends, for the account and workspace open now.
    private func replyNotificationSetUp(askingPermission: Bool) -> ReplyNotificationOffer.SetUp? {
        guard let session, let userId = currentUserId else { return nil }
        let workspace = workspace?.orgId
        let projectId = session.state.snapshot.thread?.projectId ?? session.open.projectId
        return { [weak self] run in
            let target = ReplyTarget(userId: userId, workspace: workspace, threadId: run.threadId, projectId: projectId)
            let isCurrent = { [weak self] in
                self?.session === session && !session.account.disposed && self?.currentUserId == userId
            }
            return await ReplyNotifications.shared.notifyWhenReplyReady(target, askingPermission: askingPermission, isCurrent: isCurrent) { tag, device in
                try await session.notifyWhenDone(run, tag: tag, device: device)
            }
        }
    }

    /// Opens the chat a reply notification was tapped for. A chat in another
    /// of the account's workspaces opens once that workspace has, as the
    /// action is asked again then. A tag this device does not know, or one
    /// that names another account's chat, opens nothing but the app.
    func openReplyChat(tag: String, afterSwitchingWorkspace switched: Bool) {
        let target = ReplyNotifications.shared.tags.target(of: tag)
        switch ReplyNotificationRoute(target, userId: currentUserId, workspace: workspace?.orgId) {
        case .openAppOnly:
            return
        case .openChat(let threadId, let projectId):
            // A chat already open is not read again, and keeps the draft its
            // composer holds; it still shows in its project's context.
            let alreadyOpen = session?.open.id == threadId
            openSummaryChat(id: threadId, projectId: projectId, isLocalOnly: false)
            requestNavigation(to: .chat, keepingDraft: alreadyOpen)
        case .switchWorkspace(let organization):
            let destination = organization.flatMap { id in workspaces.first { $0.orgId == id && $0.active } }
            guard !switched, organization == nil || destination != nil else { return }
            Task {
                await switchWorkspace(to: destination)
                AppIntentCoordinator.shared.enqueue(.openReplyChat(tag: tag, switchedWorkspace: true))
            }
        }
    }
}
