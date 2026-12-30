//
//  WorkBox.swift
//  TinfoilChat
//
//  Created on 09/10/26.
//  Copyright © 2026 Tinfoil. All rights reserved.

import SwiftUI
import TinfoilIcons

/// One step inside a run of agentic work: a thinking round, an adjacent
/// group of web searches, or an adjacent group of URL fetches.
enum WorkStep: Equatable {
    case thinking(content: String, isThinking: Bool, duration: Double?, startedAt: Double?)
    case webSearches([WebSearchInstance])
    case urlFetches([URLFetchState])
    case connectorCall(ConnectorCallState)
    case bunkerStep(BunkerStepState)
    case researchSubtopics(ResearchSubtopicsState)
    case researchSteer(ResearchSteerState)
    case note(String)

    /// Stable within a run; combine with the run's start index for a
    /// globally unique row id.
    var id: String {
        switch self {
        case .thinking:
            return "thinking"
        case .webSearches(let group):
            return "searches:\(group.first?.id ?? "")"
        case .urlFetches(let group):
            return "fetches:\(group.first?.id ?? "")"
        case .connectorCall(let call):
            return "connector:\(call.id)"
        case .bunkerStep(let step):
            return "bunker:\(step.id)"
        case .researchSubtopics(let step):
            return "subtopics:\(step.id)"
        case .researchSteer(let step):
            return "steer:\(step.id)"
        case .note:
            return "note"
        }
    }

    var isInFlight: Bool {
        switch self {
        case .thinking(_, let isThinking, _, _):
            return isThinking
        case .webSearches(let group):
            return group.contains { $0.status == .searching }
        case .urlFetches(let group):
            return group.contains { $0.status == .fetching }
        case .connectorCall(let call):
            return call.status == .running
        case .bunkerStep(let step):
            return step.status == .running
        case .researchSubtopics(let step):
            return step.status == .running
        case .researchSteer(let step):
            return !step.isApplied
        case .note:
            return false
        }
    }

    var connector: ConnectorCallState? {
        guard case .connectorCall(let call) = self else { return nil }
        return call
    }
}

/// What the agent is doing right now, derived from the last step of an
/// active run. Drives the collapsed row's header while streaming.
enum WorkActivity: Equatable {
    case thinking
    case searching(query: String?)
    case reading(count: Int)
    case calling(String)
    case workingInBunker(String)
    case researchingSubtopics(String)
    /// Every step has settled but the stream hasn't produced answer text yet.
    case idle
}

/// What a work header says, and how it reads.
struct WorkLabel: Equatable {
    enum Tone: Equatable {
        case live
        case settled
        case failed
        case blocked
    }

    let text: String
    let tone: Tone
    /// A thought or run still working shimmers.
    var shimmers = false
}

extension WorkStep {
    /// What a finished thought says; one the chat service timed no duration
    /// for shows no time.
    static func thoughtLabel(duration: Double?) -> String {
        guard let duration, duration >= Constants.UI.WorkSteps.minimumShownThoughtSeconds else { return "Thought" }
        return "Thought for \(ElapsedTime.label(duration))"
    }

    /// When the step started, in epoch milliseconds: the earliest stamp of
    /// its parts.
    var startedAt: Double? {
        switch self {
        case .thinking(_, _, _, let startedAt):
            return startedAt
        case .webSearches(let group):
            return group.compactMap(\.startedAt).min()
        case .urlFetches(let group):
            return group.compactMap(\.startedAt).min()
        case .connectorCall(let call):
            return call.startedAt
        case .bunkerStep(let step):
            return step.startedAt
        case .researchSubtopics(let step):
            return step.startedAt
        case .researchSteer(let step):
            return step.startedAt
        case .note:
            return nil
        }
    }

    /// When the step ended, in epoch milliseconds: the latest end of its
    /// parts. A thought ends as long after it started as it thought.
    var endedAt: Double? {
        switch self {
        case .thinking(_, _, let duration, let startedAt):
            guard let startedAt, let duration else { return nil }
            return startedAt + duration * Constants.UI.WorkSteps.millisecondsPerSecond
        case .webSearches(let group):
            return group.compactMap(\.endedAt).max()
        case .urlFetches(let group):
            return group.compactMap(\.endedAt).max()
        case .connectorCall(let call):
            return call.endedAt
        case .bunkerStep(let step):
            return step.endedAt
        case .researchSubtopics(let step):
            return step.endedAt
        case .researchSteer(let step):
            return step.endedAt
        case .note:
            return nil
        }
    }

