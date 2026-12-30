//
//  MessageView.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.
//

import SwiftUI
import Textual
import SwiftMath
import UIKit
import TinfoilIcons

func shouldShowStreamError(message: Message) -> Bool {
    message.role == .assistant && message.streamError != nil
}

enum AssistantMessageActionPolicy {
    /// A reply a free plan limit ended is not generated again: the limit
    /// refuses it until the user upgrades.
    static func canRegenerate(
        isLastMessage: Bool,
        canGenerateInCurrentChat: Bool,
        isLoading: Bool,
        messageIndex: Int,
        isRateLimitError: Bool,
        isHourlyLimitError: Bool,
        isFreePlanLimit: Bool
    ) -> Bool {
        isLastMessage
            && canGenerateInCurrentChat
            && !isLoading
            && messageIndex > 0
            && (!isRateLimitError || isHourlyLimitError)
            && !isFreePlanLimit
    }

    enum MenuAction: Equatable {
        case share
        case fork
        case report
        case delete
    }

    /// What a reply's More actions menu offers, in order. In a chat a
    /// safeguard flagged, the reply can only be reported.
    static func menuActions(
        canShare: Bool,
        canFork: Bool,
        canReport: Bool,
        canDelete: Bool,
        isSafeguardFlagged: Bool
    ) -> [MenuAction] {
        if isSafeguardFlagged { return canReport ? [.report] : [] }
        let offered: [(MenuAction, Bool)] = [(.share, canShare), (.fork, canFork), (.report, canReport), (.delete, canDelete)]
        return offered.filter(\.1).map(\.0)
    }

    enum StreamErrorRetry: Equatable {
        case continueResponse
        case regenerate
    }

    /// The retry offered on a failed response's error box. A response with
    /// something to resume is continued; otherwise it is generated again.
    static func streamErrorRetry(
        canRegenerate: Bool,
        hasPartialResponse: Bool
    ) -> StreamErrorRetry? {
        guard canRegenerate else { return nil }
        return hasPartialResponse ? .continueResponse : .regenerate
    }
}

private struct MessageSecurityMetadataView: View {
    let modelDisplayName: String?
    let isDarkMode: Bool

    private var trimmedModelDisplayName: String? {
        guard let name = modelDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    var body: some View {
        HStack(spacing: 4) {
            if let trimmedModelDisplayName {
                Text(trimmedModelDisplayName)
                    .font(.caption2)
                Text("·")
                    .font(.caption2)
            }
            HStack(spacing: 3) {
                Image(tinfoil: .lock)
                    .font(.system(size: Constants.MessageMetadata.iconSize))
                Text("Encrypted")
                    .font(.system(size: Constants.MessageMetadata.encryptedFontSize))
            }
        }
        .foregroundStyle(isDarkMode ? Color.white.opacity(0.5) : Color.black.opacity(0.5))
        .accessibilityElement(children: .combine)
    }
}

/// What a message's row shows of the chat around it. The row redraws when
/// its message or this changes, rather than on every change of the chat.
struct MessageRowContext: Equatable {
    var canGenerateInCurrentChat = false
    var isChatLoading = false
    var isEditingMessage = false
    var hasPendingAttachments = false
    var isSafeguardFlagged = false
    var canDelete = false
    var canFork = false
    var canReport = false
    var canQuote = false
    var canUseReadAloud = false
    var chatId: String?
    var downloadingAttachmentId: String?
    var promotionProjectId: String?
    var genUIRetryStates: [String: GenUIRetryState] = [:]
    /// The answers of the row's questions widgets, by widget call.
    var answers: [String: GenUIAnswersState] = [:]
    /// The user's answers to the row's connector calls that wait for their
    /// approval, as they are sent, by call.
    var connectorApprovals: [String: ConnectorApprovalState] = [:]
    /// The latest versions of the artifacts the row's cards drew that
    /// another version followed, by widget call.
    var artifactVersions: [String: ArtifactCardVersion] = [:]
    /// The open chat's error, which only the row that failed shows.
    var failure: HarnessErrorBody?
    var failureAt: Date?
    /// The error ended a compaction the user asked for, not a reply.
    var compactionFailed = false
    /// The error ended the turn that sent the chat's first message.
    var firstMessageFailed = false
    /// Dedicated Bunker URL for longer jobs, attached to Bunker limit errors.
    var bunkerDedicatedUrl: URL?

    @MainActor init(_ viewModel: ChatViewModel, message: Message, messageIndex: Int, isRenderingStream: Bool) {
        canGenerateInCurrentChat = viewModel.canGenerateInCurrentChat
        isChatLoading = viewModel.isLoading || viewModel.session?.voice != nil
        isEditingMessage = viewModel.messageEditSession != nil
        hasPendingAttachments = !viewModel.pendingAttachments.isEmpty || viewModel.heldMessage != nil
        isSafeguardFlagged = viewModel.isCurrentChatSafeguardFlagged
        canDelete = viewModel.canDeleteMessage(id: message.id)
        canFork = viewModel.canForkMessage(at: messageIndex)
        canReport = viewModel.canReportReply(message)
        canQuote = viewModel.canQuote
        canUseReadAloud = viewModel.canUseReadAloud
        chatId = viewModel.currentChat?.id
        downloadingAttachmentId = viewModel.downloadingAttachmentId
        promotionProjectId = viewModel.canPromoteCurrentChatToActiveProject ? viewModel.activeProject?.id : nil
        for toolCall in message.toolCalls {
            if let state = viewModel.genUIRetryState(toolCallId: toolCall.id) { genUIRetryStates[toolCall.id] = state }
            if toolCall.name == QuestionSet.widgetName {
                answers[toolCall.id] = viewModel.answersState(of: toolCall, isRenderingStream: isRenderingStream)
            }
            if toolCall.name == HarnessArtifacts.widgetName {
                artifactVersions[toolCall.id] = viewModel.artifactVersion(
                    messageId: viewModel.messageId(ofRow: message.id), toolCallId: toolCall.id
                )
            }
        }
        for call in message.connectorCalls {
            if let state = viewModel.connectorApprovalState(callId: call.id) { connectorApprovals[call.id] = state }
        }
        if shouldShowStreamError(message: message), let shown = viewModel.shownFailure {
            failure = shown.error
            failureAt = shown.at
            compactionFailed = viewModel.compactionFailed
            firstMessageFailed = viewModel.lastTurnSentFirstMessage
            bunkerDedicatedUrl = viewModel.bunkerDedicatedUrl
        }
    }
}

struct MessageView: View, Equatable {
    let message: Message
    let isDarkMode: Bool
    let isLastMessage: Bool
    let isLoading: Bool
    let messageIndex: Int
    let stepExpansion: WorkStepExpansion
    let context: MessageRowContext
    /// Carries out the row's actions. The row does not observe it: what it
    /// shows of the chat comes in its context.
    let viewModel: TinfoilChat.ChatViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showLongMessageSheet = false
    @State private var selectLongMessageOnPresentation = false
    @State private var userTextSelectionRequest = 0
    @State private var showRawContentModal = false
    @State private var showSourcesSheet = false
    @State private var showShareSheet = false
    @State private var showDeleteConfirmation = false
    @State private var messagePendingDeletion: (chatId: String, messageId: String)?
    @State private var reportForm: ReplyReportForm?
    @State private var reportWasSent = false

    static func == (lhs: MessageView, rhs: MessageView) -> Bool {
        lhs.message == rhs.message
            && lhs.isDarkMode == rhs.isDarkMode
            && lhs.isLastMessage == rhs.isLastMessage
            && lhs.isLoading == rhs.isLoading
            && lhs.messageIndex == rhs.messageIndex
            && lhs.stepExpansion === rhs.stepExpansion
            && lhs.context == rhs.context
            && lhs.viewModel === rhs.viewModel
    }

    private var isAnyMessageSheetPresented: Bool {
        showLongMessageSheet || showRawContentModal || showSourcesSheet || showShareSheet || reportForm != nil
    }

    private var inlineAssistantTextSelectionEnabled: Bool {
        guard !isRenderingStream else { return false }
        return message.content.count <= Constants.Rendering.maxInlineSelectionCharacters
    }

    private var isRenderingStream: Bool {
        isLoading && isLastMessage
    }

    private var canUseUserMessageActions: Bool {
        context.canGenerateInCurrentChat
            && !context.isChatLoading
            && !context.isEditingMessage
            && !context.hasPendingAttachments
    }

    private var canShowUserMessageMenu: Bool {
        !context.isSafeguardFlagged
            && !context.isChatLoading
            && !context.isEditingMessage
    }

    /// A spoken question of several people shows each one's words apart. A
    /// very long one stays collapsed as any long message does.
    private var showsSpeakers: Bool {
        message.role == .user && !message.spoken.isEmpty && !message.shouldDisplayAsAttachment
    }

    /// The user's words sit in one bubble, unless each speaker has their own.
    private var showsUserBubble: Bool {
        message.role == .user && !message.content.isEmpty && !showsSpeakers
    }

    private func forkFromHere() {
        Task { await viewModel.forkChat(throughMessageIndex: messageIndex) }
    }

    /// Continuing a reply drops the messages after it, so only the last
    /// reply the service stopped offers it: one with something to go on
    /// from, or one the model ran out of room for, even as it reasoned.
    private var canContinueStoppedReply: Bool {
        ((message.replyStop == .stopped && message.hasContinuableResponse) || message.replyStop == .truncated)
            && isLastMessage
            && context.canGenerateInCurrentChat
            && !context.isChatLoading
    }

    private var canShareAssistantMessage: Bool {
        message.hasVisibleAssistantContent && isLastMessage && !context.isChatLoading
    }

    private var canDeleteMessage: Bool {
        context.canDelete
    }

    private var assistantMenuActions: [AssistantMessageActionPolicy.MenuAction] {
        AssistantMessageActionPolicy.menuActions(
            canShare: canShareAssistantMessage,
            canFork: context.canFork,
            canReport: context.canReport,
            canDelete: canDeleteMessage,
            isSafeguardFlagged: context.isSafeguardFlagged
        )
    }

