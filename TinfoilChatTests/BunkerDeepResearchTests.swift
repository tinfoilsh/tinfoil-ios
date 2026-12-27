import Foundation
import Testing
@testable import TinfoilChat

private struct ResearchControlPlaneStub: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":false,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

private final class DynamicHarnessRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var features: [String: Bool]
    private var handlers: [HarnessRoute: [@Sendable (HarnessRequest) async throws -> HarnessResponse]] = [:]

    init(features: [String: Bool]) {
        self.features = features
    }

    func enqueue(_ route: HarnessRoute, _ handler: @escaping @Sendable (HarnessRequest) async throws -> HarnessResponse) {
        lock.withLock {
            handlers[route, default: []].append(handler)
        }
    }

    func handle(_ request: HarnessRequest) async throws -> HarnessResponse {
        if let next = lock.withLock({ () -> (@Sendable (HarnessRequest) async throws -> HarnessResponse)? in
            guard var list = handlers[request.route], !list.isEmpty else { return nil }
            let first = list.removeFirst()
            handlers[request.route] = list
            return first
        }) {
            return try await next(request)
        }

        switch request.route {
        case .session:
            let currentFeatures = lock.withLock { features }
            let payload: [String: Any] = [
                "protocol": ["version": 1, "minimum": 1],
                "user": ["id": "user-1", "anonymous": false],
                "rateLimit": ["kind": NSNull()],
                "models": [],
                "auto": ["default": "", "levels": []],
                "defaultModel": "gpt-oss-120b",
                "widgets": ["render_artifact_preview", "render_questions"],
                "profileDefaults": [:],
                "composer": [
                    "attachments": [],
                    "projectDocuments": [],
                    "pasteAsFileChars": 1000,
                    "dictationMaxSeconds": 60,
                    "dictationSegmentSeconds": 30,
                ],
                "presets": [],
                "features": currentFeatures,
            ]
            return try Answers.json(payload)(request)
        case .profileGet:
            return try Answers.json(["profile": [:], "revision": "p1"])(request)
        case .list:
            return try Answers.json(["threads": [], "nextCursor": NSNull()])(request)
        default:
            Issue.record("Unexpected request to \(request.route.rawValue)")
            throw HarnessError(code: HarnessErrorCode.connection, message: "unexpected", action: .stop)
        }
    }
}