    /// What the step's details hold, as VoiceOver names them.
    var detailsName: String {
        switch self {
        case .thinking: return "reasoning"
        case .webSearches: return "searches"
        case .urlFetches: return "links"
        case .connectorCall: return "arguments"
        case .bunkerStep: return "Bunker step details"
        case .researchSubtopics: return Constants.Research.subtopicsDetailsName
        case .researchSteer: return Constants.Research.steerDetailsName
        case .note: return "note"
        }
    }

    /// What the step's header says: what it is doing while it runs, and
    /// what it did once it settles. The summaries are the chat service's
    /// live description of a thought or search.
    func label(
        isActive: Bool,
        thinkingSummary: String? = nil,
        webSearchSummary: String? = nil,
        showConnectorName: Bool = true,
        alone: Bool = false
    ) -> WorkLabel {
        switch self {
        case .thinking(_, _, let duration, _):
            guard isActive else { return WorkLabel(text: Self.thoughtLabel(duration: duration), tone: .settled) }
            return WorkLabel(text: Self.nonEmpty(thinkingSummary) ?? "Thinking", tone: .live, shimmers: true)
        case .webSearches(let group):
            if isActive {
                if group.count > 1 {
                    return WorkLabel(text: "Searching the web on \(group.count) queries", tone: .live)
                }
                return WorkLabel(text: Self.searchingLabel(summary: webSearchSummary, query: group.first?.query), tone: .live)
            }
            switch Self.status(of: group) {
            case .failed:
                return WorkLabel(text: "Search failed", tone: .failed)
            case .blocked:
                return WorkLabel(text: group.compactMap(\.reason).first ?? "Search blocked", tone: .blocked)
            case .searching, .completed:
                return WorkLabel(text: "Searched the web on \(group.count) quer\(group.count == 1 ? "y" : "ies")", tone: .settled)
            }
        case .urlFetches(let group):
            if isActive {
                return WorkLabel(text: "Reading \(group.count) link\(group.count == 1 ? "" : "s")", tone: .live)
            }
            let read = group.filter { $0.status == .completed }.count
            if read == 0 {
                return WorkLabel(text: "Tried to read \(group.count) link\(group.count == 1 ? "" : "s")", tone: .settled)
            }
            return WorkLabel(text: "Read \(read) link\(read == 1 ? "" : "s")", tone: .settled)
        case .connectorCall(let call):
            let name = showConnectorName ? "\(call.toolName) · \(call.connectorName)" : call.toolName
            return WorkLabel(text: name, tone: isActive ? .live : .settled)
        case .bunkerStep(let step):
            let tone: WorkLabel.Tone
            switch step.status {
            case .running: tone = isActive ? .live : .settled
            case .failed: tone = .failed
            case .completed, .stopped: tone = .settled
            }
            return WorkLabel(text: step.headerTitle(alone: alone), tone: tone, shimmers: isActive && step.status == .running)
        case .researchSubtopics(let step):
            let tone: WorkLabel.Tone
            switch step.status {
            case .running: tone = isActive ? .live : .settled
            case .failed: tone = .failed
            case .completed, .stopped: tone = .settled
            }
            return WorkLabel(text: step.headerTitle, tone: tone, shimmers: isActive && step.status == .running)
        case .researchSteer(let step):
            let tone: WorkLabel.Tone = isActive && !step.isApplied ? .live : .settled
            return WorkLabel(text: step.headerTitle, tone: tone)
        case .note:
            return WorkLabel(text: "", tone: .settled)
        }
    }

    static func searchingLabel(summary: String?, query: String?) -> String {
        if let summary = nonEmpty(summary) { return summary }
        if let query { return "Searching the web: \(query)" }
        return "Searching the web"
    }

    /// The status a group of searches shows as one: searching while any
    /// runs, then failed, then blocked, and otherwise completed.
    private static func status(of group: [WebSearchInstance]) -> WebSearchStatus {
        let statuses = group.map(\.status)
        for status in [WebSearchStatus.searching, .failed, .blocked] where statuses.contains(status) {
            return status
        }
        return .completed
    }

    fileprivate static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}

/// Which work rows of a message are open. It belongs to the message's row
/// in the table rather than to its view, so a row still shows what it showed
/// when the table hosts the message in another cell.
final class WorkStepExpansion: ObservableObject {
    @Published private(set) var expandedRows: Set<String> = []

    func isExpanded(_ rowId: String) -> Bool {
        expandedRows.contains(rowId)
    }

    func toggle(_ rowId: String) {
        expandedRows.formSymmetricDifference([rowId])
    }

    /// Opens or closes a step standing alone, and with it the same step as
    /// the first of the run it may grow into, so what the step shows stays
    /// open when more steps join it.
    func toggleLoneStep(_ step: WorkStep, rowId: String) {
        let firstStepRowId = WorkRun.stepRowId(step, at: 0, in: rowId)
        let rows = [rowId, firstStepRowId]
        if isExpanded(rowId) {
            expandedRows.subtract(rows)
        } else {
            expandedRows.formUnion(rows)
        }
    }
}

