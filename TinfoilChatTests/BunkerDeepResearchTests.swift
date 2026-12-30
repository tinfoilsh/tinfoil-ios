import Foundation
import SwiftUI
import Testing
import UIKit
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

private struct LiveResearchRun {
    let router: DynamicHarnessRouter
    let transport: AsyncRoutedTransport
    let session: ChatSession
    let viewModel: ChatViewModel
    let finishContinuation: AsyncStream<Void>.Continuation
    let runningTurn: Task<Bool, Never>

    @MainActor
    @discardableResult
    func finish() async -> Bool {
        finishContinuation.yield(())
        return await runningTurn.value
    }
}

@MainActor
private func startLiveResearchRun(
    features: [String: Bool] = [
        Constants.Research.feature: true,
        Constants.Research.steerFeature: true,
    ],
    runId: String,
    instance: String,
    replyId: String = "msg_live",
    queuedItems: [[String: Any]] = [],
    initialEvents: [[String: Any]]? = nil,
    gates: [(wait: AsyncStream<Void>, frames: [[String: Any]])] = [],
    configureRouter: (DynamicHarnessRouter) -> Void = { _ in },
    readyWhen: @MainActor (ChatSession, ChatViewModel) async -> Bool = { _, viewModel in viewModel.canSteerResearch }
) async throws -> LiveResearchRun {
    let (router, transport, _, session) = try await makeResearchFixture(features: features)
    let viewModel = ChatViewModel(session: session)
    let (finishStream, finishCont) = AsyncStream<Void>.makeStream()

    router.enqueue(.turn) { request in
        let threadId = request.json["threadId"] as? String ?? "t1"
        let userId = request.json["clientRequestId"] as? String ?? "u1"
        var firstBatch: [[String: Any]] = [
            ["type": "RUN_STARTED", "threadId": threadId, "runId": runId, "instance": instance],
            ["type": "MESSAGES_SNAPSHOT", "hasOlder": false, "messages": [
                ["id": userId, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Research lighthouses", "research": ["version": 3]],
            ]],
        ]
        if !queuedItems.isEmpty {
            firstBatch.append(["type": "STATE_SNAPSHOT", "snapshot": [
                "thread": [
                    "id": threadId,
                    "title": "Lighthouses",
                    "titleState": "generated",
                    "activityAt": "2026-01-01T00:00:00Z",
                    "model": "gpt-oss-120b",
                    "webSearchEnabled": true,
                    "pinned": false,
                    "activeRun": ["runId": runId, "expiresAt": "2999-01-01T00:00:00Z", "instance": instance],
                    "messageCount": 1,
                ],
                "queue": queuedItems,
                "rateLimit": ["kind": NSNull()],
            ]])
        }
        firstBatch.append(contentsOf: initialEvents ?? [
            ["type": "REASONING_MESSAGE_CHUNK", "messageId": "\(replyId)-reasoning", "delta": "Searching..."],
        ])
        let allGates = gates + [
            (finishStream, [
                ["type": "TEXT_MESSAGE_CHUNK", "messageId": replyId, "role": "assistant", "delta": "Done."],
                ["type": "RUN_FINISHED", "threadId": threadId, "runId": runId, "metadata": [:]],
            ]),
        ]
        return try await streamedRun(firstBatch: firstBatch, gates: allGates)(request)
    }
    configureRouter(router)

    session.setResearch(true)
    let runningTurn = Task { await session.send(TurnFields(kind: .send, content: "Research lighthouses")) }
    try await waitUntil { await readyWhen(session, viewModel) }
    return LiveResearchRun(
        router: router,
        transport: transport,
        session: session,
        viewModel: viewModel,
        finishContinuation: finishCont,
        runningTurn: runningTurn
    )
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
        let (enterReportStream, enterReportCont) = AsyncStream<Void>.makeStream()
        let live = try await startLiveResearchRun(
            features: [
                Constants.Research.feature: true,
                Constants.Research.steerFeature: true,
                Constants.Bunker.feature: true,
                Constants.Bunker.managedKeysFeature: true,
            ],
            runId: "run_live_1",
            instance: "enclave-inst-7",
            replyId: "msg_r1",
            initialEvents: [
                ["type": "TOOL_CALL_START", "toolCallId": "s1", "toolCallName": "web_search", "parentMessageId": "msg_r1"],
            ],
            gates: [
                (enterReportStream, [
                    ["type": "TOOL_CALL_START", "toolCallId": "art_1", "toolCallName": HarnessArtifacts.widgetName, "parentMessageId": "msg_r1"],
                ]),
            ],
            configureRouter: { router in
                router.enqueue(.steer) { request in
                    try Answers.json(["accepted": true, "toolCallId": "steer_live_1"])(request)
                }
            },
            readyWhen: { session, _ in session.canSteerResearch }
        )
        let session = live.session
        let transport = live.transport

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

        #expect(await live.finish())
        #expect(!session.canSteerResearch)
    }

    @Test func composerAndQueueSteerActiveResearchRunWithoutCancelingAndReconcilePendingSteer() async throws {
        // The trailing button reverts to Stop when the queue is full while the
        // separate Steer pill stays available for plain-text drafts.
        #expect(shouldShowMessageStopAction(
            isStreaming: true,
            hasSubmittableContent: true,
            isMessageQueueFull: true
        ))
        #expect(!shouldShowMessageStopAction(
            isStreaming: true,
            hasSubmittableContent: true,
            isMessageQueueFull: false
        ))
        #expect(shouldShowComposerSteerPill(
            canSteerWithDraft: true,
            isEditingMessage: false,
            hasDraftText: true
        ))
        #expect(!shouldShowComposerSteerPill(
            canSteerWithDraft: true,
            isEditingMessage: false,
            hasDraftText: false
        ))
        #expect(!shouldShowComposerSteerPill(
            canSteerWithDraft: true,
            isEditingMessage: true,
            hasDraftText: true
        ))

        let (applySteerStream, applySteerCont) = AsyncStream<Void>.makeStream()
        let live = try await startLiveResearchRun(
            runId: "run_vm_1",
            instance: "inst_vm",
            replyId: "msg_vm",
            queuedItems: [
                ["queueId": "q_1", "kind": "send", "content": "Also check Rhode Island", "attachments": [], "createdAt": "2026-01-01T00:00:01Z"],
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
            ],
            configureRouter: { router in
                router.enqueue(.steer) { request in
                    try Answers.json(["accepted": true, "toolCallId": "steer_a"])(request)
                }
                router.enqueue(.steer) { request in
                    try Answers.json(["accepted": true, "toolCallId": "steer_b"])(request)
                }
                router.enqueue(.queueRemove) { request in
                    try Answers.json([:])(request)
                }
                router.enqueue(.steer) { request in
                    try Answers.refusal(409, code: HarnessErrorCode.runInFlight, action: "reload")(request)
                }
            },
            readyWhen: { _, viewModel in viewModel.canSteerResearch && viewModel.isMessageQueueFull }
        )
        let session = live.session
        let viewModel = live.viewModel
        let transport = live.transport

        // With a full post-run queue, Send refuses queueing while the dedicated Steer pill still steers live.
        #expect(!viewModel.sendMessage(text: "Focus on federal filings"))
        #expect(viewModel.steerResearch(text: "Focus on federal filings"))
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
        #expect(viewModel.steerResearch(text: "Late steering note"))
        try await waitUntil { viewModel.returnedDraft == "Late steering note" }
        #expect(viewModel.actionFailure?.title == Constants.Research.steerFailureTitle)

        #expect(await live.finish())
    }

    @Test func sendMessageQueuesFollowUpInsteadOfSteeringDuringActiveRun() async throws {
        let live = try await startLiveResearchRun(
            runId: "run_queue_vs_steer",
            instance: "inst_qvs",
            replyId: "msg_qvs",
            configureRouter: { router in
                router.enqueue(.turn) { request in
                    let threadId = request.json["threadId"] as? String ?? "t1"
                    let frames: [[String: Any]] = [
                        ["type": "STATE_DELTA", "delta": [
                            ["op": "add", "path": "/queue/-", "value": [
                                "queueId": "q_sent",
                                "kind": "send",
                                "content": "Follow up after report",
                                "attachments": [],
                                "createdAt": "2026-01-01T00:00:02Z",
                            ]],
                        ]],
                        ["type": "RUN_FINISHED", "threadId": threadId, "runId": "q_sent", "metadata": [:]],
                    ]
                    return try await streamedRun(firstBatch: frames, gates: [])(request)
                }
            }
        )
        let viewModel = live.viewModel
        let transport = live.transport

        // Pressing Send queues a turn even while steering is available; it must not call /v1/threads/steer.
        #expect(viewModel.canSteerResearchWithDraft)
        #expect(viewModel.sendMessage(text: "Follow up after report"))
        try await waitUntil {
            await transport.requests.count { $0.route == .turn } == 2
        }
        #expect(await transport.requests.count { $0.route == .steer } == 0)
        #expect(await live.finish())
    }

    @Test func composerSteerRetriesKeepTheirRequestIdsAcrossOtherNotesUntilAccepted() async throws {
        let live = try await startLiveResearchRun(
            runId: "run_retry_1",
            instance: "inst_retry",
            replyId: "msg_rt",
            configureRouter: { router in
                // 1st attempt fails with transient 503 retryable error.
                router.enqueue(.steer) { request in
                    try Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry")(request)
                }
                // 2nd attempt (exact same text) succeeds.
                router.enqueue(.steer) { request in
                    try Answers.json(["accepted": true, "toolCallId": "steer_retry_1"])(request)
                }
                // 3rd attempt (same text again after acceptance) gets a fresh nonce and fails transiently.
                router.enqueue(.steer) { request in
                    try Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry")(request)
                }
                // 4th attempt (edited text after failure) gets a fresh nonce and succeeds.
                router.enqueue(.steer) { request in
                    try Answers.json(["accepted": true, "toolCallId": "steer_retry_2"])(request)
                }
                router.enqueue(.steer) { request in
                    try Answers.json(["accepted": true, "toolCallId": "steer_retry_3"])(request)
                }
            }
        )
        let viewModel = live.viewModel
        let transport = live.transport

        // Attempt 1 fails transiently -> restores draft.
        #expect(viewModel.steerResearch(text: "Check Maine harbor records"))
        try await waitUntil { viewModel.returnedDraft == "Check Maine harbor records" }
        _ = viewModel.takeReturnedDraft()
        viewModel.actionFailure = nil

        // Attempt 2 retries identical trimmed text -> MUST reuse the exact same clientRequestId.
        #expect(viewModel.steerResearch(text: "  Check Maine harbor records  "))
        try await waitUntil {
            viewModel.activePendingResearchSteers.count == 1 && viewModel.activePendingResearchSteers.first?.isSending == false
        }

        // Attempt 3 sends the same text intentionally after acceptance -> MUST mint a new clientRequestId.
        #expect(viewModel.steerResearch(text: "Check Maine harbor records"))
        try await waitUntil { viewModel.returnedDraft == "Check Maine harbor records" }
        _ = viewModel.takeReturnedDraft()
        viewModel.actionFailure = nil

        // Attempt 4 changes the text -> MUST mint a new clientRequestId rather than colliding under the previous one.
        #expect(viewModel.steerResearch(text: "Check Vermont harbor records"))
        try await waitUntil {
            viewModel.activePendingResearchSteers.count == 2 && viewModel.activePendingResearchSteers.allSatisfy { !$0.isSending }
        }

        #expect(viewModel.steerResearch(text: "Check Maine harbor records"))
        try await waitUntil {
            viewModel.activePendingResearchSteers.contains { $0.toolCallId == "steer_retry_3" }
        }

        let steerRequests = await transport.requests.filter { $0.route == .steer }
        #expect(steerRequests.count == 5)
        let nonces = steerRequests.compactMap { $0.json["clientRequestId"] as? String }
        try #require(nonces.count == 5)
        #expect(nonces[0] == nonces[1])
        #expect(nonces[2] != nonces[1])
        #expect(nonces[3] != nonces[2])
        #expect(nonces[4] == nonces[2])

        #expect(await live.finish())
    }

    @Test func queuedSteerDoesNotResubmitWhenQueueRemovalFailsAndBlocksDuplicateInFlightTaps() async throws {
        let (releaseSteerStream, releaseSteerCont) = AsyncStream<Void>.makeStream()
        let live = try await startLiveResearchRun(
            runId: "run_q_1",
            instance: "inst_q",
            replyId: "msg_q",
            queuedItems: [
                ["queueId": "q_retry", "kind": "send", "content": "Include Connecticut", "attachments": [], "createdAt": "2026-01-01T00:00:01Z"],
            ],
            configureRouter: { router in
                router.enqueue(.steer) { request in
                    for await _ in releaseSteerStream { break }
                    return try Answers.json(["accepted": true, "toolCallId": "steer_q_retry"])(request)
                }
                // First queueRemove fails; second queueRemove succeeds.
                router.enqueue(.queueRemove) { request in
                    try Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry")(request)
                }
                router.enqueue(.queueRemove) { request in
                    try Answers.json([:])(request)
                }
            },
            readyWhen: { _, viewModel in viewModel.canSteerResearch && viewModel.queuedMessages.count == 1 }
        )
        let viewModel = live.viewModel
        let transport = live.transport

        // First tap enters in-flight state; a duplicate tap while in flight is ignored.
        viewModel.steerQueuedMessage(id: "q_retry")
        #expect(viewModel.steeringQueueIds == ["q_retry"])
        viewModel.steerQueuedMessage(id: "q_retry")

        releaseSteerCont.yield(())
        try await waitUntil { viewModel.steeringQueueIds.isEmpty && viewModel.actionFailure != nil }

        // Steering itself succeeded and stays recorded; only queue removal failed.
        #expect(await transport.requests.count { $0.route == .steer } == 1)
        #expect(await transport.requests.count { $0.route == .queueRemove } == 1)
        #expect(viewModel.activePendingResearchSteers.map(\.text) == ["Include Connecticut"])
        #expect(viewModel.activePendingResearchSteers.first?.isSending == false)
        #expect(viewModel.actionFailure?.title == "Couldn't Remove Message")
        viewModel.actionFailure = nil

        // Tapping Steer again retries ONLY removeQueued without re-submitting steerResearch.
        viewModel.steerQueuedMessage(id: "q_retry")
        try await waitUntil { await transport.requests.count { $0.route == .queueRemove } == 2 }
        try await waitUntil { viewModel.steeringQueueIds.isEmpty }
        #expect(await transport.requests.count { $0.route == .steer } == 1)
        #expect(viewModel.activePendingResearchSteers.map(\.text) == ["Include Connecticut"])

        #expect(await live.finish())
    }

    @Test func switchingChatsPreservesPendingSteersAndFencesMidFlightMutations() async throws {
        let (releaseFailedSteerStream, releaseFailedSteerCont) = AsyncStream<Void>.makeStream()
        let live = try await startLiveResearchRun(
            runId: "run_cross_1",
            instance: "inst_cross",
            replyId: "msg_c",
            configureRouter: { router in
                router.enqueue(.steer) { request in
                    try Answers.json(["accepted": true, "toolCallId": "steer_cross_1"])(request)
                }
                router.enqueue(.steer) { request in
                    for await _ in releaseFailedSteerStream { break }
                    return try Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry")(request)
                }
            }
        )
        let session = live.session
        let viewModel = live.viewModel
        let transport = live.transport
        let chatA = try #require(session.open.id)

        // Accepted steer on Chat A.
        #expect(viewModel.steerResearch(text: "Keep Chat A steer"))
        try await waitUntil {
            viewModel.pendingResearchSteers(for: chatA).first?.isSending == false
        }

        // Second steer on Chat A stays in flight while user switches to a new blank chat, then fails.
        #expect(viewModel.steerResearch(text: "Fails after leaving Chat A"))
        try await waitUntil { await transport.requests.count { $0.route == .steer } == 2 }

        // Navigate away from Chat A to a blank chat and run reconciliation.
        session.newChat(local: false)
        viewModel.reconcilePendingResearchSteers()
        #expect(viewModel.activePendingResearchSteers.isEmpty)
        // Chat A's accepted pending steer MUST still be preserved under Chat A.
        #expect(viewModel.pendingResearchSteers(for: chatA).contains { $0.text == "Keep Chat A steer" })

        // When the in-flight steer fails after leaving Chat A, it MUST NOT pollute the new chat's returnedDraft or actionFailure.
        releaseFailedSteerCont.yield(())
        try await waitUntil { viewModel.pendingResearchSteers(for: chatA).count == 1 }
        #expect(viewModel.returnedDraft == nil)
        #expect(viewModel.actionFailure == nil)
        #expect(viewModel.pendingResearchSteers(for: chatA).map(\.text) == ["Keep Chat A steer"])

        await live.finish()
    }

    @Test func failedDuplicateSteerAdjustsSurvivingDuplicateExpectedTimelineCount() async throws {
        let (releaseFirstSteerStream, releaseFirstSteerCont) = AsyncStream<Void>.makeStream()
        let (applySteerStream, applySteerCont) = AsyncStream<Void>.makeStream()
        let live = try await startLiveResearchRun(
            runId: "run_dup_1",
            instance: "inst_dup",
            replyId: "msg_dup",
            gates: [
                (applySteerStream, [
                    ["type": "TOOL_CALL_START", "toolCallId": "steer_dup", "toolCallName": Constants.Research.researchSteerTool, "parentMessageId": "msg_dup"],
                    ["type": "TOOL_CALL_ARGS", "toolCallId": "steer_dup", "delta": #"{"content":"Focus on Maine"}"#],
                    ["type": "TOOL_CALL_END", "toolCallId": "steer_dup"],
                    ["type": "TOOL_CALL_RESULT", "messageId": "m_sdup", "toolCallId": "steer_dup", "role": "tool", "content": ["status": "applied"]],
                ]),
            ],
            configureRouter: { router in
                router.enqueue(.steer) { request in
                    for await _ in releaseFirstSteerStream { break }
                    return try Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry")(request)
                }
                router.enqueue(.steer) { request in
                    try Answers.json(["accepted": true, "toolCallId": "steer_dup"])(request)
                }
            }
        )
        let session = live.session
        let viewModel = live.viewModel

        #expect(viewModel.steerResearch(text: "Focus on Maine"))
        #expect(viewModel.steerResearch(text: "Focus on Maine"))
        try await waitUntil {
            viewModel.activePendingResearchSteers.count == 2
                && viewModel.activePendingResearchSteers.contains { !$0.isSending }
        }
        #expect(viewModel.activePendingResearchSteers.map(\.expectedTimelineCount) == [1, 2])

        releaseFirstSteerCont.yield(())
        try await waitUntil { viewModel.activePendingResearchSteers.count == 1 }
        #expect(viewModel.activePendingResearchSteers.first?.expectedTimelineCount == 1)

        applySteerCont.yield(())
        try await waitUntil {
            (session.state.messages.last?.timeline?.count { $0.name == Constants.Research.researchSteerTool } ?? 0) == 1
        }
        viewModel.reconcilePendingResearchSteers()
        #expect(viewModel.activePendingResearchSteers.isEmpty)

        #expect(await live.finish())
    }

    @Test func coalescedResearchWorkRunActiveStateAndSubtopicErrorAlongsideTasksWithAccessibilityValues() throws {
        // Verify status VoiceOver values for all subtopic task states.
        #expect(ResearchSubtopicTask.Status.running.accessibilityLabel == "Running")
        #expect(ResearchSubtopicTask.Status.completed.accessibilityLabel == "Completed")
        #expect(ResearchSubtopicTask.Status.failed.accessibilityLabel == "Failed")
        #expect(ResearchSubtopicTask.Status.stopped.accessibilityLabel == "Stopped")

        // Verify top-level error on research_subtopics is preserved alongside fallback tasks from arguments and renders in ResearchSubtopicsDetailsView.
        let errorJsonData = try JSONSerialization.data(withJSONObject: ["error": "Sub-researcher quota exceeded"])
        let errorJson = try JSONDecoder().decode(Components.Schemas.Json.self, from: errorJsonData)
        let block = TimelineBlock(
            id: "sub_err",
            _type: .init(value1: .toolCall),
            toolCallId: "sub_err",
            name: Constants.Research.researchSubtopicsTool,
            arguments: #"{"tasks":[{"id":"maine","title":"Maine filings","question":"Check Maine."}]}"#,
            complete: true,
            result: errorJson
        )
        let wire = HarnessMessage(
            id: "reply_err",
            role: .init(value1: .assistant),
            createdAt: "2026-01-01T00:00:00Z",
            timeline: [block],
            research: .init(version: 3)
        )
        let mapped = ChatViewMapping.message(wire)
        let subtopicState = try #require(mapped.researchSubtopics.first)
        #expect(subtopicState.status == .failed)
        #expect(subtopicState.tasks.count == 1)
        #expect(subtopicState.tasks[0].title == "Maine filings")
        #expect(subtopicState.tasks[0].status == .failed)
        #expect(subtopicState.error == "Sub-researcher quota exceeded")

        var withoutErrorState = subtopicState
        withoutErrorState.error = nil
        let withoutErrorHost = UIHostingController(rootView: ResearchSubtopicsDetailsView(step: withoutErrorState, isDarkMode: false))
        let withErrorHost = UIHostingController(rootView: ResearchSubtopicsDetailsView(step: subtopicState, isDarkMode: false))
        let targetWidth = CGSize(width: 360, height: UIView.layoutFittingCompressedSize.height)
        let withoutErrorSize = withoutErrorHost.sizeThatFits(in: targetWidth)
        let withErrorSize = withErrorHost.sizeThatFits(in: targetWidth)
        #expect(withErrorSize.height > withoutErrorSize.height)

        let stoppedJsonData = try JSONSerialization.data(withJSONObject: [
            "tasks": [
                ["id": "maine", "title": "Maine filings", "status": "running"],
                ["id": "vermont", "title": "Vermont filings", "status": "running"],
            ],
        ])
        let stoppedJson = try JSONDecoder().decode(Components.Schemas.Json.self, from: stoppedJsonData)
        let stoppedBlock = TimelineBlock(
            id: "sub_stop",
            _type: .init(value1: .toolCall),
            toolCallId: "sub_stop",
            name: Constants.Research.researchSubtopicsTool,
            arguments: #"{"tasks":[{"id":"maine","title":"Maine filings"},{"id":"vermont","title":"Vermont filings"}]}"#,
            complete: true,
            result: stoppedJson
        )
        let unavailableDownloadDisplayData = try JSONSerialization.data(withJSONObject: [
            "status": "completed",
            "sources": [["url": "https://uscg.test/unscreened.pdf", "title": "Unscreened PDF", "injectionCheck": "unavailable"]],
        ])
        let unavailableDownloadDisplay = try JSONDecoder().decode(Components.Schemas.ToolDisplay.self, from: unavailableDownloadDisplayData)
        let unavailableDownloadBlock = TimelineBlock(
            id: "dl_unavail",
            _type: .init(value1: .toolCall),
            toolCallId: "dl_unavail",
            name: Constants.Research.webDownloadTool,
            arguments: #"{"url":"https://uscg.test/redirect"}"#,
            complete: true,
            display: unavailableDownloadDisplay
        )
        let unappliedSteerBlock = TimelineBlock(
            id: "steer_unapplied",
            _type: .init(value1: .toolCall),
            toolCallId: "steer_unapplied",
            name: Constants.Research.researchSteerTool,
            arguments: #"{"content":"Focus on harbor records"}"#,
            complete: true
        )
        let stoppedAndUnavailableWire = HarnessMessage(
            id: "reply_stop",
            role: .init(value1: .assistant),
            createdAt: "2026-01-01T00:00:00Z",
            timeline: [stoppedBlock, unavailableDownloadBlock, unappliedSteerBlock],
            research: .init(version: 3)
        )
        let stoppedMapped = ChatViewMapping.message(stoppedAndUnavailableWire, streaming: false)
        let stoppedSubtopics = try #require(stoppedMapped.researchSubtopics.first)
        #expect(stoppedSubtopics.status == .stopped)
        #expect(stoppedSubtopics.tasks.allSatisfy { $0.status == .stopped })
        #expect(stoppedSubtopics.headerTitle == "Researching 2 subtopics — stopped")

        let unappliedSteer = try #require(stoppedMapped.researchSteers.first)
        #expect(!unappliedSteer.isApplied)

        let unavailableDownload = try #require(stoppedMapped.urlFetches.first)
        #expect(unavailableDownload.isDownload)
        #expect(unavailableDownload.status == .failed)
        #expect(unavailableDownload.injectionCheck == .unavailable)
        #expect(unavailableDownload.sources == [])
        #expect(fetchInjectionStatus(for: unavailableDownload) == .unavailable)
        #expect(stoppedMapped.webSearchState == nil)

        // Verify coalesced research WorkBox stays active when a post-artifact step is still running or before final text begins, and settles once final text streams.
        var streamingResearch = Message(role: .assistant, content: "")
        streamingResearch.isResearch = true
        streamingResearch.bunkerSteps = [
            BunkerStepState(id: "pub1", tool: .publishArtifact, summary: "Published report", status: .completed),
            BunkerStepState(id: "exp1", tool: .export, summary: "Exporting CSV", status: .running),
        ]
        streamingResearch.toolCalls = [
            GenUIToolCall(
                id: "art1",
                name: HarnessArtifacts.widgetName,
                arguments: ##"{"title":"Report","source":{"type":"markdown","markdown":"# Report"}}"##
            ),
        ]
        streamingResearch.segments = [
            .bunkerStep(stepId: "pub1"),
            .toolCall(toolCallId: "art1"),
            .bunkerStep(stepId: "exp1"),
        ]

        let inFlightRuns = MessageView.inlineSegmentRuns(from: streamingResearch.segments ?? [], message: streamingResearch)
        #expect(inFlightRuns.count == 2)
        guard case .work(let inFlightWork) = inFlightRuns[0].run else {
            Issue.record("Expected coalesced research WorkRun")
            return
        }
        // Even though render_artifact_preview sits at runs[1] (runs.last), the coalesced WorkRun at runs[0] is still active!
        #expect(MessageView.isWorkRunActive(inFlightWork, id: inFlightRuns[0].id, in: inFlightRuns, isRenderingStream: true))
        #expect(!MessageView.showsIndicatorBelowReply(streamingResearch, isRenderingStream: true))

        // Once export finishes and closing summary text begins streaming, WorkBox settles and bottom indicator shows under trailing text.
        streamingResearch.bunkerSteps[1].status = .completed
        streamingResearch.content = "Final summary."
        streamingResearch.segments?.append(.text("Final summary."))
        let settledWorkRuns = MessageView.inlineSegmentRuns(from: streamingResearch.segments ?? [], message: streamingResearch)
        guard case .work(let settledWork) = settledWorkRuns[0].run else {
            Issue.record("Expected coalesced research WorkRun")
            return
        }
        #expect(!MessageView.isWorkRunActive(settledWork, id: settledWorkRuns[0].id, in: settledWorkRuns, isRenderingStream: true))
        #expect(MessageView.showsIndicatorBelowReply(streamingResearch, isRenderingStream: true))
    }

    @Test func activeBunkerRunAcceptsLiveSteeringAcrossLeadingTextAndClosesOnTrailingAnswer() async throws {
        let (applySteerStream, applySteerCont) = AsyncStream<Void>.makeStream()
        let (answerStream, answerCont) = AsyncStream<Void>.makeStream()
        let (finishStream, finishCont) = AsyncStream<Void>.makeStream()
        let (router, transport, _, session) = try await makeResearchFixture(features: [
            Constants.Bunker.feature: true,
            Constants.Bunker.managedKeysFeature: true,
            Constants.Bunker.steerFeature: true,
        ])
        let viewModel = ChatViewModel(session: session)

        router.enqueue(.turn) { request in
            let threadId = request.json["threadId"] as? String ?? "t1"
            let userId = request.json["clientRequestId"] as? String ?? "u1"
            let firstBatch: [[String: Any]] = [
                ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_bunker_1", "instance": "enclave-bunker-1"],
                ["type": "MESSAGES_SNAPSHOT", "hasOlder": false, "messages": [
                    ["id": userId, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Add a hat to the photo"],
                ]],
                ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_b1", "role": "assistant", "delta": "Opening the photo first."],
                ["type": "TOOL_CALL_START", "toolCallId": "b_1", "toolCallName": Constants.Bunker.remoteBashTool, "parentMessageId": "msg_b1"],
                ["type": "TOOL_CALL_ARGS", "toolCallId": "b_1", "delta": ##"{"script":"python step1.py","summary":"Drawing outline"}"##],
                ["type": "TOOL_CALL_END", "toolCallId": "b_1"],
            ]
            let gates: [(wait: AsyncStream<Void>, frames: [[String: Any]])] = [
                (applySteerStream, [
                    ["type": "TOOL_CALL_RESULT", "messageId": "r_1", "toolCallId": "b_1", "role": "tool", "content": ["exitCode": 0, "stdout": "ok", "stderr": ""]],
                    ["type": "TOOL_CALL_START", "toolCallId": "steer_b1", "toolCallName": Constants.Research.researchSteerTool, "parentMessageId": "msg_b1"],
                    ["type": "TOOL_CALL_ARGS", "toolCallId": "steer_b1", "delta": ##"{"content":"Use a simple cartoon hat and export"}"##],
                    ["type": "TOOL_CALL_END", "toolCallId": "steer_b1"],
                    ["type": "TOOL_CALL_RESULT", "messageId": "r_s1", "toolCallId": "steer_b1", "role": "tool", "content": ["applied": true]],
                    ["type": "TOOL_CALL_START", "toolCallId": "b_2", "toolCallName": Constants.Bunker.remoteBashTool, "parentMessageId": "msg_b1"],
                    ["type": "TOOL_CALL_ARGS", "toolCallId": "b_2", "delta": ##"{"script":"python step2.py","summary":"Rendering cartoon hat"}"##],
                    ["type": "TOOL_CALL_END", "toolCallId": "b_2"],
                ]),
                (answerStream, [
                    ["type": "TOOL_CALL_RESULT", "messageId": "r_2", "toolCallId": "b_2", "role": "tool", "content": ["exitCode": 0, "stdout": "done", "stderr": ""]],
                    ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_b1", "role": "assistant", "delta": "Switched to a simple cartoon hat."],
                ]),
                (finishStream, [
                    ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_bunker_1", "metadata": [:]],
                ]),
            ]
            return try await streamedRun(firstBatch: firstBatch, gates: gates)(request)
        }
        let (releaseSteerStream, releaseSteerCont) = AsyncStream<Void>.makeStream()
        router.enqueue(.steer) { request in
            for await _ in releaseSteerStream { break }
            return try Answers.json(["accepted": true, "toolCallId": "steer_b1"])(request)
        }
        router.enqueue(.steer) { request in
            try Answers.json(["accepted": true])(request)
        }

        let runningTurn = Task { await session.send(TurnFields(kind: .send, content: "Add a hat to the photo")) }
        try await waitUntil { session.activeSteerKind == .bunker && viewModel.activeSteerKind == .bunker }
        #expect(viewModel.canSteerBunkerWithDraft)
        #expect(!viewModel.canSteerResearchWithDraft)
        #expect(!shouldShowMessageStopAction(
            isStreaming: true,
            hasSubmittableContent: true,
            isMessageQueueFull: true,
            canSteerOnSend: true
        ))

        // Plain-text Send steers an active Bunker run directly (matching web #1040) without needing a separate Steer pill.
        #expect(viewModel.sendMessage(text: "Use a simple cartoon hat and export"))
        #expect(viewModel.isSendingBunkerSteer)
        #expect(viewModel.activePendingResearchSteers.isEmpty)

        // Even while the POST is in flight, the steering text stays visible in the reply as a waiting bubble.
        let inFlightReply = try #require(viewModel.currentChat?.messages.last)
        let inFlightRuns = MessageView.inlineSegmentRuns(from: inFlightReply.segments ?? [], message: inFlightReply)
        #expect(inFlightRuns.contains { entry in
            if case .steerNote(let note) = entry.run {
                return note.content == "Use a simple cartoon hat and export" && !note.isApplied
            }
            return false
        })

        releaseSteerCont.yield(())
        try await waitUntil {
            !viewModel.isSendingBunkerSteer
        }
        let steerRequest = try #require(await transport.requests.first { $0.route == .steer })
        #expect(steerRequest.json["runId"] as? String == "run_bunker_1")
        #expect(steerRequest.json["content"] as? String == "Use a simple cartoon hat and export")

        // Before the tool boundary applies it, the accepted Bunker note shows inline reconciled to its toolCallId.
        let waitingReply = try #require(viewModel.currentChat?.messages.last)
        let waitingRuns = MessageView.inlineSegmentRuns(from: waitingReply.segments ?? [], message: waitingReply)
        #expect(waitingRuns.contains { entry in
            if case .steerNote(let note) = entry.run {
                return note.id == "steer_b1" && note.content == "Use a simple cartoon hat and export" && !note.isApplied
            }
            return false
        })

        // A malformed steer response missing toolCallId fails with invalidResponse and restores the draft.
        #expect(viewModel.sendMessage(text: "Malformed response check"))
        try await waitUntil { !viewModel.isSendingBunkerSteer && viewModel.returnedDraft == "Malformed response check" }
        _ = viewModel.takeReturnedDraft()
        viewModel.actionFailure = nil
        let afterFailureReply = try #require(viewModel.currentChat?.messages.last)
        #expect(!afterFailureReply.researchSteers.contains { $0.content == "Malformed response check" })

        applySteerCont.yield(())
        try await waitUntil {
            (session.state.messages.last?.timeline?.count { $0.name == Constants.Research.researchSteerTool } ?? 0) == 1
        }
        viewModel.reconcilePendingResearchSteers()
        #expect(viewModel.pendingResearchSteers(for: try #require(session.open.id)).isEmpty)
        #expect(session.activeSteerKind == .bunker)

        // Once applied on the timeline, the steer bubble sits between step 1 and step 2 (not folded inside a WorkRun),
        // and the reply-wide Bunker step count covers both split steps.
        let appliedReply = try #require(viewModel.currentChat?.messages.last)
        #expect(appliedReply.bunkerSteps.count == 2)
        let appliedRuns = MessageView.inlineSegmentRuns(from: appliedReply.segments ?? [], message: appliedReply)
        #expect(appliedRuns.count { entry in
            if case .steerNote(let note) = entry.run {
                return note.id == "steer_b1" && note.isApplied
            }
            return false
        } == 1)

        answerCont.yield(())
        try await waitUntil { session.activeSteerKind == nil && !viewModel.canSteerResearch }

        await #expect(throws: HarnessError.self) {
            try await session.steerResearch("Too late")
        }

        finishCont.yield(())
        #expect(await runningTurn.value)
    }

    @Test func activeBunkerRunDoesNotOfferSteeringWithoutBunkerSteerFeature() async throws {
        let (finishStream, finishCont) = AsyncStream<Void>.makeStream()
        let (router, _, _, session) = try await makeResearchFixture(features: [
            Constants.Research.steerFeature: true,
            Constants.Bunker.feature: true,
            Constants.Bunker.managedKeysFeature: true,
            Constants.Bunker.steerFeature: false,
        ])

        router.enqueue(.turn) { request in
            let threadId = request.json["threadId"] as? String ?? "t1"
            let userId = request.json["clientRequestId"] as? String ?? "u1"
            let firstBatch: [[String: Any]] = [
                ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_no_flag", "instance": "inst-1"],
                ["type": "MESSAGES_SNAPSHOT", "hasOlder": false, "messages": [
                    ["id": userId, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Run script"],
                ]],
                ["type": "TOOL_CALL_START", "toolCallId": "b_1", "toolCallName": Constants.Bunker.remoteBashTool, "parentMessageId": "msg_b1"],
            ]
            return try await streamedRun(firstBatch: firstBatch, gates: [
                (finishStream, [
                    ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_no_flag", "metadata": [:]],
                ]),
            ])(request)
        }

        let runningTurn = Task { await session.send(TurnFields(kind: .send, content: "Run script")) }
        try await waitUntil { session.state.isSteerableBunkerRun }
        #expect(session.activeSteerKind == nil)
        #expect(!session.canSteerResearch)

        finishCont.yield(())
        #expect(await runningTurn.value)
    }

    @Test func runningBunkerStepCountTextShowsOnlyForMultiStepNonResearchBunkerWork() {
        let step1 = WorkStep.bunkerStep(BunkerStepState(id: "s1", tool: .remoteBash, summary: "Step 1", status: .completed))
        let step2 = WorkStep.bunkerStep(BunkerStepState(id: "s2", tool: .remoteBash, summary: "Step 2", status: .running))
        let singleBunker = WorkRun(steps: [step1], isResearch: false)
        let multiBunker = WorkRun(steps: [step1, step2], isResearch: false)
        let researchRun = WorkRun(steps: [step1, step2], isResearch: true)

        #expect(singleBunker.runningBunkerStepCountText == nil)
        #expect(multiBunker.runningBunkerStepCountText == "2 steps")
        #expect(researchRun.runningBunkerStepCountText == nil)
    }
}
