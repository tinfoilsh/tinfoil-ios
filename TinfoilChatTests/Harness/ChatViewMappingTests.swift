import Foundation
import OpenAPIRuntime
import Testing
@testable import TinfoilChat

@Suite("Chat view mapping")
struct ChatViewMappingTests {
    private static func message(_ object: [String: Any]) throws -> HarnessMessage {
        try HarnessMessage(jsonObject: object)
    }

    private static func reply(_ timeline: [[String: Any]]) throws -> HarnessMessage {
        try message(["id": "m", "role": "assistant", "createdAt": "2026-01-01T00:00:00Z", "timeline": timeline])
    }

    /// A call to a connector's tool as a reply's timeline holds it, with the
    /// user's approval when the call needs one.
    private static func connectorCall(status: String, approval: [String: Any]? = nil) -> [String: Any] {
        var connector: [String: Any] = [
            "id": "conn-1", "name": "Fake", "url": "https://mcp.example.test/mcp", "tool": "create_page", "title": "Create a page",
        ]
        if let approval { connector["approval"] = approval }
        let display: [String: Any] = ["status": status, "sources": [], "connector": connector]
        return ["id": "app-call", "type": "tool_call", "toolCallId": "app-call", "name": "fake__create_page", "arguments": #"{"title":"Plans"}"#,
                "complete": true, "startedAt": 1000, "endedAt": 2000, "display": display]
    }

