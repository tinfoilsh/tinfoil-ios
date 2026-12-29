import Foundation
import Testing
@testable import TinfoilChat

@Suite("Stream error presentation")
struct StreamErrorPresentationTests {
    private static func error(_ code: String, _ action: ErrorAction, kind: String? = nil, retryAfter: Int? = nil, resetsAt: String? = nil, upstreamCode: String? = nil) -> HarnessErrorBody {
        HarnessErrorBody(code: code, message: "service detail", action: action, kind: kind, retryAfter: retryAfter, resetsAt: resetsAt, upstreamCode: upstreamCode)
    }

    @Test func aBusyServiceIsResentOnceItsWaitHasPassed() {
        let shown = StreamErrorPresentation(Self.error(HarnessErrorCode.rateLimited, .retry, retryAfter: 7), occurredAt: nil)
        #expect(shown.kind == .busy)
        #expect(shown.offersRetry && shown.resends)
        #expect(shown.retryAfter == 7)
        #expect(shown.showsDetails)
    }

    @Test func replyLimitsUseTheHarnessExplanationForRefusalsAndQueuedTurns() throws {
        let data = Data("""
        {"type":"RUN_ERROR","code":"RATE_LIMITED","message":"diagnostic","action":"retry","retryAfter":8,
         "display":{"title":"Replies in progress","suggestion":"Wait for a reply to finish."}}
        """.utf8)
        let refusal = try JSONDecoder().decode(HarnessErrorBody.self, from: data)
        let queued = try JSONDecoder().decode(RunError.self, from: data)
        for error in [refusal, queued.error] {
            let shown = StreamErrorPresentation(error, occurredAt: nil)
            #expect(shown.title == "Replies in progress")
            #expect(shown.suggestion == "Wait for a reply to finish.")
            #expect(!shown.showsDetails)
            #expect(shown.offersRetry && shown.resends)
            #expect(shown.retryAfter == 8)
        }
    }

