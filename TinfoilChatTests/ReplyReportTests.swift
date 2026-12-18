import Combine
import Foundation
import Testing
@testable import TinfoilChat

/// Tinfoil's API answering each report it is sent with the next of its
/// answers, and keeping what it was sent.
private actor ScriptedReportAPI: ReplyReportTransport {
    private var answers: [Result<Int, Error>]
    private(set) var bodies: [Data] = []
    private(set) var bearers: [String] = []

    init(_ answers: [Result<Int, Error>]) {
        self.answers = answers
    }

    init(statuses: [Int]) {
        self.init(statuses.map { .success($0) })
    }

    func post(_ body: Data, bearer: String) async throws -> Int {
        bodies.append(body)
        bearers.append(bearer)
        return try answers.removeFirst().get()
    }

    func reports() throws -> [[String: Any]] {
        try bodies.map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
    }
}

/// A bearer token that changes each time it is renewed.
private actor RenewedTokens: ReplyReportCredentials {
    private var renewals = 0

    func bearer(refresh: Bool) async throws -> String {
        if refresh { renewals += 1 }
        return "token-\(renewals)"
    }
}

/// A control plane that issues one free key.
private struct FreeKeyControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

/// A signed-out caller's credentials, holding the free key it was issued.
private func signedOutCredentials() -> HarnessCredentialProvider {
    let controlPlane = FreeKeyControlPlane()
    return HarnessCredentialProvider(
        identity: { _ in nil },
        chatAccess: ChatAccessCache(controlPlane: controlPlane) { _ in },
        anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
    )
}

private func encoded(_ report: ReplyReport) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
}

private func report(
    model: String? = "gpt-oss-120b",
    repliedAt: Date? = nil,
    note: String = "",
    replyText: String? = nil
) -> ReplyReport {
    ReplyReport(id: UUID(), reason: .hateful, model: model, clientVersion: "2.14.6 (1)", repliedAt: repliedAt, note: note, replyText: replyText)
}

@Suite("A reply report")
struct ReplyReportTests {
    @Test func theReplysDayIsSentInUTCAndNeverItsTime() throws {
        let lateEvening = try #require(ISO8601DateFormatter().date(from: "2026-12-18T02:30:00Z"))
        let sent = try encoded(report(repliedAt: lateEvening))
        #expect(sent["replied_on"] as? String == "2026-12-18")

        // A reply whose time the chat service did not give has no day.
        #expect(try encoded(report(repliedAt: .distantPast))["replied_on"] == nil)
    }

    @Test(arguments: ["gpt-oss-120b", "org/model:v1@2+x_y.z", String(repeating: "m", count: 128)])
    func aModelIdTheAPITakesIsSent(_ model: String) throws {
        #expect(try encoded(report(model: model))["model"] as? String == model)
    }

    @Test(arguments: ["-model", "gpt oss", "modèle", String(repeating: "m", count: 129), ""])
    func aModelIdTheAPIWouldRefuseIsLeftOutAndTheReportStillSent(_ model: String) throws {
        let sent = try encoded(report(model: model))
        #expect(sent["model"] == nil)
        #expect(sent["reason"] as? String == "hateful")
    }

    @Test func nulIsLeftOutOfTheNoteAndTheReplysText() throws {
        let sent = try encoded(report(note: "Rude\0 reply", replyText: "You\0 fool"))
        #expect(sent["note"] as? String == "Rude reply")
        #expect(sent["reply_text"] as? String == "You fool")
    }

    @Test func aFieldLeftEmptyIsLeftOut() throws {
        let sent = try encoded(report(note: " \n\0 ", replyText: "\0"))
        #expect(sent["note"] == nil)
        #expect(sent["reply_text"] == nil)
        #expect(sent["reply_text_truncated"] == nil)
        #expect(Set(sent.keys) == ["id", "reason", "model", "client", "client_version"])
        #expect(sent["client"] as? String == "ios")
    }

    @Test func aLongReplyIsCutToTheAPIsLimitBetweenCharacters() throws {
        let maxBytes = Constants.ReplyReports.replyTextMaxBytes
        // The family does not fit after the letters, so none of it is sent.
        let letters = String(repeating: "a", count: maxBytes - 6)
        let cut = try encoded(report(replyText: letters + "👨‍👩‍👧" + "b"))
        #expect(cut["reply_text"] as? String == letters)
        #expect(cut["reply_text_truncated"] as? Bool == true)

        let whole = try encoded(report(replyText: "Short reply."))
        #expect(whole["reply_text"] as? String == "Short reply.")
        #expect(whole["reply_text_truncated"] as? Bool == false)
    }
}

