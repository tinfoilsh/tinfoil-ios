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
        guard let session, let userId = currentUserId else { return }
        let workspace = workspace?.orgId
        let projectId = session.state.snapshot.thread?.projectId ?? session.open.projectId
        replyNotificationOffer.request { [weak self] run in
            let target = ReplyTarget(userId: userId, workspace: workspace, threadId: run.threadId, projectId: projectId)
            let isCurrent = { [weak self] in
                self?.session === session && !session.account.disposed && self?.currentUserId == userId
            }
            return await ReplyNotifications.shared.notifyWhenReplyReady(target, isCurrent: isCurrent) { tag in
                try await session.notifyWhenDone(run, tag: tag)
            }
        }
    }
}
