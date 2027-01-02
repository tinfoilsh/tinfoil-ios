import Foundation
import OSLog

/// What came of asking to be notified of a reply.
enum ReplyNotificationOutcome: Equatable, Sendable {
    /// The account will be notified once the reply's run ends.
    case confirmed
    /// The reply's run is ending or over as the chat service was asked, so
    /// its reply is about to show and needs no notification.
    case unneeded
    /// The request may have reached the chat service before its answer was lost.
    case unconfirmed
    case failed
}

/// This device's channel for push notifications.
@MainActor
protocol PushRegistration: AnyObject {
    /// Whether the user turned this app's notifications off.
    func permissionDenied() async -> Bool
    /// Asks the user to let the app show notifications. Returns whether they
    /// do.
    func requestPermission() async throws -> Bool
    /// This device's registration token for push notifications.
    func token() async throws -> String
    /// Ends this device's registration, whichever account made it, so no
    /// registration an account left with the control plane delivers here.
    func revoke()
}

/// The devices the control plane notifies for an account, which each
/// request makes under the account's own session.
protocol NotificationDevices: Sendable {
    func register(token: String, userId: String, replacing previousToken: String?) async throws
    func unregister(token: String, userId: String) async throws
}

/// Notifies the user once a reply is ready: registers this device with the
/// control plane, and asks the chat service to have this device alone
/// notified once the reply's run ends, under a tag only this device can tell
/// the chat of.
@MainActor
final class ReplyNotifications: ObservableObject {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Notifications")

    static let shared = ReplyNotifications(push: FirebasePush.shared, devices: ControlPlaneNotificationDevices(), tags: .shared)

    /// The device registration this device made with the control plane last,
    /// which the account removes as it signs out.
    private struct RegisteredDevice: Codable {
        let userId: String
        let token: String
    }

    /// The user turned the app's notifications off, so none is offered.
    @Published private(set) var permissionDenied = false

    let tags: ReplyTagStore
    private let push: PushRegistration
    private let devices: NotificationDevices
    private let defaults: UserDefaults

    init(push: PushRegistration, devices: NotificationDevices, tags: ReplyTagStore, defaults: UserDefaults = .standard) {
        self.push = push
        self.devices = devices
        self.tags = tags
        self.defaults = defaults
    }

    private var registeredDevice: RegisteredDevice? {
        get {
            defaults.data(forKey: Constants.StorageKeys.ReplyNotifications.registeredDevice)
                .flatMap { try? JSONDecoder().decode(RegisteredDevice.self, from: $0) }
        }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                defaults.removeObject(forKey: Constants.StorageKeys.ReplyNotifications.registeredDevice)
                return
            }
            defaults.set(data, forKey: Constants.StorageKeys.ReplyNotifications.registeredDevice)
        }
    }

    func refreshPermission() async {
        permissionDenied = await push.permissionDenied()
    }

    /// Asks the user to let the app show notifications, as they turn on
    /// always being notified.
    func requestPermission() async {
        do {
            _ = try await push.requestPermission()
        } catch {
            Self.logger.error("Failed to ask for notification permission: \(error, privacy: .private)")
        }
        await refreshPermission()
    }

    /// Has the account notified once a reply's run ends: asks the user to
    /// let the app show notifications, which prompts only a user who has not
    /// answered yet, registers this device with the control plane, keeps
    /// which chat the notification's tag stands for, and asks the chat
    /// service to notify this device alone under the tag. Nothing is kept,
    /// and nothing is reported as set up, once the account is no longer the
    /// one that asked.
    func notifyWhenReplyReady(
        _ target: ReplyTarget,
        isCurrent: @escaping () -> Bool,
        notify: (_ tag: String, _ device: String) async throws -> Bool
    ) async -> ReplyNotificationOutcome {
        var tag: String?
        do {
            let granted = try await push.requestPermission()
            await refreshPermission()
            guard granted else { return .failed }
            try Self.ensure(isCurrent)
            let token = try await push.token()
            try Self.ensure(isCurrent)
            let previousToken = registeredDevice?.userId == target.userId && registeredDevice?.token != token
                ? registeredDevice?.token
                : nil
            try await devices.register(token: token, userId: target.userId, replacing: previousToken)
            // An account that signed out meanwhile has no device to remove
            // later: its token is deleted as it signs out.
            try Self.ensure(isCurrent)
            registeredDevice = RegisteredDevice(userId: target.userId, token: token)
            let replyTag = ReplyTagStore.newTag()
            tag = replyTag
            tags.remember(target, tag: replyTag)
            let pending = try await notify(replyTag, token)
            try Self.ensure(isCurrent)
            guard pending else {
                tags.forget(replyTag)
                return .unneeded
            }
            return .confirmed
        } catch {
            if isCurrent() {
                Self.logger.error("Failed to set up a reply notification: \(error, privacy: .private)")
                if tag != nil, Self.answerIsUnknown(error) {
                    // A push may still arrive. Keep its route until the tag expires.
                    return .unconfirmed
                }
            }
            // No push will carry the tag, so its chat is not kept.
            if let tag { tags.forget(tag) }
            return .failed
        }
    }

    private static func answerIsUnknown(_ error: Error) -> Bool {
        guard let error = error as? HarnessError else { return error is CancellationError || error is URLError }
        return error.code == HarnessErrorCode.connection || error.code == HarnessErrorCode.invalidResponse
    }

    /// Removes this device from the account's devices with the control
    /// plane, before the account signs out and its session stops working.
    /// Best effort: revoking ends delivery to this device whatever the
    /// control plane still holds.
    func unregisterDevice(userId: String) async {
        guard let device = registeredDevice, device.userId == userId else { return }
        do {
            try await devices.unregister(token: device.token, userId: userId)
            registeredDevice = nil
        } catch {
            Self.logger.error("Failed to unregister this device for notifications: \(error, privacy: .private)")
        }
    }

    /// Ends this device's push registration and forgets every tag, as an
    /// account's data leaves the device. Its session may be gone, or another
    /// account's in its place, so this uses none.
    func revoke() {
        registeredDevice = nil
        tags.clear()
        push.revoke()
    }

    private static func ensure(_ isCurrent: () -> Bool) throws {
        guard isCurrent() else { throw CancellationError() }
    }
}
