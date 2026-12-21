//
//  AssistantMessageActionPolicyTests.swift
//  TinfoilChatTests
//

import Testing
@testable import TinfoilChat

struct AssistantMessageActionPolicyTests {
    @Test func regenerationRequiresTheFinalIdleAssistantResponse() {
        #expect(AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: true,
            canGenerateInCurrentChat: true,
            isLoading: false,
            messageIndex: 1,
            isRateLimitError: false,
            isHourlyLimitError: false,
            isFreePlanLimit: false
        ))

        #expect(!AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: false,
            canGenerateInCurrentChat: true,
            isLoading: false,
            messageIndex: 1,
            isRateLimitError: false,
            isHourlyLimitError: false,
            isFreePlanLimit: false
        ))
        #expect(!AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: true,
            canGenerateInCurrentChat: true,
            isLoading: true,
            messageIndex: 1,
            isRateLimitError: false,
            isHourlyLimitError: false,
            isFreePlanLimit: false
        ))
        #expect(!AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: true,
            canGenerateInCurrentChat: false,
            isLoading: false,
            messageIndex: 1,
            isRateLimitError: false,
            isHourlyLimitError: false,
            isFreePlanLimit: false
        ))
        #expect(!AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: true,
            canGenerateInCurrentChat: true,
            isLoading: false,
            messageIndex: 0,
            isRateLimitError: false,
            isHourlyLimitError: false,
            isFreePlanLimit: false
        ))
    }

    @Test func dailyLimitKeepsUpgradeWhileHourlyLimitAllowsRegeneration() {
        #expect(!AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: true,
            canGenerateInCurrentChat: true,
            isLoading: false,
            messageIndex: 1,
            isRateLimitError: true,
            isHourlyLimitError: false,
            isFreePlanLimit: false
        ))
        #expect(AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: true,
            canGenerateInCurrentChat: true,
            isLoading: false,
            messageIndex: 1,
            isRateLimitError: true,
            isHourlyLimitError: true,
            isFreePlanLimit: false
        ))
    }

    /// A reply a free plan limit ended, such as a chat too long for the free
    /// plan, is not generated again: the limit refuses it until the user
    /// upgrades.
    @Test func aReplyAFreePlanLimitEndedIsNotGeneratedAgain() {
        #expect(!AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: true,
            canGenerateInCurrentChat: true,
            isLoading: false,
            messageIndex: 1,
            isRateLimitError: false,
            isHourlyLimitError: false,
            isFreePlanLimit: true
        ))
    }

    @Test func failedResponseContinuesWhatItStreamedOrStartsOver() {
        #expect(AssistantMessageActionPolicy.streamErrorRetry(
            canRegenerate: true,
            hasPartialResponse: true
        ) == .continueResponse)
        #expect(AssistantMessageActionPolicy.streamErrorRetry(
            canRegenerate: true,
            hasPartialResponse: false
        ) == .regenerate)
        #expect(AssistantMessageActionPolicy.streamErrorRetry(
            canRegenerate: false,
            hasPartialResponse: true
        ) == nil)
    }

    @Test func onlyTextOrToolCallsCanBeContinued() {
        var response = Message(role: .assistant, content: "")
        response.thoughts = "Thinking only"
        #expect(!response.hasContinuableResponse)

        response.toolCalls = [GenUIToolCall(id: "call_1", name: "widget", arguments: "{}")]
        #expect(response.hasContinuableResponse)

        #expect(Message(role: .assistant, content: "Partial").hasContinuableResponse)
        #expect(!Message(role: .user, content: "Question").hasContinuableResponse)
    }

    @Test func aReplyInAChatASafeguardFlaggedCanOnlyBeReported() {
        func actions(canReport: Bool, flagged: Bool) -> [AssistantMessageActionPolicy.MenuAction] {
            AssistantMessageActionPolicy.menuActions(
                canShare: true, canFork: true, canReport: canReport, canDelete: true, isSafeguardFlagged: flagged
            )
        }

        #expect(actions(canReport: true, flagged: false) == [.share, .fork, .report, .delete])
        #expect(actions(canReport: true, flagged: true) == [.report])
        #expect(actions(canReport: false, flagged: true).isEmpty)
    }
}
