import FirebaseCore
import FirebaseMessaging
import OSLog
import UIKit
import UserNotifications

/// Push notifications through Firebase Cloud Messaging. Firebase is
/// configured, and the device registered with APNs, only once the user asks
/// to be notified or a token this device held is to be deleted: configuring
/// Firebase starts its messaging, which watches whether Google can be
/// reached, so nothing of it runs for a user who never asked.
@MainActor
final class FirebasePush: PushRegistration {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Notifications")

    static let shared = FirebasePush()

    /// Whether Firebase holds a registration token of this device.
    private enum TokenState: String {
        case none
        case held
        /// The token is to be deleted, which has not succeeded yet.
        case revoking
    }

    private let defaults: UserDefaults
    /// The requests waiting for APNs to answer a registration.
    private var apnsWaiters: [CheckedContinuation<Void, Error>] = []
    /// The latest of Firebase's token operations, which run one after
    /// another so a deletion never overlaps a fetch.
    private var operations: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var tokenState: TokenState {
        get { defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState).flatMap(TokenState.init) ?? .none }
        set { defaults.set(newValue.rawValue, forKey: Constants.StorageKeys.ReplyNotifications.tokenState) }
    }

    func permissionDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    func permissionGranted() async -> Bool {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied, .notDetermined: return false
        @unknown default: return false
        }
    }

    func requestPermission() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func token() async throws -> String {
        // Recorded at once, so an account that signs out before the fetch
        // runs has the token it issues deleted.
        if tokenState == .none { tokenState = .held }
        return try await serially { [self] in
            // A token an account that signed out left is deleted before
            // another is issued.
            if tokenState == .revoking { try await deleteToken() }
            configure()
            tokenState = .held
            try await registerWithAPNs()
            return try await Messaging.messaging().token()
        }
    }

    func revoke() {
        guard tokenState != .none else { return }
        tokenState = .revoking
        startDeletion()
    }

    /// Deletes the token an earlier launch failed to.
    func resumeRevocation() {
        guard tokenState == .revoking else { return }
        startDeletion()
    }

    /// APNs answered a registration, which Firebase was given the device's
    /// token of.
    func apnsRegistered() {
        resumeAPNsWaiters(with: nil)
    }

    func apnsRegistrationFailed(_ error: Error) {
        Self.logger.error("Failed to register for remote notifications: \(error, privacy: .public)")
        resumeAPNsWaiters(with: error)
    }

    private func configure() {
        guard FirebaseApp.app() == nil else { return }
        FirebaseApp.configure()
    }

    private func startDeletion() {
        Task { [self] in
            do {
                try await serially { [self] in try await deleteToken() }
            } catch {
                Self.logger.error("Failed to delete the FCM registration token: \(error, privacy: .public)")
            }
        }
    }

    /// Deletes the token whatever this device last recorded of it, as a fetch
    /// may have issued one since the deletion was asked for.
    private func deleteToken() async throws {
        configure()
        try await Messaging.messaging().deleteToken()
        tokenState = .none
    }

    private func registerWithAPNs() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            apnsWaiters.append(continuation)
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    private func resumeAPNsWaiters(with error: Error?) {
        let waiters = apnsWaiters
        apnsWaiters = []
        for waiter in waiters {
            if let error { waiter.resume(throwing: error) } else { waiter.resume() }
        }
    }

    private func serially<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = operations
        let task = Task { @MainActor in
            await previous?.value
            return try await operation()
        }
        operations = Task { _ = try? await task.value }
        return try await task.value
    }
}
