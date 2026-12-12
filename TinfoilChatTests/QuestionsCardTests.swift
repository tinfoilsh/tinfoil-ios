import Foundation
import Testing
@testable import TinfoilChat

/// A control plane that issues one free key.
private struct FreeKeyControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

private let threadId = "0000000000001_00000000-0000-4000-8000-000000000001"

/// The questions a reply asks: one that takes an answer the user writes,
/// and one that takes none.
private let asked = #"{"questions":[{"id":"q1","prompt":"Capital of France?","selection":"single","freeText":true,"options":[{"id":"a","label":"Lyon"},{"id":"b","label":"Paris"}]},{"id":"q2","prompt":"Pick the primes","selection":"multiple","options":[{"id":"x","label":"2"},{"id":"y","label":"3"}]}]}"#

/// The session the harness opens for a signed-out caller.
private func openedSession(features: [String: Bool]) -> [String: Any] {
    [
        "protocol": ["version": 1, "minimum": 1], "user": ["id": "", "anonymous": true], "rateLimit": ["kind": NSNull()],
        "models": [], "auto": ["default": "", "levels": []], "defaultModel": "gpt-oss-120b", "widgets": [], "profileDefaults": [:],
        "composer": ["attachments": [], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
        "presets": [], "features": features,
    ]
}

/// A chat on this device whose reply asks the questions, with what the chat
/// holds written in answer to them, and the messages given after it.
private func thread(written: [String: String]? = nil, then later: [[String: Any]] = []) -> [String: Any] {
    var call: [String: Any] = ["id": "q", "type": "tool_call", "toolCallId": "q", "name": QuestionSet.widgetName, "complete": true, "arguments": asked]
    if let written { call["written"] = written }
    let messages: [[String: Any]] = [
        ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Quiz me"],
        ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "", "timeline": [call]],
    ]
    return ["id": threadId, "title": "Quiz", "titleState": "generated", "createdAt": "2026-01-01T00:00:00Z", "model": "gpt-oss-120b",
            "projectId": NSNull(), "presetId": NSNull(), "pinned": false, "webSearchEnabled": false, "messages": messages + later,
            "activeRun": NSNull(), "recordVersion": 1]
}

/// A run that answers a turn of the chat at once, and hands the turn to the
/// test.
private func answeringTurn(_ turns: AsyncStream<HarnessRequest>.Continuation) -> ScriptedTransport.Answer {
    { request in
        turns.yield(request)
        let turn = request.json
        let question: [String: Any] = ["id": turn["clientRequestId"] as? String ?? "", "role": "user", "createdAt": "2026-01-01T00:00:02Z", "content": ""]
        let reply: [String: Any] = ["id": "msg_1", "role": "assistant", "createdAt": "2026-01-01T00:00:03Z", "content": "Right.",
                                    "timeline": [["id": "msg_1_content_0", "type": "content", "content": "Right."]]]
        return try Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_1", "instance": "i"],
            ["type": "MESSAGES_SNAPSHOT", "messages": [question], "hasOlder": false],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_1", "role": "assistant", "delta": "Right."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_1", "metadata": [
                "messages": [["id": "msg_1", "isInterrupted": false]],
                "thread": thread(written: ["q1": "Marseille"], then: [question, reply]),
            ]],
        ])(request)
    }
}

/// A signed-out caller's chat on this device whose reply asks the questions,
/// shown by a view model.
@MainActor
private struct Fixture {
    let transport: ScriptedTransport
    let session: ChatSession
    let viewModel: ChatViewModel

