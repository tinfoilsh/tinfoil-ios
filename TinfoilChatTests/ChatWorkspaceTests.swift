import Foundation
import Testing
@testable import TinfoilChat

/// A control plane that answers once and keeps what it was asked.
private actor RecordingControlPlane: ControlPlaneTransport {
    private(set) var paths: [String] = []
    private(set) var identities: [String?] = []
    private let answer: ControlPlaneAnswer

    init(status: Int, body: String) {
        answer = ControlPlaneAnswer(status: status, headers: [:], body: Data(body.utf8))
    }

    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        paths.append(path)
        identities.append(identity)
        return answer
    }
}

@Suite("Chat workspaces")
struct ChatWorkspaceTests {
    private let acme = ChatWorkspace(orgId: "org_acme", name: "Acme", slug: "acme", active: true)

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "ChatWorkspaceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    /// The personal workspace keeps the names its data always had, so
    /// nothing moves; an organization's keeps its own beside them.
    @Test func thePersonalWorkspaceKeepsItsNamesAndAnOrganizationsAreItsOwn() throws {
        let userId = "user-\(UUID().uuidString)"
        let owner = ChatWorkspaceStore.scoped(userId, workspace: "org_b")
        #expect(ChatWorkspaceStore.scoped(userId, workspace: nil) == userId)
        #expect(owner != userId)
        #expect(owner != ChatWorkspaceStore.scoped(userId, workspace: "org_c"))
        #expect(ChatWorkspaceStore.scoped(Constants.Harness.Profile.localProfileKey, workspace: nil) == Constants.Harness.Profile.localProfileKey)

        let personal = try DeviceThreadStore.directory(userId: userId)
        defer { try? FileManager.default.removeItem(at: personal) }
        let workspace = try DeviceThreadStore.directory(userId: owner)
        defer { try? FileManager.default.removeItem(at: workspace) }
        #expect(personal.lastPathComponent == userId)
        #expect(workspace != personal)
        #expect(workspace.deletingLastPathComponent() == personal.deletingLastPathComponent())
    }

    @Test func theWorkspaceLastOpenedIsRememberedForEachUser() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(ChatWorkspaceStore.selected(userId: "user_a", defaults: defaults) == nil)
        ChatWorkspaceStore.select(acme, userId: "user_a", defaults: defaults)
        #expect(ChatWorkspaceStore.selected(userId: "user_a", defaults: defaults) == acme)
        #expect(ChatWorkspaceStore.selected(userId: "user_b", defaults: defaults) == nil)

        ChatWorkspaceStore.select(nil, userId: "user_a", defaults: defaults)
        #expect(ChatWorkspaceStore.selected(userId: "user_a", defaults: defaults) == nil)
        // The workspace left keeps its data, which signing out finds.
        #expect(ChatWorkspaceStore.opened(userId: "user_a", defaults: defaults) == ["org_acme"])