    @Test func anExhaustedQuotaOffersNoRetryAndOnlyTheFreeDailyOneAnUpgrade() {
        let resetsAt = "2026-10-28T15:00:00Z"
        let hourly = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .wait, kind: "hourly", resetsAt: resetsAt), occurredAt: nil)
        #expect(hourly.kind == .rateLimit && !hourly.offersRetry && !hourly.offersUpgrade)
        let time = ChatAccessCache.date(of: resetsAt)!.formatted(date: .omitted, time: .shortened)
        #expect(hourly.suggestion.contains(time))
        let daily = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .wait, kind: "free_daily"), occurredAt: nil)
        #expect(daily.offersUpgrade && !daily.offersRetry)
        // Only a free plan card leaves out the service's own message.
        #expect(hourly.showsDetails && !daily.showsDetails)
    }

    @Test func theFreeDailyLimitSaysWhenTheFreeMessagesComeBackWhenItKnows() {
        let resetsAt = "2026-10-28T15:00:00Z"
        let time = ChatAccessCache.date(of: resetsAt)!.formatted(date: .omitted, time: .shortened)
        let dated = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .wait, kind: "free_daily", resetsAt: resetsAt), occurredAt: nil)
        let undated = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .wait, kind: "free_daily"), occurredAt: nil)
        #expect(dated.suggestion.contains(time))
        #expect(dated.suggestion != undated.suggestion)
    }

    /// The app sells no API credits, so credits that ran out only ask to
    /// wait for the usage limit.
    @Test func creditsThatRanOutAskToWaitForTheUsageLimit() {
        let shown = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .stop, kind: HarnessQuotaKind.credits), occurredAt: nil)
        #expect(shown.kind == .rateLimit && !shown.offersRetry && !shown.offersUpgrade)
    }

    @Test func theDeepResearchLimitSaysWhenAnotherMayStartApartFromTheChatQuota() {
        let resetsAt = "2026-10-28T15:00:00Z"
        let research = StreamErrorPresentation(Self.error(HarnessErrorCode.researchLimitReached, .wait, retryAfter: 1_800, resetsAt: resetsAt), occurredAt: nil)
        let quota = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .wait, retryAfter: 1_800, resetsAt: resetsAt), occurredAt: nil)
        #expect(research.title != quota.title)
        let time = ChatAccessCache.date(of: resetsAt)!.formatted(date: .omitted, time: .shortened)
        #expect(research.suggestion == "You can start one Deep Research request an hour, and the next at \(time). You can still send regular messages.")
        #expect(!research.offersRetry && !research.offersUpgrade)

        let undated = StreamErrorPresentation(Self.error(HarnessErrorCode.researchLimitReached, .wait), occurredAt: nil)
        #expect(undated.suggestion == "You can start one Deep Research request an hour. You can still send regular messages.")
    }

    @Test func aKeyThisDeviceMustUnlockOffersUnlockNotRetry() {
        let shown = StreamErrorPresentation(Self.error(HarnessErrorCode.keyMismatch, .unlock), occurredAt: nil)
        #expect(shown.kind == .key && shown.offersUnlock && !shown.offersRetry)
    }

    @Test func aCodeThisClientDoesNotKnowIsExplainedByItsAction() {
        let revise = StreamErrorPresentation(Self.error("LATER_CODE", .revise), occurredAt: nil)
        #expect(revise.kind == .revise && !revise.offersRetry)
        let stop = StreamErrorPresentation(Self.error("LATER_CODE", .stop), occurredAt: nil)
        #expect(stop.kind == .refused && !stop.offersRetry)
        let retry = StreamErrorPresentation(Self.error("LATER_CODE", .retry), occurredAt: nil)
        #expect(retry.kind == .server && retry.offersRetry && !retry.resends)
    }

    @Test func aDroppedStreamIsAConnectionProblemThatResends() {
        let shown = StreamErrorPresentation(Self.error(HarnessErrorCode.streamInterrupted, .retry), occurredAt: nil)
        #expect(shown.kind == .connection && shown.resends)
    }

    @Test func aSignInRefusedThoughJustRenewedIsResentRatherThanSignedInAgain() {
        let shown = StreamErrorPresentation(HarnessErrorBody.signInUnconfirmed, occurredAt: nil)
        #expect(shown.kind == .connection)
        #expect(shown.offersRetry && shown.resends)
    }

    @Test func aChatServiceThatCouldNotBeVerifiedResendsTheMessageNeverSent() {
        let shown = StreamErrorPresentation(HarnessErrorBody.unverified, occurredAt: nil)
        #expect(shown.kind == .verification)
        #expect(shown.offersRetry && shown.resends)
    }

    @Test func anUnfinishedReplyOffersToAskForItAgain() {
        let shown = StreamErrorPresentation(HarnessErrorBody.unfinishedReply, occurredAt: nil)
        #expect(shown.kind == .unfinished && shown.offersRetry && !shown.resends)
    }

    @Test func aDocumentThatFailedToConvertShowsTheConvertersExplanation() {
        let shown = StreamErrorPresentation(Self.error(HarnessErrorCode.upstreamRefused, .revise, upstreamCode: "document_unreadable"), occurredAt: nil)
        #expect(shown.kind == .document)
        #expect(shown.suggestion == "service detail")
        #expect(!shown.offersRetry)
    }

    @Test func aChatWhoseEarlierMessagesCouldNotBeSummarizedOffersToTryAgain() {
        let shown = StreamErrorPresentation(Self.error(HarnessErrorCode.compactionFailed, .retry), occurredAt: nil)
        #expect(shown.kind == .compaction)
        #expect(shown.offersRetry && !shown.resends)
    }

    @Test func aConversationTooLongForTheModelAsksToChangeItRatherThanRetry() {
        let shown = StreamErrorPresentation(Self.error(HarnessErrorCode.contextTooLarge, .revise), occurredAt: nil)
        #expect(shown.kind == .contextLength && !shown.offersRetry)
    }

    /// A free plan restriction is explained by its code, and offers only the
    /// upgrade whatever its action asks.
    @Test func aFreePlanRestrictionExplainsEachCodeAndOffersOnlyTheUpgrade() {
        let knownCodes = [
            HarnessErrorCode.contextTooLarge,
            HarnessErrorCode.modelUnavailable,
            HarnessErrorCode.attachmentTooLarge,
            HarnessErrorCode.subscriptionRequired,
        ]
        var suggestions: Set<String> = []
        for code in knownCodes {
            let shown = StreamErrorPresentation(Self.error(code, .revise, kind: "free_chat"), occurredAt: nil)
            #expect(shown.kind == .freePlan)
            #expect(shown.offersUpgrade && !shown.offersRetry && !shown.resends && !shown.showsDetails)
            #expect(!shown.suggestion.isEmpty)
            suggestions.insert(shown.suggestion)
        }
        #expect(suggestions.count == knownCodes.count)

        let unknown = StreamErrorPresentation(Self.error("LATER_CODE", .retry, kind: "free_chat"), occurredAt: nil)
        #expect(unknown.kind == .freePlan)
        #expect(unknown.offersUpgrade && !unknown.offersRetry && !unknown.resends && !unknown.showsDetails)
        #expect(!unknown.suggestion.isEmpty)
    }

    /// A first message too long for the free plan is too long in a new chat
    /// as well, so its card asks for a shorter one instead.
    @Test func aFirstMessageTooLongForTheFreePlanAsksForAShorterOneRatherThanANewChat() {
        let free = Self.error(HarnessErrorCode.contextTooLarge, .revise, kind: "free_chat")
        #expect(StreamErrorPresentation(free, occurredAt: nil, firstMessage: true).suggestion != StreamErrorPresentation(free, occurredAt: nil).suggestion)
        // A subscriber's chat too long for the model says the same either way.
        let paid = Self.error(HarnessErrorCode.contextTooLarge, .revise)
        #expect(StreamErrorPresentation(paid, occurredAt: nil, firstMessage: true) == StreamErrorPresentation(paid, occurredAt: nil))
    }

    @Test func anOversizedFreeUploadKeepsItsExplanation() {
        let detail = Self.error("ATTACHMENT_TOO_LARGE", .revise, kind: "free_chat")
        let failure = ManagedFileError(fileName: "notes.txt", error: HarnessError(detail, status: 413))
        #expect(failure.message == detail.message)
    }

    @Test func bunkerMaxTurnsAndTimeoutUseStructuredNoticeWithoutRetry() throws {
        let dedicated = URL(string: "https://tinfoil.sh/bunkers")!
        let data = Data("""
        {"type":"RUN_ERROR","code":"MAX_TURNS","message":"This job reached the step limit","action":"stop","kind":"bunker",
         "display":{"title":"This job reached the step limit","suggestion":"Files made so far are still in this chat, so you can ask Chat to continue."}}
        """.utf8)
        let refusal = try JSONDecoder().decode(HarnessErrorBody.self, from: data)
        let runError = try JSONDecoder().decode(RunError.self, from: data)
        for error in [refusal, runError.error] {
            let shown = StreamErrorPresentation(error, occurredAt: nil, bunkerDedicatedUrl: dedicated)
            #expect(shown.kind == .bunkerLimit)
            #expect(shown.title == "This job reached the step limit")
            #expect(shown.suggestion == "Files made so far are still in this chat, so you can ask Chat to continue.")
            #expect(shown.dedicatedUrl == dedicated)
            #expect(!shown.offersRetry)
            #expect(!shown.showsDetails)
        }

        // Non-HTTPS URLs are ignored, and non-Bunker errors never carry dedicatedUrl.
        let unsafeUrl = StreamErrorPresentation(
            refusal,
            occurredAt: nil,
            bunkerDedicatedUrl: URL(string: "javascript:alert(1)")
        )
        #expect(unsafeUrl.dedicatedUrl == nil)

        let regularError = StreamErrorPresentation(
            Self.error(HarnessErrorCode.runTimeout, .retry),
            occurredAt: nil,
            bunkerDedicatedUrl: dedicated
        )
        #expect(regularError.kind != .bunkerLimit)
        #expect(regularError.dedicatedUrl == nil)

        let fallbackStepLimit = StreamErrorPresentation(
            Self.error(HarnessErrorCode.maxTurns, .stop, kind: "bunker"),
            occurredAt: nil
        )
        #expect(fallbackStepLimit.kind == .bunkerLimit)
        #expect(fallbackStepLimit.title == Constants.Bunker.maxTurnsFallbackTitle)
        #expect(fallbackStepLimit.suggestion == Constants.Bunker.limitFallbackSuggestion)
        #expect(!fallbackStepLimit.offersRetry)

        let fallbackTimeout = StreamErrorPresentation(
            Self.error(HarnessErrorCode.runTimeout, .stop, kind: "bunker"),
            occurredAt: nil
        )
        #expect(fallbackTimeout.kind == .bunkerLimit)
        #expect(fallbackTimeout.title == Constants.Bunker.runTimeoutFallbackTitle)
        #expect(fallbackTimeout.suggestion == Constants.Bunker.limitFallbackSuggestion)
        #expect(!fallbackTimeout.offersRetry)
    }
}