    private var showsAssistantMoreMenu: Bool {
        !assistantMenuActions.isEmpty
    }

    private var canRegenerateAssistantResponse: Bool {
        AssistantMessageActionPolicy.canRegenerate(
            isLastMessage: isLastMessage,
            canGenerateInCurrentChat: context.canGenerateInCurrentChat,
            isLoading: context.isChatLoading,
            messageIndex: messageIndex,
            isRateLimitError: message.isRateLimitError,
            isHourlyLimitError: message.isHourlyLimitError,
            isFreePlanLimit: streamErrorPresentation?.kind == .freePlan
        )
    }

    private var hasVisibleStreamError: Bool {
        shouldShowStreamError(message: message)
    }

    /// How the row's error card explains the open chat's error.
    private var streamErrorPresentation: StreamErrorPresentation? {
        guard hasVisibleStreamError, let failure = context.failure else { return nil }
        return StreamErrorPresentation(
            failure,
            occurredAt: context.failureAt,
            compactTurn: context.compactionFailed,
            firstMessage: context.firstMessageFailed,
            bunkerDedicatedUrl: context.bunkerDedicatedUrl
        )
    }

    private var streamErrorRetry: AssistantMessageActionPolicy.StreamErrorRetry? {
        guard hasVisibleStreamError else { return nil }
        // A failed compaction compacts again; the reply above it is whole.
        return AssistantMessageActionPolicy.streamErrorRetry(
            canRegenerate: canRegenerateAssistantResponse,
            hasPartialResponse: message.hasContinuableResponse && !context.compactionFailed
        )
    }

    /// resends says the turn never reached the chat service, so retrying
    /// sends the message again.
    private func streamErrorRetryButton(resends: Bool) -> ErrorMessageView.Retry? {
        switch streamErrorRetry {
        case .continueResponse:
            return ErrorMessageView.Retry(
                label: Constants.MessageActions.continueLabel,
                icon: Constants.MessageActions.continueIcon
            ) {
                viewModel.continueLastResponse()
            }
        case .regenerate:
            return ErrorMessageView.Retry(
                label: resends ? Constants.MessageActions.resendLabel : Constants.MessageActions.tryAgainLabel,
                icon: Constants.MessageActions.tryAgainIcon
            ) {
                viewModel.retryLastResponse()
            }
        case nil:
            return nil
        }
    }

    /// What a selection of the reply's text offers besides copying and
    /// sharing it: quoting it for the next message, where one can be sent.
    private var selectionActions: [TextSelectionAction] {
        guard message.role == .assistant, context.canQuote else { return [] }
        return [
            TextSelectionAction(Constants.Quote.actionLabel, image: UIImage(tinfoil: Constants.Quote.icon)) { [viewModel] selection in
                viewModel.quote(selection)
            }
        ]
    }

    private var showsAssistantActionSection: Bool {
        message.role == .assistant && !isRenderingStream && (message.hasVisibleAssistantContent || canDeleteMessage)
    }

    @ViewBuilder
    private var deleteMessageButton: some View {
        if canDeleteMessage {
            Button(role: .destructive) {
                guard let chatId = viewModel.currentChat?.id else { return }
                messagePendingDeletion = (chatId: chatId, messageId: message.id)
                showDeleteConfirmation = true
            } label: {
                Label(Constants.MessageActions.deleteLabel, tinfoil: Constants.MessageActions.deleteIcon)
            }
        }
    }

    /// A question that asked for deep research wears the lip on its top
    /// bubble: its answers when it sent any, otherwise its text.
    private var showsResearchLipOnText: Bool {
        message.role == .user && message.isResearch && message.answers.isEmpty && !message.content.isEmpty
    }

    /// Secondary actions for assistant messages live behind an ellipsis so the
    /// inline row stays short enough for narrow screens.
    private var assistantMoreMenu: some View {
        Menu {
            ForEach(assistantMenuActions, id: \.self) { action in
                switch action {
                case .share:
                    Button {
                        showShareSheet = true
                    } label: {
                        Label(
                            Constants.MessageActions.shareLabel,
                            tinfoil: Constants.MessageActions.shareIcon
                        )
                    }
                case .fork:
                    Button(action: forkFromHere) {
                        Label(
                            Constants.ChatFork.actionLabel,
                            tinfoil: Constants.ChatFork.actionIcon
                        )
                    }
                case .report:
                    Button {
                        reportForm = viewModel.replyReportForm(for: message)
                    } label: {
                        Label(
                            Constants.ReplyReports.actionLabel,
                            tinfoil: Constants.ReplyReports.actionIcon
                        )
                    }
                case .delete:
                    deleteMessageButton
                }
            }
        } label: {
            Image(tinfoil: Constants.MessageActions.moreIcon)
                .font(.system(size: Constants.MessageActions.iconSize))
                .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5))
                .frame(
                    width: Constants.MessageActions.buttonSize,
                    height: Constants.MessageActions.buttonSize
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(Constants.MessageActions.moreLabel)
        .accessibleHitTarget()
    }

    /// Runs of adjacent segments collapsed for inline rendering. Adjacent
    /// searches/fetches are merged into one row so long tool-call chains
    /// don't stack N full-height pills in the chat, and a run of two or
    /// more trace rows (thinking, searches, fetches) collapses further
    /// into a single `.work` row summarizing the whole run.
    enum InlineSegmentRun {
        case text(String, isTrailing: Bool)
        case step(WorkStep)
        case toolCall(GenUIToolCall)
        case connectorCall(ConnectorCallState)
        case steerNote(ResearchSteerState)
        case work(WorkRun)
    }

    struct IdentifiedInlineSegmentRun: Identifiable {
        let id: String
        let run: InlineSegmentRun
    }

    static func inlineSegmentRuns(from segments: [MessageSegment], message: Message) -> [IdentifiedInlineSegmentRun] {
        let lastTextIndex: Int? = {
            for i in segments.indices.reversed() {
                if case .text(let text) = segments[i],
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return i }
            }
            return nil
        }()

        var runs: [IdentifiedInlineSegmentRun] = []
        // Trace steps accumulated since the last visible text / tool call.
        var work: [WorkStep] = []
        var workStartIndex: Int?
        var searchBuffer: [WebSearchInstance] = []
        var fetchBuffer: [URLFetchState] = []
        var pendingText: [(index: Int, text: String)] = []

        func flushSearches() {
            guard !searchBuffer.isEmpty else { return }
            work.append(.webSearches(searchBuffer))
            searchBuffer.removeAll()
        }
        func flushFetches() {
            guard !fetchBuffer.isEmpty else { return }
            work.append(.urlFetches(fetchBuffer))
            fetchBuffer.removeAll()
        }
        func noteWorkStart(_ index: Int) {
            if workStartIndex == nil { workStartIndex = index }
        }
        func absorbPendingText() {
            guard !pendingText.isEmpty else { return }
            flushSearches()
            flushFetches()
            for entry in pendingText {
                work.append(.note(entry.text))
            }
            pendingText.removeAll()
        }
        func flushPendingText() {
            guard !pendingText.isEmpty else { return }
            for entry in pendingText {
                runs.append(IdentifiedInlineSegmentRun(
                    id: "text:\(entry.index)",
                    run: .text(entry.text, isTrailing: entry.index == lastTextIndex)
                ))
            }
            pendingText.removeAll()
        }
        func flushWork() {
            flushSearches()
            flushFetches()
            defer {
                work.removeAll()
                workStartIndex = nil
                flushPendingText()
            }
            guard let startIndex = workStartIndex, let first = work.first else { return }
            // A lone step and the run it grows into share an id, so the row
            // stays open as steps join it. A research shows as a run from its
            // first step.
            let run: InlineSegmentRun
            if work.count > 1 || message.isResearch {
                run = .work(WorkRun(steps: work, isResearch: message.isResearch))
            } else if case .connectorCall(let call) = first {
                run = .connectorCall(call)
            } else {
                run = .step(first)
            }
            runs.append(IdentifiedInlineSegmentRun(id: "work:\(startIndex):\(first.id)", run: run))
        }

        for (index, segment) in segments.enumerated() {
            switch segment {
            case .text(let text):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if !work.isEmpty || !searchBuffer.isEmpty || !fetchBuffer.isEmpty {
                    pendingText.append((index, text))
                } else {
                    runs.append(IdentifiedInlineSegmentRun(
                        id: "text:\(index)",
                        run: .text(text, isTrailing: index == lastTextIndex)
                    ))
                }
            case .thinking(let content, let isThinking, let duration, let startedAt):
                // A closed, empty thought renders nothing and must not split a run.
                guard isThinking || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                absorbPendingText()
                flushSearches()
                flushFetches()
                noteWorkStart(index)
                work.append(.thinking(
                    content: content,
                    isThinking: isThinking,
                    duration: duration,
                    startedAt: startedAt
                ))
            case .webSearch(let searchId):
                if let instance = message.webSearches?.first(where: { $0.id == searchId }) {
                    absorbPendingText()
                    flushFetches()
                    noteWorkStart(index)
                    searchBuffer.append(instance)
                }
            case .urlFetch(let fetchId):
                if let fetch = message.urlFetches.first(where: { $0.id == fetchId }) {
                    absorbPendingText()
                    flushSearches()
                    noteWorkStart(index)
                    fetchBuffer.append(fetch)
                }
            case .toolCall(let toolCallId):
                flushWork()
                if let toolCall = message.toolCalls.first(where: { $0.id == toolCallId }) {
                    runs.append(IdentifiedInlineSegmentRun(
                        id: "toolcall:\(index):\(toolCall.id)",
                        run: .toolCall(toolCall)
                    ))
                }
            case .connectorCall(let callId):
                guard let call = message.connectorCalls.first(where: { $0.id == callId }) else { continue }
                if call.status != .failed, call.approval == nil || call.approval == .approved {
                    absorbPendingText()
                    flushSearches()
                    flushFetches()
                    noteWorkStart(index)
                    work.append(.connectorCall(call))
                    continue
                }
                // A call stands on its own row, so one that waits for the
                // user's approval is never folded into a run of steps.
                flushWork()
                runs.append(IdentifiedInlineSegmentRun(
                    id: "connector:\(index):\(call.id)",
                    run: .connectorCall(call)
                ))
            case .bunkerStep(let stepId):
                guard let step = message.bunkerSteps.first(where: { $0.id == stepId }) else { continue }
                absorbPendingText()
                flushSearches()
                flushFetches()
                noteWorkStart(index)
                work.append(.bunkerStep(step))
            case .researchSubtopics(let stepId):
                guard let step = message.researchSubtopics.first(where: { $0.id == stepId }) else { continue }
                absorbPendingText()
                flushSearches()
                flushFetches()
                noteWorkStart(index)
                work.append(.researchSubtopics(step))
            case .researchSteer(let stepId):
                guard let step = message.researchSteers.first(where: { $0.id == stepId }) else { continue }
                if message.isResearch {
                    absorbPendingText()
                    flushSearches()
                    flushFetches()
                    noteWorkStart(index)
                    work.append(.researchSteer(step))
                } else {
                    absorbPendingText()
                    flushWork()
                    runs.append(IdentifiedInlineSegmentRun(
                        id: "steer:\(index):\(step.id)",
                        run: .steerNote(step)
                    ))
                }
            }
        }
        flushWork()
        if message.isResearch {
            return coalesceResearchWorkRuns(runs)
        }
        return runs
    }

