//
//  ChatModels.swift
//  TinfoilChat
//
//  What the views show of a chat and its messages, built from what the
//  chat service sends. Nothing here is stored: a chat kept on this device is
//  a StoredThread, and a stored chat lives in the cloud.
//

import Foundation
import UIKit

/// A chat as the views show it.
struct Chat: Identifiable, Equatable {
    enum TitleState: String {
        case placeholder
        case generated
        case manual
    }

    static let placeholderTitle = Constants.Harness.placeholderTitle
    /// What a chat waiting for its generated title shows.
    static let defaultTitle = "Untitled"

    let id: String
    var title: String
    var titleState: TitleState = .placeholder
    var messages: [Message]
    var createdAt: Date
    var updatedAt: Date?
    /// When the chat's latest message was written, by which lists order it.
    var activityAt: Date?
    var model: String = ""
    var messageCount: Int = 0
    var isLocalOnly: Bool = false
    var projectId: String?
    var promptPresetId: String?
    var webSearchEnabled: Bool = true
    var pinned: Bool = false
    /// The safeguards flagged the chat, which takes no more turns.
    var flagged: Bool = false
    /// A hint that a reply may be streaming, until the run's deadline.
    var activeRun: ActiveRun?
    /// How much of the model's context the chat uses, as the chat service
    /// reports it.
    var contextUsage: ContextUsage?
    /// Transient flag for ephemeral "temporary" chats, which are never
    /// stored. Powers the toolbar incognito toggle.
    var isTemporary: Bool = false
    /// Transient flag for a chat whose first save is still landing (e.g. a
    /// fork placeholder). Drives the sidebar row spinner.
    var pendingSave: Bool = false

    init(id: String, title: String, messages: [Message] = [], createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.messages = messages
        self.createdAt = createdAt
    }

    var isBlankChat: Bool {
        messages.isEmpty && messageCount == 0
    }

    /// Last conversation activity: the later of the creation time and the
    /// newest message.
    var lastActivity: Date {
        activityAt ?? messages.reduce(createdAt) { max($0, $1.timestamp) }
    }

    /// Generates a permanent reverse-timestamp ID locally (matching the web app format).
    /// Format: {reverseTimestamp padded to 13 digits}_{UUID}
    static func generateReverseId(timestampMs: Int = Int(Date().timeIntervalSince1970 * 1000)) -> String {
        let reverseTimestamp = Constants.Harness.maxReverseTimestamp - timestampMs
        let unpadded = String(reverseTimestamp)
        let reverseTsStr = String(repeating: "0", count: max(0, Constants.Harness.reverseTimestampDigits - unpadded.count)) + unpadded
        return "\(reverseTsStr)_\(UUID().uuidString.lowercased())"
    }
}

enum MessageRole: String {
    case user
    case assistant
}

// MARK: - Web Search Types

/// Outcome of prompt-injection screening for a search or fetched page.
enum PromptInjectionCheckStatus: String, Equatable {
    case passed
    case blocked
    case unavailable
    case disabled
}

/// Summary of prompt-injection screening for a web search step.
struct PromptInjectionSummary: Equatable {
    var status: PromptInjectionCheckStatus
    var passed: Int = 0
    var blocked: Int = 0
}

/// Represents a source from web search results
struct WebSearchSource: Equatable, Identifiable {
    let id: String
    let title: String
    let url: String
    let snippet: String?
    var injectionCheck: PromptInjectionCheckStatus?

    init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        url: String,
        snippet: String? = nil,
        injectionCheck: PromptInjectionCheckStatus? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.snippet = snippet
        self.injectionCheck = injectionCheck
    }
}

/// Status of a web search operation
enum WebSearchStatus: String, Equatable {
    case searching
    case completed
    case failed
    case blocked
}

/// State of web search for a message
struct WebSearchState: Equatable {
    var query: String?
    var status: WebSearchStatus
    var sources: [WebSearchSource]
    var reason: String?

    init(
        query: String? = nil,
        status: WebSearchStatus = .searching,
        sources: [WebSearchSource] = [],
        reason: String? = nil
    ) {
        self.query = query
        self.status = status
        self.sources = sources
        self.reason = reason
    }
}

// MARK: - URL Fetch Types

/// Status of a URL fetch operation
enum URLFetchStatus: String, Equatable {
    case fetching
    case completed
    case failed
    case blocked
}

