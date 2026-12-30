import Foundation

/// Builds what the views show from what the harness sends: a message from
/// its blocks, and a chat from its summary.
enum ChatViewMapping {
    private static let searchTool = "web_search"
    private static let fetchTool = "web_fetch"

    private static func isShownTool(_ name: String?) -> Bool {
        guard let name else { return false }
        return name == searchTool
            || name == fetchTool
            || name == Constants.Research.webDownloadTool
            || name.hasPrefix(harnessWidgetPrefix)
    }

    /// A message as the view shows it. A reply thinks only in its last block:
    /// reasoning ends once the reply goes on to text or a tool call.
    /// shownAs is the id the message's row was first shown with, when a turn
    /// replaced the message's own.
    static func message(_ wire: HarnessMessage, streaming: Bool = false, shownAs id: String? = nil, shared: Bool = false) -> Message {
        let role: MessageRole = wire.role.value1 == .user ? .user : .assistant
        var message = Message(id: id ?? wire.id, role: role, content: wire.content ?? "", timestamp: ChatAccessCache.date(of: wire.createdAt) ?? .distantPast)
        message.modelDisplayName = wire.modelDisplayName
        message.model = wire.model
        message.isError = wire.isError
        if role == .assistant, wire.isInterrupted == true { message.replyStop = .stopped }
        message.annotations = wire.annotations?.compactMap { annotation in
            guard let citation = annotation.urlCitation else { return nil }
            return Annotation(type: "url_citation", url_citation: URLCitation(title: citation.title, url: citation.url, start_index: citation.startIndex, end_index: citation.endIndex))
        }
        message.attachments = wire.attachments?.map(attachment) ?? []
        message.answers = wire.answers ?? []
        message.quote = wire.quote
        message.isResearch = wire.research != nil
        if role == .user, let spoken = wire.spoken {
            message.spoken = VoiceSpeakers.apart(spoken.map {
                VoiceSpeakers.Heard(speaker: $0.speaker, text: $0.text, overheard: $0.overheard == true)
            })
        }
        guard role == .assistant else { return message }

        let blocks = wire.timeline ?? []
        var segments: [MessageSegment] = []
        var searches: [WebSearchInstance] = []
        var fetches: [URLFetchState] = []
        var toolCalls: [GenUIToolCall] = []
        var connectorCalls: [ConnectorCallState] = []
        var bunkerSteps: [BunkerStepState] = []
        var subtopicSteps: [ResearchSubtopicsState] = []
        var steerSteps: [ResearchSteerState] = []
        let stoppedBunkerFrom: Int = {
            guard wire.isInterrupted == true, !streaming else { return blocks.count }
            return (blocks.lastIndex { !isBunkerCall($0) } ?? -1) + 1
        }()
        let firstBunkerCallIndex: Int? = blocks.contains { isBunkerCall($0) && $0.result != nil }
            ? nil
            : blocks.firstIndex(where: isBunkerCall)
        // The sources of every search and page read, in the order found.
        var found: [WebSearchSource] = []
        var thoughts = ""
        var text = ""
        var thinkingSeconds = 0.0
        var thinking = false
        for (index, block) in blocks.enumerated() {
            let last = index == blocks.count - 1
            // A block of a type this client does not know is left out.
            switch block._type.value1 {
            case nil:
                continue
            case .thinking:
                let content = block.content ?? ""
                let isThinking = streaming && last && block.complete != true
                thoughts += (thoughts.isEmpty ? "" : "\n\n") + content
                if let duration = block.duration { thinkingSeconds += duration }
                thinking = thinking || isThinking
                segments.append(.thinking(content: content, isThinking: isThinking, duration: block.duration, startedAt: block.startedAt))
            case .content:
                let content = block.content ?? ""
                text += content
                segments.append(.text(content))
            case .toolCall:
                // A call to a connector's tool is told by what the harness
                // shows of it, whatever its server names the tool.
                if let call = block.display?.connector {
                    let callId = block.toolCallId ?? block.id
                    connectorCalls.append(connectorCall(call, id: callId, block: block, streaming: streaming))
                    segments.append(.connectorCall(callId: callId))
                    continue
                }
                if let tool = BunkerStepState.Tool(toolName: block.name) {
                    let step = bunkerStep(
                        tool: tool,
                        block: block,
                        streaming: streaming,
                        cutByStop: index >= stoppedBunkerFrom,
                        isStarting: index == firstBunkerCallIndex,
                        shared: shared
                    )
                    bunkerSteps.append(step)
                    segments.append(.bunkerStep(stepId: step.id))
                    continue
                }
                if block.name == Constants.Research.researchSubtopicsTool {
                    let step = researchSubtopicsStep(
                        block: block,
                        streaming: streaming,
                        cutByStop: wire.isInterrupted == true && !streaming && last,
                        shared: shared
                    )
                    subtopicSteps.append(step)
                    segments.append(.researchSubtopics(stepId: step.id))
                    continue
                }
                if block.name == Constants.Research.researchSteerTool {
                    let step = researchSteerStep(block: block)
                    steerSteps.append(step)
                    segments.append(.researchSteer(stepId: step.id))
                    continue
                }
                guard isShownTool(block.name) else { continue }
                let toolCallId = block.toolCallId ?? block.id
                let status = toolStatus(block, streaming: streaming)
                let batchInjection = promptInjectionSummary(block.display?.promptInjection)
                if block.name == searchTool || block.name == fetchTool || block.name == Constants.Research.webDownloadTool {
                    if batchInjection?.status != .unavailable, status != .failed {
                        let batchBlocked = batchInjection?.status == .blocked
                        found += (block.display?.sources.map(source) ?? []).filter {
                            batchBlocked
                                ? $0.injectionCheck == .passed
                                : ($0.injectionCheck != .unavailable && $0.injectionCheck != .blocked)
                        }
                    }
                }
                if block.name == searchTool {
                    let mappedStatus: WebSearchStatus = status == .completed
                        ? (batchInjection?.status == .blocked ? .blocked : .completed)
                        : status == .failed ? .failed : .searching
                    searches.append(WebSearchInstance(
                        id: block.id, query: block.display?.query, status: mappedStatus,
                        sources: block.display?.sources.map(source), reason: nil,
                        promptInjection: batchInjection,
                        startedAt: block.startedAt, endedAt: block.endedAt
                    ))
                    segments.append(.webSearch(searchId: block.id))
                } else if block.name == fetchTool || block.name == Constants.Research.webDownloadTool {
                    let isDownload = block.name == Constants.Research.webDownloadTool
                    let urls = fetchedUrls(block)
                    guard !urls.isEmpty else { continue }
                    let unread = unreadUrls(block.result)
                    let failedChecks = failedFetchChecks(block.display?.failed)
                    let sourceChecks = sourceFetchChecks(block.display?.sources)
                    let resultFinalURL = ((block.result?.value as? [String: Any])?["finalUrl"] as? String)
                        .flatMap { $0.isEmpty ? nil : $0 }
                    for (position, rawURL) in urls.enumerated() {
                        let id = position == 0 ? toolCallId : "\(toolCallId)-\(position)"
                        let failedCheck: PromptInjectionCheckStatus? = failedChecks[rawURL] ?? nil
                        let isFailed = failedChecks.keys.contains(rawURL) || unread.contains(rawURL)
                        let candidateFinalURL = isDownload ? (block.display?.sources.first?.url ?? resultFinalURL) : nil
                        let sourceCheck = (candidateFinalURL.flatMap { sourceChecks[$0] }) ?? sourceChecks[rawURL]
                        let isUnavailable = batchInjection?.status == .unavailable
                            || failedCheck == .unavailable
                            || sourceCheck == .unavailable
                        let resolvedURL: String
                        if isDownload, status == .completed, !isFailed, !isUnavailable,
                           let finalURL = candidateFinalURL, !finalURL.isEmpty {
                            resolvedURL = finalURL
                        } else {
                            resolvedURL = rawURL
                        }
                        let fetchStatus: URLFetchStatus
                        let injectionCheck: PromptInjectionCheckStatus?
                        if status == .running {
                            fetchStatus = .fetching
                            injectionCheck = nil
                        } else if status == .failed {
                            fetchStatus = .failed
                            injectionCheck = isUnavailable ? .unavailable : failedCheck
                        } else if isUnavailable {
                            fetchStatus = .failed
                            injectionCheck = .unavailable
                        } else if isFailed {
                            fetchStatus = failedCheck == .blocked ? .blocked : .failed
                            injectionCheck = failedCheck
                        } else {
                            fetchStatus = .completed
                            injectionCheck = sourceChecks[resolvedURL] ?? sourceChecks[rawURL]
                        }
                        let matchingSources: [WebSearchSource]?
                        if fetchStatus == .failed || fetchStatus == .blocked {
                            matchingSources = block.display == nil ? nil : []
                        } else if isDownload {
                            matchingSources = block.display?.sources.map(source)
                        } else {
                            matchingSources = block.display?.sources.filter { $0.url == resolvedURL }.map(source)
                        }
                        fetches.append(URLFetchState(
                            id: id, url: resolvedURL, status: fetchStatus,
                            isDownload: isDownload,
                            sources: matchingSources,
                            injectionCheck: injectionCheck,
                            startedAt: block.startedAt, endedAt: block.endedAt
                        ))
                        segments.append(.urlFetch(fetchId: id))
                    }
                } else {
                    toolCalls.append(GenUIToolCall(id: toolCallId, name: block.name ?? "", arguments: block.arguments ?? "", answers: QuestionAnswers(block)))
                    segments.append(.toolCall(toolCallId: toolCallId))
                }
            }
        }
        message.content = text
        message.thoughts = thoughts.isEmpty ? nil : thoughts
        message.isThinking = thinking
        message.isStreaming = streaming
        // A reply still thinking has thought for no settled time yet.
        message.generationTimeSeconds = !thinking && thinkingSeconds > 0 ? thinkingSeconds : nil
        message.thinkingDuration = thinkingSeconds > 0 ? thinkingSeconds : nil
        message.segments = segments
        message.webSearches = searches.isEmpty ? nil : searches
        message.webSearchState = searches.last.map { WebSearchState(query: $0.query, status: $0.status, sources: $0.sources ?? [], reason: nil) }
        message.urlFetches = fetches
        message.toolCalls = toolCalls
        message.connectorCalls = connectorCalls
        message.bunkerSteps = bunkerSteps
        message.researchSubtopics = subtopicSteps
        message.researchSteers = steerSteps
        // Tool results arrive before the final annotations. A link can cite
        // any of the reply's screened sources, even after another search.
        message.citationUrls = Set(found.lazy.map(\.url))
        message.citationUrls.formUnion((message.annotations ?? []).lazy.map(\.url_citation.url))
        message.citationUrls.remove("")
        if wire.research != nil {
            // A research lists every source it searched and read, and those
            // its report cites, once each.
            let cited = (message.annotations ?? []).map { WebSearchSource(id: $0.url_citation.url, title: $0.url_citation.title, url: $0.url_citation.url) }
            var listed: Set<String> = []
            let sources = (found + cited).filter { !$0.url.isEmpty && listed.insert($0.url).inserted }
            if !sources.isEmpty {
                message.webSearchState = WebSearchState(query: searches.last?.query, status: searches.last?.status ?? .completed, sources: sources)
            } else if var searchState = message.webSearchState {
                searchState.sources = []
                message.webSearchState = searchState
            }
        }
        return message
    }