    private static func coalesceResearchWorkRuns(_ runs: [IdentifiedInlineSegmentRun]) -> [IdentifiedInlineSegmentRun] {
        let workIndices = runs.indices.filter {
            if case .work = runs[$0].run { return true }
            return false
        }
        guard workIndices.count > 1, let firstWorkIndex = workIndices.first else { return runs }
        var combined: [WorkStep] = []
        var kept: [IdentifiedInlineSegmentRun] = []
        for (index, entry) in runs.enumerated() {
            if case .work(let workRun) = entry.run {
                for step in workRun.steps {
                    if case .webSearches(let nextGroup) = step,
                       case .webSearches(let prevGroup) = combined.last {
                        combined[combined.count - 1] = .webSearches(prevGroup + nextGroup)
                    } else if case .urlFetches(let nextGroup) = step,
                              case .urlFetches(let prevGroup) = combined.last {
                        combined[combined.count - 1] = .urlFetches(prevGroup + nextGroup)
                    } else {
                        combined.append(step)
                    }
                }
                if index == firstWorkIndex {
                    kept.append(entry)
                }
            } else {
                kept.append(entry)
            }
        }
        let targetId = runs[firstWorkIndex].id
        if let position = kept.firstIndex(where: { $0.id == targetId }) {
            kept[position] = IdentifiedInlineSegmentRun(
                id: targetId,
                run: .work(WorkRun(steps: combined, isResearch: true))
            )
        }
        return kept
    }