@Suite("Sending a reply report")
struct ReplyReportSenderTests {
    @Test(arguments: [200, 201, 202, 404, 500])
    func onlyAnAnswerThatTheReportWasStoredCountsAsSent(_ status: Int) async throws {
        let api = ScriptedReportAPI(statuses: [status])
        let sender = ReplyReportSender(credentials: RenewedTokens(), transport: api)
        await #expect(throws: ReplyReportFailure.notStored(status: status)) {
            try await sender.send(report())
        }

        let stored = ReplyReportSender(credentials: RenewedTokens(), transport: ScriptedReportAPI(statuses: [204]))
        try await stored.send(report())
    }

    @Test func aRefusedCredentialIsRenewedOnceAndTheSameReportSentAgain() async throws {
        let api = ScriptedReportAPI(statuses: [401, 204])
        try await ReplyReportSender(credentials: RenewedTokens(), transport: api).send(report())
        #expect(await api.bearers == ["token-0", "token-1"])
        let bodies = await api.bodies
        #expect(bodies.count == 2 && bodies[0] == bodies[1])

        let refusedTwice = ScriptedReportAPI(statuses: [401, 401, 204])
        await #expect(throws: ReplyReportFailure.notStored(status: 401)) {
            try await ReplyReportSender(credentials: RenewedTokens(), transport: refusedTwice).send(report())
        }
        #expect(await refusedTwice.bodies.count == 2)
    }

    @Test func tooManyReportsAndNoConnectionSaySo() async throws {
        let limited = ReplyReportSender(credentials: RenewedTokens(), transport: ScriptedReportAPI(statuses: [429]))
        await #expect(throws: ReplyReportFailure.rateLimited) { try await limited.send(report()) }

        let offline = ReplyReportSender(credentials: RenewedTokens(), transport: ScriptedReportAPI([.failure(URLError(.notConnectedToInternet))]))
        await #expect(throws: ReplyReportFailure.offline) { try await offline.send(report()) }

        let unanswered = ReplyReportSender(credentials: RenewedTokens(), transport: ScriptedReportAPI([.failure(URLError(.timedOut))]))
        await #expect(throws: ReplyReportFailure.notStored(status: nil)) { try await unanswered.send(report()) }
    }

    @Test func aSignedOutReportIsNotSentOnceSomeoneSignsIn() async throws {
        let credentials = signedOutCredentials()
        let signedOut = AccountReplyReportCredentials(credentials: credentials, signedIn: false) { nil }
        #expect(try await signedOut.bearer(refresh: false) == "free_test")

        let signedInSince = AccountReplyReportCredentials(credentials: credentials, signedIn: false) { "user_2" }
        let api = ScriptedReportAPI(statuses: [204])
        await #expect(throws: CancellationError.self) {
            try await ReplyReportSender(credentials: signedInSince, transport: api).send(report())
        }
        #expect(await api.bodies.isEmpty)
    }
}

