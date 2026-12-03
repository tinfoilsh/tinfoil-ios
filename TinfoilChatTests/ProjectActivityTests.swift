import Foundation
import Testing
@testable import TinfoilChat

@Suite("Project activity")
struct ProjectActivityTests {
    @Test func aProjectChangedSinceItWasListedWasLastActiveWhenChanged() {
        var project = Project(Components.Schemas.Project(
            id: "p1", name: "Taxes", description: "", systemInstructions: "", updatedAt: "2026-01-10T00:00:00Z"
        ))
        project.activityAt = "2026-01-09T00:00:00Z"
        #expect(project.lastActive == ISO8601DateFormatter().date(from: "2026-01-10T00:00:00Z"))
    }

    @Test func aChatActiveSinceTheProjectsWereListedMovesItsProjectFirst() throws {
        func listed(_ id: String, activeAt: String) -> Project {
            Project(ListedProject(id: id, name: id, description: "", systemInstructions: "", updatedAt: "2026-01-01T00:00:00Z", activityAt: activeAt))
        }
        func chat(of projectId: String, activeAt: String, temporary: Bool = false) throws -> Chat {
            let activity = try #require(ISO8601DateFormatter().date(from: activeAt))
            var chat = Chat(id: "chat-\(projectId)", title: "Chat")
            chat.projectId = projectId
            chat.messageCount = 1
            chat.activityAt = activity
            chat.isTemporary = temporary
            return chat
        }
        let projects = [
            listed("a", activeAt: "2026-01-09T00:00:00Z"),
            listed("b", activeAt: "2026-01-05T00:00:00Z"),
            listed("c", activeAt: "2026-01-05T00:00:00Z"),
            listed("d", activeAt: "2026-01-05T00:00:00Z"),
        ]
        let chats = [
            // The list of every chat holds an older copy of the chat the
            // project's own list shows since it was used.
            try chat(of: "c", activeAt: "2026-01-06T00:00:00Z"),
            // A temporary chat is never stored, and moves no project.
            try chat(of: "d", activeAt: "2026-01-11T00:00:00Z", temporary: true),
            try chat(of: "c", activeAt: "2026-01-10T00:00:00Z"),
        ]

        let shown = Project.newestFirst(projects, chats: chats)

        // Projects as recent as each other keep the order they were listed in.
        #expect(shown.map(\.id) == ["c", "a", "b", "d"])
        #expect(shown.first?.lastActive == ISO8601DateFormatter().date(from: "2026-01-10T00:00:00Z"))
    }

    @Test func projectsKeptBeforeTheirActivityWasListedStillRead() throws {
        let kept = Data(#"[{"id":"p1","name":"Taxes","color":"blue","description":"Receipts","systemInstructions":"Be brief","updatedAt":"2026-01-05T00:00:00Z"}]"#.utf8)
        let project = try #require(try JSONDecoder().decode([Project].self, from: kept).first)
        #expect(project.name == "Taxes")
        #expect(project.activityAt == nil)
        #expect(project.lastActive == ISO8601DateFormatter().date(from: "2026-01-05T00:00:00Z"))
    }
}