/// Whole-second durations as work steps show them, both while they run and
/// once they finish: "8s", "3m 33s", "1h 4m".
enum ElapsedTime {
    private static let secondsPerMinute = 60
    private static let secondsPerHour = 3_600

    static func label(_ seconds: Double) -> String {
        let time = parts(seconds)
        if time.hours > 0 { return "\(time.hours)h \(time.minutes)m" }
        if time.minutes > 0 { return "\(time.minutes)m \(time.seconds)s" }
        return "\(time.seconds)s"
    }

    /// The same duration as VoiceOver says it, such as "3 minutes, 33 seconds".
    static func spokenLabel(_ seconds: Double) -> String {
        let time = parts(seconds)
        let components = time.hours > 0
            ? DateComponents(hour: time.hours, minute: time.minutes)
            : time.minutes > 0
                ? DateComponents(minute: time.minutes, second: time.seconds)
                : DateComponents(second: time.seconds)
        return spokenFormatter.string(from: components) ?? label(seconds)
    }

    private static let spokenFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute, .second]
        return formatter
    }()

    /// Whole elapsed seconds, as a clock counts them, never below zero.
    private static func parts(_ seconds: Double) -> (hours: Int, minutes: Int, seconds: Int) {
        let whole = seconds.isFinite ? Int(max(0, seconds)) : 0
        return (whole / secondsPerHour, whole % secondsPerHour / secondsPerMinute, whole % secondsPerMinute)
    }
}

/// A consecutive run of trace steps (thinking / searches / fetches) with
/// no visible answer text or GenUI widget in between. Rendered collapsed
/// as a single row naming what the run did.
struct WorkRun: Equatable {
    let steps: [WorkStep]
    /// The run is the research a reply made of its question before it
    /// answered.
    var isResearch = false

    /// When the run started, in epoch milliseconds: its earliest stamp.
    var startedAt: Double? {
        steps.compactMap(\.startedAt).min()
    }

    /// How long the run worked, in seconds: from its earliest stamp to the
    /// latest end of its steps.
    var duration: Double? {
        guard let startedAt, let endedAt = steps.compactMap(\.endedAt).max(), endedAt >= startedAt else { return nil }
        return (endedAt - startedAt) / Constants.UI.WorkSteps.millisecondsPerSecond
    }

    /// The row id a step of the run is opened under. A run can hold more
    /// than one step of a kind, so its position tells them apart.
    static func stepRowId(_ step: WorkStep, at index: Int, in runRowId: String) -> String {
        "\(runRowId)/\(index):\(step.id)"
    }

    /// What the run's header says: what it is doing now while it is live,
    /// and what it did once it settles.
    func label(isActive: Bool, thinkingSummary: String? = nil, webSearchSummary: String? = nil) -> WorkLabel {
        guard isActive else {
            let tone: WorkLabel.Tone = allBunkerStepsFailed ? .failed : .settled
            return WorkLabel(text: summaryLabel, tone: tone)
        }
        if isResearch { return WorkLabel(text: "Researching…", tone: .live, shimmers: true) }
        switch liveActivity {
        case .thinking:
            return WorkLabel(text: WorkStep.nonEmpty(thinkingSummary) ?? "Thinking", tone: .live, shimmers: true)
        case .searching(let query):
            return WorkLabel(text: WorkStep.searchingLabel(summary: webSearchSummary, query: query), tone: .live)
        case .reading(let count):
            return WorkLabel(text: "Reading \(count) link\(count == 1 ? "" : "s")", tone: .live)
        case .calling(let name):
            return WorkLabel(text: name, tone: .live)
        case .workingInBunker(let title):
            return WorkLabel(text: title, tone: .live, shimmers: true)
        case .researchingSubtopics(let title):
            return WorkLabel(text: title, tone: .live, shimmers: true)
        case .idle:
            return WorkLabel(text: "Working", tone: .live, shimmers: true)
        }
    }

    var liveActivity: WorkActivity {
        guard let last = steps.last, last.isInFlight else { return .idle }
        switch last {
        case .thinking:
            return .thinking
        case .webSearches(let group):
            return .searching(query: group.last(where: { $0.status == .searching })?.query)
        case .urlFetches(let group):
            return .reading(count: group.count)
        case .connectorCall:
            return .calling(last.label(isActive: true).text)
        case .bunkerStep(let step):
            return .workingInBunker(step.headerTitle(alone: false))
        case .researchSubtopics(let step):
            return .researchingSubtopics(step.headerTitle)
        case .researchSteer, .note:
            return .idle
        }
    }

