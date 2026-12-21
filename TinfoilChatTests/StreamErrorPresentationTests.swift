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
    }

    @Test func anExhaustedQuotaOffersNoRetryAndOnlyTheFreeDailyOneAnUpgrade() {
        let resetsAt = "2026-10-28T15:00:00Z"
        let hourly = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .wait, kind: "hourly", resetsAt: resetsAt), occurredAt: nil)
        #expect(hourly.kind == .rateLimit && !hourly.offersRetry && !hourly.offersUpgrade)
        let time = ChatAccessCache.date(of: resetsAt)!.formatted(date: .omitted, time: .shortened)
        #expect(hourly.suggestion.contains(time))
        let daily = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .wait, kind: "free_daily"), occurredAt: nil)
        #expect(daily.offersUpgrade && !daily.offersRetry)
    }

    /// The app sells no API credits, so credits that ran out only ask to
    /// wait for the usage limit.
    @Test func creditsThatRanOutAskToWaitForTheUsageLimit() {
        let shown = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .stop, kind: HarnessQuotaKind.credits), occurredAt: nil)
        #expect(shown.kind == .rateLimit && !shown.offersRetry && !shown.offersUpgrade)
        #expect(shown.title == "API credits ran out")
        #expect(shown.suggestion == "Wait for your usage limit to reset.")
    }

    @Test func theDeepResearchLimitSaysWhenAnotherMayStartApartFromTheChatQuota() {
        let resetsAt = "2026-10-28T15:00:00Z"
        let research = StreamErrorPresentation(Self.error(HarnessErrorCode.researchLimitReached, .wait, retryAfter: 1_800, resetsAt: resetsAt), occurredAt: nil)
        let quota = StreamErrorPresentation(Self.error(HarnessErrorCode.quotaExhausted, .wait, retryAfter: 1_800, resetsAt: resetsAt), occurredAt: nil)
        #expect(research.title != quota.title)
        let time = ChatAccessCache.date(of: resetsAt)!.formatted(date: .omitted, time: .shortened)
        #expect(research.suggestion.contains(time))
        #expect(!research.offersRetry && !research.offersUpgrade)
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

    @Test(arguments: [
        (HarnessErrorCode.contextTooLarge, "This chat is too long for the free plan."),
        (HarnessErrorCode.modelUnavailable, "This model requires a subscription."),
        (HarnessErrorCode.subscriptionRequired, "This feature requires a subscription."),
    ])
    func aFreePlanRestrictionShowsFixedCopyAndOffersUpgrade(_ code: String, _ expected: String) {
        let shown = StreamErrorPresentation(Self.error(code, .revise, kind: "free_chat"), occurredAt: nil)
        #expect(shown.kind == .revise && shown.title == "Free plan limit")
        #expect(shown.suggestion.contains(expected) && shown.suggestion != "service detail")
        #expect(shown.offersUpgrade && !shown.offersRetry && !shown.resends)
    }

    @Test func anOversizedFreeUploadKeepsItsExplanation() {
        let detail = Self.error("ATTACHMENT_TOO_LARGE", .revise, kind: "free_chat")
        let failure = ManagedFileError(fileName: "notes.txt", error: HarnessError(detail, status: 413))
        #expect(failure.message == detail.message)
    }
}