    @Test func aSpokenQuestionOfSeveralPeopleShowsEachOnesWordsApart() throws {
        let content = "Tinfoil.\n\nHow far is\n\nSydney from Canberra?\n\nNo idea."
        let spoken: [[String: Any]] = [
            ["speaker": 2, "text": "Tinfoil."], ["speaker": 1, "text": "How far is"],
            ["speaker": 2, "text": "Sydney from Canberra?"], ["speaker": 1, "text": "No idea."],
        ]
        let question = try Self.message(["id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": content, "spoken": spoken])
        let shown = ChatViewMapping.message(question)
        // The parts show as the chat keeps them.
        #expect(shown.spoken == [
            SpokenPart(speaker: 2, text: "Tinfoil."),
            SpokenPart(speaker: 1, text: "How far is"),
            SpokenPart(speaker: 2, text: "Sydney from Canberra?"),
            SpokenPart(speaker: 1, text: "No idea."),
        ])
        #expect(shown.content == content)
    }

    @Test func aPartOfNoKnownSpeakerGoesOnWithThePartBeforeIt() throws {
        let spoken: [[String: Any]] = [["text": "Shall we go?"], ["speaker": 2, "text": "Not this year."], ["name": "Ada", "text": "Maybe the next."]]
        let question = try Self.message([
            "id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z",
            "content": "Shall we go?\n\nNot this year.\n\nMaybe the next.", "spoken": spoken,
        ])
        // Only with nothing before it is such a part the first speaker's.
        #expect(ChatViewMapping.message(question).spoken == [
            SpokenPart(speaker: 1, text: "Shall we go?"),
            SpokenPart(speaker: 2, text: "Not this year. Maybe the next."),
        ])
    }

    @Test func wordsTheVoiceSessionOverheardShowInAPartOfTheirOwn() throws {
        let spoken: [[String: Any]] = [
            ["speaker": 1, "text": "Shall we go to Canberra?", "overheard": true], ["text": "It is far.", "overheard": true],
            ["speaker": 1, "text": "Tin, how far is it?"], ["speaker": 1, "text": "By car.", "overheard": false],
        ]
        let question = try Self.message([
            "id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z",
            "content": "Shall we go to Canberra? It is far.\n\nTin, how far is it? By car.", "spoken": spoken,
        ])
        // One voice alone shows its parts apart once some of it was overheard.
        #expect(ChatViewMapping.message(question).spoken == [
            SpokenPart(speaker: 1, text: "Shall we go to Canberra? It is far.", overheard: true),
            SpokenPart(speaker: 1, text: "Tin, how far is it? By car."),
        ])
    }

    @Test func onlyAQuestionThatHoldsAnotherVoiceShowsItsPartsApart() throws {
        let spoken: [[String: Any]] = [["speaker": 1, "text": "Hello."], ["text": "How are you?"]]
        let alone = try Self.message(["id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Hello.\n\nHow are you?", "spoken": spoken])
        #expect(ChatViewMapping.message(alone).spoken.isEmpty)
        // A name in the words themselves is text, as in any typed message.
        let typed = try Self.message(["id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Speaker 2: Hello there, everyone."])
        #expect(ChatViewMapping.message(typed).spoken.isEmpty)
        #expect(ChatViewMapping.message(typed).content == "Speaker 2: Hello there, everyone.")
    }

    @Test func aReplyStoppedEarlySaysSoUntilAContinuationFinishesIt() throws {
        let stopped = try Self.message(["id": "m", "role": "assistant", "createdAt": "2026-01-01T00:00:00Z", "content": "Half", "isInterrupted": true])
        #expect(ChatViewMapping.message(stopped).replyStop == .stopped)
        let continued = try Self.message(["id": "m", "role": "assistant", "createdAt": "2026-01-01T00:00:00Z", "content": "Half and more", "isInterrupted": false])
        #expect(ChatViewMapping.message(continued).replyStop == nil)
    }

    @Test func aReplyStillThinkingHasNoSettledThinkingTime() throws {
        // The chat service updates a thought's duration as it streams.
        let wire = try Self.reply([["id": "t1", "type": "thinking", "content": "Hmm", "duration": 2.0, "startedAt": 1000, "endedAt": 3000]])
        let live = ChatViewMapping.message(wire, streaming: true)
        #expect(live.isThinking)
        #expect(live.generationTimeSeconds == nil)
        let settled = ChatViewMapping.message(wire, streaming: false)
        #expect(!settled.isThinking)
        #expect(settled.generationTimeSeconds == 2.0)
    }

    @Test func aReplysBlocksBecomeItsTextThoughtsAndSegments() throws {
        let wire = try Self.reply([
            ["id": "t1", "type": "thinking", "content": "why", "duration": 1.5, "startedAt": 1000, "endedAt": 2500],
            ["id": "c1", "type": "content", "content": "Hello "],
            ["id": "c2", "type": "content", "content": "world"],
        ])
        let shown = ChatViewMapping.message(wire, streaming: false)
        #expect(shown.role == .assistant)
        #expect(shown.content == "Hello world")
        #expect(shown.thoughts == "why")
        #expect(shown.thinkingDuration == 1.5)
        #expect(shown.isThinking == false)
        #expect(shown.segments == [
            .thinking(content: "why", isThinking: false, duration: 1.5, startedAt: 1000),
            .text("Hello "),
            .text("world"),
        ])
    }

    @Test func onlyTheStepAReplyStreamsHasALiveSummary() throws {
        var state = ChatState()
        state.status = .streaming
        state.summaries = ["t1": "Pondering"]
        state.messages = [try Self.reply([["id": "t1", "type": "thinking", "content": "Hmm"]])]
        #expect(ChatViewMapping.thinkingSummary(of: state) == "Pondering")
        #expect(ChatViewMapping.webSearchSummary(of: state) == "")

        // The reply went on to a search, then to reading a page.
        let search: [String: Any] = ["id": "s", "type": "tool_call", "toolCallId": "s", "name": "web_search", "arguments": "{}",
                                     "display": ["query": "cats", "status": "running", "sources": []]]
        state.messages = [try Self.reply([["id": "t1", "type": "thinking", "content": "Hmm"], search])]
        #expect(ChatViewMapping.thinkingSummary(of: state) == "")
        #expect(ChatViewMapping.webSearchSummary(of: state) == "Searching the web: cats")
        let fetch: [String: Any] = ["id": "f", "type": "tool_call", "toolCallId": "f", "name": "web_fetch", "arguments": "{}",
                                    "display": ["url": "https://cats.test", "status": "running", "sources": []]]
        state.messages = [try Self.reply([search, fetch])]
        #expect(ChatViewMapping.webSearchSummary(of: state) == "Reading https://cats.test")

        // A reply that is not streaming has none.
        state.status = .idle
        #expect(ChatViewMapping.webSearchSummary(of: state) == "")
        state.messages = [try Self.reply([["id": "t1", "type": "thinking", "content": "Hmm"]])]
        #expect(ChatViewMapping.thinkingSummary(of: state) == "")
    }

    @Test func aStreamingReplyThinksOnlyInItsLastBlock() throws {
        let thinkingLast = try Self.reply([
            ["id": "c1", "type": "content", "content": "So far"],
            ["id": "t1", "type": "thinking", "content": "more"],
        ])
        #expect(ChatViewMapping.message(thinkingLast, streaming: true).isThinking)
        #expect(!ChatViewMapping.message(thinkingLast, streaming: false).isThinking)
        let textLast = try Self.reply([
            ["id": "t1", "type": "thinking", "content": "first"],
            ["id": "c1", "type": "content", "content": "then"],
        ])
        #expect(!ChatViewMapping.message(textLast, streaming: true).isThinking)
        #expect(ChatViewMapping.message(textLast, streaming: true).isStreaming)
    }

    @Test func searchesAndPageReadsShowWhatTheHarnessReports() throws {
        let wire = try Self.reply([
            ["id": "s", "type": "tool_call", "toolCallId": "s", "name": "web_search", "arguments": #"{"query":"cats"}"#, "complete": true,
             "display": ["query": "cats", "status": "completed", "sources": [["url": "https://cats.test", "title": "Cats", "snippet": "All about cats."]]]],
            ["id": "f", "type": "tool_call", "toolCallId": "f", "name": "web_fetch", "arguments": #"{"urls":["https://a.test","https://b.test"]}"#, "complete": true,
             "result": ["failed": [["url": "https://b.test", "error": "timeout"]]],
             "display": ["status": "completed", "sources": [["url": "https://a.test", "title": "A"]]]],
            ["id": "c", "type": "content", "content": "Found it."],
        ])
        let shown = ChatViewMapping.message(wire)
        let search = try #require(shown.webSearches?.first)
        #expect(search.query == "cats")
        #expect(search.status == .completed)
        #expect(search.sources?.map(\.title) == ["Cats"])
        #expect(shown.urlFetches.map(\.url) == ["https://a.test", "https://b.test"])
        #expect(shown.urlFetches.map(\.status) == [.completed, .failed])
        #expect(ChatViewMapping.message(wire, streaming: true).citationUrls == ["https://cats.test", "https://a.test"])
        #expect(shown.segments == [.webSearch(searchId: "s"), .urlFetch(fetchId: "f"), .urlFetch(fetchId: "f-1"), .text("Found it.")])
    }

    @Test func searchesAndPageReadsMapPromptInjectionStatus() throws {
        let wire = try Self.reply([
            ["id": "s", "type": "tool_call", "toolCallId": "s", "name": "web_search", "arguments": #"{"query":"cats"}"#, "complete": true,
             "display": [
                "query": "cats", "status": "completed",
                "promptInjection": ["status": "passed", "passed": 1],
                "sources": [["url": "https://cats.test", "title": "Cats", "injectionCheck": "passed"]],
             ]],
            ["id": "f", "type": "tool_call", "toolCallId": "f", "name": "web_fetch", "arguments": #"{"urls":["https://a.test","https://u.test","https://b.test"]}"#, "complete": true,
             "display": [
                "status": "completed",
                "promptInjection": ["status": "passed", "passed": 1, "blocked": 1],
                "sources": [
                    ["url": "https://a.test", "title": "A", "injectionCheck": "passed"],
                    ["url": "https://u.test", "title": "U", "injectionCheck": "unchecked"],
                ],
                "failed": [["url": "https://b.test", "injectionCheck": "blocked"]],
             ]],
            ["id": "f2", "type": "tool_call", "toolCallId": "f2", "name": "web_fetch", "arguments": #"{"urls":["https://c.test"]}"#, "complete": true,
             "display": [
                "status": "failed",
                "promptInjection": ["status": "unavailable"],
                "sources": [],
             ]],
            ["id": "d1", "type": "tool_call", "toolCallId": "d1", "name": Constants.Research.webDownloadTool, "arguments": #"{"url":"https://d.test/redirect"}"#, "complete": true,
             "display": [
                "status": "completed",
                "sources": [["url": "https://d.test/report.pdf", "title": "Report", "injectionCheck": "unavailable"]],
             ]],
        ])
        let shown = ChatViewMapping.message(wire)
        let search = try #require(shown.webSearches?.first)
        #expect(search.promptInjection == PromptInjectionSummary(status: .passed, passed: 1))
        #expect(search.sources?.first?.injectionCheck == .passed)
        #expect(shown.urlFetches.map(\.status) == [.completed, .completed, .blocked, .failed, .failed])
        #expect(shown.urlFetches.map(\.injectionCheck) == [.passed, nil, .blocked, .unavailable, .unavailable])
        #expect(shown.urlFetches.last?.sources == [])
        #expect(shown.urlFetches.last?.url == "https://d.test/redirect")
    }

    @Test func aResearchListsEachSourceItFoundReadOrCitedOnceAndAReplyThoseOfItsLastSearch() throws {
        func search(_ id: String, _ urls: [String]) -> [String: Any] {
            ["id": id, "type": "tool_call", "toolCallId": id, "name": "web_search", "arguments": "{}", "complete": true, "startedAt": 1000, "endedAt": 2000,
             "display": ["query": id, "status": "completed", "sources": urls.map { ["url": $0, "title": $0] }]]
        }
        let timeline: [[String: Any]] = [
            search("s1", ["https://a.test", "https://b.test"]),
            ["id": "f", "type": "tool_call", "toolCallId": "f", "name": "web_fetch", "arguments": #"{"url":"https://c.test"}"#, "complete": true,
             "display": ["status": "completed", "sources": [["url": "https://c.test", "title": "C"]]]],
            search("s2", ["https://b.test", "https://d.test"]),
            ["id": "c", "type": "content", "content": "Report."],
        ]
        let annotations: [[String: Any]] = [
            ["type": "url_citation", "url_citation": ["url": "https://d.test", "title": "D", "start_index": 0, "end_index": 1]],
            ["type": "url_citation", "url_citation": ["url": "https://e.test", "title": "E", "start_index": 2, "end_index": 3]],
        ]
        let reply: [String: Any] = ["id": "m", "role": "assistant", "createdAt": "2026-01-01T00:00:00Z", "timeline": timeline, "annotations": annotations]

        let answered = try ChatViewMapping.message(Self.message(reply))
        #expect(!answered.isResearch)
        #expect(answered.webSearchState?.sources.map(\.url) == ["https://b.test", "https://d.test"])
        #expect(answered.citationUrls == ["https://a.test", "https://b.test", "https://c.test", "https://d.test", "https://e.test"])

        let researched = try ChatViewMapping.message(Self.message(reply.merging(["research": ["version": 1]]) { $1 }))
        #expect(researched.isResearch)
        #expect(researched.webSearchState?.sources.map(\.url) == ["https://a.test", "https://b.test", "https://c.test", "https://d.test", "https://e.test"])
        #expect(researched.webSearches?.first?.endedAt == 2000)
    }

    @Test func aResearchExcludesUnscreenedSourcesFromBlockedBatchesAndKeepsExplicitlyPassedOnes() throws {
        let unannotatedBlockedReply: [String: Any] = [
            "id": "m_blocked",
            "role": "assistant",
            "createdAt": "2026-01-01T00:00:00Z",
            "research": ["version": 3],
            "timeline": [
                [
                    "id": "s_blocked",
                    "type": "tool_call",
                    "toolCallId": "s_blocked",
                    "name": "web_search",
                    "arguments": #"{"query":"poisoned"}"#,
                    "complete": true,
                    "display": [
                        "query": "poisoned",
                        "status": "completed",
                        "promptInjection": ["status": "blocked", "blocked": 1],
                        "sources": [
                            ["url": "https://unannotated-blocked.test", "title": "Unannotated"],
                        ],
                    ],
                ],
            ],
        ]
        let unannotatedBlocked = try ChatViewMapping.message(Self.message(unannotatedBlockedReply))
        #expect(unannotatedBlocked.webSearchState?.sources == [])

        let mixedBlockedReply: [String: Any] = [
            "id": "m_mixed",
            "role": "assistant",
            "createdAt": "2026-01-01T00:00:00Z",
            "research": ["version": 3],
            "timeline": [
                [
                    "id": "s_mixed",
                    "type": "tool_call",
                    "toolCallId": "s_mixed",
                    "name": "web_search",
                    "arguments": #"{"query":"mixed"}"#,
                    "complete": true,
                    "display": [
                        "query": "mixed",
                        "status": "completed",
                        "promptInjection": ["status": "blocked", "passed": 1, "blocked": 1],
                        "sources": [
                            ["url": "https://clean.test", "title": "Clean", "injectionCheck": "passed"],
                            ["url": "https://injected.test", "title": "Injected", "injectionCheck": "blocked"],
                            ["url": "https://unannotated.test", "title": "Unannotated"],
                        ],
                    ],
                ],
            ],
        ]
        let mixedBlocked = try ChatViewMapping.message(Self.message(mixedBlockedReply))
        #expect(mixedBlocked.webSearchState?.sources.map(\.url) == ["https://clean.test"])
        #expect(mixedBlocked.citationUrls == ["https://clean.test"])
    }

    @Test func aToolStillRunningOnceTheReplyStoppedWasCutOff() throws {
        let wire = try Self.reply([
            ["id": "s", "type": "tool_call", "toolCallId": "s", "name": "web_search", "arguments": "{}", "display": ["status": "running", "sources": []]],
        ])
        #expect(ChatViewMapping.message(wire, streaming: true).webSearches?.first?.status == .searching)
        #expect(ChatViewMapping.message(wire, streaming: false).webSearches?.first?.status == .failed)
    }

    @Test func widgetsAreShownAndOtherToolsAreNot() throws {
        let wire = try Self.reply([
            ["id": "w", "type": "tool_call", "toolCallId": "w", "name": "render_clock", "arguments": #"{"tz":"UTC"}"#, "complete": true],
            ["id": "h", "type": "tool_call", "toolCallId": "h", "name": "hidden_tool", "arguments": "{}", "complete": true],
        ])
        let shown = ChatViewMapping.message(wire)
        #expect(shown.toolCalls == [GenUIToolCall(id: "w", name: "render_clock", arguments: #"{"tz":"UTC"}"#)])
        #expect(shown.segments == [.toolCall(toolCallId: "w")])
    }

    @Test func aCallToAConnectorsToolShowsAsTheCallAndNotAsAWidget() throws {
        let wire = try Self.reply([
            Self.connectorCall(status: "completed", approval: ["status": "approved"]),
            ["id": "c", "type": "content", "content": "done"],
        ])
        let shown = ChatViewMapping.message(wire)
        #expect(shown.segments == [.connectorCall(callId: "app-call"), .text("done")])
        #expect(shown.connectorCalls == [ConnectorCallState(
            id: "app-call", connectorId: "conn-1", connectorName: "Fake", connectorURL: "https://mcp.example.test/mcp", tool: "create_page",
            title: "Create a page", arguments: #"{"title":"Plans"}"#, status: .completed, approval: .approved, startedAt: 1000, endedAt: 2000
        )])
        // Its server names the tool, which is no widget's name.
        #expect(shown.toolCalls.isEmpty)
    }

    @Test func aConnectorCallCarriesTheUsersAnswerToItsApproval() throws {
        func shownApproval(_ approval: [String: Any]) throws -> ConnectorCallState.Approval {
            let wire = try Self.reply([Self.connectorCall(status: "running", approval: approval)])
            return try #require(ChatViewMapping.message(wire, streaming: true).connectorCalls.first?.approval)
        }
        let deadline = try #require(ChatAccessCache.date(of: "2026-01-01T00:05:00Z"))
        let dated = ConnectorCallState.Approval.pending(id: "ap-1", expiresAt: deadline)
        let undated = ConnectorCallState.Approval.pending(id: "ap-1", expiresAt: nil)
        #expect(try shownApproval(["id": "ap-1", "status": "pending", "expiresAt": "2026-01-01T00:05:00Z"]) == dated)
        #expect(try shownApproval(["id": "ap-1", "status": "pending"]) == undated)
        // A pending approval that names no id cannot be answered.
        #expect(try shownApproval(["status": "pending", "expiresAt": "2026-01-01T00:05:00Z"]) == .expired)
        #expect(try shownApproval(["status": "approved"]) == .approved)
        #expect(try shownApproval(["status": "declined"]) == .declined)
        #expect(try shownApproval(["status": "expired"]) == .expired)
        // A status this client does not know shows as declined.
        #expect(try shownApproval(["status": "postponed"]) == .declined)

        // A call its connector lets run without asking has none.
        let wire = try Self.reply([Self.connectorCall(status: "running")])
        let allowed = try #require(ChatViewMapping.message(wire, streaming: true).connectorCalls.first)
        #expect(allowed.approval == nil)
    }

    @Test func aConnectorCallWaitsForItsApprovalWhileItRunsAndUntilItsDeadline() throws {
        let wire = try Self.reply([
            Self.connectorCall(status: "running", approval: ["id": "ap-1", "status": "pending", "expiresAt": "2026-01-01T00:05:00Z"]),
        ])
        let deadline = try #require(ChatAccessCache.date(of: "2026-01-01T00:05:00Z"))
        let waiting = try #require(ChatViewMapping.message(wire, streaming: true).connectorCalls.first)
        #expect(waiting.status == .running)
        #expect(waiting.arguments == #"{"title":"Plans"}"#)
        #expect(waiting.pendingApprovalId(now: deadline.addingTimeInterval(-1)) == "ap-1")
        #expect(waiting.pendingApprovalId(now: deadline) == nil)

        // A reply that stopped cut the call off, which no answer can run.
        let cutOff = try #require(ChatViewMapping.message(wire, streaming: false).connectorCalls.first)
        #expect(cutOff.status == .failed)
        #expect(cutOff.pendingApprovalId(now: deadline.addingTimeInterval(-1)) == nil)

        // An approval that names no deadline waits for as long as its call
        // runs, and one the user answered waits no more.
        var undated = waiting
        undated.approval = .pending(id: "ap-1", expiresAt: nil)
        #expect(undated.pendingApprovalId(now: .distantFuture) == "ap-1")
        var answered = waiting
        answered.approval = .approved
        #expect(answered.pendingApprovalId(now: deadline.addingTimeInterval(-1)) == nil)
    }

    @Test func aQuestionsWidgetCarriesTheAnswersTheChatSaved() throws {
        let wire = try Self.reply([
            ["id": "q", "type": "tool_call", "toolCallId": "q", "name": QuestionSet.widgetName, "arguments": "{}", "complete": true, "answers": ["q1": ["b"], "q2": ["x", "y"]], "written": ["q2": "and 5"]],
        ])
        #expect(ChatViewMapping.message(wire).toolCalls.first?.answers == QuestionAnswers(picked: ["q1": ["b"], "q2": ["x", "y"]], written: ["q2": "and 5"]))
    }

    @Test func aReplyKeepsTheIdOfTheModelThatWroteIt() throws {
        let reply = ChatViewMapping.message(try Self.message([
            "id": "m", "role": "assistant", "createdAt": "2026-01-01T00:00:00Z", "content": "Hi.",
            "model": "gpt-oss-120b", "modelDisplayName": "GPT-OSS 120B",
        ]))
        #expect(reply.model == "gpt-oss-120b")
        #expect(reply.modelDisplayName == "GPT-OSS 120B")
    }

    @Test func aUserMessageKeepsItsTextAndAttachments() throws {
        let wire = try Self.message([
            "id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Look",
            "attachments": [["id": "a", "kind": "image", "fileName": "cat.png", "mimeType": "image/png", "size": 12, "thumbnail": "AAAA"]],
        ])
        let shown = ChatViewMapping.message(wire)
        #expect(shown.role == .user)
        #expect(shown.content == "Look")
        #expect(shown.attachments.map(\.fileName) == ["cat.png"])
        #expect(shown.attachments.first?.type == .image)
        #expect(shown.attachments.first?.thumbnailBase64 == "AAAA")
        #expect(shown.attachments.first?.processingState == .completed)
    }

    @Test func anAttachmentSaysWhetherItsFileIsKeptAsUploaded() throws {
        let wire = try Self.message([
            "id": "m", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Read these",
            "attachments": [
                ["id": "a", "kind": "document", "fileName": "notes.pdf", "mimeType": "application/pdf", "hasOriginal": true],
                ["id": "b", "kind": "document", "fileName": "older.pdf", "mimeType": "application/pdf"],
            ],
        ])
        #expect(ChatViewMapping.message(wire).attachments.map(\.hasOriginalFile) == [true, false])
    }

    @Test func aUserMessageKeepsTheAnswersItSent() throws {
        let wire = try Self.message([
            "id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "",
            "answers": [["toolCallId": "q", "title": "Quiz", "questions": [
                ["id": "q1", "prompt": "Capital of France?", "answered": true, "selected": [["id": "b", "label": "Paris"]]],
                ["id": "q2", "prompt": "Pick the primes", "answered": false, "selected": []],
                ["id": "q3", "prompt": "Anything else?", "answered": true, "selected": [], "written": "No"],
            ]]],
        ])
        let shown = ChatViewMapping.message(wire)
        #expect(shown.content.isEmpty)
        #expect(shown.answers.map(\.toolCallId) == ["q"])
        #expect(shown.answers.first?.questions.map(\.answered) == [true, false, true])
        #expect(shown.answers.first?.questions.first?.selected.map(\.label) == ["Paris"])
        #expect(shown.answers.first?.questions.map(\.written) == [nil, nil, "No"])
    }

    @Test func aUserMessageKeepsTheTextItQuotes() throws {
        let question: [String: Any] = ["id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Why this one?"]
        #expect(try ChatViewMapping.message(Self.message(question)).quote == nil)
        let quoting = try ChatViewMapping.message(Self.message(question.merging(["quote": "Paris is the capital."]) { $1 }))
        #expect(quoting.quote == "Paris is the capital.")
        #expect(quoting.content == "Why this one?")
    }

    @Test func aQuestionThatAskedForDeepResearchSaysSo() throws {
        let question: [String: Any] = ["id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Compare lighthouses"]
        #expect(try !ChatViewMapping.message(Self.message(question)).isResearch)
        #expect(try ChatViewMapping.message(Self.message(question.merging(["research": ["version": 1]]) { $1 })).isResearch)
    }

    @Test func aBlockOfATypeThisClientDoesNotKnowIsLeftOut() throws {
        let wire = try Self.reply([
            ["id": "x", "type": "diagram", "content": "<svg/>"],
            ["id": "c", "type": "content", "content": "Done."],
        ])
        let shown = ChatViewMapping.message(wire)
        #expect(shown.content == "Done.")
        #expect(shown.segments == [.text("Done.")])
    }

    @Test func aToolStatusThisClientDoesNotKnowShowsAsCompleted() throws {
        let wire = try Self.reply([
            ["id": "s", "type": "tool_call", "toolCallId": "s", "name": "web_search", "arguments": "{}", "complete": true,
             "display": ["query": "cats", "status": "cached", "sources": []]],
        ])
        #expect(ChatViewMapping.message(wire, streaming: true).webSearches?.first?.status == .completed)
    }

    @Test func anAttachmentOfAKindThisClientDoesNotKnowShowsAsAFile() throws {
        let wire = try Self.message([
            "id": "u", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Watch",
            "attachments": [["id": "a", "kind": "video", "fileName": "cat.mp4", "mimeType": "video/mp4", "size": 12]],
        ])
        #expect(ChatViewMapping.message(wire).attachments.first?.type == .document)
    }

    @Test func aTitleOfAStateThisClientDoesNotKnowShowsAsItIs() throws {
        let summary = try ThreadSummary(jsonObject: [
            "id": "t", "title": "New Chat", "titleState": "translated", "activityAt": "2026-01-01T00:00:00Z",
            "model": "auto", "webSearchEnabled": true, "pinned": false, "messageCount": 2,
        ])
        let chat = ChatViewMapping.chat(summary, local: false)
        #expect(chat.title == "New Chat")
        #expect(chat.titleState == .manual)
    }

    @Test func aChatThatSaysNothingOfItsCreationIsAsOldAsItsLatestActivity() throws {
        let undated = try ThreadSummary(jsonObject: [
            "id": "t", "title": "Old", "titleState": "generated", "activityAt": "2026-01-01T00:00:00Z",
            "model": "auto", "webSearchEnabled": true, "pinned": false, "messageCount": 2,
        ])
        var newer = undated
        newer.id = "u"
        newer.createdAt = "2026-01-02T00:00:00Z"
        newer.activityAt = "2026-01-02T00:00:00Z"
        let chat = ChatViewMapping.chat(undated, local: false)
        #expect(chat.createdAt == ChatAccessCache.date(of: "2026-01-01T00:00:00Z"))
        // It lists after a chat created since, not first as a new chat would.
        #expect(ChatListOrder.created.newestFirst([chat, ChatViewMapping.chat(newer, local: false)]).map(\.id) == ["u", "t"])
    }

    @Test func aChatWaitingForItsTitleShowsTheDefaultOne() throws {
        var summary = try ThreadSummary(jsonObject: [
            "id": "t", "title": "New Chat", "titleState": "placeholder", "activityAt": "2026-01-01T00:00:00Z",
            "model": "auto", "webSearchEnabled": true, "pinned": true, "messageCount": 2,
            "contextUsage": ["usedTokens": 10, "limitTokens": 100, "percentage": 10],
            "activeRun": ["runId": "r", "expiresAt": "2026-01-01T00:01:00Z", "instance": "i"],
        ])
        var chat = ChatViewMapping.chat(summary, local: false, presetId: "user:p")
        #expect(chat.title == Chat.defaultTitle)
        #expect(chat.titleState == .placeholder)
        #expect(chat.pinned)
        #expect(chat.messageCount == 2)
        #expect(!chat.isBlankChat)
        #expect(chat.promptPresetId == "user:p")
        #expect(chat.contextUsage == ContextUsage(percentage: 10, usedTokens: 10, limitTokens: 100))
        #expect(chat.activeRun?.runId == "r")
        summary.title = "Cats"
        summary.titleState = .named(.generated)
        chat = ChatViewMapping.chat(summary, local: true)
        #expect(chat.title == "Cats")
        #expect(chat.isLocalOnly)
    }

    @Test func aListedRunIsLiveUntilItsDeadline() throws {
        let deadline = try #require(ChatAccessCache.date(of: "2026-01-01T00:01:00Z"))
        let listed = ActiveRun(runId: "r", expiresAt: "2026-01-01T00:01:00Z", instance: "i")
        #expect(listed.isLive(at: deadline.addingTimeInterval(-1)))
        #expect(!listed.isLive(at: deadline))
        // A run this app streams is live without a deadline.
        #expect(ActiveRun(runId: "r", expiresAt: "", instance: "").isLive(at: deadline))
    }

    @Test func aCompactionMarkerShowsItsSummaryOnceWrittenAndRunsUntilThen() throws {
        let written = try Self.message([
            "id": "c", "role": "compaction", "createdAt": "2026-01-01T00:00:05Z", "content": "## Goals and context\nA cat.",
            "compaction": ["messages": 4, "startedAt": 1767225600000, "endedAt": 1767225603000, "model": "gpt-oss-120b", "version": 1],
        ])
        #expect(ChatViewMapping.compaction(written) == CompactionMarker(
            id: "c", summary: "## Goals and context\nA cat.", coveredMessages: 4, isRunning: false, startedAt: 1767225600000
        ))
        // A summary still being written counts from when its marker opened.
        let opened = try Self.message(["id": "c", "role": "compaction", "createdAt": "2026-01-01T00:00:05Z"])
        let running = ChatViewMapping.compaction(opened)
        #expect(running.isRunning)
        #expect(running.coveredMessages == nil)
        #expect(running.startedAt == 1767225605000)
    }
}
