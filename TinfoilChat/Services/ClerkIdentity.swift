import ClerkKit
import Foundation

enum ChatCreditsPreference {
    private typealias Credits = Constants.RateLimit.Credits

    static func key(workspace: String?) -> String {
        Credits.choicePrefix + (workspace ?? Credits.personalWorkspace)
    }

    static func patch(metadata: JSON?, workspace: String?, enabled: Bool) -> JSON {
        var fields: [String: JSON] = [key(workspace: workspace): .bool(enabled)]
        if case let .object(current) = metadata {
            fields[Credits.legacyWorkspaces] = correctedAllowlist(current.merging(fields) { _, new in new })
        }
        return .object(fields)
    }

    private static func correctedAllowlist(_ fields: [String: JSON]) -> JSON? {
        guard case let .array(list) = fields[Credits.legacyWorkspaces] else { return nil }
        var payers = list
        for (name, value) in fields where name.hasPrefix(Credits.choicePrefix) {
            let payer = JSON.string(String(name.dropFirst(Credits.choicePrefix.count)))
            if value == .bool(true) {
                if !payers.contains(payer) { payers.append(payer) }
            } else {
                payers.removeAll { $0 == payer }
            }
        }
        return list == payers ? nil : .array(payers)
    }

    enum SyncError: Error { case conflictingChanges }

    // Clerk merges flags independently but replaces arrays. Repair only the
    // legacy list when the response includes a concurrent workspace edit.
    @MainActor
    static func save(metadata: JSON?, workspace: String?, enabled: Bool, update: (JSON) async throws -> JSON?) async throws {
        var request = patch(metadata: metadata, workspace: workspace, enabled: enabled)
        for _ in 0...Credits.maximumLegacyRepairs {
            guard case let .object(saved) = try await update(request),
                  saved[key(workspace: workspace)] == .bool(enabled) else { throw SyncError.conflictingChanges }
            guard let list = correctedAllowlist(saved) else { return }
            request = .object([Credits.legacyWorkspaces: list])
        }
        throw SyncError.conflictingChanges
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
