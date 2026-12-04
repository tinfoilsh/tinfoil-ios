import Foundation

/// The chat a reply notification opens.
struct ReplyTarget: Codable, Equatable, Sendable {
    /// The account whose chat it is.
    let userId: String
    /// The organization whose workspace holds the chat, or nil for the
    /// personal one.
    let workspace: String?
    let threadId: String
    let projectId: String?
}

/// The chat each reply notification opens, kept on this device under the tag
/// its push carries, so the tag is all of the chat that leaves the device.
final class ReplyTagStore: @unchecked Sendable {
    static let shared = ReplyTagStore()

    private struct Kept: Codable {
        let target: ReplyTarget
        let expiresAt: Date
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date

    init(defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
    }

    /// A tag for a new notification, which says nothing of its chat.
    static func newTag() -> String {
        UUID().uuidString.lowercased()
    }

    /// Records the chat a tag's notification opens, and drops the tags that
    /// expired.
    func remember(_ target: ReplyTarget, tag: String) {
        lock.withLock {
            let at = now()
            var kept = all().filter { $0.value.expiresAt > at }
            kept[tag] = Kept(target: target, expiresAt: at.addingTimeInterval(Constants.ReplyNotifications.tagRetentionSeconds))
            save(kept)
        }
    }

    /// The chat a tag's notification opens, until the tag expires.
    func target(of tag: String) -> ReplyTarget? {
        lock.withLock {
            guard let kept = all()[tag], kept.expiresAt > now() else { return nil }
            return kept.target
        }
    }

    /// No push will carry the tag, so its chat is not kept.
    func forget(_ tag: String) {
        lock.withLock {
            var kept = all()
            guard kept.removeValue(forKey: tag) != nil else { return }
            save(kept)
        }
    }

    /// Forgets every tag, as when the account they belong to leaves the
    /// device.
    func clear() {
        lock.withLock { defaults.removeObject(forKey: Constants.StorageKeys.ReplyNotifications.tags) }
    }

    private func all() -> [String: Kept] {
        guard let data = defaults.data(forKey: Constants.StorageKeys.ReplyNotifications.tags) else { return [:] }
        return (try? JSONDecoder().decode([String: Kept].self, from: data)) ?? [:]
    }

    private func save(_ kept: [String: Kept]) {
        guard !kept.isEmpty, let data = try? JSONEncoder().encode(kept) else {
            defaults.removeObject(forKey: Constants.StorageKeys.ReplyNotifications.tags)
            return
        }
        defaults.set(data, forKey: Constants.StorageKeys.ReplyNotifications.tags)
    }
}

/// Where tapping a reply notification takes the user.
enum ReplyNotificationRoute: Equatable {
    case openChat(threadId: String, projectId: String?)
    /// The workspace holding the chat opens first: an organization's, or the
    /// personal one for nil.
    case switchWorkspace(String?)
    /// The app opens as it was: the tag is unknown or expired, or names
    /// another account's chat.
    case openAppOnly

    /// Where a notification for the target takes the account signed in, in
    /// the workspace open.
    init(_ target: ReplyTarget?, userId: String?, workspace: String?) {
        guard let target, let userId, target.userId == userId else {
            self = .openAppOnly
            return
        }
        guard target.workspace == workspace else {
            self = .switchWorkspace(target.workspace)
            return
        }
        self = .openChat(threadId: target.threadId, projectId: target.projectId)
    }
}