    static func rawResponseContent(for message: Message) -> String {
        if message.thoughts != nil {
            return message.content.hasPrefix("<think>") ? "" : message.content
        }
        if message.content.hasPrefix("<think>") {
            let tagSuffix = "</think>"
            if let endTagRange = message.content.range(of: tagSuffix) {
                return String(message.content[endTagRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return message.content
    }

    static func visibleResponseContent(for message: Message) -> String {
        message.foldedOutputContent() ?? rawResponseContent(for: message)
    }

    static func isWorkRunActive(
        _ run: WorkRun,
        id: String,
        in runs: [IdentifiedInlineSegmentRun],
        isRenderingStream: Bool
    ) -> Bool {
        guard isRenderingStream else { return false }
        if id == runs.last?.id || run.steps.contains(where: \.isInFlight) { return true }
        guard run.isResearch else { return false }
        guard let workIndex = runs.firstIndex(where: { $0.id == id }) else { return false }
        let hasPostWorkOutput = runs[(workIndex + 1)...].contains { entry in
            switch entry.run {
            case .text:
                return true
            case .toolCall(let call):
                return GenUIToolCallPresentation.showsPlaceholder(
                    arguments: call.arguments,
                    isRenderingStream: true
                )
            case .connectorCall(let call):
                return call.status == .running
            case .step, .work, .steerNote:
                return false
            }
        }
        return !hasPostWorkOutput
    }

    /// Whether the indicator below a streaming reply shows: under its text, a
    /// widget or a step that has settled. A reply nothing has arrived of
    /// shows its waiting dots instead, and one whose latest row is a step
    /// still working shows that in the step's header.
    static func showsIndicatorBelowReply(_ message: Message, isRenderingStream: Bool) -> Bool {
        guard message.role == .assistant, isRenderingStream else { return false }
        let segments = message.segments ?? []
        guard !message.content.isEmpty || message.thoughts != nil || message.isThinking || !segments.isEmpty else {
            return false
        }
        if !segments.isEmpty {
            let runs = inlineSegmentRuns(from: segments, message: message)
            let hasActiveWork = runs.contains { entry in
                if case .work(let run) = entry.run {
                    return isWorkRunActive(run, id: entry.id, in: runs, isRenderingStream: true)
                }
                if case .steerNote = runs.last?.run, case .step(let step) = entry.run {
                    return step.isInFlight
                }
                return false
            }
            if hasActiveWork {
                if case .text = runs.last?.run { return true }
                return false
            }
            switch runs.last?.run {
            case .work:
                // A run that is the latest row stays live until text follows it.
                return false
            case .step(let step):
                return !step.isInFlight
            case .connectorCall(let call):
                // A call still running, or waiting for the user, says so in
                // its own row.
                return call.status != .running
            case .text, .toolCall, .steerNote, nil:
                return true
            }
        }
        // A reply without segments shows its steps above its text.
        if message.content.hasPrefix("<think>") { return message.content.contains("</think>") }
        guard message.content.isEmpty else { return true }
        let isSearching = message.webSearchState?.status == .searching
        let isFetching = message.urlFetches.contains { $0.status == .fetching }
        return !(message.isThinking || isSearching || isFetching)
    }

    /// Renders ordered message segments (text and inline event refs) in the
    /// order they streamed. Each text segment is rendered via the same
    /// markdown pipeline as the non-segmented path; event segments resolve
    /// through the message's `webSearches` / `urlFetches` maps. Adjacent
    /// same-kind event segments are grouped into one row.
    @ViewBuilder
    private func inlineSegmentsView(segments: [MessageSegment]) -> some View {
        let runs = Self.inlineSegmentRuns(from: segments, message: message)
        let runningBunkerSteps = (isRenderingStream && !message.isResearch) ? message.bunkerSteps.count : 0
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(runs.enumerated()), id: \.element.id) { index, identifiedRun in
                let isLastRun = index == runs.count - 1
                switch identifiedRun.run {
                case .text(let text, let isTrailing):
                    let isStreamingText = isTrailing && isRenderingStream
                    LaTeXMarkdownView(
                        content: text,
                        isDarkMode: isDarkMode,
                        isStreaming: isStreamingText,
                        textSelectionEnabled: inlineAssistantTextSelectionEnabled,
                        citationUrls: citationUrls
                    )
                        .equatable()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transaction { transaction in
                            transaction.animation = nil
                        }
                case .step(let step):
                    let stepActive = isRenderingStream && step.isInFlight
                    let stepCount = (isLastRun || stepActive) ? runningBunkerSteps : 0
                    workStepBox(
                        step,
                        rowId: identifiedRun.id,
                        isActive: stepActive,
                        runningBunkerSteps: stepCount
                    )
                case .toolCall(let toolCall):
                    genUIToolCallView(toolCall)
                case .connectorCall(let call):
                    connectorCallView(call)
                case .steerNote(let steer):
                    steerNoteBubble(steer)
                case .work(let run):
                    WorkBox(
                        run: run,
                        rowId: identifiedRun.id,
                        isActive: Self.isWorkRunActive(
                            run,
                            id: identifiedRun.id,
                            in: runs,
                            isRenderingStream: isRenderingStream
                        ),
                        isStreaming: isRenderingStream,
                        isDarkMode: isDarkMode,
                        thinkingSummary: isRenderingStream ? message.thinkingSummary : nil,
                        webSearchSummary: isRenderingStream ? message.webSearchSummary : nil,
                        runningBunkerSteps: runningBunkerSteps > 0 ? runningBunkerSteps : nil,
                        expansion: stepExpansion,
                        savedFileAttachments: Dictionary(uniqueKeysWithValues: message.attachments.map { ($0.id, $0) }),
                        downloadingAttachmentId: context.downloadingAttachmentId,
                        onDownloadAttachment: { viewModel.downloadOriginalFile(of: $0) },
                        onPreviewAttachment: { viewModel.previewOriginalFile(of: $0) },
                        onPromoteAttachment: promoteAttachmentHandler
                    )
                }
            }
        }
    }

    private func steerNoteBubble(_ steer: ResearchSteerState) -> some View {
        let caption = steer.isApplied
            ? Constants.Bunker.steerBubbleCaption
            : Constants.Bunker.steerBubbleWaitingCaption
        return VStack(alignment: .trailing, spacing: Constants.Bunker.steerBubbleCaptionSpacing) {
            Text(steer.content)
                .font(.body)
                .foregroundColor(isDarkMode ? .white : .black)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, Constants.Bunker.steerBubbleHorizontalPadding)
                .padding(.vertical, Constants.Bunker.steerBubbleVerticalPadding)
                .background(
                    RoundedRectangle(cornerRadius: Constants.Bunker.steerBubbleCornerRadius)
                        .fill(Color.chatSurface(isDarkMode: isDarkMode))
                )
            Text(caption)
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal, Constants.Bunker.steerBubbleCaptionSpacing)
        }
        .modifier(MessageBubbleModifier(isUserMessage: true))
        .padding(.vertical, Constants.Bunker.steerBubbleVerticalMargin)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Constants.Bunker.steerBubbleAccessibilityLabel): \(steer.content), \(caption)")
    }

    private var promoteAttachmentHandler: (@MainActor (Attachment) -> ProjectFileSave?)? {
        guard let projectId = context.promotionProjectId, let chatId = context.chatId else { return nil }
        return { attachment in
            viewModel.projectFileSave(
                .init(threadId: chatId, attachmentId: attachment.id),
                projectId: projectId, chatId: chatId
            )
        }
    }

    /// A thought, searches or link reads standing alone. Only a step still
    /// running shows the chat service's live summary of it.
    private func workStepBox(
        _ step: WorkStep,
        rowId: String,
        isActive: Bool,
        runningBunkerSteps: Int = 0
    ) -> some View {
        WorkStepBox(
            step: step,
            rowId: rowId,
            isActive: isActive,
            isDarkMode: isDarkMode,
            thinkingSummary: isActive ? message.thinkingSummary : nil,
            webSearchSummary: isActive ? message.webSearchSummary : nil,
            runningBunkerSteps: runningBunkerSteps,
            expansion: stepExpansion,
            savedFileAttachments: Dictionary(uniqueKeysWithValues: message.attachments.map { ($0.id, $0) }),
            downloadingAttachmentId: context.downloadingAttachmentId,
            onDownloadAttachment: { viewModel.downloadOriginalFile(of: $0) },
            onPreviewAttachment: { viewModel.previewOriginalFile(of: $0) },
            onPromoteAttachment: promoteAttachmentHandler
        )
    }

    /// The link reads and search of a reply saved before replies kept their
    /// steps in order.
    @ViewBuilder
    private var legacyFetchAndSearchBoxes: some View {
        if !message.urlFetches.isEmpty {
            let step = WorkStep.urlFetches(message.urlFetches)
            workStepBox(step, rowId: Self.legacyFetchesRowId, isActive: isRenderingStream && step.isInFlight)
        }
        if let webSearchState = message.webSearchState {
            let step = legacySearchStep(webSearchState)
            workStepBox(step, rowId: Self.legacySearchRowId, isActive: isRenderingStream && step.isInFlight)
        }
    }

    private func legacySearchStep(_ state: WebSearchState) -> WorkStep {
        .webSearches([WebSearchInstance(
            id: Self.legacySearchId,
            query: state.query,
            status: state.status,
            sources: state.sources,
            reason: state.reason
        )])
    }

    private static let legacySearchId = "search"
    private static let legacyThinkingRowId = "legacy:thinking"
    private static let legacySearchRowId = "legacy:search"
    private static let legacyFetchesRowId = "legacy:fetches"

    @ViewBuilder
    private func genUIToolCallView(_ toolCall: GenUIToolCall) -> some View {
        switch context.artifactVersions[toolCall.id] {
        case .checking:
            ProgressView("Checking the latest version…")
        case .failed:
            HStack {
                Text("Couldn't check the latest version.")
                Button("Retry") {
                    if let chatId = context.chatId {
                        viewModel.session?.retryArtifactLookup(in: chatId)
                    }
                }
            }
        case .later(let latest):
            widgetView(toolCall, latest: latest)
        case .drawn, nil:
            widgetView(toolCall, latest: nil)
        }
    }

    private func widgetView(_ toolCall: GenUIToolCall, latest: ListedArtifact?) -> some View {
        GenUIToolCallView(
            toolCall: toolCall,
            isStreaming: GenUIToolCallPresentation.showsPlaceholder(
                arguments: toolCall.arguments,
                isRenderingStream: isRenderingStream
            ),
            isDarkMode: isDarkMode,
            retryState: context.genUIRetryStates[toolCall.id],
            onRetry: (isRenderingStream || !context.canGenerateInCurrentChat) ? nil : {
                viewModel.retryGenUIToolCall(toolCallId: toolCall.id)
            },
            answering: context.answers[toolCall.id].map { state in
                GenUIAnswering(
                    state: state,
                    writing: state.canWrite ? viewModel.answerWriting(of: toolCall, isRenderingStream: isRenderingStream) : nil,
                    answer: { questionId, optionIds in
                        viewModel.answerQuestion(toolCallId: toolCall.id, questionId: questionId, optionIds: optionIds)
                    },
                    retry: { viewModel.retryAnswers() },
                    submit: { viewModel.submitAnswers() }
                )
            },
            laterArtifact: latest.map(laterArtifactHandler(for:)),
            promoteArtifact: promoteArtifactHandler(for: toolCall, latest: latest)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func laterArtifactHandler(for latest: ListedArtifact) -> GenUILaterArtifact {
        let inThisChat = latest.threadId == context.chatId
        let openChat: (@MainActor () -> Void)?
        if inThisChat {
            openChat = nil
        } else {
            openChat = { @MainActor in
                viewModel.openSummaryChat(id: latest.threadId, projectId: latest.projectId, isLocalOnly: false)
                viewModel.requestNavigation(to: .chat)
            }
        }
        return GenUILaterArtifact(
            latest: latest,
            inThisChat: inThisChat,
            load: { try await viewModel.latestArtifact(latest.artifactId) },
            openChat: openChat
        )
    }

    private func promoteArtifactHandler(for toolCall: GenUIToolCall, latest: ListedArtifact?) -> ProjectFileSave? {
        guard toolCall.name == HarnessArtifacts.widgetName,
              !isRenderingStream,
              let projectId = context.promotionProjectId,
              let chatId = context.chatId else { return nil }
        let source = latest?.drawing ?? ProjectDocumentPromoteSource(
            threadId: chatId, messageId: viewModel.messageId(ofRow: message.id), toolCallId: toolCall.id
        )
        return viewModel.projectFileSave(source, projectId: projectId, chatId: chatId)
    }

    private func connectorCallView(_ call: ConnectorCallState) -> some View {
        ConnectorCallView(
            call: call,
            isDarkMode: isDarkMode,
            approving: ConnectorApproving(
                state: context.connectorApprovals[call.id],
                answer: { choice in viewModel.answerConnectorApproval(call, choice: choice) }
            )
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func segmentsCoverEntireAssistantMessage(_ segments: [MessageSegment]) -> Bool {
        if message.thoughts != nil || message.isThinking {
            let hasThinkingSegment = segments.contains { segment in
                if case .thinking = segment { return true }
                return false
            }
            if !hasThinkingSegment { return false }
        }
        if !message.content.isEmpty {
            let hasTextSegment = segments.contains { segment in
                if case .text(let text) = segment, !text.isEmpty { return true }
                return false
            }
            if !hasTextSegment { return false }
        }
        for toolCall in message.toolCalls {
            let hasToolCallSegment = segments.contains { segment in
                if case .toolCall(let id) = segment, id == toolCall.id { return true }
                return false
            }
            if !hasToolCallSegment { return false }
        }
        return true
    }

    /// URLs the router annotated as web-search citations on this message.
    /// Used by the markdown renderer to rewrite plain markdown citation links
    /// to use the host domain as their display text.
    private var citationUrls: Set<String>? {
        message.citationUrls.isEmpty ? nil : message.citationUrls
    }

    var body: some View {
        HStack {
            if message.role == .user {
                Spacer()
            }

            VStack(alignment: .trailing, spacing: 4) {
            // The text a message quotes shows above everything it sent.
            if message.role == .user, let quote = message.quote, !quote.isEmpty {
                MessageQuoteView(quote: quote, isDarkMode: isDarkMode, expansion: stepExpansion)
                    .modifier(MessageBubbleModifier(isUserMessage: true))
                    .if(message.content.isEmpty && canDeleteMessage) { view in
                        view.contextMenu {
                            deleteMessageButton
                        }
                    }
            }

            // Show attachment indicators above the message bubble
            if message.role == .user && !message.attachments.isEmpty {
                MessageAttachmentIndicator(
                    attachments: message.attachments,
                    isDarkMode: isDarkMode
                )
                .if(message.content.isEmpty && canDeleteMessage) { view in
                    view.contextMenu {
                        deleteMessageButton
                    }
                }
            }

            // The answers a message sent show above its text, or alone for a
            // message that sent only answers.
            if message.role == .user && !message.answers.isEmpty {
                SentAnswersView(answers: message.answers, isDarkMode: isDarkMode, showsResearchLip: message.isResearch)
                    .modifier(MessageBubbleModifier(isUserMessage: true))
                    .if(message.content.isEmpty && canDeleteMessage) { view in
                        view.contextMenu {
                            deleteMessageButton
                        }
                    }
            }

            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 2) {
                // Show the streaming indicator for a fresh streaming assistant response (but not if we have thoughts or are thinking)
                if message.role == .assistant &&
                    message.content.isEmpty &&
                    message.thoughts == nil &&
                    !message.isThinking &&
                    (message.segments?.isEmpty ?? true) &&
                    isRenderingStream {
                    VStack(alignment: .leading, spacing: 4) {
                        legacyFetchAndSearchBoxes

                        // Show the streaming indicator unless a web search is actively in
                        // flight, in which case the search box itself pulses
                        if message.webSearchState?.status != .searching {
                            StreamingIndicator(isDarkMode: isDarkMode, spokenText: "Generating response")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Assistant messages whose timeline-derived segments cover
                // the entire message (thinking, web search, content, tool
                // calls) render through the unified inline-segments
                // pipeline so chronological order matches the webapp.
                else if message.role == .assistant,
                        let segments = message.segments,
                        !segments.isEmpty,
                        segmentsCoverEntireAssistantMessage(segments) {
                    inlineSegmentsView(segments: segments)
                }

                // If the message is thinking or has thoughts, display them in a thinking box
                else if message.isThinking || message.thoughts != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        workStepBox(
                            .thinking(
                                content: message.thoughts ?? "",
                                isThinking: message.isThinking,
                                duration: message.generationTimeSeconds,
                                startedAt: nil
                            ),
                            rowId: Self.legacyThinkingRowId,
                            isActive: message.isThinking && isRenderingStream
                        )

                        if let segments = message.segments, !segments.isEmpty {
                            inlineSegmentsView(segments: segments)
                        } else {
                            legacyFetchAndSearchBoxes

                            if !message.content.isEmpty {
                                LaTeXMarkdownView(
                                    content: message.content,
                                    isDarkMode: isDarkMode,
                                    isStreaming: isRenderingStream,
                                    textSelectionEnabled: inlineAssistantTextSelectionEnabled,
                                    citationUrls: citationUrls
                                )
                                    .equatable()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .transaction { transaction in
                                        transaction.animation = nil
                                    }
                            }
                        }
                    }
                }
                
                // Legacy support: if content still has <think> tags, parse and display
                else if let parsed = getParsedMessageContent() {
                    VStack(alignment: .leading, spacing: 4) {
                        let isThinking = !message.content.contains("</think>")
                        workStepBox(
                            .thinking(
                                content: parsed.thinkingText,
                                isThinking: isThinking,
                                duration: message.generationTimeSeconds,
                                startedAt: nil
                            ),
                            rowId: Self.legacyThinkingRowId,
                            isActive: isThinking && isRenderingStream
                        )
                        
                        // Remainder: text after </think> if present
                        if !parsed.remainderText.isEmpty {
                            LaTeXMarkdownView(
                                content: parsed.remainderText,
                                isDarkMode: isDarkMode,
                                isStreaming: isRenderingStream,
                                textSelectionEnabled: inlineAssistantTextSelectionEnabled,
                                citationUrls: citationUrls
                            )
                                .equatable()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .transaction { transaction in
                                    transaction.animation = nil
                                }
                        }
                    }
                }
                
                // Very large user messages stay collapsed so transcript rows remain cheap,
                // but retain the same visual treatment as an ordinary user bubble.
                else if message.role == .user && message.shouldDisplayAsAttachment {
                    LongUserMessagePreview(
                        content: message.content,
                        isDarkMode: isDarkMode
                    ) {
                        selectLongMessageOnPresentation = false
                        showLongMessageSheet = true
                    }
                }

                else if showsSpeakers {
                    SpokenTurnView(parts: message.spoken, isDarkMode: isDarkMode)
                }

                else if !message.content.isEmpty || !message.toolCalls.isEmpty {
                    if message.role == .user {
                        AdaptiveMarkdownText(
                            content: message.content,
                            isDarkMode: isDarkMode,
                            selectionRequestID: userTextSelectionRequest,
                            bubbleContextMenuEnabled: canShowUserMessageMenu
                        )
                    } else if let segments = message.segments, !segments.isEmpty {
                        // Render events inline in the order they streamed.
                        inlineSegmentsView(segments: segments)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            legacyFetchAndSearchBoxes

                            LaTeXMarkdownView(
                                content: message.content,
                                isDarkMode: isDarkMode,
                                isStreaming: isRenderingStream,
                                textSelectionEnabled: inlineAssistantTextSelectionEnabled,
                                citationUrls: citationUrls
                            )
                                .equatable()
                                .frame(maxWidth: .infinity, alignment: .leading)

                            // Widgets of a reply with no segments to place
                            // them in.
                            ForEach(message.toolCalls) { toolCall in
                                genUIToolCallView(toolCall)
                            }
                        }
                    }
                }

                if message.role == .assistant && !message.attachments.isEmpty {
                    MessageAttachmentIndicator(
                        attachments: message.attachments,
                        isDarkMode: isDarkMode,
                        alignment: .leading,
                        allowPromoteToProject: true
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Constants.Bunker.assistantAttachmentsTopPadding)
                }

                if message.hasUnsupportedGenUI {
                    UnsupportedGenUINoticeView(isDarkMode: isDarkMode)
                        .padding(.top, message.content.isEmpty && message.thoughts == nil ? 0 : 8)
                }

                // Persistent streaming indicator at the bottom of the
                // currently rendered assistant content. Only shown once
                // initial content has started arriving so we don't double up
                // with the initial placeholder indicator above, nor
                // with a working step's header.
                if Self.showsIndicatorBelowReply(message, isRenderingStream: isRenderingStream) {
                    StreamingIndicator(isDarkMode: isDarkMode)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Show an error box if the stream failed, with a button that
                // continues the partial response or generates it again.
                if let presentation = streamErrorPresentation, let failure = context.failure {
                    ErrorMessageView(
                        presentation: presentation,
                        details: failure.message,
                        occurredAt: context.failureAt,
                        isDarkMode: isDarkMode,
                        onUpgrade: viewModel.offersUpgrade ? { viewModel.showRateLimitPaywall = true } : nil,
                        onUnlock: { Task { await viewModel.reattemptPasskeyRecovery() } },
                        retry: streamErrorRetryButton(resends: presentation.resends)
                    )
                    .padding(.top, message.content.isEmpty && message.thoughts == nil ? 0 : 8)
                }
                
                // A reply stopped early says so. Only one the user stopped in
                // this session says who stopped it: the service stops replies
                // when it restarts too, and when the model runs out of room
                // for them, which says so.
                if message.role == .assistant, let stop = message.replyStop, !isRenderingStream,
                   streamErrorPresentation?.kind != .bunkerLimit {
                    HStack(spacing: 12) {
                        Text(stop.note)
                            .font(.caption)
                            .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5))
                        // The last reply the service stopped goes on where
                        // it stopped.
                        if canContinueStoppedReply {
                            Button {
                                viewModel.continueLastResponse()
                            } label: {
                                Label(Constants.MessageActions.continueLabel, tinfoil: Constants.MessageActions.continueIcon)
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(isDarkMode ? .white.opacity(0.8) : .black.opacity(0.7))
                            .accessibilityLabel(Constants.MessageActions.continueAccessibilityLabel)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, message.hasVisibleAssistantContent ? 8 : 0)
                }
                
                // Add action buttons for assistant messages (only when not streaming)
                if showsAssistantActionSection {
                    VStack(alignment: .leading) {
                        if message.hasVisibleAssistantContent {
                            MessageSecurityMetadataView(
                                modelDisplayName: message.modelDisplayName,
                                isDarkMode: isDarkMode
                            )
                        }

                        if !context.isSafeguardFlagged {
                            HStack(spacing: 16) {
                                if message.hasVisibleAssistantContent {
                                    Button {
                                        showRawContentModal = true
                                    } label: {
                                        Image(tinfoil: .copy)
                                            .font(.system(size: 16))
                                            .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5))
                                            .frame(width: 32, height: 32)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                    .accessibilityLabel("Copy")
                                    .accessibleHitTarget()

                                    if context.canUseReadAloud,
                                       SpeechTextProcessor.canRead(message),
                                       let chatId = context.chatId {
                                        ReadAloudButton(
                                            player: viewModel.speechPlayer,
                                            owner: SpeechOwner(chatId: chatId, messageId: message.id),
                                            isDarkMode: isDarkMode
                                        ) {
                                            try viewModel.toggleReadAloud(messageId: message.id)
                                        }
                                    }
                                }

                                // Regenerate button - only on the last eligible assistant message,
                                // unless the error box already offers the same action
                                if canRegenerateAssistantResponse && streamErrorRetry != .regenerate {
                                    Button {
                                        viewModel.regenerateLastResponse()
                                    } label: {
                                        Image(tinfoil: .refreshTwoArrows)
                                            .font(.system(size: 16))
                                            .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5))
                                            .frame(width: 32, height: 32)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                    .accessibilityLabel("Regenerate response")
                                    .accessibleHitTarget()
                                }

                                if showsAssistantMoreMenu {
                                    assistantMoreMenu
                                }

                                Spacer()
                            }
                        } else if showsAssistantMoreMenu {
                            HStack(spacing: 16) {
                                assistantMoreMenu
                                Spacer()
                            }
                        }

                        // Sources button - only show if we have web search sources
                        if let webSearchState = message.webSearchState,
                           !webSearchState.sources.isEmpty {
                            SourcesButton(
                                sources: webSearchState.sources,
                                isDarkMode: isDarkMode
                            ) {
                                showSourcesSheet = true
                            }
                        }
                    }
                    .padding(.vertical, 8)

                    // AI disclaimer - only after a visible final assistant response
                    if isLastMessage && message.hasVisibleAssistantContent {
                        Text("AI can make mistakes. Verify important information.")
                            .font(.caption2)
                            .foregroundColor(isDarkMode ? .white.opacity(0.35) : .black.opacity(0.35))
                    }
                }

                }
                .padding(.vertical, message.role == .user && !showsUserBubble ? 0 : 8)
                .padding(.horizontal, showsUserBubble ? 12 : 0)
                .fitsResearchLip(showsResearchLipOnText)
                .background {
                    if showsUserBubble {
                        if #available(iOS 26, *) {
                            RoundedRectangle(cornerRadius: 16)
                                .fill(.thickMaterial)
                        } else {
                            RoundedRectangle(cornerRadius: 16)
                                .fill(Color.userMessageBackground(isDarkMode: isDarkMode))
                        }
                    }
                }
                .if(
                        message.role == .user
                            && !message.content.isEmpty
                        && canShowUserMessageMenu
                ) { view in
                    view.contextMenu {
                        Button {
                            if message.shouldDisplayAsAttachment || showsSpeakers {
                                selectLongMessageOnPresentation = true
                                showLongMessageSheet = true
                            } else {
                                userTextSelectionRequest &+= 1
                            }
                        } label: {
                            Label("Select Text", tinfoil: .quote)
                        }

                        Button {
                            UIPasteboard.general.string = message.content
                            HapticFeedback.trigger(.copied)
                        } label: {
                            Label("Copy", tinfoil: .copy)
                        }

                        if canUseUserMessageActions {
                            Button {
                                viewModel.beginMessageEdit(at: messageIndex)
                            } label: {
                                Label("Edit", tinfoil: .writing2)
                            }
                        }

                        if context.canFork {
                            Button(action: forkFromHere) {
                                Label(
                                    "Fork",
                                    tinfoil: Constants.ChatFork.actionIcon
                                )
                            }
                        }

                        deleteMessageButton
                    }
                }
                .researchLip(showsResearchLipOnText, isDarkMode: isDarkMode)
                .modifier(MessageBubbleModifier(isUserMessage: message.role == .user))
            }
        }
        .padding(.horizontal, 4)
        // Announce who is speaking while keeping inner controls (links, tool
        // calls, action buttons, text selection) individually accessible.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(message.role == .user ? "You said" : "Assistant said")
        .confirmationDialog(
            Constants.MessageActions.deleteConfirmationTitle,
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible,
            presenting: messagePendingDeletion
        ) { target in
            Button(Constants.MessageActions.deleteLabel, role: .destructive) {
                viewModel.deleteMessage(id: target.messageId, in: target.chatId)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(Constants.MessageActions.deleteConfirmationMessage)
        }
        .sheet(isPresented: $showLongMessageSheet, onDismiss: {
            selectLongMessageOnPresentation = false
        }) {
            LongMessageDetailView(
                message: message,
                activateSelection: selectLongMessageOnPresentation
            )
            .presentationDetents([.medium, .large])
            .pageSheetSizing(in: horizontalSizeClass)
        }
        .sheet(isPresented: $showRawContentModal) {
            RawContentModalView(message: message)
                .presentationDetents([.medium, .large])
                .pageSheetSizing(in: horizontalSizeClass)
                .presentationBackground(Color.sheetBackground(isDarkMode: isDarkMode))
        }
        .sheet(isPresented: $showSourcesSheet) {
            if let sources = message.webSearchState?.sources {
                SourcesSheetView(sources: sources, isDarkMode: isDarkMode)
                    .presentationDetents([.medium, .large])
                    .pageSheetSizing(in: horizontalSizeClass)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let currentChat = viewModel.currentChat {
                ShareChatView(
                    chatTitle: currentChat.title,
                    chatId: currentChat.id
                )
                .id(currentChat.id)
                .presentationDetents([.medium, .large])
                .pageSheetSizing(in: horizontalSizeClass)
            }
        }
        .sheet(item: $reportForm, onDismiss: {
            if reportWasSent {
                reportWasSent = false
                viewModel.confirmReplyReportSent()
            }
        }) { form in
            ReportReplySheet(form: form) {
                reportWasSent = true
            }
            .presentationDetents([.medium, .large])
            .pageSheetSizing(in: horizontalSizeClass)
        }
        .onChange(of: isAnyMessageSheetPresented) { _, value in
            viewModel.showMessageSheet = value
        }
        .textual.textSelectionActions(selectionActions)
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "cite" {
                let path = url.absoluteString.dropFirst(5)
                if let tildeIndex = path.firstIndex(of: "~") {
                    let afterFirstTilde = path[path.index(after: tildeIndex)...]
                    if let secondTildeIndex = afterFirstTilde.firstIndex(of: "~") {
                        let encodedUrl = String(afterFirstTilde[..<secondTildeIndex])
                        if let decodedUrl = encodedUrl.removingPercentEncoding {
                            LinkOpener.open(decodedUrl)
                            return .handled
                        }
                    }
                }
                return .handled
            }
            return LinkOpener.canOpen(url) ? .systemAction : .discarded
        })
    }

    private var responseContent: String {
        Self.visibleResponseContent(for: message)
    }

    /// Parse message content with <think> tags
    private func getParsedMessageContent() -> (thinkingText: String, remainderText: String)? {
        // Parse if content starts with <think>
        guard message.content.hasPrefix("<think>") else { return nil }
        
        let tagPrefix = "<think>"
        let tagSuffix = "</think>"
        let start = message.content.index(message.content.startIndex, offsetBy: tagPrefix.count)
        
        if let endTagRange = message.content.range(of: tagSuffix, range: start..<message.content.endIndex) {
            let thinkingText = String(message.content[start..<endTagRange.lowerBound])
            let remainderText = String(message.content[endTagRange.upperBound...])
            return (thinkingText, remainderText)
        } else {
            // If the closing tag hasn't been received, treat all text after <think> as the thinking text.
            let thinkingText = String(message.content[start...])
            return (thinkingText, "")
        }
    }
}

