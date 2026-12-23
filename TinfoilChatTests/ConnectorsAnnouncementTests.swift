import ClerkKit
import Testing
@testable import TinfoilChat

struct ConnectorsAnnouncementTests {
    @Test func firstDisplayFollowsTheClerkAccount() {
        var announcement = ConnectorsAnnouncement()
        let first = announcement.present(for: "alice", metadata: .object(["has_completed_onboarding": .bool(true)]))
        let otherAccount = announcement.present(for: "bob", metadata: nil)
        let reopened = announcement.present(for: "alice", metadata: nil)
        #expect(first)
        #expect(otherAccount)
        #expect(!reopened)

        var otherDevice = ConnectorsAnnouncement()
        let alreadySeen = otherDevice.present(for: "alice", metadata: .object(["has_seen_connectors_announcement": .bool(true)]))
        #expect(!alreadySeen)
    }
}