    /// The latest summary of the reasoning the reply is thinking through,
    /// while it streams.
    static func thinkingSummary(of state: ChatState) -> String {
        guard state.status == .streaming,
              let last = state.messages.last, last.role.value1 == .assistant,
              let block = last.timeline?.last, block._type.value1 == .thinking else { return "" }
        return state.summaries[block.id] ?? ""
    }

    /// What the search or page read the reply waits for is doing, while it
    /// streams.
    static func webSearchSummary(of state: ChatState) -> String {
        guard state.status == .streaming,
              let last = state.messages.last, let block = last.timeline?.last, block._type.value1 == .toolCall else { return "" }
        if block.name == searchTool, let query = block.display?.query { return "Searching the web: \(query)" }
        if block.name == fetchTool, let url = block.display?.url ?? block.display?.sources.first?.url { return "Reading \(url)" }
        if block.name == Constants.Research.webDownloadTool, let url = block.display?.url ?? block.display?.sources.first?.url { return "Downloading \(url)" }
        return ""
    }

    /// A compaction marker as the view shows it above the message after it,
    /// or under the last message when it ends the chat. One whose summary is
    /// still being written has no compaction member, and counts from when it
    /// opened.
    static func compaction(_ marker: HarnessMessage) -> CompactionMarker {
        CompactionMarker(
            id: marker.id,
            summary: marker.content ?? "",
            coveredMessages: marker.compaction?.messages,
            isRunning: marker.compaction == nil,
            startedAt: marker.compaction?.startedAt ?? ChatReducer.millis(of: marker.createdAt)
        )
    }