    init(features: [String: Bool], written: [String: String]? = nil) async throws {
        transport = ScriptedTransport([Answers.json(openedSession(features: features))])
        let controlPlane = FreeKeyControlPlane()
        let credentials = HarnessCredentialProvider(
            identity: { _ in nil },
            chatAccess: ChatAccessCache(controlPlane: controlPlane) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        let client = HarnessClient(credentials: credentials, transport: transport, languages: { ["en"] })
        let account = HarnessAccount(userId: nil, client: client, credentials: credentials, keyBytes: { nil }, settings: MemoryProfileStorage(), cloudSync: false)
        try await account.refresh()
        session = ChatSession(account: account, device: DeviceThreadStore(directory: nil), cache: ChatListCache(directory: nil), receipts: nil)
        let stored = try #require(StoredThread(json: thread(written: written)))
        _ = try await session.device.add(stored, originals: [:])
        #expect(try await session.openChat(threadId, local: true) == .opened)
        viewModel = ChatViewModel(session: session)
    }

    /// The questions widget's call, as the reply's row shows it.
    func card() throws -> GenUIToolCall {
        try #require(session.state.messages.last.map { ChatViewMapping.message($0) }?.toolCalls.first)
    }
}

@Suite("The questions card")
@MainActor
struct QuestionsCardTests {
    @Test(arguments: [true, false])
    func theCardTakesWrittenAnswersOnlyWhereTheChatServiceDoes(offered: Bool) async throws {
        let fixture = try await Fixture(features: offered ? ["writtenAnswers": true] : [:], written: ["q1": "Marseille"])
        let card = try fixture.card()
        #expect(card.answers == QuestionAnswers(written: ["q1": "Marseille"]))

        let state = fixture.viewModel.answersState(of: card, isRenderingStream: false)
        #expect(state.canAnswer)
        #expect(state.canWrite == offered)
        // What the chat holds written shows either way.
        #expect(state.answers == QuestionAnswers(written: ["q1": "Marseille"]))
        // A reply still streaming takes no answers.
        let streaming = fixture.viewModel.answersState(of: card, isRenderingStream: true)
        #expect(!streaming.canAnswer)
        #expect(!streaming.canWrite)
    }

    @Test func answersCanBeSubmittedWhileWhatIsTypedDiffersFromWhatAMessageSent() async throws {
        let fixture = try await Fixture(features: ["writtenAnswers": true])
        let questions = try #require(QuestionSet(arguments: asked))
        let state = fixture.viewModel.answersState(of: try fixture.card(), isRenderingStream: false)
        #expect(state.canSend)

        #expect(!state.canSubmit(questions.answers(state.answers, typing: [:])))
        #expect(state.canSubmit(questions.answers(state.answers, typing: ["q1": "Marseille"])))
        // What says nothing, or is typed where no answer is written, is no
        // answer to send.
        #expect(!state.canSubmit(questions.answers(state.answers, typing: ["q1": " \n"])))
        #expect(!state.canSubmit(questions.answers(state.answers, typing: ["q2": "and 5"])))

        // Once a message sent what the chat holds written, only other words
        // are left to send.
        var sent = state
        sent.answers = QuestionAnswers(written: ["q1": "Marseille"])
        sent.sent = QuestionAnswers(picked: ["q1": []], written: ["q1": "Marseille"])
        #expect(!sent.canSubmit(questions.answers(sent.answers, typing: [:])))
        #expect(!sent.canSubmit(questions.answers(sent.answers, typing: ["q1": "Marseille "])))
        #expect(sent.canSubmit(questions.answers(sent.answers, typing: ["q1": "Toulouse"])))
        #expect(sent.canSubmit(questions.answers(sent.answers, typing: ["q1": ""])))
        // A chat that cannot send now submits nothing.
        sent.canSend = false
        #expect(!sent.canSubmit(questions.answers(sent.answers, typing: ["q1": "Toulouse"])))
    }

