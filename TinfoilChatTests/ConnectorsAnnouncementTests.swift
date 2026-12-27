import ClerkKit
import Foundation
import Testing
@testable import TinfoilChat

struct ConnectorsAnnouncementTests {
    @Test func firstDisplayFollowsTheClerkAccount() {
        var announcement = FeatureAnnouncement(metadataKey: Constants.Connectors.Announcement.metadataKey)
        let first = announcement.begin(for: "alice", metadata: .object(["has_completed_onboarding": .bool(true)]))
        let otherAccount = announcement.begin(for: "bob", metadata: nil)
        let reopened = announcement.begin(for: "alice", metadata: nil)
        #expect(first == .showAndSave)
        #expect(otherAccount == .showAndSave)
        #expect(reopened == .skip)

        var otherDevice = FeatureAnnouncement(metadataKey: Constants.Connectors.Announcement.metadataKey)
        let alreadySeen = otherDevice.begin(for: "alice", metadata: .object(["has_seen_connectors_announcement": .bool(true)]))
        #expect(alreadySeen == .skip)
    }

    @Test func failedSaveRetriesOnlyForTheSameUserWithoutShowingAgain() {
        var announcement = FeatureAnnouncement(metadataKey: Constants.Connectors.Announcement.metadataKey)
        _ = announcement.begin(for: "alice", metadata: nil)
        announcement.saveFailed(for: "alice")
        let other = announcement.begin(for: "bob", metadata: nil)
        let retry = announcement.begin(for: "alice", metadata: nil)
        let duringRetry = announcement.begin(for: "alice", metadata: nil)
        #expect(other == .showAndSave)
        #expect(retry == .retrySave)
        #expect(duringRetry == .skip)
    }

    @Test func bunkerAnnouncementTracksItsOwnKeyAndWillShowState() {
        var bunker = FeatureAnnouncement(metadataKey: Constants.Bunker.Announcement.metadataKey)
        let connectorsSeen: JSON = .object(["has_seen_connectors_announcement": .bool(true)])
        #expect(bunker.willShow(for: "alice", metadata: connectorsSeen))
        #expect(bunker.begin(for: "alice", metadata: connectorsSeen) == .showAndSave)
        #expect(!bunker.willShow(for: "alice", metadata: connectorsSeen))
        #expect(bunker.begin(for: "alice", metadata: connectorsSeen) == .skip)

        bunker.saveFailed(for: "alice")
        #expect(!bunker.willShow(for: "alice", metadata: connectorsSeen))
        #expect(bunker.begin(for: "alice", metadata: connectorsSeen) == .retrySave)

        let bunkerSeen: JSON = .object(["has_seen_bunker_announcement": .bool(true)])
        var otherDevice = FeatureAnnouncement(metadataKey: Constants.Bunker.Announcement.metadataKey)
        #expect(!otherDevice.willShow(for: "alice", metadata: bunkerSeen))
        #expect(otherDevice.begin(for: "alice", metadata: bunkerSeen) == .skip)
    }

    @Test func bunkerAnnouncementBannerLoadsAnimatedGifFromBundle() throws {
        let banner = try #require(BunkerAnnouncementView.loadBanner())
        let animation = try #require(banner.animation)
        let pixels = try #require(GIFPlayback.canvasPixels(of: animation))
        #expect(pixels == 1280 * 560)
        #expect(pixels <= Constants.Metadata.gifPlaybackPixelBudget)
    }
}