enum UserMessagePresentation {
    static let previewCharacterLimit = 360

    static func preview(for content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > previewCharacterLimit else { return trimmed }
        return String(trimmed.prefix(previewCharacterLimit)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// A deterministic initial selection is used because SwiftUI's context
    /// menu does not expose the long-press location to its action closure.
    static func firstSelectableRange(in text: String) -> NSRange? {
        let value = text as NSString
        let nonWhitespace = CharacterSet.whitespacesAndNewlines.inverted
        let start = value.rangeOfCharacter(from: nonWhitespace)
        guard start.location != NSNotFound else { return nil }
        let remainder = NSRange(location: start.location, length: value.length - start.location)
        let whitespace = value.rangeOfCharacter(from: .whitespacesAndNewlines, range: remainder)
        let end = whitespace.location == NSNotFound ? value.length : whitespace.location
        return NSRange(location: start.location, length: max(1, end - start.location))
    }
}

func userMessageAttributedText(content: String, isDarkMode: Bool, chatFont: ChatFont, textSize: DynamicTypeSize) -> NSAttributedString {
    var parsed = (try? AttributedString(
        markdown: content,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    )) ?? AttributedString(content)
    let runs = parsed.runs.map { ($0.range, $0.inlinePresentationIntent) }
    let bodyFont = chatFont.uiFont(forTextStyle: .body, at: textSize)
    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.lineSpacing = 2

    parsed.uiKit.font = bodyFont
    parsed.uiKit.foregroundColor = UIColor(Color.userMessageForeground(isDarkMode: isDarkMode))
    parsed.uiKit.paragraphStyle = paragraphStyle

    for (range, intent) in runs {
        guard let intent else { continue }
        if intent.contains(.code) {
            parsed[range].uiKit.font = UIFont.monospacedSystemFont(
                ofSize: bodyFont.pointSize,
                weight: intent.contains(.stronglyEmphasized) ? .bold : .regular
            )
        } else {
            var traits: UIFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
            if intent.contains(.emphasized) { traits.insert(.traitItalic) }
            if !traits.isEmpty {
                parsed[range].uiKit.font = chatFont.uiFont(forTextStyle: .body, traits: traits, at: textSize)
            }
        }
        if intent.contains(.strikethrough) {
            parsed[range].uiKit.strikethroughStyle = .single
        }
    }
    return NSAttributedString(parsed)
}

private struct LongUserMessagePreview: View {
    let content: String
    let isDarkMode: Bool
    let openAction: () -> Void
    @Environment(\.chatFont) private var chatFont
    @Environment(\.dynamicTypeSize) private var textSize

    private var attributedPreview: AttributedString {
        AttributedString(userMessageAttributedText(
            content: UserMessagePresentation.preview(for: content),
            isDarkMode: isDarkMode,
            chatFont: chatFont,
            textSize: textSize
        ))
    }

    var body: some View {
        Button(action: openAction) {
            VStack(alignment: .leading, spacing: 6) {
                Text(attributedPreview)
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: 0.78),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .allowsHitTesting(false)
                    }

                Text("Show more")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.userMessageForeground(isDarkMode: isDarkMode).opacity(0.65))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Message preview. \(UserMessagePresentation.preview(for: content))")
        .accessibilityHint("Shows the full message")
    }
}

private struct LongMessageDetailView: View {
    let message: Message
    let activateSelection: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            Color.chatBackground(isDarkMode: colorScheme == .dark)
                .frame(height: 20)

