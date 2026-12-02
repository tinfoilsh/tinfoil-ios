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

        ChatWorkspaceStore.forget(userId: "user_a", defaults: defaults)
        #expect(ChatWorkspaceStore.opened(userId: "user_a", defaults: defaults).isEmpty)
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

    @Test func theListedWorkspacesAreReadAsTheControlPlaneNamesThem() async throws {
        let plane = RecordingControlPlane(status: 200, body: #"""
        {"workspaces":[
            {"org_id":"org_acme","name":"Acme","slug":"acme","active":true},
            {"org_id":"org_beta","name":"Beta","slug":"beta","active":false},
            {"org_id":"../org","name":"Bad","slug":"bad","active":true}
        ]}
        """#)

        let listed = try await ChatWorkspaceList.fetch(from: plane, identity: "jwt")

        #expect(listed == [acme, ChatWorkspace(orgId: "org_beta", name: "Beta", slug: "beta", active: false)])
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
