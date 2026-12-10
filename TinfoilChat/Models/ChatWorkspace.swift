import Foundation

/// An organization's Tinfoil Chat workspace, where the user was given a
/// seat, as the control plane lists it. The user's personal workspace is
/// none. Each workspace is an account of its own on this device: its chats,
/// settings and content key are kept apart from every other workspace's.
struct ChatWorkspace: Codable, Equatable, Hashable, Identifiable, Sendable {
    let orgId: String
    let name: String
    let slug: String?
    /// The seat grants access now. A workspace whose seat lapsed is listed,
    /// but cannot be opened.
    let active: Bool

    var id: String { orgId }

    private enum CodingKeys: String, CodingKey {
        case orgId = "org_id"
        case name, slug, active
    }

    /// Whether an id is one a workspace can be named by, as the chat service
    /// checks it. Only such an id names a workspace's data on this device.
    static func isOrganizationId(_ id: String) -> Bool {
        guard id.hasPrefix(Constants.Workspaces.organizationIdPrefix) else { return false }
        let name = id.dropFirst(Constants.Workspaces.organizationIdPrefix.count)
        return (1...Constants.Workspaces.organizationIdMaxCharacters).contains(name.count)
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

/// The workspaces the control plane lists for the signed-in user, by name.
enum ChatWorkspaceList {
    private struct Listed: Decodable {
        let workspaces: [ChatWorkspace]
    }

    static func fetch(from controlPlane: ControlPlaneTransport, identity: String) async throws -> [ChatWorkspace] {
        let answer = try await controlPlane.get(Constants.API.Workspaces.path, identity: identity)
        guard (200..<300).contains(answer.status) else {
            throw HarnessError(code: HarnessErrorCode.upstreamRefused, message: "Your workspaces could not be listed.", action: .retry, status: answer.status)
        }
        guard let listed = try? JSONDecoder().decode(Listed.self, from: answer.body) else {
            throw HarnessError.invalidResponse
        }
        return listed.workspaces.filter { ChatWorkspace.isOrganizationId($0.orgId) }
    }
}

/// What this device keeps of the user's workspaces: the one last open, and
/// every one opened here, whose data signing out removes. The personal
/// workspace keeps its data under the names it always had; an
/// organization's workspace keeps its own under those names joined to the
/// organization's id.
enum ChatWorkspaceStore {
    /// A name the personal workspace keeps its data under, as the given
    /// organization's workspace names the same data, or as it is for the
    /// personal workspace.
    static func scoped(_ name: String, workspace: String?) -> String {
        guard let workspace else { return name }
        // An id no organization's id can be never names a path, nor the data
        // of a workspace an organization's id names.
        let safe = ChatWorkspace.isOrganizationId(workspace)
            ? workspace
            : workspace.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return name + Constants.Workspaces.storageSeparator + safe
    }

    /// The workspace the user last opened on this device, or nil for the
    /// personal one.
    static func selected(userId: String, defaults: UserDefaults = .standard) -> ChatWorkspace? {
        guard let data = defaults.data(forKey: Constants.StorageKeys.Workspace.selectedPrefix + userId),
              let workspace = try? JSONDecoder().decode(ChatWorkspace.self, from: data),
              ChatWorkspace.isOrganizationId(workspace.orgId) else { return nil }
        return workspace
    }

    static func select(_ workspace: ChatWorkspace?, userId: String, defaults: UserDefaults = .standard) {
        let key = Constants.StorageKeys.Workspace.selectedPrefix + userId
        defaults.set(true, forKey: Constants.StorageKeys.Workspace.chosenPrefix + userId)
        guard let workspace, let data = try? JSONEncoder().encode(workspace) else {
            defaults.removeObject(forKey: key)
            return
        }
        remember(workspace.orgId, userId: userId, defaults: defaults)
        defaults.set(data, forKey: key)
    }

    /// Whether the user chose a workspace on this device, as by opening one,
    /// since signing in.
    static func hasChosen(userId: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: Constants.StorageKeys.Workspace.chosenPrefix + userId)
            || selected(userId: userId, defaults: defaults) != nil
    }

    /// The organizations whose workspace the user opened on this device.
    static func opened(userId: String, defaults: UserDefaults = .standard) -> [String] {
        (defaults.stringArray(forKey: Constants.StorageKeys.Workspace.openedPrefix + userId) ?? [])
            .filter(ChatWorkspace.isOrganizationId)
    }

    /// Records a workspace before it keeps anything on this device, so
    /// signing out finds its data.
    static func remember(_ orgId: String, userId: String, defaults: UserDefaults = .standard) {
        guard ChatWorkspace.isOrganizationId(orgId) else { return }
        var orgIds = opened(userId: userId, defaults: defaults)
        guard !orgIds.contains(orgId) else { return }
        orgIds.append(orgId)
        defaults.set(orgIds, forKey: Constants.StorageKeys.Workspace.openedPrefix + userId)
    }

    /// Forgets the user's workspaces, but for those whose data could not
    /// all be removed, which a later sign-out removes.
    static func forget(userId: String, keeping unwiped: [String] = [], defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: Constants.StorageKeys.Workspace.selectedPrefix + userId)
        defaults.removeObject(forKey: Constants.StorageKeys.Workspace.chosenPrefix + userId)
        if unwiped.isEmpty {
            defaults.removeObject(forKey: Constants.StorageKeys.Workspace.openedPrefix + userId)
        } else {
            defaults.set(unwiped, forKey: Constants.StorageKeys.Workspace.openedPrefix + userId)
        }
    }
}