    /// Names what the run did, each kind of action once in the order the run
    /// first took it: "Thought, searched the web, and read 3 links".
    var summaryLabel: String {
        if isResearch { return researchLabel }
        let calls = callCount
        var actions: [String] = []
        var hasThought = false
        var hasSearched = false
        var hasRead = false
        var hasCalled = false
        var hasWorkedInBunker = false
        var hasResearchedSubtopics = false
        for step in steps {
            switch step {
            case .thinking(_, _, let duration, _) where !hasThought:
                if calls > 0, let duration, duration < Constants.UI.WorkSteps.minimumShownThoughtSeconds { continue }
                hasThought = true
                actions.append("thought")
            case .webSearches where !hasSearched:
                hasSearched = true
                actions.append("searched the web")
            case .urlFetches where !hasRead:
                hasRead = true
                actions.append(readAction)
            case .connectorCall(let call) where !hasCalled:
                hasCalled = true
                let plugins = pluginCount
                if plugins == 1 {
                    actions.append("used \(call.connectorName)" + (calls == 1 ? "" : " \(calls) times"))
                } else {
                    actions.append("made \(calls) calls across \(plugins) plugins")
                }
            case .bunkerStep where !hasWorkedInBunker:
                hasWorkedInBunker = true
                actions.append(bunkerAction)
            case .researchSubtopics where !hasResearchedSubtopics:
                hasResearchedSubtopics = true
                actions.append("researched subtopics")
            default:
                break
            }
        }
        let sentence: String
        switch actions.count {
        case 0:
            return "Worked"
        case 1:
            sentence = actions[0]
        case 2:
            sentence = "\(actions[0]) and \(actions[1])"
        default:
            sentence = actions.dropLast().joined(separator: ", ") + ", and \(actions[actions.count - 1])"
        }
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    /// The links the run read, across all its link reads; a run whose every
    /// read failed tried to read them.
    private var readAction: String {
        let read = fetches.filter { $0.status == .completed }.count
        if read > 0 { return read == 1 ? "read a link" : "read \(read) links" }
        return fetches.count == 1 ? "tried to read a link" : "tried to read \(fetches.count) links"
    }

    var hasBunkerSteps: Bool {
        !bunkerSteps.isEmpty
    }

    private var bunkerSteps: [BunkerStepState] {
        steps.compactMap { step in
            if case .bunkerStep(let bunker) = step { return bunker }
            return nil
        }
    }

    /// Running step count shown beside elapsed time on active non-research
    /// Bunker work once a run spans multiple steps.
    var runningBunkerStepCountText: String? {
        guard !isResearch else { return nil }
        return Self.runningBunkerStepCountText(for: bunkerSteps.count)
    }

    static func runningBunkerStepCountText(for count: Int) -> String? {
        guard count > 1 else { return nil }
        return "\(count) steps"
    }

    private var bunkerAction: String {
        let bunker = bunkerSteps
        if bunker.contains(where: { $0.status == .completed }) {
            return Constants.Bunker.workedAction
        }
        if bunker.contains(where: { $0.status == .failed }) {
            return Constants.Bunker.failedWorkAction
        }
        return Constants.Bunker.stoppedWorkAction
    }

    private var allBunkerStepsFailed: Bool {
        let bunker = bunkerSteps
        let actionCount = steps.count {
            if case .note = $0 { return false }
            return true
        }
        return !bunker.isEmpty && bunker.count == actionCount && bunker.allSatisfy { $0.status == .failed }
    }

    /// How long a research took, and how many searches it made and links it
    /// read across all its steps: "Researched for 12m 3s: 14 searches, 23
    /// links read".
    private var researchLabel: String {
        let searches = steps.reduce(0) { count, step in
            switch step {
            case .webSearches(let group):
                return count + group.count
            case .researchSubtopics(let subtopics):
                return count + subtopics.totalSearches
            default:
                return count
            }
        }
        let subtopicPages = steps.reduce(0) { count, step in
            if case .researchSubtopics(let subtopics) = step {
                return count + subtopics.totalPagesRead
            }
            return count
        }
        let read = fetches.filter { $0.status == .completed }.count + subtopicPages
        var counts: [String] = []
        if searches > 0 { counts.append(searches == 1 ? "1 search" : "\(searches) searches") }
        if read > 0 { counts.append(read == 1 ? "1 link read" : "\(read) links read") }
        let calls = callCount
        if calls > 0 { counts.append(calls == 1 ? "1 plugin call" : "\(calls) plugin calls") }
        let researched = duration.map { "Researched for \(ElapsedTime.label($0))" } ?? "Researched"
        return counts.isEmpty ? researched : "\(researched): \(counts.joined(separator: ", "))"
    }

    private var fetches: [URLFetchState] {
        steps.flatMap { step -> [URLFetchState] in
            if case .urlFetches(let group) = step { return group }
            return []
        }
    }

    private var callCount: Int {
        steps.count { $0.connector != nil }
    }

    fileprivate var pluginCount: Int {
        Set(steps.lazy.compactMap { $0.connector?.connectorId }).count
    }
}

/// The header of a work row. While the work runs it shows a progress
/// indicator, what the work is doing and how long it has run; once the work
/// settles, what it did. The chevron after the text turns down while the
/// row is open.
struct WorkHeader: View {
    let label: WorkLabel
    let isActive: Bool
    /// When the work started, in epoch milliseconds. Work with no stamp
    /// counts from when its header first showed.
    let startedAt: Double?
    let isExpanded: Bool
    let detailsName: String
    let isDarkMode: Bool
    /// What VoiceOver says of the header in place of its text, if anything.
    var spokenText: String? = nil
    /// Short live metadata shown beside elapsed time, such as Bunker step count.
    var badgeText: String? = nil
    /// The symbol running work leads with in place of the progress indicator,
    /// if any.
    var runningIcon: TinfoilIcon? = nil
    var faviconURL: String? = nil
    let onToggle: () -> Void

