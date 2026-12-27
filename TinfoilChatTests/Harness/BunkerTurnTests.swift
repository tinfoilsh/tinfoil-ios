import Foundation
import Testing
@testable import TinfoilChat

private struct BunkerFreeKeyControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

private func bunkerSession(features: [String: Bool]) -> [String: Any] {
    [
        "protocol": ["version": 1, "minimum": 1],
        "user": ["id": "user-1", "anonymous": false],
        "rateLimit": ["kind": NSNull()],
        "models": [],
        "auto": ["default": "", "levels": []],
        "defaultModel": "gpt-oss-120b",
        "widgets": [],
        "profileDefaults": [:],
        "composer": ["attachments": [], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
        "presets": [],
        "features": features,
    ]
}

private func okTurnAnswer(_ request: HarnessRequest) throws -> HarnessResponse {
    let threadId = request.json["threadId"] as? String ?? "t1"
    var metadata: [String: Any] = [:]
    if request.json["local"] as? Bool == true {
        metadata["thread"] = [
            "id": threadId, "title": "Local", "titleState": "generated", "createdAt": "2026-01-01T00:00:00Z",
            "model": "gpt-oss-120b", "projectId": NSNull(), "presetId": NSNull(), "pinned": false,
            "webSearchEnabled": false, "messages": [], "activeRun": NSNull(), "recordVersion": 1,
        ]
    }
    return try Answers.events([
        ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_1", "instance": "i"],
        ["type": "TEXT_MESSAGE_CHUNK", "messageId": "a1", "role": "assistant", "delta": "Done."],
        ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_1", "metadata": metadata],
    ])(request)
}

private final class ScriptedBunkerRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [[String: Bool]]
    private var turns: [ScriptedTransport.Answer]

    init(sessions: [[String: Bool]], turns: [ScriptedTransport.Answer]) {
        self.sessions = sessions
        self.turns = turns
    }

    func handle(_ request: HarnessRequest) throws -> HarnessResponse {
        switch request.route {
        case .session:
            let features = lock.withLock {
                sessions.count > 1 ? sessions.removeFirst() : (sessions.first ?? [:])
            }
            return try Answers.json(bunkerSession(features: features))(request)
        case .profileGet:
            return try Answers.json(["profile": [:], "revision": "p1"])(request)
        case .list:
            return try Answers.json(["threads": [], "nextCursor": NSNull()])(request)
        case .turn:
            let answer: ScriptedTransport.Answer? = lock.withLock {
                turns.isEmpty ? nil : turns.removeFirst()
            }
            guard let answer else {
                Issue.record("unexpected extra turn request")
                throw HarnessError(code: HarnessErrorCode.connection, message: "unexpected turn", action: .stop)
            }
            return try answer(request)
        default:
            Issue.record("unexpected request to \(request.route.rawValue)")
            throw HarnessError(code: HarnessErrorCode.connection, message: "unexpected", action: .stop)
        }
    }
}

@MainActor
private func makeFixture(
    cloudSync: Bool = true,
    sessions: [[String: Bool]],
    turns: [ScriptedTransport.Answer]
) -> (transport: ScriptedTransport, account: HarnessAccount, session: ChatSession) {
    let router = ScriptedBunkerRouter(sessions: sessions, turns: turns)
    let answer: ScriptedTransport.Answer = { try router.handle($0) }
    let transport = ScriptedTransport(Array(repeating: answer, count: 12))
    let credentials = HarnessCredentialProvider(
        identity: { _ in "jwt" },
        chatAccess: ChatAccessCache(controlPlane: BunkerFreeKeyControlPlane(), workspace: nil) { _ in },
        anonymousAccess: AnonymousAccessCache(controlPlane: BunkerFreeKeyControlPlane())
    )
    let client = HarnessClient(credentials: credentials, transport: transport, workspace: nil, languages: { ["en"] })
    let account = HarnessAccount(
        userId: "user-1",
        workspace: nil,
        client: client,
        credentials: credentials,
        keyBytes: { Data(repeating: 7, count: 32) },
        settings: MemoryProfileStorage(),
        cloudSync: cloudSync
    )
    let session = ChatSession(account: account, device: DeviceThreadStore(directory: nil), cache: ChatListCache(directory: nil), receipts: nil)
    return (transport, account, session)
}

@MainActor
struct BunkerTurnTests {
    @Test func turnResendStripsKeyAndPreservesBunkerForIdempotency() throws {
        let turn = Turn(key: "secret", clientRequestId: "req-1", threadId: "t1", content: "hi", bunker: true)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(turn)) as? [String: Any]
        #expect(encoded?["bunker"] as? Bool == true)