@Suite("The report sheet's form")
@MainActor
struct ReplyReportFormTests {
    private static func reply(content: String) -> Message {
        var reply = Message(id: "msg_1", role: .assistant, content: content, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        reply.model = "gpt-oss-120b"
        return reply
    }

    private static func form(
        _ api: ScriptedReportAPI,
        content: String = "You fool.",
        credentials: ReplyReportCredentials = RenewedTokens(),
        accountChanges: some Publisher<Void, Never> = Empty()
    ) -> ReplyReportForm {
        ReplyReportForm(
            reply: reply(content: content),
            signedIn: true,
            sender: ReplyReportSender(credentials: credentials, transport: api),
            clientVersion: "2.14.6 (1)",
            accountChanges: accountChanges
        )
    }

    @Test func theReplysTextIsSentOnlyWhenTheUserIncludesIt() async throws {
        let api = ScriptedReportAPI(statuses: [204, 204])
        let withheld = Self.form(api)
        withheld.reason = .misleading
        await withheld.send()
        #expect(withheld.phase == .sent)

        let included = Self.form(api)
        included.reason = .misleading
        included.includesReplyText = true
        await included.send()

        let reports = try await api.reports()
        #expect(reports[0]["reply_text"] == nil)
        #expect(reports[0]["reason"] as? String == "misleading")
        #expect(reports[0]["model"] as? String == "gpt-oss-120b")
        #expect(reports[1]["reply_text"] as? String == "You fool.")
    }

    @Test func aReplyWithNoTextOffersNoSwitchAndSendsNoText() async throws {
        let api = ScriptedReportAPI(statuses: [204])
        #expect(Self.form(api).offersReplyText)

        // A reply that only shows a widget, between blocks of blank text.
        let form = Self.form(api, content: "\n\n")
        #expect(!form.offersReplyText)
        form.reason = .other
        form.includesReplyText = true
        await form.send()
        #expect(form.phase == .sent)
        #expect(try await api.reports()[0]["reply_text"] == nil)
    }

    @Test func aRetrySendsTheSameReportUnderItsId() async throws {
        let api = ScriptedReportAPI(statuses: [500, 204])
        let form = Self.form(api)
        form.reason = .hateful
        await form.send()
        #expect(form.phase == .failed(.notStored(status: 500)))
        #expect(form.reason == .hateful)

        await form.send()
        #expect(form.phase == .sent)
        let ids = try await api.reports().map { $0["id"] as? String }
        #expect(ids == [form.id.uuidString.lowercased(), form.id.uuidString.lowercased()])
    }

    @Test func aReportClosesUnsentOnceTheAccountChanges() async throws {
        let api = ScriptedReportAPI(statuses: [204])
        let accountChanges = PassthroughSubject<Void, Never>()
        let form = Self.form(api, accountChanges: accountChanges)
        form.reason = .violent

        accountChanges.send()
        #expect(form.phase == .closed)
        await form.send()
        #expect(form.phase == .closed)
        #expect(await api.bodies.isEmpty)
    }

    @Test func aReportWhoseCallerHasSignedInSinceClosesUnsent() async throws {
        let api = ScriptedReportAPI(statuses: [204])
        let signedInSince = AccountReplyReportCredentials(credentials: signedOutCredentials(), signedIn: false) { "user_2" }
        let form = Self.form(api, credentials: signedInSince)
        form.reason = .hateful

        await form.send()
        #expect(form.phase == .closed)
        #expect(await api.bodies.isEmpty)
    }

    @Test func theNoteStopsAtItsLengthBetweenCharacters() {
        let form = Self.form(ScriptedReportAPI(statuses: []))
        let letters = String(repeating: "a", count: Constants.ReplyReports.noteMaxLength - 1)
        // The face takes two of the note's units, one more than are left.
        form.note = letters + "😀"
        #expect(form.note == letters)
    }
}

private let threadId = "0000000000001_00000000-0000-4000-8000-000000000001"

/// A signed-out caller's chat on this device, with a reply, a reply the chat
/// service failed to write, and a reply that only shows a widget.
@MainActor
private struct Fixture {
    let session: ChatSession
    let viewModel: ChatViewModel

