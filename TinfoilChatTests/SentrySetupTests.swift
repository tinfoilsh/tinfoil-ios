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

    @Test func privateTitlesPathsAndErrorDetailsStayOffReports() throws {
        let options = Self.configured()
        #expect(!options.enableAutoBreadcrumbTracking)
        #expect(!options.enableUserInteractionTracing)
        #expect(!options.enableUIViewControllerTracing)
        #expect(!options.enableFileIOTracing)
        #expect(!options.enableNetworkTracking)
        #expect(!options.enableCoreDataTracing)

        let privateName = "Confidential acquisition.pdf"
        let info = ["NSFilePath": privateName]
        let navigation = Breadcrumb(level: .info, category: "ui.lifecycle")
        navigation.setData(value: privateName, key: "title")
        let recovery = Breadcrumb(level: .error, category: PasskeyDiagnostics.breadcrumbCategory)
        recovery.message = "unlock: keyCurrent failed"
        recovery.setData(value: privateName, key: "detail")
        #expect(options.beforeBreadcrumb?(navigation) == nil)
        let exception = Exception(value: privateName, type: "NSCocoaErrorDomain")
        exception.mechanism = Mechanism(type: "NSError")
        exception.mechanism?.desc = privateName
        exception.mechanism?.data = info
        let event = Event(level: .error)
        event.context = ["user info": info]
        event.extra = info
        event.message = SentryMessage(formatted: privateName)
        event.fingerprint = ["passkey", "ceremony", privateName]
        event.breadcrumbs = [navigation, recovery]
        event.exceptions = [exception]

        let sent = try #require(options.beforeSend?(event))
        #expect(sent.context?["user info"] == nil)
        #expect(sent.extra == nil)
        #expect(sent.message == nil)
        #expect(sent.fingerprint == nil)
        #expect(sent.breadcrumbs?.count == 1)
        let crumb = try #require(sent.breadcrumbs?.first)
        #expect(crumb.message == "unlock: keyCurrent failed")
        #expect(crumb.data == nil)
        let reported = try #require(sent.exceptions?.first)
        #expect(reported.type == "NSCocoaErrorDomain")
        #expect(reported.value == nil)
        #expect(reported.mechanism?.desc == nil)
        #expect(reported.mechanism?.data == nil)
    }

    @Test func passkeyReportKeepsOnlyTheKnownFailureKind() throws {
        let event = Event(level: .error)
        event.fingerprint = ["passkey", "ceremony", PasskeyFlowFailure.timedOut.rawValue]
        event.message = SentryMessage(formatted: "Private recovery details")
        let sent = try #require(Self.configured().beforeSend?(event))
        #expect(sent.message?.formatted == "passkey: ceremony: \(PasskeyFlowFailure.timedOut.rawValue)")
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