    @State private var shownAt = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var start: Date {
        startedAt.map { Date(timeIntervalSince1970: $0 / Constants.UI.WorkSteps.millisecondsPerSecond) } ?? shownAt
    }

    var body: some View {
        if isActive {
            TimelineView(.periodic(from: start, by: Constants.UI.WorkSteps.elapsedTickSeconds)) { context in
                header(elapsed: context.date.timeIntervalSince(start))
            }
        } else {
            header(elapsed: nil)
        }
    }

    private func header(elapsed: TimeInterval?) -> some View {
        Button(action: onToggle) {
            HStack(spacing: Constants.UI.WorkSteps.headerSpacing) {
                if elapsed != nil {
                    if let runningIcon {
                        Image(tinfoil: runningIcon)
                            .font(.subheadline)
                            .foregroundColor(isDarkMode ? .white.opacity(0.8) : .black.opacity(0.7))
                            .symbolEffect(.pulse, isActive: !reduceMotion)
                            .accessibilityHidden(true)
                    } else {
                        StreamingIndicator(isDarkMode: isDarkMode)
                    }
                }
                if let faviconURL {
                    FaviconView(url: faviconURL, isDarkMode: isDarkMode)
                        .accessibilityHidden(true)
                }
                labelText
                if let badgeText {
                    Text("·")
                        .font(.subheadline)
                        .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.45))
                        .fixedSize()
                        .accessibilityHidden(true)
                    Text(badgeText)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.45))
                        .fixedSize()
                }
                if let elapsed {
                    if badgeText != nil {
                        Text("·")
                            .font(.subheadline)
                            .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.45))
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                    Text(ElapsedTime.label(elapsed))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.45))
                        .fixedSize()
                }
                Image(tinfoil: .chevronRight)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(isDarkMode ? .white.opacity(0.4) : .black.opacity(0.4))
                    .rotationEffect(.degrees(isExpanded ? Constants.UI.WorkSteps.chevronExpandedRotation : 0))
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: Constants.UI.WorkSteps.chevronAnimationDuration),
                        value: isExpanded
                    )
                    .fixedSize()
            }
            .padding(.vertical, Constants.UI.WorkSteps.headerVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(NoHighlightButtonStyle())
        .accessibilityLabel(spokenText ?? [label.text, badgeText, elapsed.map(ElapsedTime.spokenLabel)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint(isExpanded ? "Hides the \(detailsName)" : "Shows the \(detailsName)")
    }

    /// Live text stays on one line so the time after it stays in view; what
    /// a settled step did wraps at large text sizes rather than being cut.
    @ViewBuilder
    private var labelText: some View {
        let text = Text(label.text)
            .font(.subheadline)
            .foregroundColor(labelColor)
            .lineLimit(label.tone == .live ? 1 : nil)
            .truncationMode(.tail)
        if label.shimmers {
            text.modifier(TextShimmerAnimation())
        } else {
            text
        }
    }

    private var labelColor: Color {
        switch label.tone {
        case .live: return isDarkMode ? .white : .black.opacity(0.8)
        case .settled: return isDarkMode ? .white.opacity(0.7) : .black.opacity(0.6)
        case .failed, .blocked: return .red.opacity(0.8)
        }
    }
}

/// A thought, searches or link reads standing alone in a reply: a header
/// that opens the step's details in a box below it.
struct WorkStepBox: View {
    let step: WorkStep
    let rowId: String
    let isActive: Bool
    let isDarkMode: Bool
    let thinkingSummary: String?
    let webSearchSummary: String?
    /// Total Bunker steps across the whole streaming reply so a standalone step
    /// after a steering bubble still displays the reply-wide step count.
    var runningBunkerSteps: Int = 0
    @ObservedObject var expansion: WorkStepExpansion
    var savedFileAttachments: [String: Attachment] = [:]
    var downloadingAttachmentId: String? = nil
    var onDownloadAttachment: ((Attachment) -> Void)? = nil
    var onPreviewAttachment: ((Attachment) -> Void)? = nil
    var onPromoteAttachment: (@MainActor (Attachment) -> ProjectFileSave?)? = nil

    var bunkerBadgeText: String? {
        guard case .bunkerStep = step else { return nil }
        return WorkRun.runningBunkerStepCountText(for: runningBunkerSteps)
    }

    var body: some View {
        let isExpanded = expansion.isExpanded(rowId)
        VStack(alignment: .leading, spacing: 0) {
            WorkHeader(
                label: step.label(isActive: isActive, thinkingSummary: thinkingSummary, webSearchSummary: webSearchSummary, alone: true),
                isActive: isActive,
                startedAt: step.startedAt,
                isExpanded: isExpanded,
                detailsName: step.detailsName,
                isDarkMode: isDarkMode,
                badgeText: bunkerBadgeText,
                onToggle: { expansion.toggleLoneStep(step, rowId: rowId) }
            )
            if isExpanded {
                let showsPassedFooter = !isActive && step.allScreenedContentPassed
                VStack(alignment: .leading, spacing: 0) {
                    WorkStepDetails(
                        step: step,
                        isDarkMode: isDarkMode,
                        hidePassedFooter: showsPassedFooter || isActive,
                        savedFileAttachments: savedFileAttachments,
                        downloadingAttachmentId: downloadingAttachmentId,
                        onDownloadAttachment: onDownloadAttachment,
                        onPreviewAttachment: onPreviewAttachment,
                        onPromoteAttachment: onPromoteAttachment
                    )
                    .padding(.horizontal, Constants.UI.WorkSteps.boxPadding)
                    .padding(.top, step.detailsInsets.top)
                    .padding(.bottom, step.detailsInsets.bottom)

                    if showsPassedFooter {
                        PromptInjectionFooter(
                            status: .passed,
                            isDarkMode: isDarkMode,
                            horizontalPadding: Constants.UI.WorkSteps.boxPadding
                        )
                    }
                }
                .workStepsBox(isDarkMode: isDarkMode)
            }
        }
    }
}

/// A run of work in a reply: a header for the whole run that opens a box
/// listing its steps, each of which opens in place to its details.
struct WorkBox: View {
    let run: WorkRun
    let rowId: String
    /// The run is the latest row of a reply that is streaming.
    let isActive: Bool
    let isStreaming: Bool
    let isDarkMode: Bool
    let thinkingSummary: String?
    let webSearchSummary: String?
    /// Total Bunker steps across the whole streaming reply when steering notes
    /// split work into multiple groups.
    var runningBunkerSteps: Int? = nil
    @ObservedObject var expansion: WorkStepExpansion
    var savedFileAttachments: [String: Attachment] = [:]
    var downloadingAttachmentId: String? = nil
    var onDownloadAttachment: ((Attachment) -> Void)? = nil
    var onPreviewAttachment: ((Attachment) -> Void)? = nil
    var onPromoteAttachment: (@MainActor (Attachment) -> ProjectFileSave?)? = nil

    private var bunkerBadgeText: String? {
        guard isActive, !run.isResearch, run.hasBunkerSteps else { return nil }
        if let runningBunkerSteps, runningBunkerSteps > 0 {
            return WorkRun.runningBunkerStepCountText(for: runningBunkerSteps)
        }
        return run.runningBunkerStepCountText
    }

    var body: some View {
        let isExpanded = expansion.isExpanded(rowId)
        VStack(alignment: .leading, spacing: 0) {
            WorkHeader(
                label: run.label(isActive: isActive, thinkingSummary: thinkingSummary, webSearchSummary: webSearchSummary),
                isActive: isActive,
                startedAt: run.startedAt,
                isExpanded: isExpanded,
                detailsName: "steps",
                isDarkMode: isDarkMode,
                badgeText: bunkerBadgeText,
                runningIcon: run.isResearch ? Constants.Research.icon : nil,
                onToggle: { expansion.toggle(rowId) }
            )
            if isExpanded {
                let footerStatus = summarizeWorkStepsInjection(run.steps, isActive: isActive)
                let hidePassedFooter = footerStatus == .passed || isActive
                let showConnectorNames = isActive || run.isResearch || run.pluginCount > 1
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(run.steps.enumerated()), id: \.offset) { index, step in
                        if index > 0 {
                            Rectangle()
                                .fill(workStepsBorderColor(isDarkMode: isDarkMode))
                                .frame(height: Constants.UI.WorkSteps.boxBorderWidth)
                        }
                        stepRow(step, at: index, hidePassedFooter: hidePassedFooter, showConnectorName: showConnectorNames)
                    }
                    if let footerStatus {
                        PromptInjectionFooter(
                            status: footerStatus,
                            isDarkMode: isDarkMode,
                            horizontalPadding: Constants.UI.WorkSteps.boxPadding
                        )
                    }
                }
                .workStepsBox(isDarkMode: isDarkMode)
            }
        }
    }

    /// A step of the run: its own header, live while that step runs, which
    /// opens the step's details below it.
    @ViewBuilder
    private func stepRow(_ step: WorkStep, at index: Int, hidePassedFooter: Bool, showConnectorName: Bool) -> some View {
        if case .note(let content) = step {
            LaTeXMarkdownView(content: content, isDarkMode: isDarkMode)
                .equatable()
                .opacity(Constants.UI.WorkSteps.noteOpacity)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Constants.UI.WorkSteps.boxPadding)
                .padding(.vertical, Constants.UI.WorkSteps.boxPadding)
        } else {
            let stepRowId = WorkRun.stepRowId(step, at: index, in: rowId)
            let isStepActive = isStreaming && step.isInFlight
            let isStepExpanded = expansion.isExpanded(stepRowId)
            VStack(alignment: .leading, spacing: 0) {
                WorkHeader(
                    label: step.label(
                        isActive: isStepActive,
                        thinkingSummary: isStepActive ? thinkingSummary : nil,
                        webSearchSummary: isStepActive ? webSearchSummary : nil,
                        showConnectorName: showConnectorName
                    ),
                    isActive: isStepActive,
                    startedAt: step.startedAt,
                    isExpanded: isStepExpanded,
                    detailsName: step.detailsName,
                    isDarkMode: isDarkMode,
                    faviconURL: step.connector?.connectorURL,
                    onToggle: { expansion.toggle(stepRowId) }
                )
                if isStepExpanded {
                    WorkStepDetails(
                        step: step,
                        isDarkMode: isDarkMode,
                        hidePassedFooter: hidePassedFooter,
                        savedFileAttachments: savedFileAttachments,
                        downloadingAttachmentId: downloadingAttachmentId,
                        onDownloadAttachment: onDownloadAttachment,
                        onPreviewAttachment: onPreviewAttachment,
                        onPromoteAttachment: onPromoteAttachment
                    )
                    .padding(.bottom, step.detailsInsets.bottom)
                }
            }
            .padding(.horizontal, Constants.UI.WorkSteps.boxPadding)
        }
    }
}