    @Test(.timeLimit(.minutes(1)))
    func submittingSavesWhatTheUserTypedBeforeTheTurnThatSendsIt() async throws {
        let fixture = try await Fixture(features: ["writtenAnswers": true])
        let writing = try #require(fixture.viewModel.answerWriting(of: try fixture.card(), isRenderingStream: false))
        #expect(writing.widget == TypedAnswers.Widget(threadId: threadId, toolCallId: "q"))
        writing.typed.type("Marseille", in: writing.widget, questionId: "q1")
        // Typing reaches neither the chat nor the harness.
        #expect(fixture.viewModel.answersState(of: try fixture.card(), isRenderingStream: false).answers == QuestionAnswers())
        #expect(await fixture.transport.requests.map(\.route) == [.session])

        // The harness answers each request by its route, so a turn sent
        // without the answer saved first is answered too, and found out.
        let (turns, arrived) = AsyncStream<HarnessRequest>.makeStream()
        let saved = Answers.json(["thread": thread(written: ["q1": "Marseille"])])
        let run = answeringTurn(arrived)
        for _ in 0..<2 {
            await fixture.transport.push { request in try (request.route == .turn ? run : saved)(request) }
        }
        fixture.viewModel.submitAnswers()
        var sent = turns.makeAsyncIterator()
        let turn = try #require(await sent.next())

        let requests = await fixture.transport.requests
        try #require(requests.map(\.route) == [.session, .messageAnswer, .turn])
        #expect(requests[1].json["toolCallId"] as? String == "q")
        #expect(requests[1].json["written"] as? NSDictionary == ["q1": "Marseille"])
        #expect(requests[1].json["answers"] == nil)
        #expect(requests[1].json["local"] as? Bool == true)
        // The chat the turn sends holds the answer as saved.
        #expect(turn.json["content"] == nil)
        let messages = (turn.json["thread"] as? [String: Any])?["messages"] as? [[String: Any]]
        let call = (messages?.last?["timeline"] as? [[String: Any]])?.first
        #expect(call?["written"] as? NSDictionary == ["q1": "Marseille"])
        #expect(writing.typed.texts.isEmpty)
    }

    @Test func aQuestionThatAsksForNoWrittenAnswerTakesNone() async throws {
        let fixture = try await Fixture(features: ["writtenAnswers": true])
        let writing = try #require(fixture.viewModel.answerWriting(of: try fixture.card(), isRenderingStream: false))

        fixture.session.write(toolCallId: "q", questionId: "q2", text: "and 5")
        writing.typed.type("and 7", in: writing.widget, questionId: "q2")
        writing.save("q2")
        try await fixture.session.answersSaved(threadId)

        #expect(writing.state().answers == QuestionAnswers())
        #expect(writing.state().saveStatus == nil)
        #expect(writing.typed.texts.isEmpty)
        #expect(await fixture.transport.requests.map(\.route) == [.session])
    }

    @Test func whatTheUserTypedIsSavedOnceTheyLeaveItsField() async throws {
        let fixture = try await Fixture(features: ["writtenAnswers": true])
        let writing = try #require(fixture.viewModel.answerWriting(of: try fixture.card(), isRenderingStream: false))
        writing.typed.type("Marseille", in: writing.widget, questionId: "q1")
        await fixture.transport.push(Answers.json(["thread": thread(written: ["q1": "Marseille"])]))

        writing.save("q1")
        // The card, drawn again as the text is typed no longer, reads the
        // answer as the chat's at once.
        #expect(writing.typed.texts.isEmpty)
        #expect(writing.state().answers == QuestionAnswers(written: ["q1": "Marseille"]))
        #expect(writing.state().saveStatus == .saving)
        try await fixture.session.answersSaved(threadId)

        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .messageAnswer)
        #expect(request.json["written"] as? NSDictionary == ["q1": "Marseille"])
        #expect(request.json["answers"] == nil)
        // A row still showing the reply as it was before the answer was
        // saved shows the answer the chat holds, not the one it was drawn
        // with.
        #expect(writing.state().answers == QuestionAnswers(written: ["q1": "Marseille"]))
        #expect(writing.state().saveStatus == nil)
        #expect(try fixture.card().answers == QuestionAnswers(written: ["q1": "Marseille"]))
    }
}