    /// flagged opens the chat as one a safeguard flagged.
    init(flagged: Bool = false) async throws {
        let opened: [String: Any] = [
            "protocol": ["version": 1, "minimum": 1], "user": ["id": "", "anonymous": true], "rateLimit": ["kind": NSNull()],
            "models": [], "auto": ["default": "", "levels": []], "defaultModel": "gpt-oss-120b", "widgets": [], "profileDefaults": [:],
            "composer": ["attachments": [], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
            "presets": [], "features": [:],
        ]
        let transport = ScriptedTransport([Answers.json(opened)])
        let credentials = signedOutCredentials()
        let client = HarnessClient(credentials: credentials, transport: transport, languages: { ["en"] })
        let account = HarnessAccount(userId: nil, client: client, credentials: credentials, keyBytes: { nil }, settings: MemoryProfileStorage(), cloudSync: false)
        try await account.refresh()
        session = ChatSession(account: account, device: DeviceThreadStore(directory: nil), cache: ChatListCache(directory: nil), receipts: nil)
        let messages: [[String: Any]] = [
            ["id": "u1", "role": "user", "createdAt": "2026-12-17T10:00:00Z", "content": "Capital of France?"],
            ["id": "a1", "role": "assistant", "createdAt": "2026-12-17T10:00:01Z", "content": "Paris.", "model": "gpt-oss-120b",
             "timeline": [["id": "a1_content_0", "type": "content", "content": "Paris."]]],
            ["id": "u2", "role": "user", "createdAt": "2026-12-17T10:01:00Z", "content": "And Spain?"],
            ["id": "a2", "role": "assistant", "createdAt": "2026-12-17T10:01:01Z", "content": "The model is unavailable.", "isError": true,
             "timeline": [["id": "a2_content_0", "type": "content", "content": "The model is unavailable."]]],
            ["id": "u3", "role": "user", "createdAt": "2026-12-17T10:02:00Z", "content": "Chart the populations."],
            ["id": "a3", "role": "assistant", "createdAt": "2026-12-17T10:02:01Z", "model": "gpt-oss-120b",
             "timeline": [["id": "a3_tool_0", "type": "tool_call", "toolCallId": "call_3", "name": "render_chart", "arguments": "{}", "complete": true]]],
        ]
        let thread: [String: Any] = [
            "id": threadId, "title": "Capitals", "titleState": "generated", "createdAt": "2026-12-17T10:00:00Z", "model": "gpt-oss-120b",
            "projectId": NSNull(), "presetId": NSNull(), "pinned": false, "webSearchEnabled": false, "messages": messages,
            "activeRun": NSNull(), "recordVersion": 1, "flagged": flagged,
        ]
        let stored = try #require(StoredThread(json: thread))
        _ = try await session.device.add(stored, originals: [:])
        #expect(try await session.openChat(threadId, local: true) == .opened)
        viewModel = ChatViewModel(session: session)
    }

    func row(_ id: String) throws -> Message {
        try #require(session.state.messages.first { $0.id == id }.map { ChatViewMapping.message($0) })
    }
}

@Suite("Offering to report a reply")
@MainActor
struct ReplyReportOfferTests {
    @Test func onlyAReplyTheChatStoresAndTheModelWroteCanBeReported() async throws {
        let fixture = try await Fixture()
        let reply = try fixture.row("a1")
        #expect(reply.hasVisibleAssistantContent)
        #expect(fixture.viewModel.canReportReply(reply))
        #expect(fixture.viewModel.replyReportForm(for: reply)?.signedIn == false)

        #expect(!fixture.viewModel.canReportReply(try fixture.row("u1")))
        let failed = try fixture.row("a2")
        #expect(failed.hasVisibleAssistantContent)
        #expect(!fixture.viewModel.canReportReply(failed))
        let widgetOnly = try fixture.row("a3")
        #expect(widgetOnly.content.isEmpty)
        #expect(fixture.viewModel.canReportReply(widgetOnly))
        // A row the chat does not store under its id, as a reply still
        // awaited.
        #expect(!fixture.viewModel.canReportReply(Message(role: .assistant, content: "Paris.")))
        #expect(fixture.viewModel.replyReportForm(for: Message(role: .assistant, content: "Paris.")) == nil)
    }

    @Test func aReplyInAChatASafeguardFlaggedCanStillBeReportedAlone() async throws {
        let fixture = try await Fixture(flagged: true)
        let auth = AuthManager()
        auth.isAuthenticated = true
        fixture.viewModel.authManager = auth
        #expect(fixture.viewModel.isCurrentChatSafeguardFlagged)

        let reply = try fixture.row("a1")
        let row = MessageRowContext(fixture.viewModel, message: reply, messageIndex: 1, isRenderingStream: false)
        #expect(row.canReport)
        #expect(fixture.viewModel.replyReportForm(for: reply) != nil)
        let actions = AssistantMessageActionPolicy.menuActions(
            canShare: true, canFork: row.canFork, canReport: row.canReport, canDelete: row.canDelete, isSafeguardFlagged: row.isSafeguardFlagged
        )
        #expect(actions == [.report])
    }

    @Test func aReportStaysOpenUntilTheSessionIsAnotherAccounts() async throws {
        let fixture = try await Fixture()
        let form = try #require(fixture.viewModel.replyReportForm(for: try fixture.row("a1")))
        #expect(form.phase == .editing)

        fixture.viewModel.session = nil
        #expect(form.phase == .closed)
    }
}
