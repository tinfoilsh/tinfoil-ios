import Combine
import Foundation
import Testing
@testable import TinfoilChat

/// A push channel whose permission and token a test sets.
@MainActor
final class FakePush: PushRegistration {
    /// What the user answers when asked.
    var granted: Bool
    var denied = false
    var currentToken: String
    private(set) var tokensIssued = 0
    private(set) var revocations = 0

    init(granted: Bool = true, token: String = "fcm-token") {
        self.granted = granted
        self.currentToken = token
    }

    func permissionDenied() async -> Bool { denied }

    func requestPermission() async throws -> Bool {
        denied = !granted
        return granted
    }

    func token() async throws -> String {
        tokensIssued += 1
        return currentToken
    }

    func revoke() {
        revocations += 1
    }
}

/// The control plane's devices, as a test records them.
actor RecordingDevices: NotificationDevices {
    enum Call: Equatable {
        case register(token: String, userId: String, replacing: String?)
        case unregister(token: String, userId: String)
    }

    private(set) var calls: [Call] = []

    func register(token: String, userId: String, replacing previousToken: String?) async throws {
        calls.append(.register(token: token, userId: userId, replacing: previousToken))
    }

    func unregister(token: String, userId: String) async throws {
        calls.append(.unregister(token: token, userId: userId))
    }
}

/// Defaults of their own, removed once a test is done with them.
func scratchDefaults() throws -> (UserDefaults, () -> Void) {
    let name = "reply-notifications-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    return (defaults, { defaults.removePersistentDomain(forName: name) })
}

/// Waits a test ends, in place of the time the offer waits.
@MainActor
final class ManualWaits {
    private(set) var requested: [TimeInterval] = []
    private var pending: [AsyncStream<Void>.Continuation] = []

    func wait(_ seconds: TimeInterval) async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        requested.append(seconds)
        pending.append(continuation)
        for await _ in stream { break }
        try Task.checkCancellation()
    }

    /// Ends every wait under way, once one is.
    func elapse() async {
        while pending.isEmpty { await Task.yield() }
        let ended = pending
        pending = []
        ended.forEach { $0.yield(()); $0.finish() }
    }
}

private let target = ReplyTarget(userId: "user-1", workspace: nil, threadId: "thread-1", projectId: "project-1")

@Suite("Reply notifications")
@MainActor
struct ReplyNotificationsTests {
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    @Test func aTagOpensItsChatUntilItExpires() throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        let clock = Clock()
        let store = ReplyTagStore(defaults: defaults, now: { clock.now })
        let tag = ReplyTagStore.newTag()
        #expect(tag.range(of: #"^[A-Za-z0-9_-]{16,64}$"#, options: .regularExpression) != nil)
        store.remember(target, tag: tag)

        // The record outlives the app, as a notification tapped after a
        // relaunch reads it.
        let relaunched = ReplyTagStore(defaults: defaults, now: { clock.now })
        #expect(relaunched.target(of: tag) == target)
        #expect(relaunched.target(of: ReplyTagStore.newTag()) == nil)

        clock.now += Constants.ReplyNotifications.tagRetentionSeconds - 1
        #expect(store.target(of: tag) == target)
        clock.now += 2
        #expect(store.target(of: tag) == nil)
        // A tag remembered later drops the one that expired.
        let later = ReplyTagStore.newTag()
        store.remember(target, tag: later)
        clock.now -= 2
        #expect(store.target(of: tag) == nil)
        #expect(store.target(of: later) == target)

