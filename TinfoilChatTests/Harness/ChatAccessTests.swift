import ClerkKit
import Foundation
import Testing
@testable import TinfoilChat

/// A control plane that answers each path from a script, in order.
private actor ScriptedControlPlane: ControlPlaneTransport {
    struct Call: Equatable { let path: String; var query: [URLQueryItem] = []; let identity: String? }
    private(set) var calls: [Call] = []
    private var answers: [ControlPlaneAnswer]

    init(_ answers: [ControlPlaneAnswer]) {
        self.answers = answers
    }

    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        calls.append(Call(path: path, query: query, identity: identity))
        guard !answers.isEmpty else {
            Issue.record("unscripted control plane request to \(path)")
            throw HarnessError(code: HarnessErrorCode.connection, message: "unscripted", action: .stop)
        }
        return answers.removeFirst()
    }
}

private func answer(_ status: Int, _ json: String, headers: [String: String] = [:]) -> ControlPlaneAnswer {
    ControlPlaneAnswer(status: status, headers: headers, body: Data(json.utf8))
}

private final class Reported: @unchecked Sendable {
    var quotas: [ChatQuota] = []
    var limits: [HarnessRateLimit] { quotas.map(\.limit) }
    var credits: [ChatCredits?] = []
}

/// A workspace token store in memory, which outlives the cache it is given
/// to as the keychain outlives a launch.
private final class MemoryTokenStore: WorkspaceTokenStore, @unchecked Sendable {
    var token: String?
    func load() -> String? { token }
    func save(_ token: String?) { self.token = token }
}

/// A clock a test moves.
private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@Suite("Chat access")
struct ChatAccessTests {
    private let now = ChatAccessCache.date(of: "2027-01-15T00:00:00Z")!
    private let inAnHour = "2027-01-15T01:00:00Z"

    @Test func timestampsKeepTheirZoneAndSubsecondPrecision() throws {
        let whole = try #require(ChatAccessCache.date(of: "2027-01-14T19:00:00-05:00"))
        let fraction = try #require(ChatAccessCache.date(of: "2027-01-15T05:30:00.000125+05:30"))
        #expect(whole == now)
        #expect(fraction == now.addingTimeInterval(0.000125))
        #expect(ChatAccessCache.date(of: "2027-01-15T01:00:00") == nil)
        #expect(ChatAccessCache.date(of: "invalid") == nil)
    }

    private func cache(
        _ controlPlane: ScriptedControlPlane,
        workspace: String? = nil,
        gateStore: WorkspaceTokenStore? = nil,
        reported: Reported = Reported(),
        clock: Clock? = nil
    ) -> ChatAccessCache {
        let clock = clock ?? Clock(now)
        return ChatAccessCache(
            controlPlane: controlPlane, workspace: workspace, gateStore: gateStore,
            creditsPreference: { true },
            onRateLimit: { reported.quotas.append($0) }, onCredits: { reported.credits.append($0) }, now: { clock.now }
        )
    }