extension CompactionMarker {
    /// What the marker's header says: that the chat is being compacted while
    /// its summary is written, and how many messages the summary covers once
    /// it is.
    var label: WorkLabel {
        guard !isRunning else { return WorkLabel(text: "Compacting conversation", tone: .live, shimmers: true) }
        guard let coveredMessages else { return WorkLabel(text: "Compacted earlier messages", tone: .settled) }
        return WorkLabel(text: "Compacted \(coveredMessages) earlier message\(coveredMessages == 1 ? "" : "s")", tone: .settled)
    }
}

/// A compaction marker above the message after it: a header saying the
/// chat's earlier messages were summarized, which opens the summary the
/// model reads in their place.
struct CompactionBox: View {
    let marker: CompactionMarker
    let isDarkMode: Bool
    @ObservedObject var expansion: WorkStepExpansion

    var body: some View {
        let isExpanded = expansion.isExpanded(marker.id)
        VStack(alignment: .leading, spacing: 0) {
            WorkHeader(
                label: marker.label,
                isActive: marker.isRunning,
                startedAt: marker.startedAt,
                isExpanded: isExpanded,
                detailsName: "summary",
                isDarkMode: isDarkMode,
                spokenText: marker.isRunning ? nil : Constants.Accessibility.summarizedMessagesSeparator,
                onToggle: { expansion.toggle(marker.id) }
            )
            if isExpanded && !marker.isRunning {
                VStack(alignment: .leading, spacing: Constants.UI.Compaction.noteSpacing) {
                    LaTeXMarkdownView(content: marker.summary, isDarkMode: isDarkMode)
                        .equatable()
                    Text("The assistant now reads this summary instead of the messages above.")
                        .font(.caption)
                        .foregroundColor(isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5))
                }
                .padding(Constants.UI.WorkSteps.boxPadding)
                .workStepsBox(isDarkMode: isDarkMode)
            }
        }
    }
}