            AttributedSelectableUserTextView(
                content: message.content,
                isDarkMode: colorScheme == .dark,
                activateSelection: activateSelection
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 20)
            .background(Color.chatBackground(isDarkMode: colorScheme == .dark))
        }
    }
}

private struct AttributedSelectableUserTextView: UIViewRepresentable {
    let content: String
    let isDarkMode: Bool
    let activateSelection: Bool
    @Environment(\.chatFont) private var chatFont
    @Environment(\.dynamicTypeSize) private var textSize

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.backgroundColor = .clear
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 20, left: 0, bottom: 20, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        if context.coordinator.needsTextUpdate(content: content, isDarkMode: isDarkMode, chatFont: chatFont, textSize: textSize) {
            textView.attributedText = userMessageAttributedText(
                content: content,
                isDarkMode: isDarkMode,
                chatFont: chatFont,
                textSize: textSize
            )
            textView.linkTextAttributes = [
                .foregroundColor: UIColor(Color.userMessageForeground(isDarkMode: isDarkMode)),
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
        }
        guard activateSelection, !context.coordinator.didActivateSelection else { return }
        context.coordinator.didActivateSelection = true
        // Sheet presentation and context-menu dismissal complete on separate
        // UIKit transactions. Wait briefly so first-responder activation is
        // not discarded while the sheet is still entering the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            textView.activateInitialTextSelection()
        }
    }

    final class Coordinator {
        var didActivateSelection = false
        private var lastContent: String?
        private var lastIsDarkMode: Bool?
        private var lastChatFont: ChatFont?
        private var lastTextSize: DynamicTypeSize?

        func needsTextUpdate(content: String, isDarkMode: Bool, chatFont: ChatFont, textSize: DynamicTypeSize) -> Bool {
            guard lastContent != content || lastIsDarkMode != isDarkMode || lastChatFont != chatFont || lastTextSize != textSize else { return false }
            lastContent = content
            lastIsDarkMode = isDarkMode
            lastChatFont = chatFont
            lastTextSize = textSize
            return true
        }
    }
}

private struct SelectableTextView: UIViewRepresentable {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = .clear
        textView.font = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.alwaysBounceVertical = true
        textView.isScrollEnabled = true
        textView.showsVerticalScrollIndicator = true
        textView.textContainer.lineBreakMode = .byWordWrapping
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        uiView.textColor = colorScheme == .dark ? UIColor(white: 1.0, alpha: 0.92) : UIColor(white: 0.0, alpha: 0.92)
    }
}

private struct RawContentModalView: View {
    let message: Message

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var showCopyAllFeedback = false
    @State private var showCopyResponseFeedback = false
    @State private var showCopyThoughtsFeedback = false

    private var isDarkMode: Bool {
        colorScheme == .dark
    }

    private var hasThoughts: Bool {
        if let thoughts = message.thoughts, !thoughts.isEmpty {
            return true
        }
        return message.content.hasPrefix("<think>")
    }

