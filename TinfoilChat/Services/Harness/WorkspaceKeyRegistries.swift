import Foundation

/// Reads the key registry of any of the user's workspaces, open on this
/// device or not, each with a request of its own that carries the
/// workspace's chat access, over one channel to the harness. Each read is
/// remembered, as reading the open workspace's registry is.
@MainActor
final class WorkspaceKeyRegistries {
    private let userId: String
    private let controlPlane: URLSessionControlPlane
    private let transport: SealedTransport

    init(userId: String) throws {
        self.userId = userId
        controlPlane = try URLSessionControlPlane()
        transport = try SealedTransport()
    }

    /// The registry of `workspace`, nil for the personal one.
    func current(workspace: String?) async throws -> KeyState {
        let owner = ChatWorkspaceStore.scoped(userId, workspace: workspace)
        let chatAccess = ChatAccessCache(
            controlPlane: controlPlane,
            workspace: workspace,
            gateStore: workspace == nil ? nil : KeychainWorkspaceTokenStore(owner: owner),
            onRateLimit: { _ in }
        )
        let credentials = HarnessCredentialProvider(
            identity: { [userId] refresh in
                let token = try await ClerkIdentity.token(refresh: refresh)
                guard await ClerkIdentity.userId() == userId else { throw CancellationError() }
                guard let token else { throw HarnessError.unauthenticated }
                return token
            },
            chatAccess: chatAccess,
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        let client = HarnessClient(credentials: credentials, transport: transport, workspace: workspace)
        defer { Task { await client.dispose() } }
        let state = KeyState(try await client.post(.keysCurrent, EmptyBody()) as Components.Schemas.KeyCurrent)
        try Task.checkCancellation()
        KnownPasskeys.remember(state, owner: owner)
        return state
    }
}