        store.forget(later)
        #expect(store.target(of: later) == nil)
        store.remember(target, tag: tag)
        store.clear()
        #expect(store.target(of: tag) == nil)
    }

    @Test func aPermissionRefusedSetsNothingUp() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        let push = FakePush(granted: false)
        let devices = RecordingDevices()
        let notifications = ReplyNotifications(push: push, devices: devices, tags: ReplyTagStore(defaults: defaults), defaults: defaults)
        var asked = false

        let outcome = await notifications.notifyWhenReplyReady(target, isCurrent: { true }) { _, _ in
            asked = true
            return true
        }

        #expect(outcome == .failed)
        #expect(notifications.permissionDenied)
        #expect(push.tokensIssued == 0)
        #expect(await devices.calls.isEmpty)
        #expect(!asked)
    }

    @Test func aSetUpTheAccountLeftKeepsNoTag() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        let tags = ReplyTagStore(defaults: defaults)
        let notifications = ReplyNotifications(push: FakePush(), devices: RecordingDevices(), tags: tags, defaults: defaults)
        var current = true
        var sent: String?

        let outcome = await notifications.notifyWhenReplyReady(target, isCurrent: { current }) { tag, _ in
            sent = tag
            // The account signs out while the chat service is asked.
            current = false
            return true
        }

        #expect(outcome == .failed)
        let tag = try #require(sent)
        #expect(tags.target(of: tag) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func alwaysBeingNotifiedIsKeptWithTheProfile() async throws {
        let settings = MemoryProfileStorage()
        let account = AccentTests.account(settings)
        let manager = ProfileManager()
        manager.bind(account)
        #expect(!manager.alwaysNotifyEnabled)

        manager.setAlwaysNotifyEnabled(true)
        #expect(manager.alwaysNotifyEnabled)
        for _ in 0..<1_000 where settings.local["alwaysNotifyEnabled"] == nil { await Task.yield() }
        #expect(settings.local as NSDictionary == ["alwaysNotifyEnabled": true] as NSDictionary)

        // Another device of the account turns it off.
        try await account.updateProfile(["alwaysNotifyEnabled": false])
        for await enabled in manager.$alwaysNotifyEnabled.values where !enabled { break }
        account.dispose()
    }

    @Test func signingOutRemovesTheDeviceTheAccountRegisteredAndEveryTag() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        let push = FakePush()
        let devices = RecordingDevices()
        let tags = ReplyTagStore(defaults: defaults)
        let notifications = ReplyNotifications(push: push, devices: devices, tags: tags, defaults: defaults)
        var sent: String?
        #expect(await notifications.notifyWhenReplyReady(target, isCurrent: { true }) { tag, _ in sent = tag; return true } == .confirmed)
        let tag = try #require(sent)
        #expect(tags.target(of: tag) == target)

        // Another account signing out removes nothing of this one's.
        await notifications.unregisterDevice(userId: "user-2")
        #expect(await devices.calls == [.register(token: "fcm-token", userId: "user-1", replacing: nil)])
        await notifications.unregisterDevice(userId: "user-1")
        #expect(await devices.calls.last == .unregister(token: "fcm-token", userId: "user-1"))

        notifications.revoke()
        #expect(push.revocations == 1)
        #expect(tags.target(of: tag) == nil)
        // The device is not removed twice.
        await notifications.unregisterDevice(userId: "user-1")
        #expect(await devices.calls.count == 2)
    }

    @Test func migratingToANewIdentifierReplacesOnlyTheSameUsersPreviousToken() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        let push = FakePush(token: "legacy-token")
        let devices = RecordingDevices()
        let notifications = ReplyNotifications(push: push, devices: devices, tags: ReplyTagStore(defaults: defaults), defaults: defaults)

        #expect(await notifications.notifyWhenReplyReady(target, isCurrent: { true }) { _, _ in true } == .confirmed)

        push.currentToken = "new-fid"
        #expect(await notifications.notifyWhenReplyReady(target, isCurrent: { true }) { _, _ in true } == .confirmed)
        #expect(await notifications.notifyWhenReplyReady(target, isCurrent: { true }) { _, _ in true } == .confirmed)

        let otherUserTarget = ReplyTarget(userId: "user-2", workspace: nil, threadId: "thread-2", projectId: nil)
        push.currentToken = "user-2-fid"
        #expect(await notifications.notifyWhenReplyReady(otherUserTarget, isCurrent: { true }) { _, _ in true } == .confirmed)

        #expect(await devices.calls == [
            .register(token: "legacy-token", userId: "user-1", replacing: nil),
            .register(token: "new-fid", userId: "user-1", replacing: "legacy-token"),
            .register(token: "new-fid", userId: "user-1", replacing: nil),
            .register(token: "user-2-fid", userId: "user-2", replacing: nil),
        ])
    }

    @Test func controlPlaneDevicesSendsFIDKindReplacementAndUnregisterPayloads() async throws {
        let recorder = CaptureDevicesProtocol.Recorder()
        CaptureDevicesProtocol.recorder = recorder
        defer { CaptureDevicesProtocol.recorder = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CaptureDevicesProtocol.self]
        let client = ControlPlaneNotificationDevices(
            session: URLSession(configuration: config),
            identityProvider: { userId in "jwt-\(userId)" }
        )

        try await client.register(token: "fid-1", userId: "user-1", replacing: nil)
        try await client.register(token: "fid-2", userId: "user-1", replacing: "legacy-token")
        try await client.unregister(token: "fid-2", userId: "user-1")

        let captured = recorder.captured()
        #expect(captured.count == 3)
        #expect(captured[0].method == "POST")
        #expect(captured[0].authorization == "Bearer jwt-user-1")
        #expect(captured[0].body == ["token": "fid-1", "kind": "fid"])
        #expect(captured[1].method == "POST")
        #expect(captured[1].body == ["token": "fid-2", "kind": "fid", "replaces_token": "legacy-token"])
        #expect(captured[2].method == "DELETE")
        #expect(captured[2].body == ["token": "fid-2"])
    }
}