        let resent = turn.resend
        #expect(resent.key == nil)
        #expect(resent.bunker == true)
        let resentEncoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(resent)) as? [String: Any]
        #expect(resentEncoded?["bunker"] as? Bool == true)
    }

    @Test func storedCloudTurnSendsBunkerWhenBothFeaturesAreEnabled() async throws {
        let (transport, account, session) = makeFixture(
            sessions: [["bunker": true, "bunkerManagedKeys": true]],
            turns: [okTurnAnswer]
        )
        try await account.refresh()
        #expect(account.offersBunker)
        #expect(session.offersBunker)

        let sent = await session.send(TurnFields(kind: .send, content: "Run python"))
        #expect(sent)

        let requests = await transport.requests
        let turnRequest = try #require(requests.first { $0.route == .turn })
        #expect(turnRequest.json["bunker"] as? Bool == true)
    }

    @Test(arguments: [
        ["bunker": true, "bunkerManagedKeys": false],
        ["bunker": false, "bunkerManagedKeys": true],
        [:],
    ])
    func storedCloudTurnOmitsBunkerUnlessBothFeaturesAreEnabled(features: [String: Bool]) async throws {
        let (transport, account, session) = makeFixture(
            sessions: [features],
            turns: [okTurnAnswer]
        )
        try await account.refresh()
        #expect(!account.offersBunker)
        #expect(!session.offersBunker)

        let sent = await session.send(TurnFields(kind: .send, content: "Hello"))
        #expect(sent)

        let requests = await transport.requests
        let turnRequest = try #require(requests.first { $0.route == .turn })
        #expect(turnRequest.json["bunker"] == nil)
    }

    @Test func temporaryAndDeviceChatsNeverSendBunker() async throws {
        let (transport, account, session) = makeFixture(
            sessions: [["bunker": true, "bunkerManagedKeys": true]],
            turns: [okTurnAnswer, okTurnAnswer]
        )
        try await account.refresh()
        session.setTemporary(true)
        #expect(!session.offersBunker)
        #expect(await session.send(TurnFields(kind: .send, content: "Ephemeral")))

        session.newChat(local: true)
        #expect(!session.offersBunker)
        #expect(await session.send(TurnFields(kind: .send, content: "On device")))

        let turnRequests = await transport.requests.filter { $0.route == .turn }
        #expect(turnRequests.count == 2)
        for request in turnRequests {
            #expect(request.json["bunker"] == nil)
        }
    }

    @Test func reconnectReappliesBunkerFromCurrentAccountState() async throws {
        let (transport, account, session) = makeFixture(
            sessions: [["bunker": true, "bunkerManagedKeys": true]],
            turns: [
                Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry"),
                okTurnAnswer,
            ]
        )
        try await account.refresh()
        let first = await session.send(TurnFields(kind: .send, content: "Analyze CSV"))
        #expect(!first)

        let reconnected = await session.reconnect()
        #expect(reconnected)

        let turnRequests = await transport.requests.filter { $0.route == .turn }
        #expect(turnRequests.count == 2)
        #expect(turnRequests[0].json["bunker"] as? Bool == true)
        #expect(turnRequests[1].json["bunker"] as? Bool == true)
    }

    @Test func cloudSyncOffOmitsBunkerEvenWhenBothFeaturesAreEnabled() async throws {
        let (transport, account, session) = makeFixture(
            cloudSync: false,
            sessions: [["bunker": true, "bunkerManagedKeys": true]],
            turns: [okTurnAnswer]
        )
        try await account.refresh()
        #expect(!account.offersBunker)
        #expect(!session.offersBunker)

        let sent = await session.send(TurnFields(kind: .send, content: "Hello"))
        #expect(sent)

        let requests = await transport.requests
        let turnRequest = try #require(requests.first { $0.route == .turn })
        #expect(turnRequest.json["bunker"] == nil)
    }

    @Test func automaticLostBeforeAnswerRetryPreservesBunkerForSameNonce() async throws {
        let (transport, account, session) = makeFixture(
            sessions: [
                ["bunker": true, "bunkerManagedKeys": true],
                ["bunker": false, "bunkerManagedKeys": false],
            ],
            turns: [
                { _ in throw HarnessError(HarnessErrorBody.unreachable, urlErrorCode: .networkConnectionLost) },
                okTurnAnswer,
            ]
        )
        try await account.refresh()
        #expect(account.offersBunker)
        await transport.hold(route: .turn)
        let sending = Task { await session.send(TurnFields(kind: .send, content: "Run script")) }
        await transport.arrived()
        try await account.refresh()
        #expect(!account.offersBunker)
        await transport.release()

        #expect(await sending.value)
        let turnRequests = await transport.requests.filter { $0.route == .turn }
        #expect(turnRequests.count == 2)
        #expect(turnRequests[0].json["clientRequestId"] as? String == turnRequests[1].json["clientRequestId"] as? String)
        #expect(turnRequests[0].json["bunker"] as? Bool == true)
        #expect(turnRequests[1].json["bunker"] as? Bool == true)
    }

    @Test func reconnectPreservesOriginalBunkerForSameNonce() async throws {
        let (transport, account, session) = makeFixture(
            sessions: [
                ["bunker": true, "bunkerManagedKeys": true],
                ["bunker": false, "bunkerManagedKeys": false],
            ],
            turns: [
                Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry"),
                okTurnAnswer,
            ]
        )
        try await account.refresh()
        let first = await session.send(TurnFields(kind: .send, content: "Analyze CSV"))
        #expect(!first)

        try await account.refresh()
        #expect(!account.offersBunker)

        let reconnected = await session.reconnect()
        #expect(reconnected)

        let turnRequests = await transport.requests.filter { $0.route == .turn }
        #expect(turnRequests.count == 2)
        #expect(turnRequests[0].json["clientRequestId"] as? String == turnRequests[1].json["clientRequestId"] as? String)
        #expect(turnRequests[0].json["bunker"] as? Bool == true)
        #expect(turnRequests[1].json["bunker"] as? Bool == true)
    }
}