/// What a step holds: a thought's text, each search with its results, or
/// each link read, failed ones included.
private struct WorkStepDetails: View {
    let step: WorkStep
    let isDarkMode: Bool
    var hidePassedFooter: Bool = false
    var savedFileAttachments: [String: Attachment] = [:]
    var downloadingAttachmentId: String? = nil
    var onDownloadAttachment: ((Attachment) -> Void)? = nil
    var onPreviewAttachment: ((Attachment) -> Void)? = nil
    var onPromoteAttachment: (@MainActor (Attachment) -> ProjectFileSave?)? = nil

    var body: some View {
        switch step {
        case .thinking(let content, _, _, _):
            ThoughtText(content: content, isDarkMode: isDarkMode)
        case .connectorCall(let call):
            if call.arguments.isEmpty {
                Text("No arguments")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ConnectorCallArguments(arguments: call.arguments)
            }
        case .bunkerStep(let step):
            BunkerStepDetailsView(
                step: step,
                isDarkMode: isDarkMode,
                savedFileAttachments: savedFileAttachments,
                downloadingAttachmentId: downloadingAttachmentId,
                onDownloadAttachment: onDownloadAttachment,
                onPreviewAttachment: onPreviewAttachment,
                onPromoteAttachment: onPromoteAttachment
            )
        case .researchSubtopics(let step):
            ResearchSubtopicsDetailsView(step: step, isDarkMode: isDarkMode)
        case .researchSteer(let step):
            ResearchSteerDetailsView(step: step, isDarkMode: isDarkMode)
        case .note(let content):
            LaTeXMarkdownView(content: content, isDarkMode: isDarkMode)
                .equatable()
                .opacity(Constants.UI.WorkSteps.noteOpacity)
        case .webSearches(let group):
            let allPassed = areAllSearchesPassed(group)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(group) { instance in
                    WebSearchQueryRow(
                        instance: instance,
                        isDarkMode: isDarkMode,
                        hidePassedStatus: allPassed
                    )
                }
                if allPassed && !hidePassedFooter {
                    PromptInjectionFooter(
                        status: .passed,
                        isDarkMode: isDarkMode,
                        horizontalPadding: 0
                    )
                }
            }
        case .urlFetches(let group):
            let allPassed = areAllFetchesPassed(group)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(group) { fetch in
                    URLFetchRow(
                        fetch: fetch,
                        isDarkMode: isDarkMode,
                        hidePassedStatus: allPassed
                    )
                }
                if allPassed && !hidePassedFooter {
                    PromptInjectionFooter(
                        status: .passed,
                        isDarkMode: isDarkMode,
                        horizontalPadding: 0
                    )
                }
            }
        }
    }
}