    @Test func aSubscribersTokenIsMintedOnceAndReportsItsQuota() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"tok_1","expires_at":"\#(inAnHour)","rate_limit":{"window_hours":5,"resets_at":"2027-01-15T02:30:00Z","max_input_tokens":1000,"input_tokens_used":10,"input_tokens_remaining":990}}"#),
        ])
        let reported = Reported()
        let access = cache(plane, reported: reported)
        #expect(try await access.get(identity: "jwt") == "tok_1")
        #expect(try await access.get(identity: "jwt") == "tok_1")
        #expect(await plane.calls == [.init(path: Constants.API.SessionToken.chatPath, identity: "jwt")])
        #expect(reported.limits.first?.kind?.value1 == .hourly)
        #expect(reported.limits.first?.inputTokens?.remaining == 990)
        let info = try #require(reported.limits.first.flatMap(RateLimitInfo.init))
        #expect(info.hasUsage)
        #expect(info.usageTitle == "5-hour usage")
        #expect(info.resetsAt?.timeIntervalSince(now) == 9_000)
    }

    @Test func proWindowsFollowTheCredentialIncludingRefusalsAndCredits() async throws {
        let quota = """
        {"plan":"pro","plan_name":"Tinfoil Plus","resets_at":"\(inAnHour)","windows":[
          {"id":"month","used_percent":0.01,"used_percent_label":"<0.1%","resets_at":"2027-02-01T00:00:00Z"},
          {"id":"session","used_percent":100,"resets_at":"\(inAnHour)"},
          {"id":"day","used_percent":70.52,"used_percent_label":"70.5%","resets_at":"2027-01-15T02:00:00.000001Z","resets_in_full":true}
        ]}
        """
        let plane = ScriptedControlPlane([
            answer(429, #"{"code":"HOURLY_LIMIT_REACHED","rate_limit":\#(quota),"credits":{"available":true}}"#),
            answer(200, #"{"key":"paid","expires_at":"\#(inAnHour)","billing":"credits","rate_limit":\#(quota)}"#),
            answer(200, #"{"key":"standard","expires_at":"\#(inAnHour)","rate_limit":{"window_hours":3}}"#),
        ])
        let reported = Reported()
        let access = cache(plane, reported: reported)
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.quotaExhausted)
        let info = try #require(reported.quotas.first.flatMap(RateLimitInfo.init))
        let plan = try #require(info.usagePlan)
        #expect(info.exhausted && plan.id == .pro && info.usageTitle == "Tinfoil Plus")
        #expect(UsagePlan(wireValue: "pro", name: "Tinfoil Plus") == plan)
        #expect(info.hasUsage)
        #expect(info.usageWindows.map(\.id) == [.session, .day, .month])
        #expect(info.usageWindows.map(\.usedPercent) == [100, 70.52, 0.01])
        #expect(info.usageWindows.map(\.usedPercentLabel) == ["100%", "70.5%", "<0.1%"])
        #expect(info.usageWindows.map(\.label) == ["Session", "Day", "Billing month"])
        #expect(info.usageWindows.first?.resetsAt == now.addingTimeInterval(3600))
        #expect(info.usageWindows[0].refreshAt == now.addingTimeInterval(3600))
        #expect(info.usageWindows[0].scheduledReset == nil)
        #expect(info.usageWindows[1].scheduledReset == ChatAccessCache.date(of: "2027-01-15T02:00:01Z"))
        try await access.allowCredits(identity: "jwt", until: at(inAnHour))
        #expect(reported.credits.last??.mode == .using)
        #expect(reported.quotas.last.flatMap(RateLimitInfo.init)?.usageTitle == "Tinfoil Plus")
        #expect(reported.quotas.last?.usageWindows == info.usageWindows)
        try await access.renew(identity: "jwt")
        #expect(reported.quotas.last.flatMap(RateLimitInfo.init)?.usageTitle == "3-hour usage")
        #expect(reported.quotas.last?.usageWindows == [])
    }

    @Test func ultraUsesTheBillingMonthWithoutASessionWindow() throws {
        var budget: [String: Any] = ["plan": "ultra", "plan_name": " Tinfoil Premier ", "windows": [
            ["id": "month", "used_percent": 15, "resets_at": "2027-01-15T02:00:00Z"],
            ["id": "day", "window_hours": 36, "used_percent": 75, "resets_at": "2027-01-02T02:00:00Z"]
        ]]
        let usage = try #require(UsageWindow.parse(from: budget, allowAgentPlans: true))
        #expect(usage.plan.id == .ultra)
        #expect(usage.plan.title == "Tinfoil Premier")
        #expect(usage.windows.map(\.label) == ["36 hours", "Billing month"])
        #expect(UsageWindow.parse(from: budget, allowAgentPlans: false) == nil)
        for name in [nil, " \n", 123] as [Any?] {
            budget["plan_name"] = name
            let unnamed = try #require(UsageWindow.parse(from: budget, allowAgentPlans: true))
            #expect(unnamed.plan.title == "Usage")
            #expect(unnamed.windows == usage.windows)
        }
    }

    @Test func workspacesShowChatWindowsAndRefusePersonalProUsage() async throws {
        let chatQuota = """
        {"plan":"chat","plan_name":"Tinfoil Chat","resets_at":"\(inAnHour)","windows":[
          {"id":"month","used_percent":4,"resets_at":"2027-02-01T00:00:00Z","resets_in_full":true},
          {"id":"session","window_hours":3,"used_percent":40,"resets_at":"\(inAnHour)","resets_in_full":true},
          {"id":"day","window_hours":24,"used_percent":20,"resets_at":"2027-01-15T02:00:00Z","resets_in_full":true}
        ]}
        """
        let proQuota = """
        {"plan":"pro","resets_at":"\(inAnHour)","windows":[
          {"id":"session","used_percent":10,"resets_at":"\(inAnHour)","resets_in_full":true},
          {"id":"day","used_percent":5,"resets_at":"2027-01-15T02:00:00Z","resets_in_full":true},
          {"id":"month","used_percent":1,"resets_at":"2027-02-01T00:00:00Z","resets_in_full":true}
        ]}
        """
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"ws_chat","expires_at":"\#(inAnHour)","rate_limit":\#(chatQuota)}"#),
            answer(200, #"{"key":"ws_pro","expires_at":"\#(inAnHour)","rate_limit":\#(proQuota)}"#),
        ])
        let reported = Reported()
        let workspaceAccess = cache(plane, workspace: "org_acme", reported: reported)
        _ = try await workspaceAccess.get(identity: "jwt")
        let info = try #require(reported.quotas.first.flatMap(RateLimitInfo.init))
        let plan = try #require(info.usagePlan)
        #expect(plan.id == .chat)
        #expect(info.hasUsage)
        #expect(info.usageTitle == "Usage")
        #expect(info.usageWindows.map(\.id) == [.session, .day, .month])
        #expect(info.usageWindows.map(\.label) == ["3 hours", "24 hours", "Billing month"])
        #expect(info.usageWindows.map(\.usedPercent) == [40, 20, 4])

        // Organization workspaces never accept a Max plan payload.
        try await workspaceAccess.renew(identity: "jwt")
        #expect(reported.quotas.last?.usagePlan == nil)
        #expect(reported.quotas.last?.usageWindows == [])
    }

    @Test func anAccountWithoutASubscriptionFallsBackToItsFreeKey() async throws {
        let plane = ScriptedControlPlane([
            answer(402, #"{"error":"subscription required"}"#),
            answer(200, #"{"key":"free_1","is_free_tier":true,"expires_at":"\#(inAnHour)","rate_limit":{"max_requests":20,"remaining":19}}"#),
        ])
        let reported = Reported()
        let access = cache(plane, reported: reported)
        #expect(try await access.get(identity: "jwt") == "free_1")
        #expect(await plane.calls.map(\.path) == [Constants.API.SessionToken.chatPath, Constants.Harness.ChatAccess.freeKeyPath])
        #expect(reported.limits.first?.kind?.value1 == .freeDaily)
        #expect(reported.limits.first?.remaining == 19)
    }

    @Test func aWorkspacesTokenIsMintedForItsOrganization() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"tok_org","is_free_tier":false,"expires_at":"\#(inAnHour)"}"#),
        ])
        let access = cache(plane, workspace: "org_b")
        #expect(try await access.get(identity: "jwt") == "tok_org")
        #expect(await plane.calls == [.init(
            path: Constants.API.SessionToken.chatPath,
            query: [URLQueryItem(name: Constants.API.SessionToken.workspaceQuery, value: "org_b")],
            identity: "jwt"
        )])
    }

    @Test func aWorkspaceWithoutASeatNeverFallsBackToTheFreeKey() async throws {
        let plane = ScriptedControlPlane([
            answer(402, #"{"error":"no active seat","code":"CHAT_SEAT_REQUIRED"}"#),
            answer(200, #"{"key":"free_1","is_free_tier":true,"expires_at":"\#(inAnHour)"}"#),
        ])
        let access = cache(plane, workspace: "org_b")
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.seatRequired)
        #expect(refused?.action == .stop)
        // The refusal answers again without asking the control plane, and
        // never for the free key.
        let again = await failure { _ = try await access.get(identity: "jwt") }
        #expect(again == refused)
        #expect(await plane.calls.map(\.path) == [Constants.API.SessionToken.chatPath])
    }

    /// The token last minted for a workspace outlasts its expiry, an hourly
    /// cap, a refresh and a relaunch, so the workspace can still be read.
    @Test func aWorkspacesLastTokenOutlastsItsCapAndARelaunch() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"tok_org","expires_at":"\#(inAnHour)"}"#),
            answer(429, #"{"code":"HOURLY_LIMIT_REACHED","error":"Hourly limit reached"}"#),
        ])
        let store = MemoryTokenStore()
        let clock = Clock(now)
        let access = cache(plane, workspace: "org_b", gateStore: store, clock: clock)
        #expect(await access.workspaceGate() == nil)
        #expect(try await access.get(identity: "jwt") == "tok_org")
        clock.now = ChatAccessCache.date(of: inAnHour)!.addingTimeInterval(1)
        await access.reset()
        let capped = await failure { _ = try await access.get(identity: "jwt") }
        #expect(capped?.code == HarnessErrorCode.quotaExhausted)
        #expect(await access.workspaceGate() == "tok_org")
        let relaunched = cache(ScriptedControlPlane([]), workspace: "org_b", gateStore: store)
        #expect(await relaunched.workspaceGate() == "tok_org")
        #expect(await cache(ScriptedControlPlane([]), gateStore: store).workspaceGate() == nil)
    }

    @Test(arguments: [
        (402, #"{"error":"no active seat","code":"CHAT_SEAT_REQUIRED"}"#),
        (403, #"{"error":"suspended"}"#),
    ])
    func aRefusedSeatOrASuspensionTakesTheWorkspacesTokenAway(_ status: Int, _ body: String) async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"tok_org","expires_at":"\#(inAnHour)"}"#),
            answer(status, body),
        ])
        let store = MemoryTokenStore()
        let access = cache(plane, workspace: "org_b", gateStore: store)
        #expect(try await access.get(identity: "jwt") == "tok_org")
        _ = await failure { _ = try await access.get(identity: "jwt", refresh: true) }
        #expect(await access.workspaceGate() == nil)
        #expect(store.token == nil)
    }

    /// A seat the harness refused takes the token held away too: the next
    /// request asks the control plane again rather than reusing it.
    @Test func aSeatTheHarnessRefusedTakesTheTokenHeldAway() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"tok_org","expires_at":"\#(inAnHour)"}"#),
            answer(402, #"{"error":"no active seat","code":"CHAT_SEAT_REQUIRED"}"#),
        ])
        let store = MemoryTokenStore()
        let access = cache(plane, workspace: "org_b", gateStore: store)
        #expect(try await access.get(identity: "jwt") == "tok_org")
        await access.forgetGate()
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.seatRequired)
        #expect(await access.workspaceGate() == nil)
        #expect(store.token == nil)
    }

    @Test func aFreeKeyIsNeverAWorkspacesAccess() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"free_1","is_free_tier":true,"expires_at":"\#(inAnHour)"}"#),
        ])
        let access = cache(plane, workspace: "org_b")
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.upstreamRefused)
    }

    @Test func anHourlyCapIsKeptUntilItResets() async throws {
        let resets = "2027-01-15T00:30:00Z"
        let plane = ScriptedControlPlane([
            answer(429, #"{"code":"HOURLY_LIMIT_REACHED","error":"Hourly limit reached","resets_at":"\#(resets)","rate_limit":{"window_hours":4}}"#),
            answer(200, #"{"key":"tok_2","expires_at":"\#(inAnHour)"}"#),
        ])
        let reported = Reported()
        let clock = Clock(now)
        let access = cache(plane, reported: reported, clock: clock)
        let first = await failure { try await access.get(identity: "jwt") }
        #expect(first?.code == HarnessErrorCode.quotaExhausted)
        #expect(first?.action == .wait)
        #expect(first?.detail.kind == "hourly")
        #expect(first?.detail.resetsAt == resets)
        let detail = try #require(first?.detail)
        #expect(StreamErrorPresentation(detail, occurredAt: now).title == "4-hour usage limit reached")
        #expect(reported.limits.first?.remaining == 0)
        // The refusal answers again without asking the control plane.
        let second = await failure { try await access.get(identity: "jwt") }
        #expect(second == first)
        #expect(await plane.calls.count == 1)
        // Once it lifts, the control plane is asked again.
        clock.now = ChatAccessCache.date(of: resets)!.addingTimeInterval(1)
        #expect(try await access.get(identity: "jwt") == "tok_2")
        #expect(await plane.calls.count == 2)
    }

    @Test func aTransientFailureKeepsTheTokenHeld() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"tok_1","expires_at":"\#(inAnHour)"}"#),
            answer(503, #"{"error":"busy"}"#),
            answer(200, #"{"key":"tok_2","expires_at":"\#(inAnHour)"}"#),
        ])
        let access = cache(plane)
        #expect(try await access.get(identity: "jwt") == "tok_1")
        // Refreshing asks again; the busy answer is refused to the caller
        // that refreshed but leaves the token for everyone else.
        let refused = await failure { try await access.get(identity: "jwt", refresh: true) }
        #expect(refused?.code == HarnessErrorCode.upstreamRefused)
        #expect(refused?.action == .retry)
        #expect(try await access.get(identity: "jwt") == "tok_1")
        await access.reset()
        #expect(try await access.get(identity: "jwt") == "tok_2")
    }

    @Test func aSignedOutCallersFreeKeyIsCheckedAndKept() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"paid_1","is_free_tier":false,"expires_at":"\#(inAnHour)"}"#),
            answer(200, #"{"key":"free_2","is_free_tier":true,"expires_at":"\#(inAnHour)"}"#),
        ])
        let anonymous = AnonymousAccessCache(controlPlane: plane, now: { now })
        let refused = await failure { try await anonymous.get() }
        #expect(refused?.code == HarnessErrorCode.upstreamRefused)
        #expect(try await anonymous.get() == "free_2")
        #expect(try await anonymous.get() == "free_2")
        #expect(await plane.calls.count == 2)
        #expect(await plane.calls.allSatisfy { $0.identity == nil })
    }

    // MARK: - API credits past the hourly limit

    private let resets = "2027-01-15T00:30:00Z"
    private let billedToCredits = URLQueryItem(name: Constants.API.SessionToken.billingQuery, value: Constants.API.SessionToken.creditsBilling)

    private func atTheLimit(credits: String? = #"{"available":true,"balance_dollars":12.34}"#, resetsAt: String? = nil) -> ControlPlaneAnswer {
        answer(429, #"{"code":"HOURLY_LIMIT_REACHED","error":"Hourly limit reached","resets_at":"\#(resetsAt ?? resets)""# + (credits.map { #","credits":\#($0)}"# } ?? "}"))
    }

    private func paidWithCredits(_ key: String, expiresAt: String, resetsAt: String? = nil) -> ControlPlaneAnswer {
        answer(200, #"{"key":"\#(key)","expires_at":"\#(expiresAt)","is_free_tier":false,"billing":"credits","rate_limit":{"resets_at":"\#(resetsAt ?? resets)"},"credits":{"available":true,"balance_dollars":12.34}}"#)
    }

    private func at(_ time: String) -> Date {
        ChatAccessCache.date(of: time)!
    }

    @Test func automaticCreditsRespectWorkspaceChoicesAndLegacyExclusions() {
        let fields: JSON = .object([
            "api_credits_enabled_personal": .bool(false),
            "api_credits_enabled_org_b": .bool(true),
            "api_credits_workspaces": .array([.string("personal"), .string("org_a")]),
        ])
        #expect(!ChatCreditsPreference.enabled(metadata: fields, workspace: nil))
        #expect(ChatCreditsPreference.enabled(metadata: fields, workspace: "org_a"))
        #expect(ChatCreditsPreference.enabled(metadata: fields, workspace: "org_b"))
        #expect(!ChatCreditsPreference.enabled(metadata: fields, workspace: "org_c"))
        #expect(ChatCreditsPreference.enabled(metadata: nil, workspace: nil))
        #expect(!ChatCreditsPreference.enabled(metadata: .null, workspace: nil))
        #expect(!ChatCreditsPreference.enabled(metadata: .object(["api_credits_enabled_personal": .string("true")]), workspace: nil))
        #expect(ChatCreditsPreference.enabled(metadata: .object(["api_credits_enabled_org_b": .bool(false)]), workspace: nil))
        #expect(ChatCreditsPreference.patch(metadata: fields, workspace: "org_a", enabled: false) == .object([
            "api_credits_enabled_org_a": .bool(false),
            "api_credits_workspaces": .array([.string("org_b")]),
        ]))
        #expect(ChatCreditsPreference.patch(metadata: nil, workspace: nil, enabled: false) == .object([
            "api_credits_enabled_personal": .bool(false),
        ]))
    }

    @Test @MainActor func aConcurrentOptOutRepairsOnlyTheLegacyArray() async throws {
        let before: JSON = .object(["api_credits_workspaces": .array([.string("personal"), .string("org_a")])])
        var current: [String: JSON] = ["api_credits_enabled_personal": .bool(false)]
        var requests: [JSON] = []
        try await ChatCreditsPreference.save(metadata: before, workspace: "org_a", enabled: false) { patch in
            requests.append(patch)
            current.merge(try #require(patch.objectValue)) { _, new in new }
            return .object(current)
        }
        #expect(requests == [
            .object(["api_credits_enabled_org_a": .bool(false), "api_credits_workspaces": .array([.string("personal")])]),
            .object(["api_credits_workspaces": .array([])]),
        ])
        #expect(current["api_credits_enabled_personal"] == .bool(false))
        #expect(current["api_credits_enabled_org_a"] == .bool(false))
    }

    @Test func syncedChoiceNeverAuthorizesANewLimitAndDisablingDropsPaidAccess() async throws {
        actor Preference {
            var metadata = JSON.object([:])
            func set(_ value: Bool) { metadata = .object(["api_credits_enabled_org_b": .bool(value)]) }
        }
        let preference = Preference()
        let plane = ScriptedControlPlane([
            atTheLimit(),
            paidWithCredits("first", expiresAt: inAnHour),
            atTheLimit(resetsAt: inAnHour),
            paidWithCredits("next", expiresAt: inAnHour, resetsAt: inAnHour),
            atTheLimit(resetsAt: inAnHour),
        ])
        let clock = Clock(now)
        let access = ChatAccessCache(
            controlPlane: plane, workspace: "org_b",
            creditsPreference: { ChatCreditsPreference.enabled(metadata: await preference.metadata, workspace: "org_b") },
            onRateLimit: { _ in }, now: { clock.now }
        )
        let first = await failure { _ = try await access.get(identity: "jwt") }
        #expect(first?.code == HarnessErrorCode.quotaExhausted)
        try await access.allowCredits(identity: "jwt", until: at(resets))
        #expect(try await access.get(identity: "jwt") == "first")
        clock.now = at(resets).addingTimeInterval(1)
        let next = await failure { _ = try await access.get(identity: "jwt") }
        #expect(next?.code == HarnessErrorCode.quotaExhausted)
        try await access.allowCredits(identity: "jwt", until: at(inAnHour))
        #expect(try await access.get(identity: "jwt") == "next")
        await preference.set(false)
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.quotaExhausted)
        await preference.set(true)
        let stillWaiting = await failure { _ = try await access.get(identity: "jwt") }
        #expect(stillWaiting?.code == HarnessErrorCode.quotaExhausted)
        let org = URLQueryItem(name: Constants.API.SessionToken.workspaceQuery, value: "org_b")
        #expect(await plane.calls.map(\.query) == [[org], [org, billedToCredits], [org], [org, billedToCredits], [org]])
    }

    @Test func aStaleOfferAndAFailedConfirmationCannotAuthorizeALaterRequest() async throws {
        let plane = ScriptedControlPlane([
            atTheLimit(),
            atTheLimit(),
            answer(503, #"{"error":"busy"}"#),
            atTheLimit(),
        ])
        let access = cache(plane)
        _ = await failure { _ = try await access.get(identity: "jwt") }
        let mismatch = await failure { try await access.allowCredits(identity: "jwt", until: at(inAnHour)) }
        #expect(mismatch?.code == HarnessErrorCode.quotaExhausted)
        let refused = await failure { try await access.allowCredits(identity: "jwt", until: at(resets)) }
        #expect(refused?.code == HarnessErrorCode.upstreamRefused)
        let again = await failure { try await access.renew(identity: "jwt") }
        #expect(again?.code == HarnessErrorCode.quotaExhausted)
        #expect(await plane.calls.map(\.query) == [[], [], [billedToCredits], []])
    }

    @Test func aConsentAsksForCreditsOnlyUntilTheLimitResets() async throws {
        let plane = ScriptedControlPlane([
            atTheLimit(),
            paidWithCredits("tok_c1", expiresAt: "2027-01-15T00:10:00Z"),
            paidWithCredits("tok_c2", expiresAt: "2027-01-15T00:20:00Z"),
            answer(200, #"{"key":"tok_2","expires_at":"2027-01-15T02:00:00Z"}"#),
        ])
        let reported = Reported()
        let clock = Clock(now)
        let access = cache(plane, workspace: "org_b", reported: reported, clock: clock)
        _ = await failure { _ = try await access.get(identity: "jwt") }
        #expect(reported.credits.last == ChatCredits(mode: .offered, until: at(resets), balanceDollars: 12.34))

        try await access.allowCredits(identity: "jwt", until: at(resets))
        #expect(try await access.get(identity: "jwt") == "tok_c1")
        #expect(reported.credits.last == ChatCredits(mode: .using, until: at(resets), balanceDollars: 12.34))
        // Renewed before the limit resets, the access is still paid with
        // API credits; after, the subscription pays again.
        clock.now = at("2027-01-15T00:06:00Z")
        #expect(try await access.get(identity: "jwt") == "tok_c2")
        clock.now = at(resets).addingTimeInterval(1)
        #expect(try await access.get(identity: "jwt") == "tok_2")
        #expect(reported.credits.last == .some(nil))
        let workspace = URLQueryItem(name: Constants.API.SessionToken.workspaceQuery, value: "org_b")
        #expect(await plane.calls.map(\.query) == [[workspace], [workspace, billedToCredits], [workspace, billedToCredits], [workspace]])
    }

    /// Access paid with API credits may outlive the hourly limit it was
    /// minted past, but no new request carries it once the limit resets.
    @Test func accessPaidWithCreditsIsNotReusedOnceTheLimitResets() async throws {
        let plane = ScriptedControlPlane([
            atTheLimit(),
            paidWithCredits("tok_c", expiresAt: "2027-01-15T00:40:00Z"),
            answer(200, #"{"key":"tok_2","expires_at":"\#(inAnHour)"}"#),
        ])
        let clock = Clock(now)
        let access = cache(plane, clock: clock)
        _ = await failure { _ = try await access.get(identity: "jwt") }
        try await access.allowCredits(identity: "jwt", until: at(resets))
        clock.now = at("2027-01-15T00:29:00Z")
        #expect(try await access.get(identity: "jwt") == "tok_c")
        #expect(await plane.calls.count == 2)
        clock.now = at(resets).addingTimeInterval(1)
        #expect(try await access.get(identity: "jwt") == "tok_2")
        #expect(await plane.calls.map(\.query) == [[], [billedToCredits], []])
    }

    /// Usage counted after the offer can move the limit's reset later than
    /// the time the user allowed API credits until. They pay no later than
    /// that time, until the user allows the later offer.
    @Test func creditsPayNoLaterThanTheTimeAllowedWhenTheLimitResetsLater() async throws {
        let moved = "2027-01-15T01:30:00Z"
        let plane = ScriptedControlPlane([
            atTheLimit(),
            paidWithCredits("tok_c", expiresAt: "2027-01-15T00:40:00Z", resetsAt: moved),
            atTheLimit(resetsAt: moved),
        ])
        let reported = Reported()
        let clock = Clock(now)
        let access = cache(plane, reported: reported, clock: clock)
        _ = await failure { _ = try await access.get(identity: "jwt") }
        try await access.allowCredits(identity: "jwt", until: at(resets))
        #expect(reported.credits.last == ChatCredits(mode: .using, until: at(resets), balanceDollars: 12.34))
        clock.now = at("2027-01-15T00:29:00Z")
        #expect(try await access.get(identity: "jwt") == "tok_c")
        clock.now = at(resets).addingTimeInterval(1)
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.quotaExhausted)
        #expect(refused?.detail.kind == HarnessQuotaKind.hourly)
        #expect(reported.credits.last == ChatCredits(mode: .offered, until: at(moved), balanceDollars: 12.34))
        #expect(await plane.calls.map(\.query) == [[], [billedToCredits], []])
    }

    /// A workspace keeps reading with its last included token while new
    /// access is refused, never with one paid with API credits.
    @Test func accessPaidWithCreditsNeverBecomesTheWorkspacesGate() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"tok_org","expires_at":"\#(inAnHour)"}"#),
            atTheLimit(),
            paidWithCredits("tok_c", expiresAt: "2027-01-15T00:10:00Z"),
        ])
        let store = MemoryTokenStore()
        let access = cache(plane, workspace: "org_b", gateStore: store)
        #expect(try await access.get(identity: "jwt") == "tok_org")
        _ = await failure { _ = try await access.get(identity: "jwt", refresh: true) }
        try await access.allowCredits(identity: "jwt", until: at(resets))
        #expect(try await access.get(identity: "jwt") == "tok_c")
        #expect(await access.workspaceGate() == "tok_org")
        #expect(store.token == "tok_org")
    }

    /// Once the limit resets, chat is no longer shown as paid with API
    /// credits, even when the access minted after it could not be.
    @Test func paidWithCreditsEndsAtTheResetThoughTheNextMintFails() async throws {
        let plane = ScriptedControlPlane([
            atTheLimit(),
            paidWithCredits("tok_c", expiresAt: "2027-01-15T00:40:00Z"),
            answer(503, #"{"error":"busy"}"#),
        ])
        let reported = Reported()
        let clock = Clock(now)
        let access = cache(plane, reported: reported, clock: clock)
        _ = await failure { _ = try await access.get(identity: "jwt") }
        try await access.allowCredits(identity: "jwt", until: at(resets))
        #expect(reported.credits.last??.mode == .using)
        clock.now = at(resets).addingTimeInterval(1)
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.upstreamRefused)
        #expect(reported.credits.last == .some(nil))
    }

    /// Under the limit the control plane mints included access even when
    /// API credits are allowed, which ends paying with them.
    @Test func accessMintedWithoutBillingIsTheSubscriptionsAgain() async throws {
        let plane = ScriptedControlPlane([
            atTheLimit(),
            paidWithCredits("tok_c", expiresAt: "2027-01-15T00:10:00Z"),
            answer(200, #"{"key":"tok_1","expires_at":"\#(inAnHour)"}"#),
        ])
        let reported = Reported()
        let clock = Clock(now)
        let access = cache(plane, reported: reported, clock: clock)
        _ = await failure { _ = try await access.get(identity: "jwt") }
        try await access.allowCredits(identity: "jwt", until: at(resets))
        #expect(reported.credits.last??.mode == .using)
        #expect(try await access.get(identity: "jwt", refresh: true) == "tok_1")
        #expect(reported.credits.last == .some(nil))
        // Included access is kept past the limit the credits were for.
        clock.now = at(resets).addingTimeInterval(1)
        #expect(try await access.get(identity: "jwt") == "tok_1")
        #expect(await plane.calls.count == 3)
    }

    @Test func withoutACreditsMemberTheHourlyLimitIsAsBefore() async throws {
        let plane = ScriptedControlPlane([atTheLimit(credits: nil), atTheLimit(credits: nil)])
        let reported = Reported()
        let access = cache(plane, reported: reported)
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.quotaExhausted)
        #expect(refused?.detail.kind == HarnessQuotaKind.hourly)
        #expect(reported.credits == [nil])
        // Nothing was offered, so allowing credits asks for none.
        let again = await failure { try await access.allowCredits(identity: "jwt", until: at(resets)) }
        #expect(again == refused)
        #expect(await plane.calls.map(\.query) == [[], []])
    }

    @Test(arguments: [
        ("spend_limit", ChatCredits.Unavailable.spendLimit),
        ("insufficient_credits", .insufficientCredits),
        ("a_later_reason", .inactive),
    ])
    func creditsThatCannotPayAreNeverAskedFor(_ reason: String, _ read: ChatCredits.Unavailable) async throws {
        let plane = ScriptedControlPlane([
            atTheLimit(credits: #"{"available":false,"reason":"\#(reason)"}"#),
            atTheLimit(credits: #"{"available":false,"reason":"\#(reason)"}"#),
        ])
        let reported = Reported()
        let access = cache(plane, reported: reported)
        _ = await failure { _ = try await access.get(identity: "jwt") }
        #expect(reported.credits == [ChatCredits(mode: .unavailable(read), until: at(resets), balanceDollars: nil)])
        _ = await failure { try await access.allowCredits(identity: "jwt", until: at(resets)) }
        #expect(await plane.calls.map(\.query) == [[], []])
    }

    /// A reply that ended at the hourly limit has the access minted again,
    /// though the access held has not expired, so the offer shows.
    @Test func aReplyEndedAtTheLimitAsksWhetherCreditsCanPay() async throws {
        let plane = ScriptedControlPlane([
            answer(200, #"{"key":"tok_1","expires_at":"\#(inAnHour)"}"#),
            atTheLimit(),
        ])
        let reported = Reported()
        let access = cache(plane, reported: reported)
        let provider = HarnessCredentialProvider(identity: { _ in "jwt" }, chatAccess: access, anonymousAccess: AnonymousAccessCache(controlPlane: plane))
        #expect(try await access.get(identity: "jwt") == "tok_1")
        await provider.renewChatAccess(creditsRanOut: false)
        #expect(reported.credits.last??.mode == .offered)
        #expect(await plane.calls.count == 2)
    }

    /// API credits that ran out end the consent at once, before the limit
    /// resets: the access they paid for is not reused, and the next is
    /// minted without them.
    @Test func creditsThatRanOutEndTheConsent() async throws {
        let plane = ScriptedControlPlane([
            atTheLimit(),
            paidWithCredits("tok_c", expiresAt: "2027-01-15T00:10:00Z"),
            atTheLimit(credits: #"{"available":false,"reason":"insufficient_credits"}"#),
        ])
        let reported = Reported()
        let access = cache(plane, reported: reported)
        let provider = HarnessCredentialProvider(identity: { _ in "jwt" }, chatAccess: access, anonymousAccess: AnonymousAccessCache(controlPlane: plane))
        _ = await failure { _ = try await access.get(identity: "jwt") }
        try await provider.allowCredits(until: at(resets))
        #expect(try await access.get(identity: "jwt") == "tok_c")
        await provider.renewChatAccess(creditsRanOut: true)
        let refused = await failure { _ = try await access.get(identity: "jwt") }
        #expect(refused?.code == HarnessErrorCode.quotaExhausted)
        #expect(reported.credits.last == ChatCredits(mode: .unavailable(.insufficientCredits), until: at(resets), balanceDollars: nil))
        #expect(await plane.calls.map(\.query) == [[], [billedToCredits], []])
    }

    private func failure(_ body: () async throws -> Void) async -> HarnessError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? HarnessError
        }
    }
}