private actor AsyncRoutedTransport: HarnessTransport {
    nonisolated let verifications: AsyncStream<EnclaveVerificationResult>
    private nonisolated let verified: AsyncStream<EnclaveVerificationResult>.Continuation
    private(set) var requests: [HarnessRequest] = []
    private let router: DynamicHarnessRouter

    init(router: DynamicHarnessRouter) {
        self.router = router
        (verifications, verified) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func voiceEndpoint(sessionId: String) async throws -> VoiceEndpoint {
        throw HarnessError(HarnessErrorBody.unverified)
    }

    func send(_ request: HarnessRequest) async throws -> HarnessResponse {
        requests.append(request)
        return try await router.handle(request)
    }
}

private func streamedRun(
    firstBatch: [[String: Any]],
    gates: [(wait: AsyncStream<Void>, frames: [[String: Any]])]
) -> @Sendable (HarnessRequest) async throws -> HarnessResponse {
    { _ in
        var nextId = 0
        func encodeFrames(_ batch: [[String: Any]], into continuation: AsyncThrowingStream<Data, Error>.Continuation) {
            for event in batch {
                let data = try! JSONSerialization.data(withJSONObject: event)
                let text = "id: \(nextId)\ndata: \(String(decoding: data, as: UTF8.self))\n\n"
                nextId += 1
                continuation.yield(Data(text.utf8))
            }
        }
        let body = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                encodeFrames(firstBatch, into: continuation)
                for gate in gates {
                    for await _ in gate.wait { break }
                    if Task.isCancelled { break }
                    encodeFrames(gate.frames, into: continuation)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return HarnessResponse(
            status: 200,
            headers: ["content-type": "text/event-stream"],
            sealed: true,
            body: body
        )
    }
}

@MainActor
private func makeResearchFixture(
    features: [String: Bool]
) async throws -> (router: DynamicHarnessRouter, transport: AsyncRoutedTransport, account: HarnessAccount, session: ChatSession) {
    let router = DynamicHarnessRouter(features: features)
    let transport = AsyncRoutedTransport(router: router)
    let credentials = HarnessCredentialProvider(
        identity: { _ in "jwt" },
        chatAccess: ChatAccessCache(controlPlane: ResearchControlPlaneStub(), workspace: nil) { _ in },
        anonymousAccess: AnonymousAccessCache(controlPlane: ResearchControlPlaneStub())
    )
    let client = HarnessClient(credentials: credentials, transport: transport, workspace: nil, languages: { ["en"] })
    let account = HarnessAccount(
        userId: "user-1",
        workspace: nil,
        client: client,
        credentials: credentials,
        keyBytes: { Data(repeating: 9, count: 32) },
        settings: MemoryProfileStorage(),
        cloudSync: true
    )
    let session = ChatSession(
        account: account,
        device: DeviceThreadStore(directory: nil),
        cache: ChatListCache(directory: nil),
        receipts: nil
    )
    try await account.refresh()
    session.newChat(local: false)
    return (router, transport, account, session)
}

@MainActor
private func waitUntil(
    sourceLocation: SourceLocation = #_sourceLocation,
    _ predicate: @MainActor () async -> Bool
) async throws {
    for _ in 0..<400 where !(await predicate()) {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(await predicate(), sourceLocation: sourceLocation)
}

private func frame(_ id: Int, _ event: [String: Any]) throws -> Frame {
    try HarnessProtocolFixtures.frame(event, id: id)
}

@Suite("Bunker Deep Research")
@MainActor
struct BunkerDeepResearchTests {
    @Test func recordedResearchFixtureReplaysAndGroupsIntoSingleWorkRunWithOutsideArtifactAndSummary() throws {
        let recorded = try #require(try HarnessProtocolFixtures.recordedRuns().first { $0.name == "research.json" })
        let state = try recorded.frames.reduce(ChatState()) { try ChatReducer.reduce($0, $1) }
        #expect(state.messages.count == 2)
        #expect(state.messages[0].research?.version == 3)
        #expect(state.messages[1].research?.version == 3)

        let mapped = ChatViewMapping.message(state.messages[1])
        #expect(mapped.isResearch)
        let runs = MessageView.inlineSegmentRuns(from: mapped.segments ?? [], message: mapped)
        #expect(runs.count == 3)

        guard case .work(let workRun) = runs[0].run,
              case .toolCall(let artifactCall) = runs[1].run,
              case .text(let summary, let isTrailing) = runs[2].run else {
            Issue.record("Expected single research WorkRun, artifact card, and trailing summary text; got \(runs.map(\.id))")
            return
        }
        #expect(workRun.isResearch)
        #expect(workRun.label(isActive: false) == WorkLabel(text: "Researched for 12s: 2 searches", tone: .settled))
        #expect(artifactCall.name == HarnessArtifacts.widgetName)
        #expect(summary.contains("The full report is above."))
        #expect(isTrailing)
    }

    @Test func storedDeepResearchTurnSendsBunkerAndResearchOptionsWithoutConnectors() async throws {
        let (router, transport, account, session) = try await makeResearchFixture(features: [
            Constants.Bunker.feature: true,
            Constants.Bunker.managedKeysFeature: true,
            Constants.Research.feature: true,
            Constants.Connectors.feature: true,
        ])
        #expect(account.offersBunker)
        #expect(session.offersBunker)
        #expect(session.researchAvailable)

        router.enqueue(.turn) { request in
            let threadId = request.json["threadId"] as? String ?? "t1"
            return try Answers.events([
                ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_1", "instance": "inst_1"],
                ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_1", "role": "assistant", "delta": "Report."],
                ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_1", "metadata": [:]],
            ])(request)
        }

        session.setResearch(true)
        #expect(session.researching)
        let finished = await session.send(TurnFields(kind: .send, content: "Audit New England lighthouse filings"))
        #expect(finished)
        #expect(!session.researching)

        let requests = await transport.requests
        let turnRequest = try #require(requests.first { $0.route == .turn })
        #expect(turnRequest.json["bunker"] as? Bool == true)
        let options = try #require(turnRequest.json["options"] as? [String: Any])
        #expect(options["research"] as? Bool == true)
        #expect(options["connectors"] == nil)
    }

    @Test func foldsBunkerDownloadSubtopicsAndSteerStepsIntoSingleResearchWorkRunKeepingArtifactAndExportsOutside() throws {
        let threadId = "0000000000001_00000000-0000-4000-8000-000000000010"
        let runId = "00000000000000000000000000000020"
        let replyId = "msg_research_reply"
        let subtopicsArgs = #"{"tasks":[{"id":"maine","title":"Maine registry","question":"Count Maine lighthouses from USCG filings."},{"id":"vermont","title":"Vermont registry","question":"Count Vermont lighthouses."}]}"#
        let steerArgs = #"{"content":"Include New Hampshire harbor lights."}"#
        let artifactArgs = ##"{"title":"New England Lighthouses","source":{"type":"markdown","markdown":"# Report\n65 in Maine."}}"##
        let exportedAttachment: [String: Any] = [
            "id": "att_csv_1",
            "kind": "document",
            "fileName": "lighthouses.csv",
            "mimeType": "text/csv",
            "size": 1024,
        ]

        let preFinishEvents: [[String: Any]] = [
            ["type": "RUN_STARTED", "timestamp": "2026-01-01T00:00:00Z", "threadId": threadId, "runId": runId, "instance": "inst_1"],
            ["type": "MESSAGES_SNAPSHOT", "timestamp": "2026-01-01T00:00:01Z", "hasOlder": false, "messages": [
                ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Compare lighthouses", "research": ["version": 3]],
            ]],
            ["type": "REASONING_MESSAGE_CHUNK", "timestamp": "2026-01-01T00:00:02Z", "messageId": "\(replyId)-reasoning", "delta": "Planning waves."],
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:03Z", "toolCallId": "s1", "toolCallName": "web_search", "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:03Z", "toolCallId": "s1", "delta": #"{"query":"uscg light list pdf"}"#],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:03Z", "toolCallId": "s1"],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:05Z", "messageId": "m_s1", "toolCallId": "s1", "role": "tool",
             "content": ["query": "uscg light list pdf", "results": [["url": "https://uscg.test/index", "title": "USCG Index", "injectionCheck": "passed"]]],
             "display": [
                "query": "uscg light list pdf",
                "status": "completed",
                "promptInjection": ["status": "passed", "passed": 1],
                "sources": [["url": "https://uscg.test/index", "title": "USCG Index", "injectionCheck": "passed"]],
             ]],
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:06Z", "toolCallId": "d1", "toolCallName": Constants.Research.webDownloadTool, "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:06Z", "toolCallId": "d1", "delta": #"{"url":"https://uscg.test/redirect-pdf"}"#],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:06Z", "toolCallId": "d1"],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:09Z", "messageId": "m_d1", "toolCallId": "d1", "role": "tool",
             "content": [
                "url": "https://uscg.test/redirect-pdf",
                "finalUrl": "https://uscg.test/files/lights-2026.pdf",
                "title": "Downloaded file",
                "contentType": "application/pdf",
                "sizeBytes": 4096,
                "pages": [["url": "https://uscg.test/files/lights-2026.pdf", "title": "Downloaded file", "text": "Maine: 65", "injectionCheck": "passed"]],
                "failed": [],
             ],
             "display": [
                "url": "https://uscg.test/redirect-pdf",
                "status": "completed",
                "promptInjection": ["status": "passed", "passed": 1],
                "sources": [["url": "https://uscg.test/files/lights-2026.pdf", "title": "Downloaded file", "injectionCheck": "passed"]],
             ]],
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:10Z", "toolCallId": "sub1", "toolCallName": Constants.Research.researchSubtopicsTool, "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:10Z", "toolCallId": "sub1", "delta": subtopicsArgs],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:10Z", "toolCallId": "sub1"],
            ["type": "ACTIVITY_SNAPSHOT", "timestamp": "2026-01-01T00:00:11Z", "messageId": "act_sub1", "activityType": "TOOL",
             "content": ["toolCallId": "sub1", "tool": Constants.Research.researchSubtopicsTool, "progress": 0, "output": []]],
            ["type": "ACTIVITY_DELTA", "timestamp": "2026-01-01T00:00:15Z", "messageId": "act_sub1", "activityType": "TOOL",
             "patch": [
                ["op": "replace", "path": "/progress", "value": 0.5],
                ["op": "add", "path": "/output/-", "value": "[Maine registry] Searching: maine lighthouses"],
                ["op": "add", "path": "/output/-", "value": "[Maine registry] completed (2 searches, 1 pages)"],
             ]],
        ]

        var state = ChatState()
        for (idx, event) in preFinishEvents.enumerated() {
            state = try ChatReducer.reduce(state, try frame(idx, event))
        }

        // Mid-stream check: subtopics step is running, Maine task shows completed from progress note while Vermont still runs.
        var midStreamReply = ChatViewMapping.message(try #require(state.messages.last), streaming: true)
        midStreamReply.isResearch = true
        let liveSubtopics = try #require(midStreamReply.researchSubtopics.first)
        #expect(liveSubtopics.status == .running)
        #expect(liveSubtopics.progressNotes == [
            "[Maine registry] Searching: maine lighthouses",
            "[Maine registry] completed (2 searches, 1 pages)",
        ])
        #expect(liveSubtopics.tasks.map(\.status) == [.completed, .running])
        let liveRuns = MessageView.inlineSegmentRuns(from: midStreamReply.segments ?? [], message: midStreamReply)
        #expect(liveRuns.count == 1)
        if case .work(let liveWork) = liveRuns.first?.run {
            #expect(liveWork.label(isActive: true) == WorkLabel(text: "Researching…", tone: .live, shimmers: true))
        } else {
            Issue.record("Expected live research WorkRun")
        }

        // Simulate rejoining from a snapshot where block.activity is nil and block.progress holds prior lines, then applying a new ACTIVITY_DELTA.
        var rejoinedReply = try #require(state.messages.last)
        if let subIdx = rejoinedReply.timeline?.firstIndex(where: { $0.id == "sub1" }) {
            rejoinedReply.timeline?[subIdx].activity = nil
        }
        state.messages[state.messages.count - 1] = rejoinedReply

        let remainingEvents: [[String: Any]] = [
            ["type": "ACTIVITY_DELTA", "timestamp": "2026-01-01T00:00:20Z", "messageId": "act_sub1", "activityType": "TOOL",
             "patch": [
                ["op": "replace", "path": "/progress", "value": 1.0],
                ["op": "add", "path": "/output/-", "value": "[Vermont registry] completed (1 searches, 2 pages)"],
             ]],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:21Z", "messageId": "m_sub1", "toolCallId": "sub1", "role": "tool",
             "content": ["tasks": [
                ["id": "maine", "title": "Maine registry", "status": "completed", "searches": 2, "pagesRead": 1, "commandsRun": 1],
                ["id": "vermont", "title": "Vermont registry", "status": "completed", "searches": 1, "pagesRead": 2],
             ]]],
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:22Z", "toolCallId": "steer_1", "toolCallName": Constants.Research.researchSteerTool, "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:22Z", "toolCallId": "steer_1", "delta": steerArgs],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:22Z", "toolCallId": "steer_1"],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:22Z", "messageId": "m_steer1", "toolCallId": "steer_1", "role": "tool",
             "content": ["status": "applied"]],
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:25Z", "toolCallId": "bash_1", "toolCallName": Constants.Bunker.remoteBashTool, "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:25Z", "toolCallId": "bash_1", "delta": #"{"script":"python3 verify.py","summary":"Verifying totals in Bunker"}"#],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:25Z", "toolCallId": "bash_1"],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:28Z", "messageId": "m_bash1", "toolCallId": "bash_1", "role": "tool",
             "content": ["exitCode": 0, "stdout": "ok\n", "stderr": "", "truncated": false]],
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:29Z", "toolCallId": "view_1", "toolCallName": Constants.Bunker.viewImageTool, "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:29Z", "toolCallId": "view_1", "delta": #"{"path":"chart.png","summary":"Inspecting chart"}"#],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:29Z", "toolCallId": "view_1"],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:30Z", "messageId": "m_view1", "toolCallId": "view_1", "role": "tool",
             "content": ["path": "chart.png", "fileName": "chart.png", "size": 2048, "width": 800, "height": 600, "tiles": 1]],
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:35Z", "toolCallId": "pub_1", "toolCallName": Constants.Bunker.publishArtifactTool, "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:35Z", "toolCallId": "pub_1", "delta": #"{"path":"report.md","title":"New England Lighthouses","kind":"markdown","summary":"Publishing report"}"#],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:35Z", "toolCallId": "pub_1"],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:36Z", "messageId": "m_pub1", "toolCallId": "pub_1", "role": "tool",
             "content": ["artifactId": "art_doc_1", "title": "New England Lighthouses", "kind": "markdown", "path": "report.md", "size": 8192]],
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:36Z", "toolCallId": "art_preview_1", "toolCallName": HarnessArtifacts.widgetName, "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:36Z", "toolCallId": "art_preview_1", "delta": artifactArgs],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:36Z", "toolCallId": "art_preview_1"],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:36Z", "messageId": "m_art1", "toolCallId": "art_preview_1", "role": "tool",
             "content": ["artifactId": "art_doc_1"]],
            // Report-phase export and post-publish reasoning still fold into the single research WorkRun.
            ["type": "TOOL_CALL_START", "timestamp": "2026-01-01T00:00:38Z", "toolCallId": "exp_1", "toolCallName": Constants.Bunker.exportTool, "parentMessageId": replyId],
            ["type": "TOOL_CALL_ARGS", "timestamp": "2026-01-01T00:00:38Z", "toolCallId": "exp_1", "delta": #"{"path":"lighthouses.csv","summary":"Exporting CSV dataset"}"#],
            ["type": "TOOL_CALL_END", "timestamp": "2026-01-01T00:00:38Z", "toolCallId": "exp_1"],
            ["type": "TOOL_CALL_RESULT", "timestamp": "2026-01-01T00:00:40Z", "messageId": "m_exp1", "toolCallId": "exp_1", "role": "tool",
             "content": ["attachmentId": "att_csv_1", "fileName": "lighthouses.csv", "size": 1024],
             "metadata": ["attachment": exportedAttachment]],
            ["type": "REASONING_MESSAGE_CHUNK", "timestamp": "2026-01-01T00:00:42Z", "messageId": "\(replyId)-reasoning", "delta": "Summarizing key findings."],
            ["type": "TEXT_MESSAGE_CHUNK", "timestamp": "2026-01-01T00:00:45Z", "messageId": replyId, "role": "assistant", "delta": "Maine has 65 lighthouses. See the report and CSV above."],
            ["type": "RUN_FINISHED", "timestamp": "2026-01-01T00:00:46Z", "threadId": threadId, "runId": runId, "metadata": [
                "messages": [[
                    "id": replyId,
                    "research": ["version": 3],
                    "attachments": [exportedAttachment],
                ]],
            ]],
        ]

        let baseId = preFinishEvents.count
        for (offset, event) in remainingEvents.enumerated() {
            state = try ChatReducer.reduce(state, try frame(baseId + offset, event))
        }

        let finalMessage = ChatViewMapping.message(try #require(state.messages.last))
        #expect(finalMessage.isResearch)
        #expect(finalMessage.attachments.map(\.fileName) == ["lighthouses.csv"])
        #expect(finalMessage.urlFetches.count == 1)
        #expect(finalMessage.urlFetches[0].isDownload)
        #expect(finalMessage.urlFetches[0].url == "https://uscg.test/files/lights-2026.pdf")
        #expect(finalMessage.urlFetches[0].injectionCheck == .passed)
        #expect(finalMessage.webSearchState?.sources.map(\.url) == [
            "https://uscg.test/index",
            "https://uscg.test/files/lights-2026.pdf",
        ])

        let subtopics = try #require(finalMessage.researchSubtopics.first)
        #expect(subtopics.progressNotes.count == 3)
        #expect(subtopics.totalSearches == 3)
        #expect(subtopics.totalPagesRead == 3)

        let steer = try #require(finalMessage.researchSteers.first)
        #expect(steer.content == "Include New Hampshire harbor lights.")
        #expect(steer.isApplied)

        let runs = MessageView.inlineSegmentRuns(from: finalMessage.segments ?? [], message: finalMessage)
        #expect(runs.count == 3)
        guard case .work(let researchRun) = runs[0].run,
              case .toolCall(let artifactWidget) = runs[1].run,
              case .text(let closingText, let isTrailing) = runs[2].run else {
            Issue.record("Expected [WorkRun, artifact preview, closing text], got \(runs.map(\.id))")
            return
        }

        #expect(researchRun.isResearch)
        #expect(researchRun.steps.map(\.id) == [
            "thinking",
            "searches:s1",
            "fetches:d1",
            "subtopics:sub1",
            "steer:steer_1",
            "bunker:bash_1",
            "bunker:view_1",
            "bunker:pub_1",
            "bunker:exp_1",
            "thinking",
        ])
        // 1 top-level search + 3 subtopic searches = 4 searches; 1 web_download + 3 subtopic pages = 4 links read.
        // Started at 00:00:02Z (2s), latest timed step ended at 00:00:40Z (40s) -> 38s duration.
        #expect(researchRun.label(isActive: false) == WorkLabel(text: "Researched for 38s: 4 searches, 4 links read", tone: .settled))
        #expect(researchRun.steps[3].label(isActive: false) == WorkLabel(text: "Researched 2 subtopics", tone: .settled))
        #expect(researchRun.steps[4].label(isActive: false) == WorkLabel(text: "Steered: Include New Hampshire harbor lights.", tone: .settled))
        #expect(summarizeWorkStepsInjection(researchRun.steps, isActive: false) == .passed)

        #expect(artifactWidget.id == "art_preview_1")
        #expect(artifactWidget.name == HarnessArtifacts.widgetName)
        #expect(closingText == "Maine has 65 lighthouses. See the report and CSV above.")
        #expect(isTrailing)
    }

    @Test func dispatchesLiveSteerRequestToActiveRunInstanceWithoutCancelingAndStopsOnceReportBegins() async throws {
        let (router, transport, _, session) = try await makeResearchFixture(features: [
            Constants.Research.feature: true,
            Constants.Research.steerFeature: true,
            Constants.Bunker.feature: true,
            Constants.Bunker.managedKeysFeature: true,
        ])

        let (enterReportStream, enterReportCont) = AsyncStream<Void>.makeStream()
        let (finishStream, finishCont) = AsyncStream<Void>.makeStream()

        router.enqueue(.turn) { request in
            let threadId = request.json["threadId"] as? String ?? "t1"
            let userId = request.json["clientRequestId"] as? String ?? "u1"
            return try await streamedRun(
                firstBatch: [
                    ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_live_1", "instance": "enclave-inst-7"],
                    ["type": "MESSAGES_SNAPSHOT", "hasOlder": false, "messages": [
                        ["id": userId, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Research lighthouses", "research": ["version": 3]],
                    ]],
                    ["type": "TOOL_CALL_START", "toolCallId": "s1", "toolCallName": "web_search", "parentMessageId": "msg_r1"],
                ],
                gates: [
                    (enterReportStream, [
                        ["type": "TOOL_CALL_START", "toolCallId": "art_1", "toolCallName": HarnessArtifacts.widgetName, "parentMessageId": "msg_r1"],
                    ]),
                    (finishStream, [
                        ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_r1", "role": "assistant", "delta": "Final summary."],
                        ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_live_1", "metadata": [:]],
                    ]),
                ]
            )(request)
        }
        router.enqueue(.steer) { request in
            try Answers.json(["accepted": true])(request)
        }

        session.setResearch(true)
        let runningTurn = Task { await session.send(TurnFields(kind: .send, content: "Research lighthouses")) }
        try await waitUntil { session.canSteerResearch }

        let steerNonce = UUID().uuidString.lowercased()
        try await session.steerResearch("  Include New Hampshire harbor lights.  ", clientRequestId: steerNonce)

        let requestsAfterSteer = await transport.requests
        #expect(!requestsAfterSteer.contains { $0.route == .cancel })
        let steerRequest = try #require(requestsAfterSteer.first { $0.route == .steer })
        #expect(steerRequest.headers[HarnessHeader.instance] == "enclave-inst-7")
        #expect(steerRequest.json["threadId"] as? String == session.open.id)
        #expect(steerRequest.json["runId"] as? String == "run_live_1")
        #expect(steerRequest.json["clientRequestId"] as? String == steerNonce)
        #expect(steerRequest.json["content"] as? String == "Include New Hampshire harbor lights.")
        #expect(steerRequest.json["key"] as? String == Data(repeating: 9, count: 32).base64EncodedString())

        // Once the run enters the report phase (render_artifact_preview), live steering is no longer offered.
        enterReportCont.yield(())
        try await waitUntil { !session.canSteerResearch }

        await #expect(throws: HarnessError.self) {
            try await session.steerResearch("Too late")
        }
        #expect(await transport.requests.count { $0.route == .steer } == 1)

        finishCont.yield(())
        #expect(await runningTurn.value)
        #expect(!session.canSteerResearch)
    }

    @Test func composerAndQueueSteerActiveResearchRunWithoutCancelingAndReconcilePendingSteer() async throws {
        #expect(!shouldShowMessageStopAction(
            isStreaming: true,
            hasSubmittableContent: true,
            isMessageQueueFull: true,
            canSteerResearch: true
        ))
        #expect(shouldShowMessageStopAction(
            isStreaming: true,
            hasSubmittableContent: true,
            isMessageQueueFull: true,
            canSteerResearch: false
        ))

        let (router, transport, _, session) = try await makeResearchFixture(features: [
            Constants.Research.feature: true,
            Constants.Research.steerFeature: true,
        ])
        let viewModel = ChatViewModel(session: session)

        let (applySteerStream, applySteerCont) = AsyncStream<Void>.makeStream()
        let (finishStream, finishCont) = AsyncStream<Void>.makeStream()

        router.enqueue(.turn) { request in
            let threadId = request.json["threadId"] as? String ?? "t1"
            let userId = request.json["clientRequestId"] as? String ?? "u1"
            return try await streamedRun(
                firstBatch: [
                    ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_vm_1", "instance": "inst_vm"],
                    ["type": "MESSAGES_SNAPSHOT", "hasOlder": false, "messages": [
                        ["id": userId, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Research lighthouses", "research": ["version": 3]],
                    ]],
                    ["type": "STATE_SNAPSHOT", "snapshot": [
                        "thread": [
                            "id": threadId,
                            "title": "Lighthouses",
                            "titleState": "generated",
                            "activityAt": "2026-01-01T00:00:00Z",
                            "model": "gpt-oss-120b",
                            "webSearchEnabled": true,
                            "pinned": false,
                            "activeRun": ["runId": "run_vm_1", "expiresAt": "2999-01-01T00:00:00Z", "instance": "inst_vm"],
                            "messageCount": 1,
                        ],
                        "queue": [
                            ["queueId": "q_1", "kind": "send", "content": "Also check Rhode Island", "attachments": [], "createdAt": "2026-01-01T00:00:01Z"],
                        ],
                        "rateLimit": ["kind": NSNull()],
                    ]],
                    ["type": "REASONING_MESSAGE_CHUNK", "messageId": "msg_vm-reasoning", "delta": "Searching..."],
                ],
                gates: [
                    (applySteerStream, [
                        ["type": "TOOL_CALL_START", "toolCallId": "steer_a", "toolCallName": Constants.Research.researchSteerTool, "parentMessageId": "msg_vm"],
                        ["type": "TOOL_CALL_ARGS", "toolCallId": "steer_a", "delta": #"{"content":"Focus on federal filings"}"#],
                        ["type": "TOOL_CALL_END", "toolCallId": "steer_a"],
                        ["type": "TOOL_CALL_RESULT", "messageId": "m_sa", "toolCallId": "steer_a", "role": "tool", "content": ["status": "applied"]],
                        ["type": "TOOL_CALL_START", "toolCallId": "steer_b", "toolCallName": Constants.Research.researchSteerTool, "parentMessageId": "msg_vm"],
                        ["type": "TOOL_CALL_ARGS", "toolCallId": "steer_b", "delta": #"{"content":"Also check Rhode Island"}"#],
                        ["type": "TOOL_CALL_END", "toolCallId": "steer_b"],
                        ["type": "TOOL_CALL_RESULT", "messageId": "m_sb", "toolCallId": "steer_b", "role": "tool", "content": ["status": "applied"]],
                    ]),
                    (finishStream, [
                        ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_vm", "role": "assistant", "delta": "Done."],
                        ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_vm_1", "metadata": [:]],
                    ]),
                ]
            )(request)
        }
        router.enqueue(.steer) { request in
            try Answers.json(["accepted": true])(request)
        }
        router.enqueue(.steer) { request in
            try Answers.json(["accepted": true])(request)
        }
        router.enqueue(.queueRemove) { request in
            try Answers.json([:])(request)
        }
        router.enqueue(.steer) { request in
            try Answers.refusal(409, code: HarnessErrorCode.runInFlight, action: "reload")(request)
        }

        session.setResearch(true)
        let runningTurn = Task { await session.send(TurnFields(kind: .send, content: "Research lighthouses")) }
        try await waitUntil { viewModel.canSteerResearch && viewModel.isMessageQueueFull }

        // Even with a full post-run queue, sending plain text from the composer steers the active research run.
        #expect(viewModel.sendMessage(text: "Focus on federal filings"))
        try await waitUntil {
            viewModel.activePendingResearchSteers.first?.isSending == false
        }
        #expect(viewModel.activePendingResearchSteers.map(\.text) == ["Focus on federal filings"])

        // Steering from an eligible queued message sends /v1/threads/steer and removes the queued turn without canceling.
        viewModel.steerQueuedMessage(id: "q_1")
        try await waitUntil {
            await transport.requests.contains { $0.route == .queueRemove }
        }
        try await waitUntil {
            viewModel.activePendingResearchSteers.count == 2 && viewModel.activePendingResearchSteers.allSatisfy { !$0.isSending }
        }

        let steerContents = await transport.requests
            .filter { $0.route == .steer }
            .compactMap { $0.json["content"] as? String }
        #expect(steerContents == ["Focus on federal filings", "Also check Rhode Island"])
        #expect(await transport.requests.count { $0.route == .turn } == 1)
        #expect(await transport.requests.count { $0.route == .cancel } == 0)

        // Once the research_steer blocks arrive on the reply timeline, pending steers reconcile away.
        applySteerCont.yield(())
        try await waitUntil {
            (session.state.messages.last?.timeline?.count { $0.name == Constants.Research.researchSteerTool } ?? 0) == 2
        }
        viewModel.reconcilePendingResearchSteers()
        #expect(viewModel.activePendingResearchSteers.isEmpty)

        // A refused steer restores the user's text to returnedDraft so nothing is lost.
        #expect(viewModel.sendMessage(text: "Late steering note"))
        try await waitUntil { viewModel.returnedDraft == "Late steering note" }
        #expect(viewModel.actionFailure?.title == Constants.Research.steerFailureTitle)

        finishCont.yield(())
        #expect(await runningTurn.value)
    }
}