    private var thoughtsContent: String? {
        if let thoughts = message.thoughts, !thoughts.isEmpty {
            return thoughts
        }
        if message.content.hasPrefix("<think>") {
            let tagPrefix = "<think>"
            let tagSuffix = "</think>"
            let start = message.content.index(message.content.startIndex, offsetBy: tagPrefix.count)

            if let endTagRange = message.content.range(of: tagSuffix, range: start..<message.content.endIndex) {
                return String(message.content[start..<endTagRange.lowerBound])
            } else {
                return String(message.content[start...])
            }
        }
        return nil
    }

    private var rawResponseContent: String {
        MessageView.rawResponseContent(for: message)
    }

    private var responseContent: String {
        MessageView.visibleResponseContent(for: message)
    }

    private var fullRawContent: String {
        if let thoughts = thoughtsContent, !thoughts.isEmpty {
            if !rawResponseContent.isEmpty {
                return thoughts + "\n\n" + rawResponseContent
            }
            return thoughts
        }
        return rawResponseContent
    }

    private var sheetBackground: Color {
        Color.sheetBackground(isDarkMode: isDarkMode)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SelectableTextView(text: fullRawContent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 20)

                Divider()

                VStack(spacing: 10) {
                    copyButton(
                        action: copyAll,
                        icon: showCopyAllFeedback ? .checkmark : .copy,
                        label: showCopyAllFeedback ? "Copied All!" : "Copy All"
                    )

                    if (hasThoughts || responseContent != rawResponseContent) && !responseContent.isEmpty {
                        copyButton(
                            action: copyResponse,
                            icon: showCopyResponseFeedback ? .checkmark : .quote,
                            label: showCopyResponseFeedback ? "Copied Response!" : "Copy Response"
                        )
                    }

                    if hasThoughts {
                        copyButton(
                            action: copyThoughts,
                            icon: showCopyThoughtsFeedback ? .checkmark : .brain,
                            label: showCopyThoughtsFeedback ? "Copied Thoughts!" : "Copy Thoughts"
                        )
                    }
                }
                .padding(20)
            }
            .background(sheetBackground)
            .navigationTitle("Raw Content")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(tinfoil: .xmark)
                            .font(.system(size: 18, weight: .medium))
                    }
                }
            }
        }
    }

    private func copyButton(action: @escaping () -> Void, icon: TinfoilIcon, label: String) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(tinfoil: icon)
                Text(label)
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(isDarkMode ? .white : .black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isDarkMode ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
            )
        }
        .buttonStyle(.plain)
    }

    private func copyAll() {
        UIPasteboard.general.string = fullRawContent
        HapticFeedback.trigger(.copied)
        withAnimation {
            showCopyAllFeedback = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                showCopyAllFeedback = false
            }
        }
    }

    private func copyResponse() {
        UIPasteboard.general.string = responseContent
        HapticFeedback.trigger(.copied)
        withAnimation {
            showCopyResponseFeedback = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                showCopyResponseFeedback = false
            }
        }
    }

    private func copyThoughts() {
        if let thoughts = thoughtsContent {
            UIPasteboard.general.string = thoughts
            HapticFeedback.trigger(.copied)
            withAnimation {
                showCopyThoughtsFeedback = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                withAnimation {
                    showCopyThoughtsFeedback = false
                }
            }
        }
    }
}

/// Modifier that handles message bubble sizing based on sender
struct MessageBubbleModifier: ViewModifier {
    let isUserMessage: Bool
    
