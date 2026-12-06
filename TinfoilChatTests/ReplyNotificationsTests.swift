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
    /// Whether the user already lets the app show notifications.
    var allowed: Bool
    private(set) var permissionRequests = 0
    private(set) var tokensIssued = 0
    private(set) var revocations = 0

    init(granted: Bool = true, allowed: Bool = false) {
        self.granted = granted
        self.allowed = allowed
    }

    func permissionDenied() async -> Bool { denied }

    func permissionGranted() async -> Bool { allowed }

    func requestPermission() async throws -> Bool {
        permissionRequests += 1
        denied = !granted
        allowed = granted
        return granted
    }

    func token() async throws -> String {
        tokensIssued += 1
        return "fcm-token"
    }

    func revoke() {
        revocations += 1
    }
}

/// The control plane's devices, as a test records them.
actor RecordingDevices: NotificationDevices {
    enum Call: Equatable {
        case register(token: String, userId: String)
        case unregister(token: String, userId: String)
    }

    private(set) var calls: [Call] = []

    func register(token: String, userId: String) async throws {
        calls.append(.register(token: token, userId: userId))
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

    /// An account that always asks to be notified is set up without a
    /// prompt, where the user already lets the app show notifications, and
    /// is not set up where they do not yet.
    @Test(arguments: [true, false])
    func aSetUpWithoutAskingNeverPromptsAndNeedsThePermissionGiven(allowed: Bool) async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        let push = FakePush(allowed: allowed)
        let devices = RecordingDevices()
        let notifications = ReplyNotifications(push: push, devices: devices, tags: ReplyTagStore(defaults: defaults), defaults: defaults)
        var asked = false

        let outcome = await notifications.notifyWhenReplyReady(target, askingPermission: false, isCurrent: { true }) { _, _ in
            asked = true
            return true
        }

        #expect(push.permissionRequests == 0)
        #expect(outcome == (allowed ? .confirmed : .failed))
        #expect(asked == allowed)
        #expect(await devices.calls == (allowed ? [.register(token: "fcm-token", userId: "user-1")] : []))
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
        #expect(await devices.calls == [.register(token: "fcm-token", userId: "user-1")])
        await notifications.unregisterDevice(userId: "user-1")
        #expect(await devices.calls.last == .unregister(token: "fcm-token", userId: "user-1"))

        notifications.revoke()
        #expect(push.revocations == 1)
        #expect(tags.target(of: tag) == nil)
        // The device is not removed twice.
        await notifications.unregisterDevice(userId: "user-1")
        #expect(await devices.calls.count == 2)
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

    @Test(arguments: [ReplyNotificationOutcome.confirmed, .failed])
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
        await reach(offer, outcome == .confirmed ? .confirmed : .failed)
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

        // The switch is turned on, where the app may show notifications.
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

    @Test func anAccountThatAlwaysAsksIsSetUpForEachRunWithoutAnOffer() async {
        let waits = ManualWaits()
        let offer = ReplyNotificationOffer(wait: waits.wait)
        var setUp: [NotifiableRun] = []
        let automatic: ReplyNotificationOffer.SetUp = { run in
            setUp.append(run)
            return .confirmed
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
