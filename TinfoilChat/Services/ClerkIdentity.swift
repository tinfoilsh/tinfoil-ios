import ClerkKit
import Foundation

enum ChatCreditsPreference {
    private typealias Credits = Constants.RateLimit.Credits

    static func key(workspace: String?) -> String {
        Credits.choicePrefix + (workspace ?? Credits.personalWorkspace)
    }

    static func patch(metadata: JSON?, workspace: String?, enabled: Bool) -> JSON {
        var fields: [String: JSON] = [key(workspace: workspace): .bool(enabled)]
        let payer = JSON.string(workspace ?? Credits.personalWorkspace)
        if !enabled, case let .array(legacy) = metadata?[Credits.legacyWorkspaces], legacy.contains(payer) {
            fields[Credits.legacyWorkspaces] = .array(legacy.filter { $0 != payer })
        }
        return .object(fields)
    }

    static func enabled(metadata: JSON?, workspace: String?) -> Bool {
        guard let metadata else { return true }
        guard case let .object(fields) = metadata else { return false }
        if let choice = fields[key(workspace: workspace)] { return choice == .bool(true) }
        // A workspace missing from a saved allowlist may have been explicitly disabled.
        guard let legacy = fields[Credits.legacyWorkspaces] else { return true }
        guard case let .array(workspaces) = legacy else { return false }
        return workspaces.contains(.string(workspace ?? Credits.personalWorkspace))
    }
}

/// The signed-in account's identity, as its Clerk session token.
enum ClerkIdentity {
    /// The signed-in user's id, or nil when signed out.
    static func userId() async -> String? {
        await Clerk.shared.user?.id
    }

    /// The session's token, or nil when signed out. Refreshing asks Clerk
    /// for a new token rather than its cached one. A failure to reach Clerk
    /// falls back to the token last issued, and is thrown when there is
    /// none, so an outage is retried rather than taken for a revoked
    /// session.
    static func token(refresh: Bool) async throws -> String? {
        guard await !Clerk.shared.publishableKey.isEmpty else { return nil }
        if await !Clerk.shared.isLoaded {
            try await Clerk.shared.refreshClient()
        }
        // No session is the only condition that means "signed out".
        guard let session = await Clerk.shared.session else { return nil }
        if refresh {
            return try await session.getToken(.init(skipCache: true))
        }
        do {
            return try await session.getToken() ?? session.lastActiveToken?.jwt
        } catch {
            guard let last = session.lastActiveToken?.jwt else { throw error }
            return last
        }
    }
}