    func body(content: Content) -> some View {
        Group {
            if isUserMessage {
                // User messages get adaptive width based on content with minimum width
                RowShareLayout(
                    edge: .trailing,
                    maximumWidthFraction: Constants.UI.UserBubble.maximumWidthFraction,
                    minimumWidth: Constants.UI.UserBubble.minimumWidth
                ) {
                    content
                        .frame(minWidth: Constants.UI.UserBubble.minimumWidth, alignment: .trailing)
                }
            } else {
                content
                    // Assistant messages get nearly full width
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Places its content against one edge of the row it is offered, no wider
/// than a share of that row, so it narrows and widens with the chat rather
/// than with the screen.
private struct RowShareLayout: Layout {
    let edge: HorizontalEdge
    let maximumWidthFraction: CGFloat
    var minimumWidth: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(contentProposal(in: proposal))
        return CGSize(width: max(size.width, proposal.width ?? size.width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let size = content.sizeThatFits(contentProposal(in: ProposedViewSize(bounds.size)))
        content.place(
            at: CGPoint(x: edge == .leading ? bounds.minX : bounds.maxX, y: bounds.minY),
            anchor: edge == .leading ? .topLeading : .topTrailing,
            proposal: ProposedViewSize(size)
        )
    }

    private func contentProposal(in proposal: ProposedViewSize) -> ProposedViewSize {
        guard let rowWidth = proposal.width else { return proposal }
        return ProposedViewSize(
            width: max(minimumWidth, rowWidth * maximumWidthFraction),
            height: proposal.height
        )
    }
}

/// A specialized markdown text view for user messages
struct AdaptiveMarkdownText: View {
    let content: String
    let isDarkMode: Bool
    let horizontalPadding: CGFloat
    let selectionRequestID: Int
    let bubbleContextMenuEnabled: Bool

    init(
        content: String,
        isDarkMode: Bool,
        horizontalPadding: CGFloat = 0,
        selectionRequestID: Int = 0,
        bubbleContextMenuEnabled: Bool = true
    ) {
        self.content = content
        self.isDarkMode = isDarkMode
        self.horizontalPadding = horizontalPadding
        self.selectionRequestID = selectionRequestID
        self.bubbleContextMenuEnabled = bubbleContextMenuEnabled
    }

    var body: some View {
        InlineSelectableUserText(
            content: content,
            isDarkMode: isDarkMode,
            selectionRequestID: selectionRequestID,
            bubbleContextMenuEnabled: bubbleContextMenuEnabled
        )
            .padding(.horizontal, horizontalPadding)
    }
}

/// Textual and SwiftUI selection surfaces cannot drag handles reliably inside
/// UIHostingConfiguration table cells. A non-scrolling UITextView keeps the
/// system selection interaction inline without changing the bubble layout.
private struct InlineSelectableUserText: UIViewRepresentable {
    let content: String
    let isDarkMode: Bool
    let selectionRequestID: Int
    let bubbleContextMenuEnabled: Bool
    @Environment(\.chatFont) private var chatFont
    @Environment(\.dynamicTypeSize) private var textSize

    func makeCoordinator() -> Coordinator {
        Coordinator(selectionRequestID: selectionRequestID)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = InlineSelectableUITextView()
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = false
        textView.textContainer.heightTracksTextView = false
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.defaultHigh, for: .vertical)
        textView.delegate = context.coordinator
        textView.bubbleContextMenuEnabled = bubbleContextMenuEnabled
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        let shouldActivateSelection = context.coordinator.update(
            selectionRequestID: selectionRequestID
        )
        (textView as? InlineSelectableUITextView)?.bubbleContextMenuEnabled = bubbleContextMenuEnabled
        textView.linkTextAttributes = [
            .foregroundColor: UIColor(Color.userMessageForeground(isDarkMode: isDarkMode)),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        let attributedText = makeAttributedText()
        if !textView.attributedText.isEqual(to: attributedText) {
            textView.attributedText = attributedText
            textView.invalidateIntrinsicContentSize()
        }
        if shouldActivateSelection {
            // Let SwiftUI dismiss its context menu before making the native
            // text input first responder and revealing selection handles.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak textView] in
                textView?.activateInitialTextSelection()
            }
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView textView: UITextView,
        context: Context
    ) -> CGSize? {
        // With no width offered, the text reports its unwrapped width as
        // its ideal size, as SwiftUI's Text does.
        let maximumWidth = proposal.width ?? .greatestFiniteMagnitude
        textView.textContainer.size = CGSize(width: maximumWidth, height: .greatestFiniteMagnitude)
        textView.layoutManager.ensureLayout(for: textView.textContainer)

        let initialRect = textView.layoutManager.usedRect(for: textView.textContainer)
        let measuredWidth = min(maximumWidth, ceil(initialRect.width))
        textView.textContainer.size = CGSize(width: measuredWidth, height: .greatestFiniteMagnitude)
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let finalRect = textView.layoutManager.usedRect(for: textView.textContainer)

        return CGSize(
            width: measuredWidth,
            height: ceil(max(finalRect.height, context.environment.chatFont.uiFont(forTextStyle: .body, at: context.environment.dynamicTypeSize).lineHeight))
        )
    }

    private func makeAttributedText() -> NSAttributedString {
        userMessageAttributedText(content: content, isDarkMode: isDarkMode, chatFont: chatFont, textSize: textSize)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        private var selectionRequestID: Int

        init(selectionRequestID: Int) {
            self.selectionRequestID = selectionRequestID
        }

        func update(selectionRequestID: Int) -> Bool {
            guard self.selectionRequestID != selectionRequestID else { return false }
            self.selectionRequestID = selectionRequestID
            return true
        }
    }
}

private extension UITextView {
    func activateInitialTextSelection() {
        guard let range = UserMessagePresentation.firstSelectableRange(in: text) else { return }
        selectedRange = range
        becomeFirstResponder()
    }
}

private final class InlineSelectableUITextView: UITextView {
    var bubbleContextMenuEnabled = true

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if bubbleContextMenuEnabled,
           gestureRecognizer is UILongPressGestureRecognizer,
           gestureRecognizer.view === self,
           selectedRange.length == 0 {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

struct ThinkingChunkView: View, Equatable {
    let chunk: ThinkingChunk
    let isDarkMode: Bool
    @Environment(\.chatFont) private var chatFont

    static func == (lhs: ThinkingChunkView, rhs: ThinkingChunkView) -> Bool {
        if lhs.chunk.isComplete && rhs.chunk.isComplete {
            return lhs.chunk.id == rhs.chunk.id && lhs.isDarkMode == rhs.isDarkMode
        }
        return lhs.chunk.id == rhs.chunk.id &&
               lhs.chunk.content == rhs.chunk.content &&
               lhs.isDarkMode == rhs.isDarkMode
    }

    var body: some View {
        Text(chunk.content)
            .font(chatFont.font(.body))
            .foregroundColor(isDarkMode ? .white.opacity(0.9) : Color.black.opacity(0.8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Constants.UI.WorkSteps.thoughtParagraphSpacing)
    }
}

struct NoHighlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Shimmer effect for in-progress text: the content renders dimmed while a
/// bright band of the content itself sweeps across, so the effect stays
/// visible for any text color in both light and dark mode.
struct TextShimmerAnimation: ViewModifier {
    @State private var offset: CGFloat = -1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content
                .opacity(0.5)
                .overlay(
                    content.mask(
                        GeometryReader { geometry in
                            let shimmerWidth = geometry.size.width * 0.5
                            LinearGradient(
                                colors: [
                                    .clear,
                                    .white,
                                    .clear
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: shimmerWidth)
                            .offset(x: offset * (geometry.size.width + shimmerWidth))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    )
                )
                .onAppear {
                    withAnimation(
                        .easeInOut(duration: 2.0)
                        .repeatForever(autoreverses: false)
                    ) {
                        offset = 1.0
                    }
                }
        }
    }
}

struct UnsupportedGenUINoticeView: View {
    let isDarkMode: Bool
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(tinfoil: .sparkle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(accent.highlight)

            VStack(alignment: .leading, spacing: 4) {
                Text("Component unavailable")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(isDarkMode ? .white : .black)

                Text("This message includes a component that isn't available in this version of the app.")
                    .font(.caption)
                    .foregroundColor(isDarkMode ? .white.opacity(0.7) : .black.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(accent.highlight.opacity(0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(accent.highlight.opacity(0.3), lineWidth: 1)
                )
        )
    }
}

struct ErrorMessageView: View {
    struct Retry {
        let label: String
        let icon: TinfoilIcon
        let action: () -> Void
    }

    let presentation: StreamErrorPresentation
    /// The chat service's own description of the error.
    let details: String
    /// When the error happened, from which a wait it asks for counts.
    let occurredAt: Date?
    let isDarkMode: Bool
    var onUpgrade: (() -> Void)? = nil
    var onUnlock: (() -> Void)? = nil
    var retry: Retry? = nil

    @State private var shownAt = Date()
    @State private var showsDetails = false
    @Environment(\.accent) private var accent

    private var accentColor: Color {
        switch presentation.kind {
        case .rateLimit, .freePlan, .busy, .queueFull: return accent.highlight
        default: return .red
        }
    }

    private var headerIcon: TinfoilIcon {
        switch presentation.kind {
        case .rateLimit, .freePlan: return .gauge
        case .connection: return .globeX
        case .verification: return .shieldWithExclamation
        case .key: return .keySlash
        default: return .warning
        }
    }

    private var retryAt: Date? {
        presentation.retryAfter.map { (occurredAt ?? shownAt).addingTimeInterval(TimeInterval($0)) }
    }

    private var secondaryTextColor: Color {
        isDarkMode ? .white.opacity(0.7) : .black.opacity(0.7)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(tinfoil: headerIcon)
                    .foregroundColor(accentColor)
                    .font(.system(size: 16))

                Text(presentation.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(isDarkMode ? .white : .black)

                Spacer()

                if !details.isEmpty, presentation.showsDetails {
                    Button {
                        withAnimation { showsDetails.toggle() }
                    } label: {
                        Image(tinfoil: .chevronDown)
                            .font(.caption)
                            .rotationEffect(.degrees(showsDetails ? 180 : 0))
                            .foregroundColor(secondaryTextColor)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel(showsDetails ? "Hide error details" : "Show error details")
                }
            }
            .accessibilityElement(children: .contain)

            Text(presentation.suggestion)
                .font(.subheadline)
                .foregroundColor(secondaryTextColor)
                .multilineTextAlignment(.leading)

            if let dedicatedUrl = presentation.dedicatedUrl {
                Link(destination: dedicatedUrl) {
                    HStack(spacing: Constants.Bunker.Announcement.linkIconSpacing) {
                        Text(Constants.Bunker.dedicatedLinkLabel)
                        Image(tinfoil: .externalLink)
                            .resizable()
                            .scaledToFit()
                            .frame(
                                width: Constants.Bunker.Announcement.linkIconSize,
                                height: Constants.Bunker.Announcement.linkIconSize
                            )
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(accent.highlight)
                }
                .accessibleHitTarget()
            }

            if showsDetails, presentation.showsDetails {
                Text(details)
                    .font(.caption.monospaced())
                    .foregroundColor(secondaryTextColor)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
            }

            if let onUpgrade, presentation.offersUpgrade {
                Button(action: onUpgrade) {
                    Text("Upgrade to Premium")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(accent.primaryForeground)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(accent.primary)
                        )
                }
                .buttonStyle(PlainButtonStyle())
            }

            if let onUnlock, presentation.offersUnlock {
                outlinedButton(label: "Unlock", icon: .key, action: onUnlock)
            }

            if let retry, presentation.offersRetry {
                if let retryAt, retryAt > Date() {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = Int(ceil(retryAt.timeIntervalSince(context.date)))
                        outlinedButton(
                            label: seconds > 0 ? "\(retry.label) in \(seconds)s" : retry.label,
                            icon: retry.icon,
                            action: retry.action
                        )
                        .disabled(seconds > 0)
                        .opacity(seconds > 0 ? 0.5 : 1)
                    }
                } else {
                    outlinedButton(label: retry.label, icon: retry.icon, action: retry.action)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(accentColor.opacity(0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(accentColor.opacity(0.3), lineWidth: 1)
                )
        )
    }

    private func outlinedButton(label: String, icon: TinfoilIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, tinfoil: icon)
                .font(.subheadline.weight(.medium))
                .foregroundColor(isDarkMode ? .white : .black)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(accentColor.opacity(0.5), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Sources Button and Sheet

/// Button showing "Sources" with overlapping favicons
private struct SourcesButton: View {
    let sources: [WebSearchSource]
    let isDarkMode: Bool
    let action: () -> Void

    private static let label = "Sources"

    private var uniqueDomainSources: [(domain: String, url: String)] {
        var seen = Set<String>()
        var entries: [(domain: String, url: String)] = []
        for source in sources {
            let domain = getDomain(from: source.url)
            if !seen.contains(domain) {
                seen.insert(domain)
                entries.append((domain: domain, url: source.url))
            }
        }
        return entries
    }

    private func getDomain(from urlString: String) -> String {
        guard let url = URL(string: urlString),
              let host = url.host else {
            return urlString
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func sourceFavicon(url: String, zIndex: Double) -> some View {
        let backgroundColor: Color = isDarkMode ? .black : .white
        let borderColor: Color = isDarkMode
            ? .white.opacity(0.2)
            : .black.opacity(0.1)

        return FaviconImage(
            url: url,
            placeholderColor: .gray,
            placeholderFontSize: 10
        )
        .frame(width: Constants.SourcesButton.faviconSize, height: Constants.SourcesButton.faviconSize)
        .background(backgroundColor)
        .clipShape(Circle())
        .overlay(Circle().stroke(borderColor, lineWidth: 1))
        .zIndex(zIndex)
    }

    var body: some View {
        let domainSources = uniqueDomainSources

        // The pill shows as many favicons as fit within its share of the
        // chat's width, dropping those that would push it wider.
        RowShareLayout(edge: .leading, maximumWidthFraction: Constants.SourcesButton.maxWidthFraction) {
            ViewThatFits(in: .horizontal) {
                ForEach(Array((1...max(1, domainSources.count)).reversed()), id: \.self) { count in
                    pill(showing: Array(domainSources.prefix(count)))
                }
            }
        }
    }

    private func pill(showing displayedSources: [(domain: String, url: String)]) -> some View {
        Button(action: action) {
            HStack(spacing: Constants.SourcesButton.labelSpacing) {
                Text(Self.label)
                    .font(.system(.footnote, weight: .medium))

                // Overlapping favicons
                HStack(spacing: -Constants.SourcesButton.faviconOverlap) {
                    ForEach(Array(displayedSources.enumerated()), id: \.offset) { index, entry in
                        sourceFavicon(
                            url: entry.url,
                            zIndex: Double(displayedSources.count - index)
                        )
                    }
                }
            }
            .padding(.horizontal, Constants.SourcesButton.horizontalPadding)
            .padding(.vertical, 8)
            .background(isDarkMode ? Color.white.opacity(0.1) : Color.black.opacity(0.05))
            .cornerRadius(20)
        }
        .buttonStyle(PlainButtonStyle())
        .foregroundColor(isDarkMode ? .white : .black)
        .accessibilityLabel(Self.label)
        .accessibilityValue("\(sources.count) source\(sources.count == 1 ? "" : "s")")
        .accessibilityHint("Shows web sources")
    }
}

/// Sheet view showing all sources
private struct SourcesSheetView: View {
    let sources: [WebSearchSource]
    let isDarkMode: Bool

    private func getDomain(from urlString: String) -> String {
        guard let url = URL(string: urlString),
              let host = url.host else {
            return urlString
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(sources) { source in
                        Button {
                            LinkOpener.open(source.url)
                        } label: {
                            HStack(spacing: 12) {
                                FaviconImage(
                                    url: source.url,
                                    placeholderColor: .secondary,
                                    placeholderFontSize: 12
                                )
                                .frame(width: 24, height: 24)
                                .clipShape(RoundedRectangle(cornerRadius: 6))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.title)
                                        .font(.system(.subheadline, weight: .medium))
                                        .foregroundColor(isDarkMode ? .white : .black)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    Text(getDomain(from: source.url))
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                Image(tinfoil: .arrowUpRight)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isDarkMode ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background((isDarkMode ? Color.black : Color(UIColor.systemBackground)).ignoresSafeArea())
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(isDarkMode ? Color.black : Color(UIColor.systemBackground), for: .navigationBar)
        }
        .preferredColorScheme(isDarkMode ? .dark : .light)
    }
}