    private enum ToolStatus { case running, completed, failed }

    /// A web search or page fetch shows what the harness reports of it. A
    /// call it reports nothing of yet runs while its reply streams; one
    /// still running once the reply stopped was cut off.
    private static func toolStatus(_ block: TimelineBlock, streaming: Bool) -> ToolStatus {
        if let status = block.display?.status {
            // A status this client does not know shows as completed.
            switch status.value1 {
            case .completed, nil: return .completed
            case .failed: return .failed
            case .running: return streaming ? .running : .failed
            }
        }
        if let result = block.result {
            if let object = result.value as? [String: Any],
               let error = object["error"], !(error is NSNull) {
                return .failed
            }
            return .completed
        }
        return streaming ? .running : .failed
    }

    private static func isBunkerCall(_ block: TimelineBlock) -> Bool {
        block._type.value1 == .toolCall && block.name.map { Constants.Bunker.allTools.contains($0) } == true
    }

    private static func decodeJSON<T: Decodable>(_ raw: String?, as type: T.Type) -> T? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func decodeResult<T: Decodable>(_ result: Components.Schemas.Json?, as type: T.Type) -> T? {
        guard let result else { return nil }
        let data: Data?
        if let string = result.value as? String {
            data = string.data(using: .utf8)
        } else {
            data = try? JSONEncoder().encode(result)
        }
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func trimmedSummary(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private struct SubtopicsArgumentsPayload: Decodable {
        struct TaskInput: Decodable {
            var id: String?
            var title: String?
            var question: String?
        }
        var tasks: [TaskInput]?
    }

    private struct SubtopicsResultPayload: Decodable {
        struct TaskOutcome: Decodable {
            var id: String?
            var title: String?
            var status: String?
            var searches: Int?
            var pagesRead: Int?
            var commandsRun: Int?
            var error: String?
        }
        var tasks: [TaskOutcome]?
        var error: String?
    }

    private struct SteerArgumentsPayload: Decodable {
        var content: String?
    }

    private static func researchSubtopicsStep(
        block: TimelineBlock,
        streaming: Bool,
        cutByStop: Bool,
        shared: Bool
    ) -> ResearchSubtopicsState {
        let argTasks = decodeJSON(block.arguments, as: SubtopicsArgumentsPayload.self)?.tasks ?? []
        let resultPayload = decodeResult(block.result, as: SubtopicsResultPayload.self)
        let progressNotes = (block.progress ?? [])
            .compactMap { ($0.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let topError = trimmedSummary(resultPayload?.error)

        let status: ResearchSubtopicsState.Status
        let tasks: [ResearchSubtopicTask]

        func fallbackTasks(
            status defaultStatus: ResearchSubtopicTask.Status,
            inferFromProgress: Bool = false
        ) -> [ResearchSubtopicTask] {
            argTasks.enumerated().map { index, task in
                let title = trimmedSummary(task.title) ?? trimmedSummary(task.question) ?? "Subtopic \(index + 1)"
                let taskStatus: ResearchSubtopicTask.Status
                if inferFromProgress && defaultStatus == .running {
                    let completedPrefix = "[\(title)] completed ("
                    let failedPrefix = "[\(title)] failed ("
                    if progressNotes.contains(where: { $0.hasPrefix(completedPrefix) }) {
                        taskStatus = .completed
                    } else if progressNotes.contains(where: { $0.hasPrefix(failedPrefix) }) {
                        taskStatus = .failed
                    } else {
                        taskStatus = .running
                    }
                } else {
                    taskStatus = defaultStatus
                }
                return ResearchSubtopicTask(
                    id: trimmedSummary(task.id) ?? "task-\(index)",
                    title: title,
                    question: trimmedSummary(task.question),
                    status: taskStatus
                )
            }
        }

        if block.result == nil {
            if streaming {
                status = .running
            } else if shared && block.complete != false && !cutByStop {
                status = .completed
            } else {
                status = .stopped
            }
            let defaultTaskStatus: ResearchSubtopicTask.Status = {
                switch status {
                case .running: return .running
                case .completed: return .completed
                case .failed: return .failed
                case .stopped: return .stopped
                }
            }()
            tasks = fallbackTasks(status: defaultTaskStatus, inferFromProgress: true)
        } else if topError != nil && (resultPayload?.tasks ?? []).isEmpty {
            status = .failed
            tasks = fallbackTasks(status: .failed)
        } else {
            let outcomes = resultPayload?.tasks ?? []
            if outcomes.isEmpty {
                tasks = fallbackTasks(status: .completed)
            } else {
                tasks = outcomes.enumerated().map { index, outcome in
                    let outcomeId = trimmedSummary(outcome.id)
                    let matched = argTasks.first { input in
                        guard let inputId = trimmedSummary(input.id), let outcomeId else { return false }
                        return inputId == outcomeId
                    } ?? (argTasks.indices.contains(index) ? argTasks[index] : nil)
                    let taskStatus: ResearchSubtopicTask.Status
                    switch outcome.status {
                    case "failed":
                        taskStatus = .failed
                    case "running":
                        taskStatus = streaming ? .running : .stopped
                    default:
                        taskStatus = .completed
                    }
                    return ResearchSubtopicTask(
                        id: outcomeId ?? trimmedSummary(matched?.id) ?? "task-\(index)",
                        title: trimmedSummary(outcome.title) ?? trimmedSummary(matched?.title) ?? trimmedSummary(matched?.question) ?? "Subtopic \(index + 1)",
                        question: trimmedSummary(matched?.question),
                        status: taskStatus,
                        searches: outcome.searches ?? 0,
                        pagesRead: outcome.pagesRead ?? 0,
                        commandsRun: outcome.commandsRun ?? 0,
                        error: trimmedSummary(outcome.error)
                    )
                }
            }
            if !tasks.isEmpty && tasks.allSatisfy({ $0.status == .failed }) {
                status = .failed
            } else if !tasks.isEmpty && tasks.allSatisfy({ $0.status == .stopped }) {
                status = .stopped
            } else if tasks.contains(where: { $0.status == .running }) {
                status = .running
            } else {
                status = .completed
            }
        }

        return ResearchSubtopicsState(
            id: block.toolCallId ?? block.id,
            status: status,
            tasks: tasks,
            progressNotes: progressNotes,
            error: topError,
            startedAt: block.startedAt,
            endedAt: block.endedAt
        )
    }

    private static func researchSteerStep(block: TimelineBlock) -> ResearchSteerState {
        let content = trimmedSummary(decodeJSON(block.arguments, as: SteerArgumentsPayload.self)?.content) ?? ""
        return ResearchSteerState(
            id: block.toolCallId ?? block.id,
            content: content,
            isApplied: block.result != nil,
            startedAt: block.startedAt,
            endedAt: block.endedAt
        )
    }

    private static func bunkerStep(
        tool: BunkerStepState.Tool,
        block: TimelineBlock,
        streaming: Bool,
        cutByStop: Bool,
        isStarting: Bool,
        shared: Bool
    ) -> BunkerStepState {
        let failure = decodeResult(block.result, as: Components.Schemas.BunkerToolFailure.self)
        let bashResult = tool == .remoteBash ? decodeResult(block.result, as: Components.Schemas.RemoteBashResult.self) : nil
        let status: BunkerStepState.Status
        if block.result == nil {
            if streaming {
                status = .running
            } else if shared && block.complete != false && !cutByStop {
                status = .completed
            } else {
                status = .stopped
            }
        } else if let failure {
            let stopped = failure.code == Constants.Bunker.callStoppedCode || (cutByStop && failure.code == nil)
            status = stopped ? .stopped : .failed
        } else if let bashResult, Constants.Bunker.cutOffExitCodes.contains(bashResult.exitCode) {
            status = .failed
        } else {
            status = .completed
        }

        var summary = trimmedSummary(decodeJSON(block.arguments, as: Components.Schemas.BunkerSharedArguments.self)?.summary)
        var script: String?
        var output: BunkerStepState.CommandOutput?
        var path: String?
        var saved: BunkerStepState.SavedFile?
        var viewed: BunkerStepState.ViewedImage?
        var published: BunkerStepState.PublishedArtifact?

        switch tool {
        case .remoteBash:
            if let args = decodeJSON(block.arguments, as: Components.Schemas.RemoteBashArguments.self) {
                summary = summary ?? trimmedSummary(args.summary)
                script = args.script
            }
            if let bashResult {
                output = BunkerStepState.CommandOutput(
                    exitCode: bashResult.exitCode,
                    stdout: bashResult.stdout,
                    stderr: bashResult.stderr,
                    truncated: bashResult.truncated
                )
            }
        case .export:
            if let args = decodeJSON(block.arguments, as: Components.Schemas.BunkerExportArguments.self) {
                summary = summary ?? trimmedSummary(args.summary)
                path = args.path
            }
            if let res = decodeResult(block.result, as: Components.Schemas.BunkerExportResult.self) {
                saved = BunkerStepState.SavedFile(attachmentId: res.attachmentId, fileName: res.fileName, size: res.size)
            }
        case .viewImage:
            if let args = decodeJSON(block.arguments, as: Components.Schemas.BunkerViewImageArguments.self) {
                summary = summary ?? trimmedSummary(args.summary)
                path = args.path
            }
            if let res = decodeResult(block.result, as: Components.Schemas.BunkerViewImageResult.self) {
                viewed = BunkerStepState.ViewedImage(
                    fileName: res.fileName,
                    size: res.size,
                    width: res.width,
                    height: res.height,
                    tiles: res.tiles
                )
            }
        case .publishArtifact:
            if let args = decodeJSON(block.arguments, as: Components.Schemas.BunkerPublishArtifactArguments.self) {
                summary = summary ?? trimmedSummary(args.summary)
                path = args.path
            }
            if let res = decodeResult(block.result, as: Components.Schemas.BunkerPublishArtifactResult.self) {
                published = BunkerStepState.PublishedArtifact(
                    artifactId: res.artifactId,
                    title: res.title,
                    kind: res.kind.rawValue,
                    size: res.size
                )
            }
        }

        return BunkerStepState(
            id: block.toolCallId ?? block.id,
            tool: tool,
            summary: summary,
            status: status,
            isStarting: status == .running && isStarting,
            failureCode: status == .failed ? failure?.code : nil,
            script: script,
            output: output,
            path: path,
            saved: saved,
            viewed: viewed,
            published: published,
            startedAt: block.startedAt,
            endedAt: block.endedAt
        )
    }

    private static func connectorCall(_ call: Components.Schemas.ConnectorCall, id: String, block: TimelineBlock, streaming: Bool) -> ConnectorCallState {
        let status: ConnectorCallState.Status
        switch toolStatus(block, streaming: streaming) {
        case .running: status = .running
        case .completed: status = .completed
        case .failed: status = .failed
        }
        return ConnectorCallState(
            id: id, connectorId: call.id, connectorName: call.name, connectorURL: call.url, tool: call.tool, title: call.title,
            arguments: block.arguments ?? "", status: status, approval: call.approval.map(approval), startedAt: block.startedAt, endedAt: block.endedAt
        )
    }

    /// The user's answer to a call that needs it. A status this client does
    /// not know shows as declined, and a pending approval that names no id
    /// to answer it under as expired.
    private static func approval(_ approval: Components.Schemas.ToolApproval) -> ConnectorCallState.Approval {
        switch approval.status.value1 {
        case .pending:
            guard let id = approval.id else { return .expired }
            return .pending(id: id, expiresAt: approval.expiresAt.flatMap(ChatAccessCache.date(of:)))
        case .approved: return .approved
        case .expired: return .expired
        case .declined, nil: return .declined
        }
    }

    private static func source(_ source: Components.Schemas.ToolDisplay.SourcesPayloadPayload) -> WebSearchSource {
        WebSearchSource(
            id: source.url,
            title: source.title,
            url: source.url,
            snippet: source.snippet,
            injectionCheck: injectionStatus(source.injectionCheck)
        )
    }

    private static func injectionStatus(_ status: Components.Schemas.PromptInjectionStatus?) -> PromptInjectionCheckStatus? {
        guard let value = status?.value1 else { return nil }
        switch value {
        case .passed: return .passed
        case .blocked: return .blocked
        case .unavailable: return .unavailable
        case .disabled: return .disabled
        }
    }

    private static func promptInjectionSummary(_ display: Components.Schemas.PromptInjectionDisplay?) -> PromptInjectionSummary? {
        guard let display, let status = injectionStatus(display.status) else { return nil }
        return PromptInjectionSummary(
            status: status,
            passed: display.passed ?? 0,
            blocked: display.blocked ?? 0
        )
    }

    private static func sourceFetchChecks(_ sources: [Components.Schemas.ToolDisplay.SourcesPayloadPayload]?) -> [String: PromptInjectionCheckStatus] {
        guard let sources else { return [:] }
        var checks: [String: PromptInjectionCheckStatus] = [:]
        for entry in sources {
            if let status = injectionStatus(entry.injectionCheck) {
                checks[entry.url] = status
            }
        }
        return checks
    }

    private static func failedFetchChecks(_ failed: [Components.Schemas.FailedDisplayURL]?) -> [String: PromptInjectionCheckStatus?] {
        guard let failed else { return [:] }
        var checks: [String: PromptInjectionCheckStatus?] = [:]
        for entry in failed {
            checks[entry.url] = injectionStatus(entry.injectionCheck)
        }
        return checks
    }

    /// The pages a fetch reads, as its arguments name them; while they
    /// stream, the page the harness reports, if it reported one yet.
    private static func fetchedUrls(_ block: TimelineBlock) -> [String] {
        if let data = block.arguments?.data(using: .utf8), let arguments = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            var urls = (arguments["urls"] as? [Any])?.compactMap { $0 as? String } ?? []
            if let url = arguments["url"] as? String { urls.append(url) }
            urls = urls.filter { !$0.isEmpty }
            if !urls.isEmpty { return urls }
        }
        return block.display?.url.map { [$0] } ?? []
    }

    /// The pages a fetch's result lists as not read.
    private static func unreadUrls(_ result: Components.Schemas.Json?) -> Set<String> {
        guard let object = result?.value as? [String: Any], let failed = object["failed"] as? [Any] else { return [] }
        return Set(failed.compactMap { ($0 as? [String: Any])?["url"] as? String })
    }

    static func attachment(_ view: Components.Schemas.AttachmentView) -> Attachment {
        var mapped = attachment(
            id: view.id, kind: view.kind, fileName: view.fileName, mimeType: view.mimeType, size: view.size,
            thumbnail: view.thumbnail, textContent: view.textContent, description: view.description
        )
        mapped.hasOriginalFile = view.hasOriginal == true
        if view.originalMimeType == Constants.Metadata.gifContentType { mapped.mimeType = view.originalMimeType }
        mapped.originalFileName = view.originalFileName
        return mapped
    }

    /// An upload also carries the copy of an image the chat sends models.
    static func attachment(_ uploaded: Components.Schemas.Attachment) -> Attachment {
        var attachment = attachment(
            id: uploaded.id, kind: uploaded.kind, fileName: uploaded.fileName, mimeType: uploaded.mimeType, size: uploaded.size,
            thumbnail: uploaded.thumbnail, textContent: uploaded.textContent, description: uploaded.description
        )
        attachment.base64 = uploaded.base64
        return attachment
    }

    /// An attachment the harness holds is complete as the view shows it.
    private static func attachment(
        id: String, kind: Components.Schemas.AttachmentKind, fileName: String, mimeType: String, size: Int?,
        thumbnail: String?, textContent: String?, description: String?
    ) -> Attachment {
        var attachment = Attachment(
            id: id,
            type: kind.value1 == .image ? .image : .document,
            fileName: fileName,
            mimeType: mimeType,
            fileSize: Int64(size ?? 0)
        )
        attachment.thumbnailBase64 = thumbnail
        attachment.textContent = textContent
        attachment.description = description
        attachment.processingState = .completed
        return attachment
    }

    /// A queued turn's attachments that can be shown. One the chat already
    /// holds is named by its id alone.
    static func queuedAttachments(_ item: QueueItem, originals: Originals) -> [Attachment] {
        item.attachments.compactMap { queued in
            guard let id = queued.id, let kind = queued.kind, let fileName = queued.fileName else { return nil }
            let gif = originals[id].flatMap { $0.mimeType == Constants.Metadata.gifContentType ? $0 : nil }
            return attachment(Components.Schemas.AttachmentView(id: id, kind: kind, fileName: fileName, mimeType: queued.mimeType ?? "", size: queued.size, thumbnail: gif?.base64 ?? queued.thumbnail))
        }
    }

    /// A queued turn as the queue shows it, with the text it quotes.
    static func queuedMessage(_ item: QueueItem, originals: Originals) -> QueuedMessage {
        QueuedMessage(id: item.queueId, text: item.content ?? "", quote: item.quote, attachments: queuedAttachments(item, originals: originals))
    }

    /// A chat waiting for its generated title shows the default one.
    static func title(_ summary: ThreadSummary) -> String {
        summary.titleState.value1 == .placeholder && summary.title == Constants.Harness.placeholderTitle ? Chat.defaultTitle : summary.title
    }

    /// A chat as the view shows it, from its summary and the messages shown.
    /// A chat that says nothing of its creation was created as long ago as
    /// its latest activity, so a list does not show it as new.
    static func chat(_ summary: ThreadSummary, messages: [Message] = [], local: Bool, temporary: Bool = false, presetId: String? = nil) -> Chat {
        let createdAt = summary.createdAt.flatMap(ChatAccessCache.date(of:)) ?? ChatAccessCache.date(of: summary.activityAt) ?? Date()
        var chat = Chat(id: summary.id, title: title(summary), messages: messages, createdAt: createdAt)
        // A title state this client does not know shows its title as it is.
        switch summary.titleState.value1 {
        case .placeholder: chat.titleState = .placeholder
        case .generated: chat.titleState = .generated
        case .manual, nil: chat.titleState = .manual
        }
        chat.isLocalOnly = local
        chat.isTemporary = temporary
        chat.projectId = summary.projectId
        chat.promptPresetId = presetId
        chat.webSearchEnabled = summary.webSearchEnabled
        chat.updatedAt = summary.updatedAt.flatMap(ChatAccessCache.date(of:))
        chat.activityAt = ChatAccessCache.date(of: summary.activityAt)
        chat.flagged = summary.flagged ?? false
        chat.pinned = summary.pinned
        chat.model = summary.model
        chat.messageCount = summary.messageCount
        chat.activeRun = summary.activeRun.map { ActiveRun(runId: $0.runId, expiresAt: $0.expiresAt, instance: $0.instance) }
        chat.contextUsage = summary.contextUsage.map { ContextUsage(percentage: $0.percentage, usedTokens: $0.usedTokens, limitTokens: $0.limitTokens) }
        return chat
    }
}

/// A hint that a reply may be streaming, until the run's deadline.
struct ActiveRun: Equatable, Sendable {
    let runId: String
    let expiresAt: String
    let instance: String

    /// Whether the run may still be streaming: until its deadline, or while
    /// this app streams it, which names no deadline.
    func isLive(at now: Date) -> Bool {
        guard let deadline = ChatAccessCache.date(of: expiresAt) else { return true }
        return deadline > now
    }
}
