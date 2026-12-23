import ClerkKit
import Testing
@testable import TinfoilChat

struct ConnectorsAnnouncementTests {
    @Test func firstDisplayFollowsTheClerkAccount() {
        var announcement = ConnectorsAnnouncement()
        let first = announcement.begin(for: "alice", metadata: .object(["has_completed_onboarding": .bool(true)]))
        let otherAccount = announcement.begin(for: "bob", metadata: nil)
        let reopened = announcement.begin(for: "alice", metadata: nil)
        #expect(first == .showAndSave)
        #expect(otherAccount == .showAndSave)
        #expect(reopened == .skip)

        var otherDevice = ConnectorsAnnouncement()
        let alreadySeen = otherDevice.begin(for: "alice", metadata: .object(["has_seen_connectors_announcement": .bool(true)]))
        #expect(alreadySeen == .skip)
    }

    @Test func failedSaveRetriesOnlyForTheSameUserWithoutShowingAgain() {
        var announcement = ConnectorsAnnouncement()
        _ = announcement.begin(for: "alice", metadata: nil)
        announcement.saveFailed(for: "alice")
        let other = announcement.begin(for: "bob", metadata: nil)
        let retry = announcement.begin(for: "alice", metadata: nil)
        let duringRetry = announcement.begin(for: "alice", metadata: nil)
        #expect(other == .showAndSave)
        #expect(retry == .retrySave)
        #expect(duringRetry == .skip)
    }
}
