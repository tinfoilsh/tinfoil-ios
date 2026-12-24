import ClerkKit
import Foundation

/// The devices the control plane notifies for the signed-in account, which
/// each request names under the account's Clerk session.
struct ControlPlaneNotificationDevices: NotificationDevices {
    enum DevicesError: Error {
        /// The account the request is for is not the one signed in.
        case notSignedIn
        case refused(status: Int?)
    }

    private static let defaultSession = URLSession.ephemeralRefusingRedirects(timeout: Constants.ReplyNotifications.requestTimeoutSeconds)

    private let session: URLSession
    private let identityProvider: @MainActor @Sendable (String) async throws -> String

    init(
        session: URLSession = Self.defaultSession,
        identityProvider: @escaping @MainActor @Sendable (String) async throws -> String = Self.identity(of:)
    ) {
        self.session = session
        self.identityProvider = identityProvider
    }

    func register(token: String, userId: String, replacing previousToken: String?) async throws {
        var payload = [
            Constants.ReplyNotifications.tokenField: token,
            Constants.ReplyNotifications.kindField: Constants.ReplyNotifications.fidKind,
        ]
        if let previousToken, !previousToken.isEmpty, previousToken != token {
            payload[Constants.ReplyNotifications.replacesTokenField] = previousToken
        }
        try await send("POST", payload: payload, userId: userId, timeout: Constants.ReplyNotifications.requestTimeoutSeconds)
    }

    func unregister(token: String, userId: String) async throws {
        let payload = [Constants.ReplyNotifications.tokenField: token]
        try await send("DELETE", payload: payload, userId: userId, timeout: Constants.ReplyNotifications.unregisterTimeoutSeconds)
    }

    private func send(_ method: String, payload: [String: String], userId: String, timeout: TimeInterval) async throws {
        let identity = try await identityProvider(userId)
        var request = URLRequest(url: Constants.ReplyNotifications.devicesURL, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(identity)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        let (_, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        guard let status, (200..<300).contains(status) else { throw DevicesError.refused(status: status) }
    }

    /// The token of the account's Clerk session, read from the session the
    /// account still holds once it is read, so a request never goes under
    /// another account's.
    @MainActor
    private static func identity(of userId: String) async throws -> String {
        guard Clerk.shared.user?.id == userId, let session = Clerk.shared.session else { throw DevicesError.notSignedIn }
        let token: String?
        do {
            token = try await session.getToken() ?? session.lastActiveToken?.jwt
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard let last = session.lastActiveToken?.jwt else { throw error }
            token = last
        }
        guard let token, !token.isEmpty, Clerk.shared.user?.id == userId, Clerk.shared.session?.id == session.id else {
            throw DevicesError.notSignedIn
        }
        return token
    }
}
