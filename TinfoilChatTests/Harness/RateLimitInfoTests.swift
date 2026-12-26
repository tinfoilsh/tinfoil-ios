import Foundation
import Testing
@testable import TinfoilChat

struct RateLimitInfoTests {
    @Test func unlabeledUsageKeepsTheReportedPrecision() {
        for percent in [0.00000012, 99.99999999] {
            let window = UsageWindow(id: .day, usedPercent: percent, resetsAt: .distantFuture, resetsInFull: false)
            #expect(window.usedPercentLabel != "0%")
            #expect(window.usedPercentLabel != "100%")
            #expect(window.usedPercentLabel == "\(percent.formatted(.number.precision(.fractionLength(8))))%")
        }
    }

    @Test func onlyUnusedShortProWindowsWaitForFirstUse() {
        let reset = Date(timeIntervalSince1970: 1_767_225_600)
        #expect(UsageWindow(id: .session, usedPercent: 0, resetsAt: reset, resetsInFull: false).refreshAt == nil)
        #expect(UsageWindow(id: .day, usedPercent: 0, resetsAt: reset, resetsInFull: false).refreshAt == nil)
        #expect(UsageWindow(id: .session, usedPercent: 0.01, resetsAt: reset, resetsInFull: true).scheduledReset == reset)
        #expect(UsageWindow(id: .day, usedPercent: 0.01, resetsAt: reset, resetsInFull: true).scheduledReset == reset)
        #expect(UsageWindow(id: .month, usedPercent: 0, resetsAt: reset, resetsInFull: false).scheduledReset == reset)
    }

    @Test func invalidWindowHoursRejectThePayload() {
        let reset = "2027-02-01T00:00:00Z"
        for bad in [0, -3, true, 1.5] as [Any] {
            let payload: [String: Any] = [
                "plan": "chat",
                "windows": [
                    ["id": "session", "window_hours": bad, "used_percent": 10, "resets_at": reset, "resets_in_full": true],
                    ["id": "day", "used_percent": 5, "resets_at": reset, "resets_in_full": true],
                    ["id": "month", "used_percent": 1, "resets_at": reset, "resets_in_full": true],
                ],
            ]
            #expect(UsageWindow.parse(from: payload, allowAgentPlans: true) == nil)
        }
    }

    @Test func anHourlyPlanThatBudgetsTokensIsNotExhausted() {
        let minted = HarnessRateLimit(kind: .named(.hourly), inputTokens: .init(max: 1000, used: 10, remaining: 990))
        let info = RateLimitInfo(minted)
        #expect(info?.kind == .hourly)
        #expect(info?.usageTitle == "Usage")
        #expect(info?.hasTokenBudget == true)
        #expect(info?.exhausted == false)
    }

    @Test func aQuotaWithNoRequestsLeftIsExhausted() {
        #expect(RateLimitInfo(HarnessRateLimit(kind: .named(.hourly), maxRequests: 0, remaining: 0))?.exhausted == true)
        #expect(RateLimitInfo(HarnessRateLimit(kind: .named(.freeDaily), maxRequests: 20, remaining: 0))?.exhausted == true)
        #expect(RateLimitInfo(HarnessRateLimit(kind: .named(.freeDaily), maxRequests: 20, remaining: 3))?.exhausted == false)
    }

    @Test func requestLimitsShowUsageWithoutMistakingAnHourlyRefusalForABudget() throws {
        var limit = HarnessRateLimit(kind: .named(.freeDaily), maxRequests: 20, remaining: 3)
        let daily = try #require(RateLimitInfo(limit))
        #expect(daily.hasUsage)
        #expect(daily.requestsUsed == 17)
        limit.remaining = nil
        #expect(RateLimitInfo(limit)?.hasUsage == false)
        let refusal = ControlPlaneQuota.hourlyLimitReached(of: nil, resetsAt: nil)
        #expect(RateLimitInfo(refusal)?.hasUsage == false)
    }

    @Test func usageKeepsEachReportedBudgetAndItsReset() throws {
        let input = Components.Schemas.TokenBudget(max: 1000, used: 100, remaining: 900)
        let output = Components.Schemas.TokenBudget(max: 200, used: 180, remaining: 20)
        var limit = HarnessRateLimit(kind: .named(.hourly), resetsAt: "2026-01-01T00:00:00Z", inputTokens: input, outputTokens: output)
        let info = try #require(RateLimitInfo(limit))
        #expect(info.inputTokens == input)
        #expect(info.outputTokens == output)
        #expect(info.resetsAt == Date(timeIntervalSince1970: 1_767_225_600))

        limit.inputTokens = nil
        #expect(RateLimitInfo(limit)?.hasTokenBudget == true)
        limit.outputTokens = nil
        #expect(RateLimitInfo(limit)?.hasTokenBudget == false)
    }

    @Test func aQuotaOfAKindThisClientDoesNotKnowIsNotShown() throws {
        let limit = try JSONDecoder().decode(HarnessRateLimit.self, from: Data(#"{"kind":"weekly","maxRequests":20,"remaining":3}"#.utf8))
        #expect(RateLimitInfo(limit) == nil)
        #expect(RateLimitInfo(HarnessRateLimit(kind: nil)) == nil)
    }
}