/// Tracks the state of a single URL being fetched or downloaded during web search
struct URLFetchState: Equatable, Identifiable {
    let id: String
    let url: String
    var status: URLFetchStatus
    var isDownload: Bool
    var sources: [WebSearchSource]?
    var injectionCheck: PromptInjectionCheckStatus?
    /// When the read started, in epoch ms, from which its header counts
    /// while it runs.
    var startedAt: Double?
    /// When the read ended, in epoch ms.
    var endedAt: Double?

    init(
        id: String = UUID().uuidString.lowercased(),
        url: String,
        status: URLFetchStatus = .fetching,
        isDownload: Bool = false,
        sources: [WebSearchSource]? = nil,
        injectionCheck: PromptInjectionCheckStatus? = nil,
        startedAt: Double? = nil,
        endedAt: Double? = nil
    ) {
        self.id = id
        self.url = url
        self.status = status
        self.isDownload = isDownload
        self.sources = sources
        self.injectionCheck = injectionCheck
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

/// One delegated sub-researcher task within a `research_subtopics` step.
struct ResearchSubtopicTask: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case running
        case completed
        case failed
        case stopped

        var accessibilityLabel: String {
            switch self {
            case .running: return Constants.Research.taskRunningAccessibilityValue
            case .completed: return Constants.Research.taskCompletedAccessibilityValue
            case .failed: return Constants.Research.taskFailedAccessibilityValue
            case .stopped: return Constants.Research.taskStoppedAccessibilityValue
            }
        }
    }

    let id: String
    let title: String
    var question: String?
    var status: Status
    var searches: Int = 0
    var pagesRead: Int = 0
    var commandsRun: Int = 0
    var error: String?
}

/// A parallel `research_subtopics` fan-out step in a deep research reply.
struct ResearchSubtopicsState: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case running
        case completed
        case failed
        case stopped
    }

    let id: String
    var status: Status
    var tasks: [ResearchSubtopicTask]
    var progressNotes: [String] = []
    var error: String?
    var startedAt: Double?
    var endedAt: Double?

    var totalSearches: Int {
        tasks.reduce(0) { $0 + $1.searches }
    }

    var totalPagesRead: Int {
        tasks.reduce(0) { $0 + $1.pagesRead }
    }

    var headerTitle: String {
        let count = tasks.count
        switch status {
        case .running:
            guard count > 0 else { return Constants.Research.researchingSubtopicsTitle }
            if count == 1 { return "Researching subtopic: \(tasks[0].title)" }
            return "Researching \(count) subtopics"
        case .completed:
            guard count > 0 else { return Constants.Research.researchedSubtopicsTitle }
            return "Researched \(count) subtopic\(count == 1 ? "" : "s")"
        case .failed:
            return Constants.Research.failedSubtopicsTitle
        case .stopped:
            let base = count > 0
                ? "Researching \(count) subtopic\(count == 1 ? "" : "s")"
                : Constants.Research.researchingSubtopicsTitle
            return base + Constants.Research.stoppedSubtopicsSuffix
        }
    }
}

/// A live user steering instruction applied to an active deep research run.
struct ResearchSteerState: Identifiable, Equatable, Sendable {
    let id: String
    let content: String
    var isApplied: Bool
    var startedAt: Double?
    var endedAt: Double?

    var headerTitle: String {
        let singleLine = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !singleLine.isEmpty else {
            return isApplied ? Constants.Research.steeredTitle : Constants.Research.steeringTitle
        }
        let limit = Constants.Research.steerPreviewMaxLength
        let preview = singleLine.count > limit
            ? String(singleLine.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
            : singleLine
        return Constants.Research.steerPrefix + preview
    }
}

/// A single web search instance referenced by an inline message segment.
struct WebSearchInstance: Equatable, Identifiable {
    let id: String
    var query: String?
    var status: WebSearchStatus
    var sources: [WebSearchSource]?
    var reason: String?
    var promptInjection: PromptInjectionSummary?
    /// When the search started, in epoch ms, from which its header counts
    /// while it runs.
    var startedAt: Double? = nil
    /// When the search ended, in epoch ms.
    var endedAt: Double? = nil
}

/// An ordered segment of assistant content. Preserves the exact order in which
/// text and inline events (thinking, web search, URL fetch, tool call,
/// connector call) streamed.
enum MessageSegment: Equatable {
    case text(String)
    /// `startedAt` is when the thought started, in epoch ms, from which its
    /// header counts while it runs; absent on legacy messages.
    case thinking(content: String, isThinking: Bool, duration: Double?, startedAt: Double? = nil)
    case webSearch(searchId: String)
    case urlFetch(fetchId: String)
    case toolCall(toolCallId: String)
    case connectorCall(callId: String)
    case bunkerStep(stepId: String)
    case researchSubtopics(stepId: String)
    case researchSteer(stepId: String)
}

private struct DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}


enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    init(from decoder: Decoder) throws {
        if let object = try? decoder.container(keyedBy: DynamicCodingKey.self) {
            var values: [String: JSONValue] = [:]
            for key in object.allKeys {
                values[key.stringValue] = try object.decode(JSONValue.self, forKey: key)
            }
            self = .object(values)
            return
        }

        if var array = try? decoder.unkeyedContainer() {
            var values: [JSONValue] = []
            while !array.isAtEnd {
                values.append(try array.decode(JSONValue.self))
            }
            self = .array(values)
            return
        }

        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self = .null
        } else if let value = try? single.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? single.decode(Double.self) {
            self = .number(value)
        } else if let value = try? single.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.dataCorruptedError(in: single, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .null:
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        case .bool(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .number(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .string(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .array(let values):
            var container = encoder.unkeyedContainer()
            for value in values {
                try container.encode(value)
            }
        case .object(let values):
            var container = encoder.container(keyedBy: DynamicCodingKey.self)
            for (key, value) in values {
                guard let codingKey = DynamicCodingKey(stringValue: key) else { continue }
                try container.encode(value, forKey: codingKey)
            }
        }
    }
}

/// URL citation from web search results, matching React's Annotation type
struct URLCitation: Equatable {
    let title: String
    let url: String
    let start_index: Int?
    let end_index: Int?
}

/// Annotation wrapper, matching React's { type: 'url_citation', url_citation: URLCitation }
struct Annotation: Equatable {
    let type: String
    let url_citation: URLCitation
}

struct GenUIToolCall: Equatable, Identifiable {
    let id: String
    let name: String
    let arguments: String
    /// The answers the chat saved of a widget the user answers in place.
    var answers = QuestionAnswers()
}

/// A user message submitted while the assistant was busy, held until the
/// current response finishes, or one held until its files finish
/// uploading. Mirrors the webapp's `QueuedMessage`.
struct QueuedMessage: Identifiable, Equatable {
    let id: String
    let text: String
    /// The text of a reply the message is sent with as its quote.
    let quote: String?
    let attachments: [Attachment]
    /// The message waits on this device for its attachments to finish
    /// uploading before it is sent.
    let waitsForUploads: Bool

    init(
        id: String = UUID().uuidString.lowercased(),
        text: String,
        quote: String? = nil,
        attachments: [Attachment] = [],
        waitsForUploads: Bool = false
    ) {
        self.id = id
        self.text = text
        self.quote = quote
        self.attachments = attachments
        self.waitsForUploads = waitsForUploads
    }

    /// Whether this queued item holds plain text alone (no attachments, no
    /// quote, not waiting on uploads) so it can steer an active research run
    /// instead of waiting for the run to end.
    var canBeSentAsResearchSteer: Bool {
        !waitsForUploads
            && attachments.isEmpty
            && (quote?.isEmpty ?? true)
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// A live steering update submitted to an active deep research run, shown
/// above the composer until the run applies it on its next step.
struct PendingResearchSteer: Identifiable, Equatable, Sendable {
    let id: String
    let chatId: String
    let runId: String
    let text: String
    var steerKind: ChatState.SteerKind = .research
    var toolCallId: String? = nil
    var expectedTimelineCount: Int
    var isSending: Bool
}

/// Represents a single message in a chat

/// A message as the views show it: a question's text, or a reply's text,
/// reasoning, searches, page reads and widgets, as the chat service's
/// blocks describe them.
struct Message: Identifiable, Equatable {
    let id: String
    let role: MessageRole
    var content: String
    var modelDisplayName: String? = nil
    /// The id of the model that wrote the reply, as the chat service names it.
    var model: String? = nil
    var thoughts: String? = nil
    var isThinking: Bool = false
    var timestamp: Date
    var isStreaming: Bool = false
    var streamError: String? = nil
    var isRateLimitError: Bool = false
    /// True when the rate-limit error is the subscriber hourly usage cap rather
    /// than the free-tier daily limit, which a regeneration may outlast.
    var isHourlyLimitError: Bool = false
    var generationTimeSeconds: Double? = nil
    var webSearchState: WebSearchState? = nil
    var urlFetches: [URLFetchState] = []
    var attachments: [Attachment] = []
    var thinkingDuration: Double? = nil
    var isError: Bool? = nil
    var annotations: [Annotation]? = nil
    var citationUrls: Set<String> = []
    var segments: [MessageSegment]? = nil
    var webSearches: [WebSearchInstance]? = nil
    var toolCalls: [GenUIToolCall] = []
    /// The calls the reply made to the tools of the account's connectors.
    var connectorCalls: [ConnectorCallState] = []
    /// The steps the reply ran in the chat's Tinfoil Bunker.
    var bunkerSteps: [BunkerStepState] = []
    /// Parallel sub-researcher steps delegated during deep research.
    var researchSubtopics: [ResearchSubtopicsState] = []
    /// Live user steering instructions applied during deep research.
    var researchSteers: [ResearchSteerState] = []
    /// The chat service's live summaries of the step the reply streams: the
    /// reasoning it is thinking through, and the search or page read under
    /// way.
    var thinkingSummary = ""
    var webSearchSummary = ""
    /// The answers to questions widgets a question sent the model.
    var answers: [WidgetAnswers] = []
    /// The text of a reply a question was sent with as its quote.
    var quote: String? = nil
    /// Why the reply ended before it finished, if it did.
    var replyStop: ReplyStop? = nil
    /// The compaction marker that sits before the message, shown above it.
    var compaction: CompactionMarker? = nil
    /// The compaction marker that ends the chat after the message, shown
    /// under it.
    var compactionAfter: CompactionMarker? = nil
    /// The message comes before the chat's latest compaction marker, whose
    /// summary the model reads in its place.
    var isOutOfContext: Bool = false
    /// The question asked for deep research; the reply researched its
    /// question at length before it answered, or is the reply of a research
    /// still running.
    var isResearch: Bool = false
    /// The parts of a spoken question that different people said, when a
    /// voice other than the conversation's first was heard in it or some of
    /// it was overheard. Each part shows in a bubble of its own.
    var spoken: [SpokenPart] = []

    init(id: String = UUID().uuidString.lowercased(), role: MessageRole, content: String, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
    }

    /// True when this assistant message has at least one tool call whose
    /// widget is not registered on this client. Used to surface the
    /// "interactive component unavailable" notice for forward
    /// compatibility (e.g. a newly-added widget that web supports but
    /// iOS hasn't shipped yet).
    @MainActor var hasUnsupportedGenUI: Bool {
        toolCalls.contains { GenUIRegistry.widget(named: $0.name) == nil }
    }

    static let longMessageAttachmentThreshold = 1200
    var shouldDisplayAsAttachment: Bool {
        role == .user && content.count >= Message.longMessageAttachmentThreshold
    }

    var hasVisibleAssistantContent: Bool {
        role == .assistant && (
            !content.isEmpty
                || thoughts?.isEmpty == false
                || segments?.isEmpty == false
                || webSearches?.isEmpty == false
                || webSearchState != nil
                || !urlFetches.isEmpty
                || !toolCalls.isEmpty
                || !bunkerSteps.isEmpty
                || !researchSubtopics.isEmpty
                || !researchSteers.isEmpty
                || !attachments.isEmpty
                || annotations?.isEmpty == false
        )
    }

    /// True when a continuation request would show the model something to
    /// resume: text or tool calls. Thoughts alone are not always sent back.
    var hasContinuableResponse: Bool {
        role == .assistant && (!content.isEmpty || !toolCalls.isEmpty || !connectorCalls.isEmpty || !bunkerSteps.isEmpty || !researchSubtopics.isEmpty || !researchSteers.isEmpty)
    }

    /// Returns the unfolded response text when intermediate narration appeared
    /// between trace steps, or nil when no narration was folded.
    func foldedOutputContent() -> String? {
        guard let segments, !segments.isEmpty else { return nil }
        var inWork = false
        var pendingText: [String] = []
        var folded = false
        var parts: [String] = []
        var lastWasText = false

        func appendText(_ text: String) {
            if lastWasText, !parts.isEmpty {
                parts[parts.count - 1] += text
            } else {
                parts.append(text)
            }
            lastWasText = true
        }

        func flushPendingText() {
            for text in pendingText {
                appendText(text)
            }
            pendingText.removeAll()
        }

        func enterTraceStep() {
            if !pendingText.isEmpty {
                folded = true
                pendingText.removeAll()
            }
            inWork = true
            lastWasText = false
        }

        for segment in segments {
            switch segment {
            case .text(let text):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if inWork {
                    pendingText.append(text)
                } else {
                    appendText(text)
                }
            case .thinking(let content, let isThinking, _, _):
                guard isThinking || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                enterTraceStep()
            case .webSearch(let searchId):
                if webSearches?.contains(where: { $0.id == searchId }) == true {
                    enterTraceStep()
                }
            case .urlFetch(let fetchId):
                if urlFetches.contains(where: { $0.id == fetchId }) {
                    enterTraceStep()
                }
            case .bunkerStep(let stepId):
                if bunkerSteps.contains(where: { $0.id == stepId }) {
                    enterTraceStep()
                }
            case .researchSubtopics(let stepId):
                if researchSubtopics.contains(where: { $0.id == stepId }) {
                    enterTraceStep()
                }
            case .researchSteer(let stepId):
                if researchSteers.contains(where: { $0.id == stepId }) {
                    enterTraceStep()
                }
            case .connectorCall(let callId):
                guard let call = connectorCalls.first(where: { $0.id == callId }) else { continue }
                if call.status != .failed, call.approval == nil || call.approval == .approved {
                    enterTraceStep()
                } else {
                    flushPendingText()
                    inWork = false
                    lastWasText = false
                }
            case .toolCall(let toolCallId):
                flushPendingText()
                inWork = false
                if toolCalls.contains(where: { $0.id == toolCallId }) {
                    lastWasText = false
                }
            }
        }
        flushPendingText()
        guard folded else { return nil }
        return parts.joined(separator: "\n\n")
    }
}

/// A compaction marker as the views show it: the summary the model reads in
/// place of every message before it, which the chat service wrote once the
/// chat outgrew the model's window.
struct CompactionMarker: Equatable {
    let id: String
    /// The summary, in Markdown; empty while it is written.
    let summary: String
    /// How many earlier messages the summary covers, once it is written.
    let coveredMessages: Int?
    let isRunning: Bool
    /// When the summary was started, in epoch milliseconds.
    let startedAt: Double?
}

/// Why a reply ended before it finished, as a note under it says.
enum ReplyStop: Equatable {
    /// The user stopped it in this session.
    case canceledByUser
    /// The chat service stopped it for a reason it does not record: the user,
    /// elsewhere or before a relaunch, or a restart of the service.
    case stopped
    /// The model ran out of room for it in its context window, in this
    /// session.
    case truncated

    var note: String {
        switch self {
        case .canceledByUser: return "Response canceled by user"
        case .stopped: return "Response stopped"
        case .truncated: return "Response reached the length limit"
        }
    }
}

// MARK: - Haptic Feedback

/// Utility for handling haptic feedback in chat interactions
@MainActor
enum HapticFeedback {
    /// Available haptic feedback types for chat interactions
    enum FeedbackType {
        case error
        case success
        case warning
        /// A tick as a choice changes, as a picker's does.
        case selection
        /// A tap of a style, at an intensity from 0 to 1, or the style's own
        /// when none is given.
        case impact(UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat? = nil)
    }

    private static let notificationGenerator = UINotificationFeedbackGenerator()
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    /// A generator for each style of tap, kept so one readied plays at once.
    private static var impactGenerators: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]

    /// Triggers haptic feedback of specified type if enabled in settings
    static func trigger(_ type: FeedbackType) {
        guard isEnabled else { return }

        switch type {
        case .error:
            notificationGenerator.notificationOccurred(.error)
        case .success:
            notificationGenerator.notificationOccurred(.success)
        case .warning:
            notificationGenerator.notificationOccurred(.warning)
        case .selection:
            selectionGenerator.selectionChanged()
        case .impact(let style, let intensity):
            if let intensity {
                impactGenerator(style).impactOccurred(intensity: intensity)
            } else {
                impactGenerator(style).impactOccurred()
            }
        }
    }

    /// Readies feedback that may play shortly, as when a drag begins that
    /// can end in it, so it plays without delay.
    static func prepare(_ type: FeedbackType) {
        guard isEnabled else { return }

        switch type {
        case .error, .success, .warning:
            notificationGenerator.prepare()
        case .selection:
            selectionGenerator.prepare()
        case .impact(let style, _):
            impactGenerator(style).prepare()
        }
    }

    /// Whether the user has Haptic Feedback on in Settings, as it is until
    /// they turn it off.
    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: Constants.StorageKeys.Settings.hapticFeedbackEnabled) as? Bool ?? true
    }

    private static func impactGenerator(_ style: UIImpactFeedbackGenerator.FeedbackStyle) -> UIImpactFeedbackGenerator {
        if let generator = impactGenerators[style] {
            return generator
        }
        let generator = UIImpactFeedbackGenerator(style: style)
        impactGenerators[style] = generator
        return generator
    }
}

