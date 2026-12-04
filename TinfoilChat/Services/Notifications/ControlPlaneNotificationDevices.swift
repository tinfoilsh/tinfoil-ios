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
        guard await ClerkIdentity.userId() == userId, let identity = try await ClerkIdentity.token(refresh: false) else {
            throw DevicesError.notSignedIn
        }
        var request = URLRequest(url: Constants.ReplyNotifications.devicesURL, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(identity)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["token": token])
        let (_, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        guard let status, (200..<300).contains(status) else { throw DevicesError.refused(status: status) }
    }
}
