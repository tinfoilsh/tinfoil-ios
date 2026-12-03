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

    @Test func projectsKeptBeforeTheirActivityWasListedStillRead() throws {
        let kept = Data(#"[{"id":"p1","name":"Taxes","color":"blue","description":"Receipts","systemInstructions":"Be brief","updatedAt":"2026-01-05T00:00:00Z"}]"#.utf8)
        let project = try #require(try JSONDecoder().decode([Project].self, from: kept).first)
        #expect(project.name == "Taxes")
        #expect(project.activityAt == nil)
        #expect(project.lastActive == ISO8601DateFormatter().date(from: "2026-01-05T00:00:00Z"))
    }
}