/// The feedback each action the user takes plays, so the same action feels
/// the same wherever it is taken.
extension HapticFeedback.FeedbackType {
    /// The chat took a message the user sent.
    static let messageSent = Self.impact(.medium)
    /// The sidebar a drag let go of settled open or closed.
    static let sidebarSettled = Self.impact(.soft)
    /// A temporary chat started, ended or was kept.
    static let temporaryChatToggled = Self.impact(.rigid)
    /// A message, or code in one, was copied.
    static let copied = Self.impact(.light)
    /// Holding the voice button started a recording. The microphone
    /// silences haptics while it records, so letting go plays none.
    static let recordingStarted = Self.impact(.medium)
    /// A different model was picked.
    static let modelPicked = Self.selection
}


// MARK: - Rate Limit Info

/// The account's quota as the views show it.
struct RateLimitInfo: Equatable {
    /// Distinguishes the anonymous/free-tier daily request limit from the
    /// per-account hourly usage cap that subscribers hit. Both flow through the
    /// same channel but render differently: the hourly cap is transient, does
    /// not block input, and offers no upgrade (the user already subscribes).
    enum Kind {
        case freeDaily
        case hourly
    }

    var maxRequests: Int
    /// The requests left, when the quota counts requests. An hourly plan
    /// budgets tokens and reports no count until its limit is reached.
    var remaining: Int?
    let usageWindow: String?
    let resetsAt: Date?
    let inputTokens: Components.Schemas.TokenBudget?
    let outputTokens: Components.Schemas.TokenBudget?
    private(set) var usagePlan: UsagePlan?
    private(set) var usageWindows: [UsageWindow] = []
    var kind: Kind = .freeDaily