private final class CaptureDevicesProtocol: URLProtocol {
    struct Captured: Sendable {
        let method: String?
        let authorization: String?
        let body: [String: String]?
    }

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Captured] = []

        func append(_ item: Captured) {
            lock.withLock { items.append(item) }
        }

        func captured() -> [Captured] {
            lock.withLock { items }
        }
    }

    nonisolated(unsafe) static var recorder: Recorder?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let rawBody: Data? = if let body = request.httpBody {
            body
        } else if let stream = request.httpBodyStream {
            Self.readAll(from: stream)
        } else {
            nil
        }
        let decoded = rawBody.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        Self.recorder?.append(Captured(
            method: request.httpMethod,
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            body: decoded
        ))
        let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readAll(from stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

@Suite("Reply notification route")
struct ReplyNotificationRouteTests {
    private let personal = ReplyTarget(userId: "user-1", workspace: nil, threadId: "thread-1", projectId: "project-1")
    private let organization = ReplyTarget(userId: "user-1", workspace: "org_a", threadId: "thread-2", projectId: nil)

    @Test func aTapOpensTheChatInTheWorkspaceItWasAskedFrom() {
        #expect(ReplyNotificationRoute(personal, userId: "user-1", workspace: nil) == .openChat(threadId: "thread-1", projectId: "project-1"))
        #expect(ReplyNotificationRoute(organization, userId: "user-1", workspace: "org_a") == .openChat(threadId: "thread-2", projectId: nil))
    }

    @Test func aChatInAnotherWorkspaceOpensThatWorkspaceFirst() {
        #expect(ReplyNotificationRoute(organization, userId: "user-1", workspace: nil) == .switchWorkspace("org_a"))
        #expect(ReplyNotificationRoute(organization, userId: "user-1", workspace: "org_b") == .switchWorkspace("org_a"))
        #expect(ReplyNotificationRoute(personal, userId: "user-1", workspace: "org_a") == .switchWorkspace(nil))
    }

    @Test func anotherAccountsChatOrAnUnknownTagOpensOnlyTheApp() throws {
        #expect(ReplyNotificationRoute(personal, userId: "user-2", workspace: nil) == .openAppOnly)
        #expect(ReplyNotificationRoute(organization, userId: "user-2", workspace: "org_a") == .openAppOnly)
        #expect(ReplyNotificationRoute(personal, userId: nil, workspace: nil) == .openAppOnly)
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        let unknown = ReplyTagStore(defaults: defaults).target(of: ReplyTagStore.newTag())
        #expect(ReplyNotificationRoute(unknown, userId: "user-1", workspace: nil) == .openAppOnly)
    }
}

@Suite("Reply notification offer", .timeLimit(.minutes(1)))
@MainActor
struct ReplyNotificationOfferTests {
    private let run = NotifiableRun(threadId: "thread-1", runId: "run-1")
    private let laterRun = NotifiableRun(threadId: "thread-1", runId: "run-2")

    private func reach(_ offer: ReplyNotificationOffer, _ banner: ReplyNotificationBanner) async {
        for await shown in offer.$banner.values where shown == banner { return }
    }

    /// Lets the offer's tasks run, as long as a change they would make takes.
    private func settle() async {
        for _ in 0..<100 { await Task.yield() }
    }

    /// An offer shown for the run.
    private func offered(_ run: NotifiableRun, _ waits: ManualWaits) async -> ReplyNotificationOffer {
        let offer = ReplyNotificationOffer(wait: waits.wait)
        offer.follow(run, offerable: true)
        await waits.elapse()
        await reach(offer, .offer)
        return offer
    }

    @Test func aReplyIsOfferedOnceItHasStreamedForTheDelay() async {
        let waits = ManualWaits()
        let offer = ReplyNotificationOffer(wait: waits.wait)
        offer.follow(run, offerable: true)
        await settle()
        #expect(offer.banner == .hidden)

        await waits.elapse()
        await reach(offer, .offer)
        #expect(waits.requested == [Constants.ReplyNotifications.offerDelaySeconds])

        // The run ends, or the view moves to another chat.
        offer.follow(nil, offerable: true)
        #expect(offer.banner == .hidden)
    }

    @Test func aRunLeftBeforeTheDelayIsOfferedOnlyAfterAFullDelay() async {
        let waits = ManualWaits()
        let offer = ReplyNotificationOffer(wait: waits.wait)
        offer.follow(run, offerable: true)
        offer.follow(nil, offerable: true)
        await waits.elapse()
        offer.follow(run, offerable: true)
        await settle()
        #expect(offer.banner == .hidden)

        await waits.elapse()
        await reach(offer, .offer)
    }

    @Test(arguments: [(String?.none, false), ("user-1", true)])
    func nothingIsOfferedToASignedOutUserOrWithNotificationsOff(userId: String?, permissionDenied: Bool) async {
        let waits = ManualWaits()
        let offer = ReplyNotificationOffer(wait: waits.wait)
        offer.follow(run, offerable: ReplyNotificationOffer.isOfferable(userId: userId, permissionDenied: permissionDenied))
        await settle()
        #expect(waits.requested.isEmpty)
        #expect(offer.banner == .hidden)
    }

    @Test func aDismissedOfferStaysClosedForItsRunAndALaterRunIsOfferedAgain() async {
        let waits = ManualWaits()
        let offer = await offered(run, waits)
        offer.dismiss()
        #expect(offer.banner == .hidden)

        offer.follow(nil, offerable: true)
        offer.follow(run, offerable: true)
        await settle()
        #expect(offer.banner == .hidden)

        offer.follow(laterRun, offerable: true)
        await waits.elapse()
        await reach(offer, .offer)
    }

    @Test(arguments: [ReplyNotificationOutcome.confirmed, .failed, .unconfirmed])
    func whatCameOfTheOfferShowsForAWhile(outcome: ReplyNotificationOutcome) async {
        let waits = ManualWaits()
        let offer = await offered(run, waits)
        let (setUp, finish) = AsyncStream<Void>.makeStream()
        var asked: NotifiableRun?
        offer.request { run in
            asked = run
            for await _ in setUp { break }
            return outcome
        }
        #expect(offer.banner == .enabling)

        finish.yield(())
        let expected: ReplyNotificationBanner = switch outcome {
        case .confirmed: .confirmed
        case .unconfirmed: .unconfirmed
        case .failed: .failed
        case .unneeded: .hidden
        }
        await reach(offer, expected)
        #expect(asked == run)
        await settle()
        #expect(offer.banner != .hidden)
        await waits.elapse()
        await reach(offer, .hidden)
        #expect(waits.requested.last == Constants.ReplyNotifications.answerShownSeconds)
    }

    @Test func aConfirmationOffersToAlwaysNotifyUntilTheSwitchIsOn() async {
        let waits = ManualWaits()
        let offer = ReplyNotificationOffer(wait: waits.wait)
        offer.follow(run, offerable: true, offersAlways: true)
        await waits.elapse()
        await reach(offer, .offer)

        offer.request { _ in .confirmed }
        await reach(offer, .offerAlways)
        await settle()
        // It stays until it is answered.
        #expect(offer.banner == .offerAlways)
        #expect(waits.requested == [Constants.ReplyNotifications.offerDelaySeconds])

        // The switch is turned on.
        offer.follow(run, offerable: true, automatically: { _ in .confirmed })
        #expect(offer.banner == .confirmed)
        await waits.elapse()
        await reach(offer, .hidden)
        #expect(waits.requested == [Constants.ReplyNotifications.offerDelaySeconds, Constants.ReplyNotifications.answerShownSeconds])
    }

    @Test func aFailureDoesNotOfferToAlwaysNotify() async {
        let waits = ManualWaits()
        let offer = ReplyNotificationOffer(wait: waits.wait)
        offer.follow(run, offerable: true, offersAlways: true)
        await waits.elapse()
        await reach(offer, .offer)

        offer.request { _ in .failed }
        await reach(offer, .failed)
        await waits.elapse()
        await reach(offer, .hidden)
    }

    @Test(arguments: [ReplyNotificationOutcome.confirmed, .unconfirmed])
    func anAccountThatAlwaysAsksIsSetUpForEachRunWithoutAnOffer(outcome: ReplyNotificationOutcome) async {
        let waits = ManualWaits()
        let offer = ReplyNotificationOffer(wait: waits.wait)
        var setUp: [NotifiableRun] = []
        let automatic: ReplyNotificationOffer.SetUp = { run in
            setUp.append(run)
            return outcome
        }
        offer.follow(run, offerable: true, automatically: automatic)
        await settle()
        #expect(setUp.isEmpty)

        await waits.elapse()
        while setUp.isEmpty { await Task.yield() }
        await settle()
        #expect(setUp == [run])
        #expect(offer.banner == .hidden)
        // Nothing shows, so nothing waits to go.
        #expect(waits.requested == [Constants.ReplyNotifications.offerDelaySeconds])

        offer.follow(laterRun, offerable: true, automatically: automatic)
        await settle()
        #expect(setUp == [run])
        await waits.elapse()
        while setUp.count < 2 { await Task.yield() }
        #expect(setUp == [run, laterRun])
        #expect(offer.banner == .hidden)
    }

    @Test func anAutomaticSetUpThatFailsSaysSoForAWhile() async {
        let waits = ManualWaits()
        let offer = ReplyNotificationOffer(wait: waits.wait)
        offer.follow(run, offerable: true, automatically: { _ in .failed })

        await waits.elapse()
        await reach(offer, .failed)
        await waits.elapse()
        await reach(offer, .hidden)
        #expect(waits.requested == [Constants.ReplyNotifications.offerDelaySeconds, Constants.ReplyNotifications.answerShownSeconds])
    }

    /// A run offered before the switch was turned on keeps its offer, which
    /// is all that can still set it up.
    @Test func anOfferMadeBeforeTheSwitchWasTurnedOnStays() async {
        let waits = ManualWaits()
        let offer = await offered(run, waits)
        var setUp = false

        offer.follow(run, offerable: true, automatically: { _ in
            setUp = true
            return .confirmed
        })
        await settle()

        #expect(offer.banner == .offer)
        #expect(!setUp)
    }

    @Test func aReplyThatNeedsNoNotificationClosesItsOffer() async {
        let waits = ManualWaits()
        let offer = await offered(run, waits)
        offer.request { _ in .unneeded }
        await reach(offer, .hidden)
        await settle()
        #expect(waits.requested.count == 1)
    }

    @Test func anOfferDismissedWhileItsSetUpRunsStaysClosed() async {
        let waits = ManualWaits()
        let offer = await offered(run, waits)
        let (setUp, finish) = AsyncStream<Void>.makeStream()
        var done = false
        offer.request { _ in
            for await _ in setUp { break }
            done = true
            return .confirmed
        }
        offer.dismiss()
        finish.yield(())
        while !done { await Task.yield() }
        await settle()
        #expect(offer.banner == .hidden)
    }
}

@Suite("Firebase push", .timeLimit(.minutes(1)))
@MainActor
struct FirebasePushTests {
    private enum StubError: Error {
        case failed
    }

    @Test func revokingUnregistersAndDeletesTheInstallationBeforeClearingState() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }

        var events: [String] = []
        weak var weakPush: FirebasePush?
        let push = FirebasePush(
            defaults: defaults,
            actions: FirebasePush.Actions(
                configure: { _ in events.append("configure") },
                registerAPNs: {
                    events.append("registerAPNs")
                    weakPush?.apnsRegistered()
                },
                registerFCM: {
                    events.append("registerFCM")
                    weakPush?.receiveRegistration("fid-1")
                },
                installationID: {
                    events.append("installationID")
                    return "fid-fallback"
                },
                unregisterFCM: {
                    events.append("unregisterFCM")
                },
                deleteInstallation: {
                    events.append("deleteInstallation")
                }
            )
        )
        weakPush = push

        let fid = try await push.token()
        #expect(fid == "fid-1")
        #expect(defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState) == "held")

        push.revoke()
        while defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState) != "none" {
            await Task.yield()
        }

        #expect(events == [
            "configure",
            "registerAPNs",
            "registerFCM",
            "configure",
            "unregisterFCM",
            "deleteInstallation",
        ])

        // A second revoke after completion does not touch Firebase again.
        push.revoke()
        for _ in 0..<50 { await Task.yield() }
        #expect(events.count == 6)
    }

    @Test func failedInstallationDeleteKeepsRevocationPendingUntilNextAccountRegisters() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }

        var firstDeleteAttempts = 0
        weak var firstWeakPush: FirebasePush?
        let firstPush = FirebasePush(
            defaults: defaults,
            actions: FirebasePush.Actions(
                configure: { _ in },
                registerAPNs: { firstWeakPush?.apnsRegistered() },
                registerFCM: { firstWeakPush?.receiveRegistration("fid-1") },
                installationID: { "fid-fallback" },
                unregisterFCM: {},
                deleteInstallation: {
                    firstDeleteAttempts += 1
                    throw StubError.failed
                }
            )
        )
        firstWeakPush = firstPush

        #expect(try await firstPush.token() == "fid-1")
        firstPush.revoke()
        while firstDeleteAttempts == 0 { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        #expect(defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState) == "revoking")

        var events: [String] = []
        weak var nextWeakPush: FirebasePush?
        let nextPush = FirebasePush(
            defaults: defaults,
            actions: FirebasePush.Actions(
                configure: { _ in events.append("configure") },
                registerAPNs: {
                    events.append("registerAPNs")
                    nextWeakPush?.apnsRegistered()
                },
                registerFCM: {
                    events.append("registerFCM")
                    nextWeakPush?.receiveRegistration("fid-2")
                },
                installationID: {
                    events.append("installationID")
                    return "fid-fallback"
                },
                unregisterFCM: {
                    events.append("unregisterFCM")
                },
                deleteInstallation: {
                    events.append("deleteInstallation")
                }
            )
        )
        nextWeakPush = nextPush

        let nextFID = try await nextPush.token()
        #expect(nextFID == "fid-2")
        #expect(defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState) == "held")
        #expect(events == [
            "configure",
            "unregisterFCM",
            "deleteInstallation",
            "configure",
            "registerAPNs",
            "registerFCM",
        ])
    }

    @Test func resumingRevocationBeforeNextAccountRegistersDoesNotDeleteTheNewInstallation() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        defaults.set("revoking", forKey: Constants.StorageKeys.ReplyNotifications.tokenState)

        var events: [String] = []
        weak var weakPush: FirebasePush?
        let push = FirebasePush(
            defaults: defaults,
            actions: FirebasePush.Actions(
                configure: { _ in events.append("configure") },
                registerAPNs: {
                    events.append("registerAPNs")
                    weakPush?.apnsRegistered()
                },
                registerFCM: {
                    events.append("registerFCM")
                    weakPush?.receiveRegistration("fid-2")
                },
                installationID: {
                    events.append("installationID")
                    return "fid-fallback"
                },
                unregisterFCM: {
                    events.append("unregisterFCM")
                },
                deleteInstallation: {
                    events.append("deleteInstallation")
                }
            )
        )
        weakPush = push

        push.resumeRevocation()
        push.resumeRevocation()
        let fid = try await push.token()
        for _ in 0..<50 { await Task.yield() }

        #expect(fid == "fid-2")
        #expect(defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState) == "held")
        #expect(events == [
            "configure",
            "unregisterFCM",
            "deleteInstallation",
            "configure",
            "registerAPNs",
            "registerFCM",
        ])
    }

    @Test func revokingDuringPendingDeletionOrAPNsWaitCancelsRegistration() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        defaults.set("revoking", forKey: Constants.StorageKeys.ReplyNotifications.tokenState)

        var events: [String] = []
        weak var weakPush: FirebasePush?
        let push = FirebasePush(
            defaults: defaults,
            actions: FirebasePush.Actions(
                configure: { _ in events.append("configure") },
                registerAPNs: { events.append("registerAPNs") },
                registerFCM: {
                    events.append("registerFCM")
                    weakPush?.receiveRegistration("fid-unexpected")
                },
                installationID: {
                    events.append("installationID")
                    return "fid-unexpected"
                },
                unregisterFCM: { events.append("unregisterFCM") },
                deleteInstallation: {
                    events.append("deleteInstallation")
                    weakPush?.revoke()
                }
            )
        )
        weakPush = push

        do {
            _ = try await push.token()
            Issue.record("Expected CancellationError when revoked during deleteToken")
        } catch is CancellationError {
        }
        for _ in 0..<50 { await Task.yield() }

        #expect(defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState) == "none")
        #expect(!events.contains("registerAPNs"))
        #expect(!events.contains("registerFCM"))

        // Also cancel an in-flight registration waiting on APNs so revocation runs immediately.
        var apnsWaitEvents: [String] = []
        let pushWaitingOnAPNs = FirebasePush(
            defaults: defaults,
            actions: FirebasePush.Actions(
                configure: { _ in apnsWaitEvents.append("configure") },
                registerAPNs: { apnsWaitEvents.append("registerAPNs") },
                registerFCM: { apnsWaitEvents.append("registerFCM") },
                installationID: {
                    apnsWaitEvents.append("installationID")
                    return "fid-unexpected"
                },
                unregisterFCM: { apnsWaitEvents.append("unregisterFCM") },
                deleteInstallation: { apnsWaitEvents.append("deleteInstallation") }
            )
        )

        let tokenTask = Task { try await pushWaitingOnAPNs.token() }
        while !apnsWaitEvents.contains("registerAPNs") { await Task.yield() }
        pushWaitingOnAPNs.revoke()

        do {
            _ = try await tokenTask.value
            Issue.record("Expected CancellationError when revoked while waiting on APNs")
        } catch is CancellationError {
        }
        while defaults.string(forKey: Constants.StorageKeys.ReplyNotifications.tokenState) != "none" {
            await Task.yield()
        }
        #expect(!apnsWaitEvents.contains("registerFCM"))
        #expect(apnsWaitEvents.contains("unregisterFCM"))
        #expect(apnsWaitEvents.contains("deleteInstallation"))
    }

    @Test(arguments: [true, false])
    func fallsBackToInstallationIDWhenDelegateReportsNilOrDoesNotFire(deliversNil: Bool) async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }

        weak var weakPush: FirebasePush?
        let push = FirebasePush(
            defaults: defaults,
            actions: FirebasePush.Actions(
                configure: { _ in },
                registerAPNs: { weakPush?.apnsRegistered() },
                registerFCM: {
                    if deliversNil { weakPush?.receiveRegistration(nil) }
                },
                installationID: { "fid-from-installations" },
                unregisterFCM: {},
                deleteInstallation: {}
            )
        )
        weakPush = push

        let fid = try await push.token()
        #expect(fid == "fid-from-installations")
    }

    @Test func failsWhenNeitherDelegateNorInstallationsProvidesAnID() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }

        weak var weakPush: FirebasePush?
        let push = FirebasePush(
            defaults: defaults,
            actions: FirebasePush.Actions(
                configure: { _ in },
                registerAPNs: { weakPush?.apnsRegistered() },
                registerFCM: { weakPush?.receiveRegistration(nil) },
                installationID: { "" },
                unregisterFCM: {},
                deleteInstallation: {}
            )
        )
        weakPush = push

        await #expect(throws: Error.self) {
            _ = try await push.token()
        }
    }
}
