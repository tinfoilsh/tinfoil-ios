import FirebaseCore
import FirebaseInstallations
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
final class FirebasePush: NSObject, PushRegistration, MessagingDelegate {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Notifications")

    static let shared = FirebasePush()

    private enum RegistrationError: Error {
        case missingInstallationID
    }

    /// Whether Firebase holds a registration of this device.
    private enum TokenState: String {
        case none
        case held
        /// The registration is to be removed, which has not succeeded yet.
        case revoking
    }

    struct Actions {
        let configure: @MainActor (MessagingDelegate) -> Void
        let registerAPNs: @MainActor () -> Void
        let registerFCM: @MainActor () async throws -> Void
        let unregisterFCM: @MainActor () async throws -> Void
        let deleteInstallation: @MainActor () async throws -> Void

        static let live = Actions(
            configure: { delegate in
                if FirebaseApp.app() == nil {
                    FirebaseApp.configure()
                }
                Messaging.messaging().delegate = delegate
            },
            registerAPNs: {
                UIApplication.shared.registerForRemoteNotifications()
            },
            registerFCM: {
                try await Messaging.messaging().register()
            },
            unregisterFCM: {
                try await Messaging.messaging().unregister()
            },
            deleteInstallation: {
                try await Installations.installations().delete()
            }
        )
    }

    private let defaults: UserDefaults
    private let actions: Actions
    /// The requests waiting for APNs to answer a registration.
    private var apnsWaiters: [CheckedContinuation<Void, Error>] = []
    /// The registration waiting for MessagingDelegate to deliver the FID.
    private var registrationWaiter: CheckedContinuation<String, Error>?
    private var registrationResult: Result<String, Error>?
    /// The latest of Firebase's registration operations, which run one after
    /// another so an unregistration never overlaps a registration.
    private var operations: Task<Void, Never>?
    private var revocationEpoch: UInt64 = 0

    init(defaults: UserDefaults = .standard, actions: Actions = .live) {
        self.defaults = defaults
        self.actions = actions
        super.init()
    }

    private var tokenState: TokenState {
        get { defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState).flatMap(TokenState.init) ?? .none }
        set { defaults.set(newValue.rawValue, forKey: Constants.StorageKeys.ReplyNotifications.tokenState) }
    }

    func permissionDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    func requestPermission() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func token() async throws -> String {
        // Recorded at once, so an account that signs out before registration
        // runs has the registration it creates removed.
        if tokenState == .none { tokenState = .held }
        let epoch = revocationEpoch
        return try await serially { [self] in
            guard epoch == revocationEpoch else { throw CancellationError() }
            // A registration an account that signed out left is removed before
            // another is created.
            if tokenState == .revoking { try await deleteToken() }
            guard epoch == revocationEpoch else { throw CancellationError() }
            configure()
            tokenState = .held
            try await registerWithAPNs()
            guard epoch == revocationEpoch else { throw CancellationError() }
            let installationID = try await registerInstallationID()
            guard epoch == revocationEpoch else { throw CancellationError() }
            return installationID
        }
    }

    func revoke() {
        guard tokenState != .none else { return }
        revocationEpoch &+= 1
        tokenState = .revoking
        resumeAPNsWaiters(with: CancellationError())
        startDeletion()
    }

    /// Deletes the registration an earlier launch failed to.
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

    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistration installationId: String?) {
        let deliver: @MainActor () -> Void = { [weak self] in
            self?.receiveRegistration(installationId)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(deliver)
        } else {
            Task { @MainActor in deliver() }
        }
    }

    func receiveRegistration(_ installationId: String?) {
        let result: Result<String, Error> = if let installationId, !installationId.isEmpty {
            .success(installationId)
        } else {
            .failure(RegistrationError.missingInstallationID)
        }
        registrationResult = result
        if let waiter = registrationWaiter {
            registrationWaiter = nil
            waiter.resume(with: result)
        }
    }

    private func configure() {
        actions.configure(self)
    }

    private func registerInstallationID() async throws -> String {
        registrationResult = nil
        try await actions.registerFCM()
        if let result = registrationResult {
            return try result.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            if let result = registrationResult {
                continuation.resume(with: result)
            } else {
                registrationWaiter = continuation
            }
        }
    }

    private func startDeletion() {
        let previous = operations
        operations = Task { @MainActor [self] in
            await previous?.value
            guard tokenState == .revoking else { return }
            do {
                try await deleteToken()
            } catch {
                Self.logger.error("Failed to unregister from FCM: \(error, privacy: .public)")
            }
        }
    }

    /// Unregisters the installation whatever this device last recorded of it,
    /// as a registration may have completed since the removal was asked for.
    private func deleteToken() async throws {
        configure()
        try await actions.unregisterFCM()
        try await actions.deleteInstallation()
        tokenState = .none
    }

    private func registerWithAPNs() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            apnsWaiters.append(continuation)
            actions.registerAPNs()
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