        ChatWorkspaceStore.remember("org_beta", userId: "user_a", defaults: defaults)
        ChatWorkspaceStore.forget(userId: "user_a", keeping: ["org_beta"], defaults: defaults)
        #expect(ChatWorkspaceStore.opened(userId: "user_a", defaults: defaults) == ["org_beta"])
        ChatWorkspaceStore.forget(userId: "user_a", defaults: defaults)
        #expect(ChatWorkspaceStore.opened(userId: "user_a", defaults: defaults).isEmpty)
    }

    /// Choosing the personal workspace, which keeps no selection, counts as
    /// a choice as much as opening an organization's, until signing out.
    @Test func aWorkspaceChoiceIsRememberedForEachUserUntilSigningOut() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(!ChatWorkspaceStore.hasChosen(userId: "user_a", defaults: defaults))
        ChatWorkspaceStore.select(nil, userId: "user_a", defaults: defaults)
        #expect(ChatWorkspaceStore.hasChosen(userId: "user_a", defaults: defaults))
        #expect(!ChatWorkspaceStore.hasChosen(userId: "user_b", defaults: defaults))

        ChatWorkspaceStore.select(acme, userId: "user_b", defaults: defaults)
        #expect(ChatWorkspaceStore.hasChosen(userId: "user_b", defaults: defaults))

        ChatWorkspaceStore.forget(userId: "user_a", defaults: defaults)
        #expect(!ChatWorkspaceStore.hasChosen(userId: "user_a", defaults: defaults))
        #expect(ChatWorkspaceStore.hasChosen(userId: "user_b", defaults: defaults))
    }

    /// A reinstall, or a removal that failed, can leave a workspace's data
    /// this device has no record of opening: signing out finds and removes
    /// it too, with a workspace's local profile, kept under the workspace
    /// alone.
    @MainActor
    @Test func signingOutRemovesWorkspaceDataThisDeviceHasNoRecordOf() throws {
        let userId = "user-\(UUID().uuidString)"
        let owner = ChatWorkspaceStore.scoped(userId, workspace: "org_left")
        let directory = try DeviceThreadStore.directory(userId: owner)
        #expect(PromptCacheSecret.secret(userId: owner) != nil)
        let profiled = Constants.Workspaces.organizationIdPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        _ = try DeviceProfileStorage(workspace: profiled).saveLocalProfile(["nickname": "Ada"], replace: true)
        let profileKey = ChatWorkspaceStore.scoped(Constants.Harness.Profile.localProfileKey, workspace: profiled)
        #expect(ChatWorkspaceStore.opened(userId: userId).isEmpty)
        #expect(ChatViewModel.workspacesOnDevice(userId: userId).isSuperset(of: ["org_left", profiled]))

        ChatViewModel.wipeDeviceChats(userId: userId)

        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(try KeychainHelper.shared.loadString(for: Constants.Harness.promptCacheSecretKeyPrefix + owner) == nil)
        #expect(try KeychainHelper.shared.load(for: profileKey, service: Constants.Harness.Profile.keychainService) == nil)
        #expect(ChatWorkspaceStore.opened(userId: userId).isEmpty)
    }

    @Test func onlyAnOrganizationsIdNamesAWorkspace() {
        #expect(ChatWorkspace.isOrganizationId("org_2Z3kq1h5H4mUu6a7Zx9KzVbF5Qe"))
        #expect(!ChatWorkspace.isOrganizationId("org_"))
        #expect(!ChatWorkspace.isOrganizationId("user_a"))
        #expect(!ChatWorkspace.isOrganizationId("org_a/../b"))
        #expect(!ChatWorkspace.isOrganizationId("org_a\norg_b"))
        #expect(!ChatWorkspace.isOrganizationId("org_a\n"))
        #expect(!ChatWorkspace.isOrganizationId("org_" + String(repeating: "a", count: Constants.Workspaces.organizationIdMaxCharacters + 1)))
    }

    /// An id no organization's can be names no path, and no data of the
    /// personal workspace or of another workspace.
    @Test func anIdNoOrganizationsCanBeNamesNoPathOrOtherData() throws {
        let scoped = ChatWorkspaceStore.scoped("user_a", workspace: "../org_b")
        #expect(!scoped.contains("/"))
        #expect(!scoped.contains(".."))
        #expect(scoped != "user_a")
        #expect(scoped != ChatWorkspaceStore.scoped("user_a", workspace: "org_b"))

        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        ChatWorkspaceStore.remember("../org_b", userId: "user_a", defaults: defaults)
        #expect(ChatWorkspaceStore.opened(userId: "user_a", defaults: defaults).isEmpty)
    }

    @Test func theListedWorkspacesAreReadAsTheControlPlaneNamesThem() async throws {
        let plane = RecordingControlPlane(status: 200, body: #"""
        {"workspaces":[
            {"org_id":"org_acme","name":"Acme","slug":"acme","active":true},
            {"org_id":"org_beta","name":"Beta","slug":null,"active":false},
            {"org_id":"../org","name":"Bad","slug":"bad","active":true}
        ]}
        """#)

        let listed = try await ChatWorkspaceList.fetch(from: plane, identity: "jwt")

        #expect(listed == [acme, ChatWorkspace(orgId: "org_beta", name: "Beta", slug: nil, active: false)])
        #expect(await plane.paths == [Constants.API.Workspaces.path])
        #expect(await plane.identities == ["jwt"])
    }

    @Test func aRefusedListIsAFailureNotAnEmptyOne() async throws {
        let plane = RecordingControlPlane(status: 503, body: #"{"error":"busy"}"#)
        await #expect(throws: HarnessError.self) {
            _ = try await ChatWorkspaceList.fetch(from: plane, identity: "jwt")
        }
    }
}
