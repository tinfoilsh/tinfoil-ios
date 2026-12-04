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

    private static let session = URLSession.ephemeralRefusingRedirects(timeout: Constants.ReplyNotifications.requestTimeoutSeconds)

    func register(token: String, userId: String) async throws {
        try await send("POST", token: token, userId: userId, timeout: Constants.ReplyNotifications.requestTimeoutSeconds)
    }

    func unregister(token: String, userId: String) async throws {
        try await send("DELETE", token: token, userId: userId, timeout: Constants.ReplyNotifications.unregisterTimeoutSeconds)
    }

    private func send(_ method: String, token: String, userId: String, timeout: TimeInterval) async throws {
        let identity = try await Self.identity(of: userId)
        var request = URLRequest(url: Constants.ReplyNotifications.devicesURL, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(identity)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["token": token])
        let (_, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        guard let status, (200..<300).contains(status) else { throw DevicesError.refused(status: status) }
    }

    /// The token of the account's Clerk session, read from the session the
    /// account still holds once it is read, so a request never goes under
    /// another account's.
    @MainActor
    private static func identity(of userId: String) async throws -> String {
        guard Clerk.shared.user?.id == userId, let session = Clerk.shared.session else { throw DevicesError.notSignedIn }
        let token = (try? await session.getToken()) ?? session.lastActiveToken?.jwt
        guard let token, !token.isEmpty, Clerk.shared.user?.id == userId, Clerk.shared.session?.id == session.id else {
            throw DevicesError.notSignedIn
        }
        return token
    }
}