    var hasTokenBudget: Bool { inputTokens != nil || outputTokens != nil }

    var requestsUsed: Int? {
        guard maxRequests > 0, let remaining else { return nil }
        return maxRequests - min(maxRequests, max(0, remaining))
    }

    var hasUsage: Bool { hasTokenBudget || !usageWindows.isEmpty || requestsUsed != nil }

    var usageTitle: String {
        if let usagePlan { return usagePlan.title }
        if kind == .freeDaily { return "Daily usage" }
        return usageWindow.map { "\($0) usage" } ?? "Usage"
    }

    init?(_ quota: ChatQuota) {
        self.init(quota.limit)
        usagePlan = quota.usagePlan
        usageWindows = quota.usageWindows
    }

    /// The quota the chat service reports, when it reports one of a kind
    /// this client knows.
    init?(_ limit: HarnessRateLimit) {
        switch limit.kind?.value1 {
        case .freeDaily: kind = .freeDaily
        case .hourly: kind = .hourly
        case nil: return nil
        }
        maxRequests = limit.maxRequests ?? 0
        remaining = limit.remaining
        usageWindow = Constants.RateLimit.usageWindow(limit.windowHours)
        resetsAt = limit.resetsAt.flatMap(ChatAccessCache.date(of:))
        inputTokens = limit.inputTokens
        outputTokens = limit.outputTokens
    }

    /// Whether the quota is used up: it counts requests and none are left.
    var exhausted: Bool {
        guard let remaining else { return false }
        return remaining <= 0
    }
}

extension HarnessRateLimit {
    /// The quota is of a kind this client shows.
    var isShown: Bool { RateLimitInfo(self) != nil }
}