/// A thought's text in chunks, so a very long thought never lays out as
/// one Text whose layout blocks the main thread.
private struct ThoughtText: View {
    let content: String
    let isDarkMode: Bool

    @State private var chunks: [ThinkingChunk]? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let chunks {
                ForEach(chunks) { chunk in
                    ThinkingChunkView(chunk: chunk, isDarkMode: isDarkMode)
                        .equatable()
                }
            } else if !content.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        }
        // A thought still streaming is chunked again as it grows.
        .task(id: content) {
            guard !content.isEmpty else { return }
            let text = content
            let chunked = await Task.detached {
                ThinkingTextChunker.chunk(growing: text)
            }.value
            guard !Task.isCancelled else { return }
            chunks = chunked
        }
    }
}

private extension WorkStep {
    /// The space a box leaves above and below a step's details. Each kind's
    /// rows pad themselves, so the box adds what brings them to its padding.
    var detailsInsets: (top: CGFloat, bottom: CGFloat) {
        let layout = Constants.UI.WorkSteps.self
        switch self {
        case .thinking:
            return (layout.boxPadding, layout.boxPadding - layout.thoughtParagraphSpacing)
        case .webSearches:
            return (layout.boxPadding - layout.searchRowPadding, layout.boxPadding - layout.searchRowPadding)
        case .urlFetches:
            return (layout.boxPadding - layout.linkRowPadding, layout.boxPadding - layout.linkRowPadding)
        case .connectorCall, .bunkerStep, .researchSubtopics, .researchSteer, .note:
            return (layout.boxPadding, layout.boxPadding)
        }
    }
}

func workStepsBorderColor(isDarkMode: Bool) -> Color {
    isDarkMode ? .white.opacity(0.1) : .black.opacity(0.1)
}

private extension View {
    /// The bordered box a work row opens its details in.
    func workStepsBox(isDarkMode: Bool) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: Constants.UI.WorkSteps.boxCornerRadius)
                    .stroke(workStepsBorderColor(isDarkMode: isDarkMode), lineWidth: Constants.UI.WorkSteps.boxBorderWidth)
            )
    }
}
