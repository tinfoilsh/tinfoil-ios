import Sentry
import Testing
@testable import TinfoilChat

@Suite("Sentry setup")
struct SentrySetupTests {
    /// The installation's ID, as Sentry gives an event without a user.
    private static let installationID = "6A1D2C47-3F0B-4E8A-9C55-0D7E31B8F2A9"
    /// The app context and its hash of the device, under the names Sentry writes them.
    private static let sentryAppContext = "app"
    private static let sentryDeviceAppHash = "device_app_hash"
    private static let sentryAppVersion = "app_version"

    private static func configured() -> Options {
        let options = Options()
        AppDelegate.configureSentry(options)
        return options
    }

    @Test func noSessionOrMetricIsSent() {
        let options = Self.configured()
        #expect(!options.enableAutoSessionTracking)
        #expect(!options.enableMetrics)
    }

    @Test func anEventGoesWithoutTheInstallationsIDOrTheDevicesHash() throws {
        let event = Event(level: .error)
        event.user = User(userId: Self.installationID)
        event.context = [
            Self.sentryAppContext: [Self.sentryDeviceAppHash: "4f7c0d2b9e", Self.sentryAppVersion: "2.14.6"],
        ]

        let sent = try #require(Self.configured().beforeSend?(event))

        #expect(sent.user == nil)
        let app = try #require(sent.context?[Self.sentryAppContext])
        #expect(app[Self.sentryDeviceAppHash] == nil)
        #expect(app[Self.sentryAppVersion] as? String == "2.14.6")
    }
}
