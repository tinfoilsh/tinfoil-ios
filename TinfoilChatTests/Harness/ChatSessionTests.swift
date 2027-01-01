import Combine
import ClerkKit
import Foundation
import SwiftUI
import Testing
@testable import TinfoilChat

/// A control plane that issues one free key.
private struct FreeKeyControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

@MainActor
private struct Fixture {
    let transport: ScriptedTransport
    let account: HarnessAccount
    let session: ChatSession

    /// A signed-out caller, whose chats live in memory, or an account with
    /// cloud sync whose key is held.
    init(userId: String? = nil, workspace: String? = nil, answers: [ScriptedTransport.Answer], receipts: RunReceiptStore? = nil, settings: MemoryProfileStorage = MemoryProfileStorage(), keyBytes: @escaping @MainActor () throws -> Data? = { Data(repeating: 7, count: 32) }) {
        transport = ScriptedTransport(answers)
        let controlPlane: ControlPlaneTransport
        if let workspace {
            controlPlane = WorkspaceTokenControlPlane(organization: workspace)
        } else {
            controlPlane = FreeKeyControlPlane()
        }
        let credentials = HarnessCredentialProvider(
            identity: { _ in userId == nil ? nil : "jwt" },
            chatAccess: ChatAccessCache(controlPlane: controlPlane, workspace: workspace) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        let client = HarnessClient(credentials: credentials, transport: transport, workspace: workspace, languages: { ["en"] })
        account = HarnessAccount(
            userId: userId.map { ChatWorkspaceStore.scoped($0, workspace: workspace) },
            workspace: workspace,
            client: client,
            credentials: credentials,
            keyBytes: keyBytes,
            settings: settings,
            cloudSync: userId != nil
        )
        session = ChatSession(account: account, device: DeviceThreadStore(directory: nil), cache: ChatListCache(directory: nil), receipts: receipts)
    }
}

private let threadId = "0000000000001_00000000-0000-4000-8000-000000000001"

/// The session the harness opens for a signed-in account.
private let signedInSession: [String: Any] = [
    "protocol": ["version": 1, "minimum": 1], "user": ["id": "user-1", "anonymous": false], "rateLimit": ["kind": NSNull()],
    "models": [], "auto": ["default": "", "levels": []], "defaultModel": "gpt-oss-120b", "widgets": [], "profileDefaults": [:],
    "composer": ["attachments": [], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
    "presets": [], "features": [:],
]

private func summary(id: String = threadId, title: String = "Kept title", titleState: String = "generated", messageCount: Int = 1) -> [String: Any] {
    ["id": id, "title": title, "titleState": titleState, "createdAt": "2026-01-01T00:00:00Z", "updatedAt": NSNull(),
     "activityAt": "2026-01-01T00:00:00Z", "projectId": NSNull(), "model": "kimi-k3", "webSearchEnabled": false, "pinned": false,
     "contextUsage": NSNull(), "activeRun": NSNull(), "messageCount": messageCount]
}

private func record(id: String = threadId, messages: [[String: Any]]) -> [String: Any] {
    ["id": id, "title": "Kept title", "titleState": "generated", "createdAt": "2026-01-01T00:00:00Z", "model": "kimi-k3",
     "projectId": NSNull(), "presetId": NSNull(), "pinned": false, "webSearchEnabled": false, "messages": messages,
     "activeRun": NSNull(), "recordVersion": 1, "aLaterMember": "kept"]
}

/// A reply asking two questions, with the answers the chat saved of them.
/// Both take an answer the user writes.
private func questionsReply(answers: [String: [String]]? = nil, written: [String: String]? = nil) -> [String: Any] {
    var block: [String: Any] = [
        "id": "q", "type": "tool_call", "toolCallId": "q", "name": QuestionSet.widgetName, "complete": true,
        "arguments": #"{"questions":[{"id":"q1","prompt":"Capital of France?","selection":"single","freeText":true,"options":[{"id":"a","label":"Lyon"},{"id":"b","label":"Paris"}]},{"id":"q2","prompt":"Pick the primes","selection":"multiple","freeText":true,"options":[{"id":"x","label":"2"},{"id":"y","label":"3"}]}]}"#,
    ]
    if let answers { block["answers"] = answers }
    if let written { block["written"] = written }
    return ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "", "timeline": [block]]
}

/// The questions widget the replies ask their questions in, among those the
/// user types in.
private let questionsWidget = TypedAnswers.Widget(threadId: threadId, toolCallId: "q")

/// The session the harness opens for a caller who may research questions in
/// depth.
private let researchSession: [String: Any] = signedInSession.merging([
    "features": ["research": true],
]) { $1 }

/// A device chat's run whose reply researched its question, or only asked
/// what the research needs to know.
private func researchRun(_ runId: String, reply: String, researched: Bool) -> ScriptedTransport.Answer {
    { request in
        let threadId = request.json["threadId"] as! String
        var committed: [String: Any] = ["id": reply, "isInterrupted": false]
        if researched { committed["research"] = ["version": 1] }
        return try Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": runId, "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": reply, "role": "assistant", "delta": "Report."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": runId, "metadata": ["messages": [committed]]],
        ])(request)
    }
}

/// A reply that drew an artifact's card under a call id.
private func artifactReply(_ id: String, call: String) -> [String: Any] {
    ["id": id, "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "", "timeline": [[
        "id": call, "type": "tool_call", "toolCallId": call, "name": HarnessArtifacts.widgetName, "complete": true,
        "arguments": ##"{"title":"Plan","source":{"type":"markdown","markdown":"# Plan"}}"##, "result": ["artifactId": "art-\(id)"],
    ]]]
}

/// A version of an artifact, drawn by a reply of a chat.
private func artifactVersion(_ artifactId: String, in chat: String, message: String) -> [String: Any] {
    ["artifactId": artifactId, "threadId": chat, "threadTitle": "Plans", "projectId": NSNull(), "messageId": message, "toolCallId": "call-9",
     "title": "Plan v2", "sourceType": "markdown", "createdAt": "2026-01-02T00:00:00Z"]
}

/// A stored chat as the harness opens it, holding its first question.
private let firstQuestionWindow: [String: Any] = summary().merging([
    "revision": "rev-1", "presetId": NSNull(), "flagged": false,
    "messages": [["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"]],
    "hasOlder": false,
]) { $1 }

/// A run that answers "Second answer." and returns the device chat whole.
private func deviceRun(id: String, question: String, questionId: String) -> [[String: Any]] {
    let reply = "msg_5"
    let messages: [[String: Any]] = [
        ["id": questionId, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": question, "attachments": []],
        ["id": reply, "role": "assistant", "createdAt": "2026-01-01T00:00:00Z", "content": "Second answer.", "model": "kimi-k3",
         "modelDisplayName": "Kimi K3", "timeline": [["id": "\(reply)_content_0", "type": "content", "content": "Second answer."]]],
    ]
    return [
        ["type": "RUN_STARTED", "timestamp": "2026-01-01T00:00:00Z", "threadId": id, "runId": "run_2", "instance": "i"],
        ["type": "MESSAGES_SNAPSHOT", "timestamp": "2026-01-01T00:00:01Z", "messages": [messages[0]], "hasOlder": false],
        ["type": "STATE_SNAPSHOT", "timestamp": "2026-01-01T00:00:02Z", "snapshot": ["thread": summary(id: id), "queue": [], "rateLimit": ["kind": NSNull()]]],
        ["type": "TEXT_MESSAGE_CHUNK", "timestamp": "2026-01-01T00:00:03Z", "messageId": reply, "role": "assistant", "delta": "Second answer."],
        ["type": "RUN_FINISHED", "timestamp": "2026-01-01T00:00:05Z", "threadId": id, "runId": "run_2", "metadata": [
            "messages": [["id": reply, "model": "kimi-k3", "modelDisplayName": "Kimi K3", "usage": ["promptTokens": 1, "completionTokens": 2], "isError": false, "isInterrupted": false]],
            "thread": record(id: id, messages: messages),
        ]],
    ]
}

/// The start of a device chat's run, through part of its reply, whose
/// question is the turn's message.
private func cutOffRun(_ request: HarnessRequest) -> [[String: Any]] {
    let turn = request.json
    return [
        ["type": "RUN_STARTED", "timestamp": "2026-01-01T00:00:00Z", "threadId": turn["threadId"] as! String, "runId": "run_2", "instance": "i"],
        ["type": "MESSAGES_SNAPSHOT", "timestamp": "2026-01-01T00:00:01Z", "hasOlder": false, "messages": [
            ["id": turn["clientRequestId"] as! String, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "hello"],
        ]],
        ["type": "TEXT_MESSAGE_CHUNK", "timestamp": "2026-01-01T00:00:02Z", "messageId": "msg_5", "role": "assistant", "delta": "Half"],
    ]
}

/// The harness's answer to renaming a device chat: the chat it was sent,
/// under the title the user set.
private func renamed(_ title: String) -> ScriptedTransport.Answer {
    { request in
        var thread = request.json["thread"] as? [String: Any] ?? [:]
        thread["title"] = title
        thread["titleState"] = "manual"
        return try Answers.json(["thread": thread])(request)
    }
}

/// A run's stream that sends `head`, then `tail` once `release` yields.
private func heldRun(_ head: [[String: Any]], then tail: [[String: Any]], until release: AsyncStream<Void>) -> ScriptedTransport.Answer {
    func text(_ frames: [[String: Any]], from first: Int) -> Data {
        var text = ""
        for (offset, frame) in frames.enumerated() {
            let data = try! JSONSerialization.data(withJSONObject: frame)
            text += "id: \(first + offset)\ndata: \(String(decoding: data, as: UTF8.self))\n\n"
        }
        return Data(text.utf8)
    }
    let start = text(head, from: 0)
    let end = text(tail, from: head.count)
    return { _ in
        HarnessResponse(status: 200, headers: ["content-type": "text/event-stream"], sealed: true, body: AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(start)
                for await _ in release { break }
                continuation.yield(end)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        })
    }
}

/// A run that answers a device chat's turn: it adds the turn's message and a
/// reply to the chat as the turn sent it, and returns that chat.
private func answeringRun(_ request: HarnessRequest) throws -> HarnessResponse {
    let turn = request.json
    let id = turn["threadId"] as! String
    let sent = (turn["thread"] as? [String: Any])?["messages"] as? [[String: Any]] ?? []
    let question: [String: Any] = ["id": turn["clientRequestId"] as! String, "role": "user", "createdAt": "2026-01-01T00:01:00Z", "content": turn["content"] as? String ?? ""]
    let reply: [String: Any] = ["id": "msg_9", "role": "assistant", "createdAt": "2026-01-01T00:01:01Z", "content": "Third answer.",
                                "timeline": [["id": "msg_9_content_0", "type": "content", "content": "Third answer."]]]
    return try Answers.events([
        ["type": "RUN_STARTED", "threadId": id, "runId": "run_9", "instance": "i"],
        ["type": "MESSAGES_SNAPSHOT", "messages": sent + [question], "hasOlder": false],
        ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_9", "role": "assistant", "delta": "Third answer."],
        ["type": "RUN_FINISHED", "threadId": id, "runId": "run_9", "metadata": [
            "messages": [["id": "msg_9", "isInterrupted": false]],
            "thread": record(id: id, messages: sent + [question, reply]),
        ]],
    ])(request)
}

@Suite("Chat session")
@MainActor
struct ChatSessionTests {
    @Test func settingsReadsUsageFromTheSignedInWorkspaceOnly() {
        let workspace = ChatWorkspace(orgId: "org_team", name: "Team", slug: nil, active: true)
        let auth = AuthManager()
        auth.localUserData = ["id": "user-1"]
        auth.isAuthenticated = true
        auth.hasActiveSubscription = false
        let personal = Fixture(userId: "user-1", answers: [])
        let team = Fixture(userId: "user-1", workspace: workspace.orgId, answers: [])
        let model = ChatViewModel(session: personal.session)
        model.authManager = auth
        #expect(model.usageAccount === personal.account)
        model.workspace = workspace
        #expect(model.usageAccount == nil)
        model.session = team.session
        #expect(model.usageAccount === team.account)
        auth.isAuthenticated = false
        #expect(model.usageAccount == nil)
    }

    private func voiceFixture(
        organization: Bool,
        opening: Bool = false,
        recorder: AudioRecordingService? = nil,
        features: [String: Bool] = ["voice": true, "voiceStored": true, "transcription": true]
    ) async throws -> (Fixture, ChatViewModel, AuthManager) {
        let accountID = UUID().uuidString
        let workspace = organization ? ChatWorkspace(orgId: "org_team", name: "Team", slug: nil, active: true) : nil
        var user: [String: Any] = ["id": accountID, "anonymous": false]
        user["org"] = workspace?.orgId
        let opened = signedInSession.merging([
            "user": user,
            "features": features,
            "voiceCatalog": [
                "model": "gpt-oss-120b", "defaultVoice": "lake", "defaultSpeed": 1.2,
                "minSpeed": 0.8, "maxSpeed": 1.6, "speedStep": 0.05,
                "voices": [["id": "lake", "language": "English", "name": "Lake"],
                           ["id": "sun", "language": "French", "name": "Soleil"]]
            ] as [String: Any]
        ]) { $1 }
        let fixture = Fixture(userId: accountID, workspace: workspace?.orgId, answers: [Answers.json(opened), Answers.json([:])])
        if !opening { try await fixture.account.refresh() }
        let viewModel = ChatViewModel(session: fixture.session, audioRecorder: recorder)
        viewModel.workspace = workspace
        let auth = AuthManager()
        auth.localUserData = ["id": accountID]
        auth.isAuthenticated = true
        auth.hasActiveSubscription = !organization
        auth.safeguards.setUsesExamples(true)
        viewModel.authManager = auth
        if !opening {
            await auth.safeguards.refresh()
            for await ready in viewModel.$safeguardsHaveLoaded.values where ready { break }
        }
        return (fixture, viewModel, auth)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func voiceWaitsForTheOpenChatWithoutAnotherTap(organization: Bool) async throws {
        let (fixture, model, auth) = try await voiceFixture(organization: organization, opening: true)
        #expect(model.canRequestVoice && model.canUseAudioInput)
        #expect(!model.canSendInCurrentContext)
        model.requestVoice()
        #expect(model.voiceStatus == .connecting)
        #expect(!model.canUseAudioInput && !model.canRequestVoice)
        _ = try await fixture.account.loadedSession()
        #expect(model.voiceStatus == .connecting)
        #expect(!model.canStartVoice)
        await fixture.account.refreshProfile()
        #expect(model.voiceSetup == nil)
        #expect(fixture.session.voice == nil)
        await auth.safeguards.refresh()
        for await setup in model.$voiceSetup.values where setup != nil { break }
        #expect(model.voiceSetup?.choice.voice == "lake")
        #expect(model.voiceStatus == nil)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .profileGet])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func anEarlyVoiceRequestDoesNotSurviveStopOrChangingChats(changeChat: Bool) async throws {
        let (fixture, model, auth) = try await voiceFixture(organization: false, opening: true)
        model.requestVoice()
        #expect(model.voiceStatus == .connecting)
        if changeChat { fixture.session.newChat() } else { model.stopVoice() }
        await auth.safeguards.refresh()
        try await fixture.account.refresh()
        let maximumYields = 1_000
        for _ in 0..<maximumYields {
            if model.voiceStatus == nil { break }
            await Task.yield()
        }
        #expect(model.voiceStatus == nil)
        #expect(model.voiceSetup == nil)
        #expect(fixture.session.voice == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func earlyAudioRespectsTheAccountAndTheServicesFeatureFlags() async throws {
        let (fixture, model, auth) = try await voiceFixture(organization: false, opening: true, features: [:])
        auth.hasActiveSubscription = false
        #expect(!model.canUseAudioInput && !model.offersVoice)
        auth.hasActiveSubscription = true
        model.requestVoice()
        #expect(model.voiceStatus == .connecting)
        await auth.safeguards.refresh()
        try await fixture.account.refresh()
        for await error in model.$actionFailure.values where error != nil { break }
        #expect(model.voiceStatus == nil && model.voiceSetup == nil)
        #expect(!model.canUseAudioInput && !model.offersVoice)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .profileGet])
    }

    private final class Recorder: AudioRecordingService {
        var seconds: TimeInterval?
        private var finish: (() -> Void)?
        override var hasPermission: Bool { true }

        override func startRecording(segmentSeconds: TimeInterval, handOver: @escaping HandOver) throws {
            seconds = segmentSeconds
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data("dictated audio".utf8).write(to: file)
            finish = { handOver(file, 0) }
        }

        override func stopRecording() {
            finish?()
            finish = nil
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func dictationCanFinishBeforeTheChatConnects(transcription: Bool) async throws {
        let recorder = Recorder()
        let (fixture, model, auth) = try await voiceFixture(
            organization: false, opening: true, recorder: recorder, features: ["transcription": transcription]
        )
        model.openDictation(for: fixture.account, store: nil)
        await model.startAudioRecording()
        #expect(model.isRecording && !model.canRequestVoice)
        #expect(recorder.seconds == TimeInterval(Constants.Audio.Dictation.initialSegmentSeconds))
        model.enterBackground()
        #expect(!model.isRecording && model.isTranscribing)
        #expect(!model.showRateLimitPaywall)
        await fixture.transport.push(Answers.json(["text": "Hello."]))
        try await fixture.account.refresh()
        await auth.safeguards.refresh()
        if !transcription {
            for await failed in model.$dictationFailed.values where failed > 0 { break }
            #expect(await fixture.transport.requests.map(\.route) == [.session, .profileGet])
            #expect(model.takeDictatedText().isEmpty)
            return
        }
        for await ids in model.$dictationReadyChatIds.values where !ids.isEmpty { break }
        #expect(model.takeDictatedText() == ["Hello."])
        let requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.session, .profileGet, .transcriptions])
        #expect(requests.last?.body.range(of: Data("dictated audio".utf8)) != nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aFlagStopsDictationBeforeUploadOrBeforeItsResultReturns(duringUpload: Bool) async throws {
        let (fixture, model, auth) = try await voiceFixture(organization: false, opening: true, recorder: Recorder())
        model.openDictation(for: fixture.account, store: nil)
        await model.startAudioRecording()
        model.stopAudioRecording()
        try #require(model.isTranscribing)
        let chatId = try #require(model.currentChat?.id)
        try await fixture.account.refresh()
        await fixture.transport.push(Answers.json(["text": "Withheld."]))
        if duringUpload {
            await fixture.transport.hold()
            await auth.safeguards.refresh()
            await fixture.transport.arrived()
        }
        auth.safeguards.toggleSimulatedFlag(chatId)
        if duringUpload { await fixture.transport.release() }
        else { await auth.safeguards.refresh() }
        for await transcribing in model.$isTranscribing.values where !transcribing { break }
        #expect(await fixture.transport.requests.filter { $0.route == .transcriptions }.count == (duringUpload ? 1 : 0))
        #expect(model.dictation.state == Dictation.State())
        #expect(model.takeDictatedText().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func refreshingSafeguardsDuringDictationKeepsTheTranscriptWithoutUploadingAgain() async throws {
        let (fixture, model, auth) = try await voiceFixture(organization: false, recorder: Recorder())
        model.openDictation(for: fixture.account, store: nil)
        await fixture.transport.push(Answers.json(["text": "One recording."]))
        await fixture.transport.hold()
        await model.startAudioRecording()
        model.stopAudioRecording()
        await fixture.transport.arrived()
        auth.safeguards.setSessionId(UUID().uuidString)
        await fixture.transport.release()
        for await ready in model.$safeguardsHaveLoaded.values where !ready { break }
        await auth.safeguards.refresh()
        for await transcribing in model.$isTranscribing.values where !transcribing { break }
        #expect(model.takeDictatedText() == ["One recording."])
        #expect(await fixture.transport.requests.filter { $0.route == .transcriptions }.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBlockedChatDoesNotHoldUpAnotherChatsDictation() async throws {
        let (fixture, model, auth) = try await voiceFixture(organization: false)
        model.openDictation(for: fixture.account, store: nil)
        let openId = try #require(model.currentChat?.id)
        auth.safeguards.toggleSimulatedFlag(openId)
        fixture.account.invalidateKey()
        #expect(model.sendBlock == .loading)
        await fixture.transport.push(Answers.json(["text": "For the other chat."]))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("dictation".utf8).write(to: file)
        model.dictation.recorded(file, chatId: threadId, dictationId: UUID().uuidString, index: 0, startedAt: Date(), persist: false)
        for await transcribing in model.$isTranscribing.values where !transcribing { break }
        #expect(model.takeDictatedText().isEmpty)
        #expect(model.dictation.take(chatId: threadId) == ["For the other chat."])
    }

    @Test(.timeLimit(.minutes(1)))
    func aVoiceFailureInABlankChatShowsTheReason() async throws {
        let (fixture, model, auth) = try await voiceFixture(organization: false, opening: true, recorder: Recorder())
        let userId = try #require(auth.localUserId)
        let key = "\(Constants.Voice.onboardingKey).\(userId)"
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        await fixture.transport.push(Answers.refusal(503, code: "VOICE_UNAVAILABLE", action: "retry"))
        model.requestVoice()
        #expect(model.voiceStatus == .connecting)
        await auth.safeguards.refresh()
        try await fixture.account.refresh()
        for await failure in model.$actionFailure.values where failure != nil { break }
        #expect(model.actionFailure?.message == "refused")
        #expect(model.voiceStatus == nil)
        #expect(model.messages.isEmpty)
        #expect(await fixture.transport.requests.last?.route == .voiceSession)
    }

    @Test(arguments: [true, false])
    func aVoiceConversationAsksWhoSpeaksOnlyWhereTheChatServiceKeepsIt(offered: Bool) async throws {
        var features = ["voice": true, "voiceStored": true]
        if offered { features["voiceSpeakers"] = true }
        let (fixture, _, _) = try await voiceFixture(organization: false, features: features)
        #expect(fixture.session.offersVoice)
        #expect(fixture.session.tellsVoiceSpeakers == offered)
    }

    @Test func voiceControlsFitTheNarrowComposer() async throws {
        let (_, viewModel, auth) = try await voiceFixture(organization: false)
        #expect(viewModel.canStartVoice && viewModel.canUseAudioInput)
        let composer = MessageInputView(messageText: .constant(""), viewModel: viewModel).environmentObject(auth)
        let host = UIHostingController(rootView: composer)
        let phone = CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
        #expect(host.sizeThatFits(in: phone).width <= phone.width)
        let controls = UIHostingController(rootView: VoiceCallControls(status: .speaking, viewModel: viewModel))
        #expect(controls.sizeThatFits(in: phone).width <= phone.width)
    }

    private func window(showing host: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        return window
    }

    @Test func slidingTheSidebarLeavesTheTranscriptAndUnchangedRowsAlone() throws {
        final class ReadCountingModel: ChatViewModel {
            var rowReads: [String] = []
            var transcriptReads = 0

            override func isChatStreaming(_ chatId: String) -> Bool {
                rowReads.append(chatId)
                return super.isChatStreaming(chatId)
            }

            override var messages: [Message] {
                transcriptReads += 1
                return super.messages
            }
        }

        let session = Fixture(answers: []).session
        for index in 0..<ChatList.pageSize {
            session.list.deviceEdits.add(try ThreadSummary(jsonObject: summary(id: String(index))))
        }
        let model = ReadCountingModel(session: session)
        let auth = AuthManager()
        auth.isAuthenticated = false
        model.authManager = auth
        let sidebar = SidebarState()
        let layout = SidebarLayout(sidebar: sidebar, overlaysChat: true, verticalFold: nil)
        sidebar.setOpen(true)
        let panel = ChatSidebar(
            onClose: sidebar.close, onSectionSelected: { _ in },
            navigationRequest: .constant(nil), isSearchShown: .constant(false),
            overlaysChat: true, viewModel: model, changes: model.sidebarChanges, authManager: auth,
            onSubscribe: {}, onRequestSignIn: {}
        )
        let panes = layout.panes(
            chat: ChatListView(isDarkMode: false, isLoading: false, viewModel: model, messageText: .constant("")),
            panel: panel.equatable(), changes: model.sidebarChanges, dismissKeyboard: {}
        )
        .environmentObject(auth)
        .environmentObject(model)
        .environment(Clerk.shared)
        let host = UIHostingController(rootView: panes)
        let window = try window(showing: host)
        defer { window.isHidden = true }
        func render() {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
        window.layoutIfNeeded()
        render()
        let rows = model.rowReads
        let transcriptReads = model.transcriptReads
        try #require(transcriptReads > 0)
        try #require(!rows.isEmpty)
        #expect(Set(rows).count < session.list.deviceListed.count)
        sidebar.close()
        render()
        #expect(!model.sidebarChanges.isShown)
        let travel = layout.sidebarTravel(leadingInset: 0)
        sidebar.beginDrag(travel: travel)
        sidebar.moveDrag(translation: travel / 2)
        render()
        #expect(model.sidebarChanges.isShown)
        sidebar.endDrag(translation: travel, velocity: 0)
        render()
        #expect(sidebar.isOpen)
        #expect(model.rowReads == rows)
        #expect(model.transcriptReads == transcriptReads)

        sidebar.close()
        render()
        let newChat = try ThreadSummary(jsonObject: summary(id: "newest"))
        session.list.deviceEdits.add(newChat)
        model.sidebarChanges.changed()
        render()
        #expect(model.rowReads == rows)
        sidebar.setOpen(true)
        render()
        #expect(model.rowReads.contains(newChat.id))
    }

    @Test func voiceReplacesTheEditorAndReturnsItsDraftWhenCanceled() async throws {
        let (_, model, auth) = try await voiceFixture(organization: false, opening: true)
        let original = "Keep this draft"
        var draft = original
        let composer = MessageInputView(messageText: Binding(get: { draft }, set: { draft = $0 }), viewModel: model)
            .environmentObject(auth)
            .transaction { $0.disablesAnimations = true }
        let host = UIHostingController(rootView: composer)
        let window = try window(showing: host)
        defer { window.isHidden = true }
        func editor() -> UITextView? {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            return ChatFontTests.textView(in: host.view)
        }
        try #require(editor()?.text == original)
        model.requestVoice()
        try #require(model.voiceStatus == .connecting)
        #expect(editor() == nil)
        model.stopVoice()
        #expect(editor()?.text == original)
        #expect(draft == original)
    }

    @Test(.timeLimit(.minutes(1)))
    func voiceFollowsAGrowingReplyUntilTheReaderScrollsAway() async throws {
        let (_, model, auth) = try await voiceFixture(organization: false, opening: true)
        model.requestVoice()
        defer { model.stopVoice() }
        try #require(model.voiceStatus == .connecting)
        var earlier: [Message] = []
        var question = Message(role: .user, content: "Where should we walk?")
        var reply = Message(role: .assistant, content: "Start at the waterfront.")
        let bottom = UUID()
        let user = UUID()
        func transcript() -> some View {
            MessageTableView(
                messages: earlier + [question, reply], isDarkMode: false, isLoading: false, viewModel: model,
                isAtBottom: .constant(true), scrollTrigger: bottom, scrollToUserTrigger: user,
                tableOpacity: .constant(1), keyboardHeight: 0
            )
            .frame(width: 320, height: 360)
            .environmentObject(auth)
        }
        let host = UIHostingController(rootView: transcript())
        let window = try window(showing: host)
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        func findTable(_ view: UIView) -> MessageListTableView? {
            if let table = view as? MessageListTableView { return table }
            return view.subviews.compactMap(findTable).first
        }
        let table = try #require(findTable(host.view))
        #expect(table.clipsToBounds)
        let (frames, next) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let updates = UIUpdateLink(view: table) { _, _ in next.yield() }
        updates.requiresContinuousUpdates = true
        updates.isEnabled = true
        defer { updates.isEnabled = false }
        let maximumFrames = 90
        let passage = String(repeating: " Follow the path along the water until you reach the bridge.", count: 15)
        func extendReply() async throws {
            let target = table.contentSize.height + table.bounds.height
            reply.content += passage
            reply.segments = [.thinking(content: "Planning the route", isThinking: false, duration: 2), .text(reply.content)]
            host.rootView = transcript()
            for await _ in frames.prefix(maximumFrames) where table.contentSize.height >= target { break }
            try #require(table.contentSize.height >= target)
        }
        func atEnd() -> Bool {
            abs(table.bounds.maxY - table.adjustedContentInset.bottom - table.contentSize.height) < 1
        }
        try await extendReply()
        try await extendReply()
        #expect(atEnd())
        table.contentOffset.y = 0
        try await extendReply()
        #expect(table.contentOffset.y == 0)
        table.scrollToRow(at: IndexPath(row: 1, section: 0), at: .bottom, animated: false)
        try await extendReply()
        #expect(atEnd())

        // Insert more turns while the last row is still resizing. Each
        // reply must stay visible as older rows leave the screen.
        let additionalTurns = 10
        for turn in 1...additionalTurns {
            earlier += [question, reply]
            question = Message(role: .user, content: "What is stop \(turn)?")
            reply = Message(role: .assistant, content: "At the bridge.")
            host.rootView = transcript()
            let index = IndexPath(row: earlier.count + 1, section: 0)
            for await _ in frames.prefix(maximumFrames) where table.indexPathsForVisibleRows?.contains(index) == true { break }
            let cell = try #require(table.cellForRow(at: index))
            try await extendReply()
            try #require(atEnd())
            let visibleHeight = try #require(cell.layer.presentation()?.bounds.height)
            #expect(abs(visibleHeight - cell.bounds.height) < 1)
        }

        model.stopVoice()
        try await extendReply()
        #expect(!atEnd())
        #expect(!table.clipsToBounds)
    }

    @Test(arguments: [false, true])
    func pullingTheWelcomeScreenUsesTheSameVoiceSetupAsTheButton(organization: Bool) async throws {
        let (fixture, viewModel, auth) = try await voiceFixture(organization: organization)
        func list(_ messages: [Message]) -> MessageTableView {
            MessageTableView(
                messages: messages, isDarkMode: false, isLoading: false, viewModel: viewModel,
                isAtBottom: .constant(true), scrollTrigger: UUID(), scrollToUserTrigger: UUID(),
                tableOpacity: .constant(1), keyboardHeight: 0
            )
        }
        let table = UITableView()
        let coordinator = MessageTableView.Coordinator(list([]))
        coordinator.tableView = table
        #expect(table.refreshControl == nil)
        #expect(coordinator.tableView(table, numberOfRowsInSection: 0) == 0)

        let fullPull = Constants.EmptyChatGestures.voicePullDeadZone + Constants.EmptyChatGestures.voicePullActivationDistance
        #expect(!EmptyChatStageView.triggerVoicePullOnRelease(translationY: fullPull - 8, messages: [], isLoading: false, viewModel: viewModel))
        #expect(viewModel.voiceSetup == nil)

        #expect(EmptyChatStageView.triggerVoicePullOnRelease(translationY: fullPull, messages: [], isLoading: false, viewModel: viewModel))
        let setup = try #require(viewModel.voiceSetup)
        #expect(setup.choice.voice == "lake")
        #expect(fixture.session.voice == nil)
        viewModel.voiceSetup = nil
        viewModel.requestVoice()
        #expect(viewModel.voiceSetup?.choice == setup.choice)
        viewModel.voiceSetup = nil

        let withMessages = [Message(role: .user, content: "Earlier question")]
        coordinator.parent = list(withMessages)
        #expect(coordinator.tableView(table, numberOfRowsInSection: 0) == 1)
        #expect(!EmptyChatStageView.triggerVoicePullOnRelease(translationY: fullPull, messages: withMessages, isLoading: false, viewModel: viewModel))
        #expect(viewModel.voiceSetup == nil)
        fixture.session.newChat()
        viewModel.beginVoice(setup, choice: setup.choice)
        #expect(fixture.session.voice == nil)
        auth.completeVoiceOnboarding()
        #expect(!auth.hasCompletedVoiceOnboarding)
        #expect(viewModel.canStartVoice)
        auth.localUserData = ["id": "another-user"]
        #expect(!viewModel.canStartVoice)
        #expect(await fixture.transport.requests.allSatisfy { $0.route != .voiceSession })
    }

    @Test(arguments: [false, true])
    func finishingSignInKeepsTheCallOpeningInTheBlankChat(differentStorage: Bool) async throws {
        let (fixture, viewModel, _) = try await voiceFixture(organization: false)
        viewModel.restoreStorageTab()
        let local = (viewModel.activeStorageTab == .local) != differentStorage
        viewModel.activeStorageTab = local ? .local : .cloud
        fixture.session.newChat(local: local)
        let catalog = try #require(viewModel.voiceCatalog)
        let choice = try #require(VoiceChoice(catalog: catalog))
        fixture.session.startVoice(choice: choice, options: TurnOptions(), recorder: .shared) { _ in Issue.record("Unexpected permission request") }
        defer { viewModel.stopVoice() }
        let call = try #require(fixture.session.voice)
        #expect(call.status == .connecting)
        viewModel.restoreChatAfterSignIn()
        #expect(fixture.session.voice === call)
        #expect(fixture.session.open.local == local)
        #expect(viewModel.activeStorageTab == (local ? .local : .cloud))
    }

    @Test func spokenVoiceChangesStayInTheCallWhenEditingSpeed() async throws {
        let (fixture, viewModel, _) = try await voiceFixture(organization: false)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = try #require(viewModel.voiceCatalog)
        var choice = try #require(VoiceChoice(catalog: catalog))
        choice.save(to: defaults)
        fixture.session.startVoice(choice: choice, options: TurnOptions(), recorder: .shared) { _ in Issue.record("Unexpected permission request") }
        defer { viewModel.stopVoice() }
        let call = try #require(fixture.session.voice)
        call.receive(.choice, ["model": catalog.model, "voice": "sun", "speed": 1.4])
        choice.voice = "sun"
        choice.speed = 1.4
        #expect(viewModel.currentVoice(in: catalog, defaults: defaults) == choice)
        choice.speed = 1.5
        viewModel.chooseVoice(choice, in: catalog, defaults: defaults)
        #expect(viewModel.currentVoice(in: catalog, defaults: defaults) == choice)
        viewModel.stopVoice()
        choice.voice = "lake"
        #expect(viewModel.currentVoice(in: catalog, defaults: defaults) == choice)
    }

    /// How the key reads once it is retired, for a session that had read its
    /// settings with it.
    enum RetiredKeyRead: CaseIterable {
        /// No key is held.
        case gone
        /// None is held either, and the last read of the settings failed
        /// because the locked device could not read the key.
        case goneAfterUnreadable
        /// The user is entering the old key again, which is staged until the
        /// registry refuses it.
        case enteredAgain
    }

    /// A start fresh on another device deleted what the retired key opened,
    /// which this device still caches. Its own chats are not the cloud's.
    @Test(arguments: [true, false], RetiredKeyRead.allCases)
    func aRetiredKeysCloudDataIsClearedAndChatsOnThisDeviceStay(localChatOpen: Bool, read: RetiredKeyRead) async throws {
        let localId = "0000000000002_00000000-0000-4000-8000-000000000002"
        let messages = [["role": "user", "id": "first", "createdAt": "2026-01-01T00:00:00Z", "content": "Earlier"]]
        let settings = MemoryProfileStorage()
        var key: Data? = Data(repeating: 7, count: 32)
        var keyReadable = true
        let fixture = Fixture(
            userId: "user-1", answers: [Answers.json(signedInSession), Answers.json(["nickname": "Ada"])], settings: settings, keyBytes: {
                guard keyReadable else { throw KeychainError.unavailable }
                return key
            }
        )
        let session = fixture.session
        try await fixture.account.refresh()
        #expect(settings.cloudCache["user-1"]?["nickname"] as? String == "Ada")
        await fixture.transport.push(Answers.json(["threads": [summary()], "nextCursor": NSNull()]))
        try await session.list.refresh()
        #expect(session.list.cloudListed.map(\.id) == [threadId])
        _ = try await session.device.add(try #require(StoredThread(json: record(id: localId, messages: messages))), originals: [:])
        session.list.reloadDevice()
        for await listed in session.list.$deviceListed.values where !listed.isEmpty { break }
        if !localChatOpen {
            let window = summary().merging(["messages": messages, "hasOlder": false, "revision": "one", "flagged": false]) { $1 }
            await fixture.transport.push(Answers.json(window))
        }
        #expect(try await session.openChat(localChatOpen ? localId : threadId, local: localChatOpen) == .opened)
        let viewModel = ChatViewModel(session: session)
        viewModel.projects = [Project(Components.Schemas.Project(id: "p1", name: "Taxes", description: "", systemInstructions: ""))]

        switch read {
        case .gone:
            key = nil
        case .goneAfterUnreadable:
            keyReadable = false
            #expect(await !fixture.account.refreshProfile())
            keyReadable = true
            key = nil
        case .enteredAgain:
            await fixture.transport.push(Answers.refusal(409, code: HarnessErrorCode.keyMismatch, action: "unlock"))
        }
        await viewModel.clearRetiredKeyData()

        #expect(settings.cloudCache["user-1"] == nil)
        #expect(fixture.account.profile["nickname"] == nil)
        #expect(session.list.cloudListed.isEmpty)
        #expect(viewModel.projects.isEmpty)
        #expect(viewModel.clearedCloudDataCount == 1)
        #expect(session.open.id == (localChatOpen ? localId : nil))
        #expect(session.list.deviceListed.map(\.id) == [localId])
        #expect(try await session.device.get(localId)?.messages.count == 1)
    }

    /// With cloud sync off nothing shown was read with the key, so the
    /// settings and chats of this device stay as they are.
    @Test func aRetirementWithCloudSyncOffLeavesThisDevicesDataShown() async throws {
        let settings = MemoryProfileStorage()
        var key: Data? = Data(repeating: 7, count: 32)
        let fixture = Fixture(
            userId: "user-1", answers: [Answers.json(signedInSession), Answers.json(["nickname": "Ada"])], settings: settings, keyBytes: { key }
        )
        let session = fixture.session
        try await fixture.account.refresh()
        await fixture.account.storageModeChanged(cloudSync: false)
        let messages = [["role": "user", "id": "first", "createdAt": "2026-01-01T00:00:00Z", "content": "Earlier"]]
        _ = try await session.device.add(try #require(StoredThread(json: record(messages: messages))), originals: [:])
        #expect(try await session.openChat(threadId, local: true) == .opened)

        key = nil
        await ChatViewModel(session: session).clearRetiredKeyData()

        #expect(fixture.account.profileReady)
        #expect(fixture.account.profile["nickname"] as? String == "Ada")
        #expect(session.open.id == threadId)
    }

    /// Two sheets presented at once drop one of them, so the key is asked
    /// for only while nothing else is shown.
    @Test func theNewKeyIsAskedForOnlyWhileNothingElseIsPresented() throws {
        let viewModel = ChatViewModel(session: Fixture(userId: "user-1", answers: []).session)
        #expect(!viewModel.askForNewKeyAfterReset(isPresenting: false))
        viewModel.setAppPresentationReady(true)

        #expect(!viewModel.askForNewKeyAfterReset(isPresenting: true))
        viewModel.showWorkspaceChoice = true
        #expect(!viewModel.askForNewKeyAfterReset(isPresenting: false))
        #expect(!viewModel.showCloudSyncOnboarding)
        viewModel.showWorkspaceChoice = false

        #expect(viewModel.askForNewKeyAfterReset(isPresenting: false))
        #expect(viewModel.showCloudSyncOnboarding)
        #expect(viewModel.cloudSyncOnboardingMode == .recovery)
        // The sheet shown for it is itself presented.
        #expect(viewModel.askForNewKeyAfterReset(isPresenting: true))
    }

    @Test func stopAndKeyLossCancelPendingVoiceBeforeCapture() async throws {
        let (fixture, viewModel, _) = try await voiceFixture(organization: false)
        let catalog = try #require(viewModel.voiceCatalog)
        let choice = try #require(VoiceChoice(catalog: catalog))
        fixture.session.startVoice(choice: choice, options: TurnOptions(), recorder: .shared) { _ in Issue.record("A canceled call reported a permission failure") }
        #expect(fixture.session.voice?.status == .connecting)
        viewModel.enterBackground()
        #expect(fixture.session.voice == nil)
        fixture.session.startVoice(choice: choice, options: TurnOptions(), recorder: .shared) { _ in Issue.record("A locked chat requested the microphone") }
        #expect(fixture.session.voice?.status == .connecting)
        fixture.account.invalidateKey()
        #expect(fixture.session.voice == nil)
        #expect(!viewModel.canRequestVoice && !viewModel.canRecordInCurrentChat)
        #expect(await fixture.transport.requests.allSatisfy { $0.route != .voiceSession })
    }

    @Test func aStoredVoiceCallFollowsRepliesWithoutReopeningTheLockedKeychain() async throws {
        let sessionData = signedInSession.merging(["features": ["voice": true, "voiceStored": true]]) { $1 }
        var locked = false
        let key = Data(repeating: 7, count: 32)
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(sessionData), Answers.json([:])], keyBytes: {
            if locked { throw KeychainError.unavailable }
            return key
        })
        try await fixture.account.refresh()
        await fixture.transport.push { request in
            try Answers.json([
                "threadId": request.json["threadId"] as! String, "ticket": "voice-ticket",
                "sessionId": "session", "instance": "instance-1", "expiresAt": "2027-01-01T00:00:00Z"
            ])(request)
        }
        let voice = try await fixture.session.openVoiceSession(options: TurnOptions())
        await fixture.transport.push(Answers.json(["runId": "run_1"]))
        // Simulate the follow stream dropping once while locked, then succeeding on rejoin.
        await fixture.transport.push { _ in throw HarnessError(HarnessErrorBody.unreachable, urlErrorCode: .networkConnectionLost) }
        await fixture.transport.push(researchRun("run_1", reply: "answer", researched: false))
        await fixture.transport.push(Answers.refusal(410, code: "VOICE_SESSION_ENDED", action: "stop"))
        await fixture.transport.hold()
        let following = Task { try await fixture.session.followVoice(voice) }
        await fixture.transport.arrived()
        locked = true
        await fixture.transport.release()
        try await following.value
        let follows = await fixture.transport.requests.filter { $0.route == .follow }
        #expect(follows.count == 2)
        for request in follows {
            #expect(request.json["key"] as? String == key.base64EncodedString())
            #expect(request.json["runId"] as? String == "run_1")
        }
        #expect(throws: KeychainError.unavailable) { try fixture.account.key() }
    }

    @Test(arguments: [true, false])
    func voiceContinuesAnExistingChatOnItsOwnStore(local: Bool) async throws {
        let opened = signedInSession.merging(["features": ["voice": true, "voiceStored": true]]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(opened), Answers.json([:])])
        try await fixture.account.refresh()
        let messages = [["role": "user", "id": "first", "createdAt": "2026-01-01T00:00:00Z", "content": "Earlier"]]
        if local {
            let held = try #require(StoredThread(json: record(messages: messages)))
            _ = try await fixture.session.device.add(held, originals: [:])
        } else {
            let window = summary().merging(["messages": messages, "hasOlder": false, "revision": "one", "flagged": false]) { $1 }
            await fixture.transport.push(Answers.json(window))
        }
        #expect(try await fixture.session.openChat(threadId, local: local) == .opened)
        await fixture.transport.push(Answers.json([
            "threadId": threadId, "ticket": "voice-ticket", "sessionId": "session",
            "instance": "instance-1", "expiresAt": "2026-12-19T09:00:00Z"
        ]))
        let voice = try await fixture.session.openVoiceSession(options: TurnOptions(model: "gpt-oss-120b", thinking: false))
        #expect(voice.threadId == threadId)
        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .voiceSession)
        let body = request.json
        #expect(body["threadId"] as? String == threadId)
        #expect((body["options"] as? [String: Any])?["model"] as? String == "gpt-oss-120b")
        if local {
            #expect(body["key"] == nil)
            #expect(body["profile"] != nil)
            let copy = try #require(body["thread"] as? [String: Any])
            #expect((copy["messages"] as? [[String: Any]])?.first?["content"] as? String == "Earlier")
        } else {
            #expect(body["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
            #expect(body["thread"] == nil)
            #expect(body["profile"] == nil)
        }
        await fixture.transport.push(Answers.refusal(410, code: "VOICE_SESSION_ENDED", action: "stop"))
        try await fixture.session.followVoice(voice)
        #expect(await fixture.transport.requests.last?.route == .voiceRuns)
        #expect(fixture.session.open.failure == nil)
        #expect(fixture.session.state.messages.first?.content == "Earlier")
    }

    @Test func changingChatsWhileVoiceOpensDiscardsTheSession() async throws {
        let opened = signedInSession.merging(["features": ["voice": true, "voiceStored": true]]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(opened), Answers.json([:])])
        try await fixture.account.refresh()
        await fixture.transport.push { request in
            try Answers.json([
                "threadId": request.json["threadId"] as! String, "ticket": "voice-ticket",
                "sessionId": "session", "instance": "instance-1", "expiresAt": "2026-12-19T09:00:00Z"
            ])(request)
        }
        await fixture.transport.hold()
        let opening = Task { try await fixture.session.openVoiceSession(options: TurnOptions()) }
        await fixture.transport.arrived()
        fixture.session.newChat()
        await fixture.transport.release()
        await #expect(throws: CancellationError.self) { try await opening.value }
        #expect(fixture.session.open.id == nil)
    }

    @Test func aSignedOutCallersTurnCarriesTheChatAndStoresTheReply() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        session.newChat()
        #expect(session.open.local)
        #expect(session.open.id == nil)
        // The turn's answer depends on the id the session picks, so it is
        // scripted once the request arrives.
        let transport = fixture.transport
        await transport.push { request in
            let turn = request.json
            return try Answers.events(deviceRun(id: turn["threadId"] as! String, question: "second question", questionId: turn["clientRequestId"] as! String))(request)
        }
        let finished = await session.send(TurnFields(kind: .send, content: "second question", options: TurnOptions(model: "kimi-k3")))
        #expect(finished)
        let request = try #require(await transport.requests.first)
        #expect(request.route == .turn)
        #expect(request.headers["Authorization"] == "Bearer free_test")
        let turn = request.json
        #expect(turn["local"] as? Bool == true)
        #expect(turn["key"] == nil)
        #expect(turn["content"] as? String == "second question")
        // A new chat has no copy to send; the harness makes it.
        #expect(turn["thread"] == nil)
        #expect((turn["options"] as? [String: Any])?["model"] as? String == "kimi-k3")
        // A signed-out caller's turn is scoped to this device's own prompt
        // cache as it is sent.
        let secret = try #require(PromptCacheSecret.secret(userId: nil))
        #expect((turn["options"] as? [String: Any])?["cacheSecret"] as? String == secret)
        let opened = try #require(session.open.id)
        #expect(turn["threadId"] as? String == opened)
        #expect(session.open.unsaved == nil)
        #expect(session.state.status == .idle)
        #expect(session.state.messages.map { $0.content ?? $0.timeline?.first?.content } == ["second question", "Second answer."])
        #expect(session.state.snapshot.thread?.title == "Kept title")
        // The device store holds the chat the run returned, under the id
        // the session chose, with every member the harness sent.
        let stored = try #require(try await session.device.get(opened))
        #expect(stored.messages.count == 2)
        #expect(stored["aLaterMember"]?.stringValue == "kept")
        #expect(stored.recordVersion == 1)
    }

    @Test func aNewDeviceChatIsListedFromItsFirstMessageAndAsItsReplyIsStored() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        session.newChat()
        await fixture.transport.push { request in
            let turn = request.json
            return try Answers.events(deviceRun(id: turn["threadId"] as! String, question: "hello", questionId: turn["clientRequestId"] as! String))(request)
        }
        await fixture.transport.hold()
        let sending = Task { await session.send(TurnFields(kind: .send, content: "hello")) }
        await fixture.transport.arrived()

        let threadId = try #require(session.open.id)
        #expect(session.list.deviceListed.map(\.id) == [threadId])
        #expect(session.list.deviceListed.first?.messageCount == 1)
        await fixture.transport.release()
        #expect(await sending.value)
        #expect(session.list.deviceListed.map(\.id) == [threadId])
        #expect(session.list.deviceListed.first?.title == "Kept title")
        #expect(session.list.deviceListed.first?.messageCount == 2)
    }

    /// A free session offers no Auto, so a user who picked it, as a
    /// subscriber, starts a new chat on the session's default instead. A
    /// deprecated model is listed for the chats already on it, and starts none.
    @Test(arguments: [("gemma4-31b", "gemma4-31b"), ("auto", "deepseek-v4-1-flash"), ("retiring-model", "deepseek-v4-1-flash")])
    func aNewChatRunsOnThePickedModelOnlyWhileTheSessionOffersIt(picked: String, sent: String) async throws {
        let settings = MemoryProfileStorage()
        settings.local = ["selectedModel": picked]
        let model = { (id: String, deprecated: Bool) -> [String: Any] in
            ["id": id, "label": id, "shortLabel": id, "compactLabel": id, "icon": "", "description": "", "badges": [], "reasoning": NSNull(), "deprecated": deprecated, "multimodal": false]
        }
        let free = signedInSession.merging([
            "user": ["id": "", "anonymous": true],
            "models": [model("deepseek-v4-1-flash", false), model("gemma4-31b", false), model("retiring-model", true)],
            "defaultModel": "deepseek-v4-1-flash",
        ]) { $1 }
        let fixture = Fixture(answers: [Answers.json(free)], settings: settings)
        _ = try await fixture.account.loadedSession()
        let session = fixture.session
        session.newChat()
        await fixture.transport.push { request in
            let turn = request.json
            return try Answers.events(deviceRun(id: turn["threadId"] as! String, question: "hello", questionId: turn["clientRequestId"] as! String))(request)
        }

        #expect(await session.send(TurnFields(kind: .send, content: "hello")))

        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        #expect((turn.json["options"] as? [String: Any])?["model"] as? String == sent)
    }

    @Test func openingADeviceChatShowsItsMessagesAndUpdatesGoThroughTheHarness() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        let stored = StoredThread(json: record(messages: [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"],
            ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:00Z", "content": "first answer", "timeline": [["id": "b1", "type": "content", "content": "first answer"]]],
        ]))!
        _ = try await session.device.add(stored, originals: [:])
        session.list.reloadDevice()
        #expect(try await session.openChat(threadId, local: true) == .opened)
        #expect(session.open.id == threadId)
        #expect(session.open.model == "kimi-k3")
        #expect(session.state.messages.map(\.id) == ["u1", "a1"])
        #expect(session.state.snapshot.thread?.titleState.value1 == .generated)

        var renamed = stored
        renamed["title"] = .string("Dogs")
        renamed["titleState"] = .string("manual")
        await fixture.transport.push(Answers.json(["thread": renamed.json]))
        let updated = try await session.update(threadId, ThreadPatch(title: "Dogs"))
        #expect(updated?.title == "Dogs")
        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .update)
        #expect(request.json["local"] as? Bool == true)
        #expect(request.json["title"] as? String == "Dogs")
        #expect(request.json["thread"] != nil)
        #expect(try await session.device.get(threadId)?.title == "Dogs")
        #expect(session.state.snapshot.thread?.title == "Dogs")
    }

    @Test func theSidebarAddsOnlyFavoritesOutsideTheLoadedPage() async throws {
        let onPage = summary(id: "a", title: "On page").merging(["pinned": true]) { $1 }
        let olderTitle = onPage.merging(["title": "Older title"]) { $1 }
        let beyondPage = summary(id: "b", title: "Beyond page").merging(["pinned": true]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(signedInSession), Answers.json([:]),
            Answers.json(["threads": [onPage], "pinned": [olderTitle, beyondPage]]),
        ])
        try await fixture.account.refresh()
        try await fixture.session.list.refresh()
        let model = ChatViewModel(session: fixture.session)
        #expect(model.cloudSidebarSummaries.map(\.title) == ["Beyond page", "On page"])
    }

    @Test(arguments: [true, false])
    func refreshingDuringDeletionKeepsTheChatHiddenUntilTheServiceAnswers(succeeds: Bool) async throws {
        let id = Chat.generateReverseId()
        let favorite = summary(id: id).merging(["pinned": true]) { $1 }
        let updated = favorite.merging(["title": "Updated elsewhere"]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(signedInSession), Answers.json([:]),
            Answers.json(["threads": [favorite], "pinned": [favorite]]),
            Answers.json(["threads": [updated, summary()], "pinned": [updated]]),
            succeeds ? Answers.json([:]) : Answers.refusal(503, code: "BUNKER_UNAVAILABLE", action: "retry"),
        ])
        try await fixture.account.refresh()
        let list = fixture.session.list
        try await list.refresh()
        try #require(list.cloudListed.map(\.id) == [id])
        try #require(list.pinnedListed.map(\.id) == [id])

        await fixture.transport.hold(route: .delete)
        let deletion = Task { try await fixture.session.remove(id) }
        await fixture.transport.arrived()
        try await list.refresh()
        #expect(list.cloudListed.map(\.id) == [threadId])
        #expect(list.pinnedListed.isEmpty)
        await fixture.transport.release()

        if succeeds {
            try await deletion.value
            #expect(list.cloudListed.map(\.id) == [threadId])
            #expect(list.pinnedListed.isEmpty)
        } else {
            await #expect(throws: HarnessError.self) { try await deletion.value }
            #expect(list.cloudListed.map(\.id) == [id, threadId])
            #expect(list.pinnedListed.map(\.title) == ["Updated elsewhere"])
        }
    }

    @Test func deletingDeviceChatsTellsTheHarnessWithoutAKey() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        let stored = StoredThread(json: record(messages: [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"],
        ]))!
        _ = try await session.device.add(stored, originals: [:])
        session.list.reloadDevice()
        func sent(_ count: Int) async -> [HarnessRequest] {
            var attempts = 0
            while await fixture.transport.requests.count < count, attempts < 100 {
                attempts += 1
                await Task.yield()
            }
            return await fixture.transport.requests
        }

        // A harness out of reach leaves the chat deleted.
        await fixture.transport.push { _ in throw HarnessError(HarnessErrorBody.unreachable, urlErrorCode: .notConnectedToInternet) }
        try await session.remove(threadId)
        #expect(try await session.device.get(threadId) == nil)
        let deletion = try #require(await sent(1).first)
        #expect(deletion.route == .delete)
        #expect(deletion.json["id"] as? String == threadId)
        #expect(deletion.json["local"] as? Bool == true)
        #expect(deletion.json["key"] == nil)

        await fixture.transport.push(Answers.json(["deleted": 0]))
        try await session.removeAll()
        let everything = try #require(await sent(2).last)
        #expect(everything.route == .deleteAll)
        #expect(everything.json["local"] as? Bool == true)
        #expect(everything.json["key"] == nil)
    }

    @Test(arguments: [true, false])
    func alwaysBeingNotifiedIsOfferedOnlyByAHarnessThatKeepsIt(harnessKeeps: Bool) async throws {
        let opened = signedInSession.merging(["features": harnessKeeps ? ["alwaysNotify": true] : [:]]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(opened), Answers.json([:])])
        try await fixture.account.refresh()

        #expect(fixture.session.offersAlwaysNotify == harnessKeeps)
    }

    @Test(arguments: [true, false])
    func deletingEveryChatKeepsTheFavoritesOnlyOnAHarnessThatKeepsThem(harnessKeeps: Bool) async throws {
        let favoriteId = "0000000000002_00000000-0000-4000-8000-000000000002"
        let favorite = summary(id: favoriteId).merging(["pinned": true]) { $1 }
        let opened = signedInSession.merging(["features": harnessKeeps ? ["keepPinned": true] : [:]]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(opened), Answers.json([:]),
            Answers.json(["threads": [summary(), favorite], "pinned": [favorite], "nextCursor": NSNull()]),
        ])
        try await fixture.account.refresh()
        let session = fixture.session
        try await session.list.refresh()
        try #require(session.list.pinnedListed.map(\.id) == [favoriteId])
        #expect(session.canKeepFavorites == harnessKeeps)

        // Once the chats are deleted the harness lists the favorite it kept.
        // It hears of the device's deletion meanwhile.
        let harness: ScriptedTransport.Answer = { request in
            guard request.route == .list else { return try Answers.json(["deleted": 1])(request) }
            return try Answers.json(["threads": [favorite], "pinned": [favorite], "nextCursor": NSNull()])(request)
        }
        for _ in 0..<3 { await fixture.transport.push(harness) }
        try await session.removeAll(keepingFavorites: true)

        let deletion = try #require(await fixture.transport.requests.first { $0.route == .deleteAll })
        #expect(deletion.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
        #expect(deletion.json["local"] == nil)
        #expect(deletion.json["keepPinned"] as? Bool == (harnessKeeps ? true : nil))
        let kept = harnessKeeps ? [favoriteId] : []
        #expect(session.list.pinnedListed.map(\.id) == kept)
        #expect(session.list.cloudListed.map(\.id) == kept)
    }

    @Test func aChatOpenedOnAnUnansweredMessageAsksTheHarnessToAnswerIt() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        let stored = StoredThread(json: record(messages: [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "second question"],
        ]))!
        _ = try await session.device.add(stored, originals: [:])
        session.list.reloadDevice()
        #expect(try await session.openChat(threadId, local: true) == .opened)
        #expect(!session.hasUnfinishedReply)

        await fixture.transport.push(Answers.events(deviceRun(id: threadId, question: "second question", questionId: "u1")))
        #expect(await session.retry())
        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .turn)
        #expect(request.json["kind"] as? String == "retry")
        #expect(session.state.messages.count == 2)
        #expect(!session.hasUnfinishedReply)
    }

    @Test func aDeviceChatsRunLeftBehindByARelaunchIsFollowedOnceTheChatOpens() async throws {
        let name = "ChatSessionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let receipts = RunReceiptStore(userId: nil, defaults: defaults)
        // The app was closed while the chat's reply ran: the chat holds its
        // question, and the run's receipt is kept.
        receipts.write(RunReceipt(threadId: threadId, runId: "run_2", instance: "i"))
        let fixture = Fixture(answers: [], receipts: receipts)
        let session = fixture.session
        let stored = try #require(StoredThread(json: record(messages: [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "second question"],
        ])))
        _ = try await session.device.add(stored, originals: [:])
        session.list.reloadDevice()
        // The relaunched app opens on a new chat before the user opens the
        // one whose reply ran.
        session.newChat()
        #expect(receipts.read(threadId: threadId)?.runId == "run_2")
        await fixture.transport.push(Answers.events(deviceRun(id: threadId, question: "second question", questionId: "u1")))

        #expect(try await session.openChat(threadId, local: true) == .opened)
        for await state in session.controller.$view.values where state.status == .idle && state.messages.count == 2 { break }
        for await runs in session.controller.$deviceRuns.values where runs[threadId] == nil { break }

        let follow = try #require(await fixture.transport.requests.last)
        #expect(follow.route == .follow)
        #expect(follow.json["runId"] as? String == "run_2")
        #expect(follow.headers[HarnessHeader.instance] == "i")
        #expect(try await session.device.get(threadId)?.messages.count == 2)
        // The reply is stored, so the run is not followed again.
        #expect(receipts.read(threadId: threadId) == nil)
    }

    @Test func aDeviceChatRenamedBeforeAMessageIsQueuedKeepsItsTitleOnceTheQueuedReplyEnds() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        let first: [[String: Any]] = [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"],
            ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "First answer."],
        ]
        let second = first + [
            ["id": "u2", "role": "user", "createdAt": "2026-01-01T00:00:02Z", "content": "second question"],
            ["id": "msg_5", "role": "assistant", "createdAt": "2026-01-01T00:00:03Z", "content": "Second answer."],
        ]
        let third = second + [
            ["id": "u3", "role": "user", "createdAt": "2026-01-01T00:00:04Z", "content": "third question"],
            ["id": "msg_6", "role": "assistant", "createdAt": "2026-01-01T00:00:05Z", "content": "Third answer."],
        ]
        _ = try await session.device.add(try #require(StoredThread(json: record(messages: first))), originals: [:])
        #expect(try await session.openChat(threadId, local: true) == .opened)
        let (secondEnd, endSecond) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_2", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_5", "role": "assistant", "delta": "Second"],
        ], then: [
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_2", "metadata": ["thread": record(messages: second)]],
        ], until: secondEnd))
        let replying = Task { await session.send(TurnFields(kind: .send, content: "second question")) }
        for await runs in session.controller.$deviceRuns.values where runs[threadId] != nil { break }

        // The user renames the chat while its reply runs, then queues a
        // message, whose run the harness starts from the chat the reply
        // before it returns, under the title the chat had then.
        await fixture.transport.push(renamed("Dogs"))
        _ = try await session.update(threadId, ThreadPatch(title: "Dogs"))
        let queued: [String: Any] = ["queueId": "run_3", "kind": "send", "content": "third question", "quote": NSNull(), "attachments": [], "createdAt": "2026-01-01T00:00:04Z"]
        let (thirdEnd, endThird) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun([
            ["type": "STATE_DELTA", "threadId": threadId, "runId": "run_3", "delta": [["op": "add", "path": "/queue/-", "value": queued]]],
        ], then: [
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": ["thread": record(messages: third)]],
        ], until: thirdEnd))
        let queueing = Task { await session.send(TurnFields(kind: .send, content: "third question")) }
        for await state in session.controller.$view.values where !state.snapshot.queue.isEmpty { break }

        endSecond.yield(())
        _ = await replying.value
        endThird.yield(())
        _ = await queueing.value

        let stored = try #require(try await session.device.get(threadId))
        #expect(stored.messages.count == 6)
        #expect(stored.title == "Dogs")
        #expect(stored.titleState.value1 == .manual)
    }

    @Test func aDeviceChatRenamedWhileItsReplyRunsKeepsItsTitleWhenTheReplyIsCollectedAfterARelaunch() async throws {
        let name = "ChatSessionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let receipts = RunReceiptStore(userId: nil, defaults: defaults)
        let fixture = Fixture(answers: [], receipts: receipts)
        let session = fixture.session
        let question: [String: Any] = ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"]
        _ = try await session.device.add(try #require(StoredThread(json: record(messages: [question]))), originals: [:])
        #expect(try await session.openChat(threadId, local: true) == .opened)
        let (end, endRun) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_2", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_5", "role": "assistant", "delta": "Second"],
        ], then: [
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_2", "metadata": ["thread": record(messages: [question])]],
        ], until: end))
        let replying = Task { await session.send(TurnFields(kind: .send, content: "second question")) }
        for await runs in session.controller.$deviceRuns.values where runs[threadId] != nil { break }
        await fixture.transport.push(renamed("Dogs"))
        _ = try await session.update(threadId, ThreadPatch(title: "Dogs"))

        // The app is closed before the reply ends and opened again. The run,
        // followed from its start, returns the chat under the title it had
        // when its turn read it.
        let relaunched = ChatSession(account: fixture.account, device: session.device, cache: ChatListCache(directory: nil), receipts: receipts)
        await fixture.transport.push(Answers.events(deviceRun(id: threadId, question: "second question", questionId: "u2")))
        #expect(try await relaunched.openChat(threadId, local: true) == .opened)
        for await state in relaunched.controller.$view.values where state.status == .idle && state.messages.last?.id == "msg_5" { break }
        for await runs in relaunched.controller.$deviceRuns.values where runs[threadId] == nil { break }

        let stored = try #require(try await relaunched.device.get(threadId))
        #expect(stored.messages.count == 2)
        #expect(stored.title == "Dogs")
        #expect(stored.titleState.value1 == .manual)
        #expect(receipts.read(threadId: threadId) == nil)
        endRun.yield(())
        _ = await replying.value
    }

    /// The reply a device chat stores, as a cut-off run left it.
    private static func storedReply(_ session: ChatSession, _ threadId: String) async throws -> [String: JSONValue]? {
        try await session.device.get(threadId)?.messages.last?.objectValue
    }

    @Test func aDeviceRunTheHarnessNoLongerHasKeepsWhatItStreamedAsInterrupted() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        session.newChat()
        // The stream breaks, and the harness, restarted, no longer has the run.
        await fixture.transport.push { request in try Answers.events(cutOffRun(request))(request) }
        await fixture.transport.push(Answers.refusal(404, code: HarnessErrorCode.runNotFound, action: "reload"))

        #expect(!(await session.send(TurnFields(kind: .send, content: "hello"))))

        #expect(await fixture.transport.requests.map(\.route) == [.turn, .follow])
        let threadId = try #require(session.open.id)
        #expect(session.state.status == .idle)
        #expect(session.state.messages.count == 2)
        #expect(session.state.messages.last?.id == "msg_5")
        #expect(session.state.messages.last?.isInterrupted == true)
        #expect(session.endsOnStoppedReply)
        let reply = try #require(try await Self.storedReply(session, threadId))
        #expect(reply["id"]?.stringValue == "msg_5")
        #expect(reply["content"]?.stringValue == "Half")
        #expect(reply["isInterrupted"]?.boolValue == true)
    }

    @Test func aDeviceRunCutOffAfterItsChatWasLeftKeepsWhatItStreamed() async throws {
        let (release, cut) = AsyncStream<Void>.makeStream()
        let fixture = Fixture(answers: [])
        let session = fixture.session
        session.newChat()
        await fixture.transport.push { request in try heldRun(cutOffRun(request), then: [], until: release)(request) }
        await fixture.transport.push(Answers.refusal(404, code: HarnessErrorCode.runNotFound, action: "reload"))
        let sending = Task { await session.send(TurnFields(kind: .send, content: "hello")) }
        for await state in session.controller.$view.values where state.messages.last?.id == "msg_5" { break }
        let threadId = try #require(session.open.id)

        // The user opens a new chat, then the stream breaks and the harness no
        // longer has the run.
        session.newChat()
        cut.yield(())
        #expect(await sending.value == false)

        #expect(await fixture.transport.requests.map(\.route) == [.turn, .follow])
        let reply = try #require(try await Self.storedReply(session, threadId))
        #expect(reply["id"]?.stringValue == "msg_5")
        #expect(reply["content"]?.stringValue == "Half")
        #expect(reply["isInterrupted"]?.boolValue == true)
    }

    /// A device chat stored with its last reply cut off, as the chat service
    /// leaves one it stops while it restarts.
    private static let stoppedReplyChat = StoredThread(json: record(messages: [
        ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"],
        ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "Half", "isInterrupted": true,
         "timeline": [["id": "b1", "type": "content", "content": "Half"]]],
    ]))!

    @Test func aReplyTheServiceStoppedGoesOnWhereItStopped() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        _ = try await session.device.add(Self.stoppedReplyChat, originals: [:])
        session.list.reloadDevice()
        #expect(try await session.openChat(threadId, local: true) == .opened)
        #expect(session.endsOnStoppedReply)

        let messages: [[String: Any]] = [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"],
            ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "Half, then the rest.", "isInterrupted": false,
             "timeline": [["id": "b1", "type": "content", "content": "Half, then the rest."]]],
        ]
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_5", "instance": "i", "messageId": "a1"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "a1", "role": "assistant", "delta": ", then the rest."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_5", "metadata": [
                "messages": [["id": "a1", "isInterrupted": false]],
                "thread": record(messages: messages),
            ]],
        ]))
        #expect(await session.continueReply(at: 1))

        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .turn)
        #expect(request.json["kind"] as? String == "continue")
        #expect(request.json["messageId"] as? String == "a1")
        #expect(session.state.messages.map(\.id) == ["u1", "a1"])
        #expect(session.state.messages.last?.timeline?.first?.content == "Half, then the rest.")
        #expect(!session.endsOnStoppedReply)
    }

    @Test func aDeviceChatIsReadAloudByItsIdAtTheSpeedItsProfileHolds() async throws {
        let settings = MemoryProfileStorage()
        settings.local = ["readAloudSpeed": 1.5]
        let fixture = Fixture(answers: [], settings: settings)
        let session = fixture.session
        _ = try await session.device.add(Self.stoppedReplyChat, originals: [:])
        session.list.reloadDevice()
        #expect(try await session.openChat(threadId, local: true) == .opened)
        await fixture.transport.push { _ in .collected(status: 200, headers: ["content-type": Constants.Speech.contentType], sealed: true, body: Data([0, 0])) }

        _ = try await session.speak("a1")

        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .speech)
        #expect(request.json["local"] as? Bool == true)
        #expect(request.json["threadId"] as? String == threadId)
        #expect(request.json["messageId"] as? String == "a1")
        #expect(request.json["speed"] as? Double == 1.5)
    }

    @Test func aReplyTheUserStoppedHereIsNotOfferedToGoOn() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        _ = try await session.device.add(Self.stoppedReplyChat, originals: [:])
        session.list.reloadDevice()
        #expect(try await session.openChat(threadId, local: true) == .opened)
        #expect(session.endsOnStoppedReply)

        session.controller.markCanceled(["a1"])

        #expect(!session.endsOnStoppedReply)
    }

    @Test func aTemporaryChatIsKeptOnceItsReplyIsStored() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        session.newChat()
        session.setTemporary(true)
        await fixture.transport.push { request in
            let turn = request.json
            return try Answers.events(deviceRun(id: turn["threadId"] as! String, question: "hello", questionId: turn["clientRequestId"] as! String))(request)
        }
        #expect(await session.send(TurnFields(kind: .send, content: "hello")))
        let threadId = try #require(session.open.id)
        #expect(try await session.device.get(threadId) == nil)
        #expect(session.list.deviceListed.isEmpty)

        try await session.saveTemporary()
        #expect(!session.open.temporary)
        #expect(session.open.id == threadId)
        #expect(try await session.device.get(threadId)?.messages.count == 2)
        #expect(session.state.messages.count == 2)
    }

    @Test func aStoredChatIsNamedByItsKey() async throws {
        let window = firstQuestionWindow
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(window)])
        let session = fixture.session
        #expect(!session.open.local)
        #expect(try await session.openChat(threadId, local: false) == .opened)
        let request = try #require(await fixture.transport.requests.first)
        #expect(request.route == .get)
        #expect(request.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
        #expect(request.json["id"] as? String == threadId)
        #expect(session.state.messages.map(\.id) == ["u1"])

        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "STATE_SNAPSHOT", "snapshot": ["thread": summary(messageCount: 3), "queue": [], "rateLimit": ["kind": NSNull()]]],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "Hi."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]))
        #expect(await session.send(TurnFields(kind: .send, content: "again")))
        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        #expect(turn.json["key"] as? String != nil)
        #expect(turn.json["local"] == nil)
        #expect(turn.json["thread"] == nil)
        #expect(session.state.messages.map(\.id).contains("msg_6"))
        #expect(session.state.messages.last?.timeline?.first?.content == "Hi.")
    }

    @Test func aStoredChatsArtifactCardsFollowTheirArtifactsToTheirLatestVersionsAgainAfterEachRun() async throws {
        let messages: [[String: Any]] = [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "a plan"],
            artifactReply("a1", call: "art"),
            ["id": "u2", "role": "user", "createdAt": "2026-01-01T00:00:02Z", "content": "another plan"],
            // A model may name calls in different replies alike.
            artifactReply("a2", call: "art"),
        ]
        let window = summary(messageCount: 4).merging(["revision": "rev-1", "presetId": NSNull(), "flagged": false, "messages": messages, "hasOlder": false]) { $1 }
        let opened = signedInSession.merging(["features": ["artifactVersions": true]]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(opened), Answers.json(window),
            // The first card's artifact was revised in another chat since.
            Answers.json(["artifacts": [
                ["messageId": "a1", "toolCallId": "art", "artifactId": "art-1", "latest": artifactVersion("art-1", in: "other-chat", message: "msg-9")],
                ["messageId": "a2", "toolCallId": "art", "artifactId": "art-2"],
            ]]),
        ])
        _ = try await fixture.account.loadedSession()
        let session = fixture.session

        #expect(try await session.openChat(threadId, local: false) == .opened)
        await session.artifactsRead?.value

        let read = try #require(await fixture.transport.requests.last)
        #expect(read.route == .artifactsThread)
        #expect(read.json["threadId"] as? String == threadId)
        #expect(read.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
        let first = ArtifactCall(messageId: "a1", toolCallId: "art")
        let second = ArtifactCall(messageId: "a2", toolCallId: "art")
        guard case .ready(let initial) = session.artifactLookup else {
            Issue.record("Missing initial artifact lookup")
            return
        }
        #expect(initial[first]?.latest?.threadId == "other-chat")
        #expect(initial[second]?.artifactId == "art-2")
        #expect(initial[second]?.latest == nil)

        // A reply in this chat revises the second card's artifact.
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "Revised."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]))
        await fixture.transport.push(Answers.json(["artifacts": [
            ["messageId": "a1", "toolCallId": "art", "artifactId": "art-1", "latest": artifactVersion("art-1", in: "other-chat", message: "msg-9")],
            ["messageId": "a2", "toolCallId": "art", "artifactId": "art-2", "latest": artifactVersion("art-2", in: threadId, message: "msg_6")],
        ]]))
        #expect(await session.send(TurnFields(kind: .send, content: "revise it")))
        await session.artifactsRead?.value

        #expect(await fixture.transport.requests.map(\.route) == [.session, .get, .artifactsThread, .turn, .artifactsThread])
        guard case .ready(let updated) = session.artifactLookup else {
            Issue.record("Missing refreshed artifact lookup")
            return
        }
        #expect(updated[second]?.latest?.threadId == threadId)
        #expect(updated[second]?.latest?.messageId == "msg_6")
        #expect(updated[first]?.latest?.threadId == "other-chat")
    }

    @Test func failedArtifactLookupBlocksTheDrawingUntilTheOpenChatRetries() async throws {
        let window = summary(messageCount: 2).merging([
            "revision": "rev-1", "presetId": NSNull(), "flagged": false, "hasOlder": false,
            "messages": [
                ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "a plan"],
                artifactReply("a1", call: "art"),
            ],
        ]) { $1 }
        let opened = signedInSession.merging(["features": ["artifactVersions": true]]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(opened), Answers.json(window),
            Answers.refusal(502, code: "UPSTREAM_REFUSED", action: "retry"),
            Answers.json(["artifacts": [
                ["messageId": "a1", "toolCallId": "art", "artifactId": "art-1", "latest": artifactVersion("art-1", in: "other-chat", message: "new")],
            ]]),
        ])
        _ = try await fixture.account.loadedSession()
        let session = fixture.session
        let viewModel = ChatViewModel(session: session)
        #expect(try await session.openChat(threadId, local: false) == .opened)
        await session.artifactsRead?.value
        try #require(viewModel.artifactVersion(messageId: "a1", toolCallId: "art") == .failed)
        let reply = try #require(viewModel.messages.last)
        let streamingRow = {
            MessageRowContext(viewModel, message: reply, messageIndex: 1, isRenderingStream: true)
        }
        #expect(streamingRow().artifactVersions["art"] == .failed)
        session.retryArtifactLookup(in: "other-chat")
        #expect(session.artifactLookup == .failed)
        session.retryArtifactLookup(in: threadId)
        #expect(viewModel.artifactVersion(messageId: "a1", toolCallId: "art") == .checking)
        #expect(streamingRow().artifactVersions["art"] == .checking)
        await session.artifactsRead?.value
        guard case .later(let latest) = viewModel.artifactVersion(messageId: "a1", toolCallId: "art") else {
            Issue.record("Retry did not open the revised drawing")
            return
        }
        #expect(latest.messageId == "new")
        #expect(latest.threadId == "other-chat")
        #expect(await fixture.transport.requests.filter { $0.route == .artifactsThread }.count == 2)
    }

    @Test(arguments: zip([true, false], [true, false]))
    func aDeviceChatOrAHarnessThatKeepsArtifactsInTheirChatsReadsNoArtifacts(local: Bool, offered: Bool) async throws {
        let messages: [[String: Any]] = [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "a plan"],
            artifactReply("a1", call: "art"),
        ]
        let opened = signedInSession.merging(["features": offered ? ["artifactVersions": true] : [:]]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(opened)])
        _ = try await fixture.account.loadedSession()
        let session = fixture.session
        if local {
            let stored = try #require(StoredThread(json: record(messages: messages)))
            _ = try await session.device.add(stored, originals: [:])
        } else {
            await fixture.transport.push(Answers.json(summary(messageCount: 2).merging([
                "revision": "rev-1", "presetId": NSNull(), "flagged": false, "messages": messages, "hasOlder": false,
            ]) { $1 }))
        }

        #expect(try await session.openChat(threadId, local: local) == .opened)

        #expect(session.state.messages.last?.timeline?.first?.name == HarnessArtifacts.widgetName)
        #expect(session.artifactsRead == nil)
        #expect(session.artifactLookup == .notRequired)
        #expect(await fixture.transport.requests.map(\.route) == (local ? [.session] : [.session, .get]))
    }

    @Test func aStopShowsAtOnceAndATurnSentMeanwhileGoesOnceTheReplyStopped() async throws {
        let window = firstQuestionWindow
        let (release, stopped) = AsyncStream<Void>.makeStream()
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(window)])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        await fixture.transport.push(heldRun([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "Half"],
        ], then: [
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [
                "cancelled": true, "messages": [["id": "msg_6", "isInterrupted": true]],
            ]],
        ], until: release))
        await fixture.transport.push(Answers.json([:]))
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_4", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_7", "role": "assistant", "delta": "More."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_4", "metadata": [:]],
        ]))
        let first = Task { await session.send(TurnFields(kind: .send, content: "again")) }
        for await state in session.controller.$view.values where state.messages.last?.id == "msg_6" { break }

        try await session.cancel()

        #expect(session.stopping)
        // The reply it stops is known at once, so leaving the chat before the
        // run ends still says the user stopped it.
        #expect(session.controller.canceled == ["msg_6"])
        let stop = try #require(await fixture.transport.requests.last)
        #expect(stop.route == .cancel)
        #expect(stop.json["runId"] as? String == "run_3")
        // The harness ends a turn queued behind a reply it stops, so the next
        // waits for it, and the chat takes no other until then.
        let next = Task { await session.send(TurnFields(kind: .send, content: "more")) }
        for _ in 0..<100 where !session.controller.holding { await Task.yield() }
        #expect(session.controller.holding)
        #expect(!session.acceptsTurn)
        #expect(await fixture.transport.requests.map(\.route) == [.get, .turn, .cancel])
        stopped.yield(())
        #expect(await first.value == false)
        #expect(await next.value)
        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        #expect(turn.json["content"] as? String == "more")
        #expect(session.controller.canceled == ["msg_6"])
        #expect(!session.stopping)
    }

    @Test func askingToBeNotifiedOfAReplyNamesItsRunToTheInstanceHoldingIt() async throws {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(firstQuestionWindow)])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        let (release, ended) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "Half"],
        ], then: [
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ], until: release))
        let sending = Task { await session.send(TurnFields(kind: .send, content: "again")) }
        for await state in session.controller.$view.values where state.messages.last?.id == "msg_6" { break }
        let run = try #require(session.notifiableRun)
        #expect(run == NotifiableRun(threadId: threadId, runId: "run_3"))

        await fixture.transport.push(Answers.json([:]))
        #expect(try await session.notifyWhenDone(run, tag: "tag_0123456789abcdef", device: "fcm-token"))
        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .notify)
        #expect(request.headers[HarnessHeader.instance] == "i")
        #expect(request.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
        #expect(request.json["threadId"] as? String == threadId)
        #expect(request.json["runId"] as? String == "run_3")
        #expect(request.json["tag"] as? String == "tag_0123456789abcdef")
        #expect(request.json["device"] as? String == "fcm-token")

        // A run that is ending, or has ended, as the request arrives needs no
        // notification, and the chat shows nothing of the refusal.
        await fixture.transport.push(Answers.refusal(404, code: HarnessErrorCode.runNotFound, action: "reload"))
        #expect(try await session.notifyWhenDone(run, tag: "tag_0123456789abcdef", device: "fcm-token") == false)
        await fixture.transport.push(Answers.refusal(409, code: HarnessErrorCode.runInFlight, action: "reload"))
        #expect(try await session.notifyWhenDone(run, tag: "tag_0123456789abcdef", device: "fcm-token") == false)
        await fixture.transport.push(Answers.refusal(503, code: HarnessErrorCode.upstreamRefused, action: "retry"))
        await #expect(throws: HarnessError.self) { try await session.notifyWhenDone(run, tag: "tag_0123456789abcdef", device: "fcm-token") }
        #expect(session.open.failure == nil)
        #expect(session.state.status == .streaming)

        ended.yield(())
        #expect(await sending.value)
        #expect(session.notifiableRun == nil)
    }

    @Test func aReplyNotificationKeepsItsChatOnlyWhileTheChatServiceWillSendIt() async throws {
        let (defaults, remove) = try scratchDefaults()
        defer { remove() }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(firstQuestionWindow)])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        let (release, ended) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "Half"],
        ], then: [
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ], until: release))
        let sending = Task { await session.send(TurnFields(kind: .send, content: "again")) }
        for await state in session.controller.$view.values where state.messages.last?.id == "msg_6" { break }
        let run = try #require(session.notifiableRun)
        let tags = ReplyTagStore(defaults: defaults)
        let devices = RecordingDevices()
        let notifications = ReplyNotifications(push: FakePush(), devices: devices, tags: tags, defaults: defaults)
        let target = ReplyTarget(userId: "user-1", workspace: nil, threadId: threadId, projectId: nil)
        func notify(answer: @escaping ScriptedTransport.Answer) async throws -> (ReplyNotificationOutcome, String) {
            await fixture.transport.push(answer)
            let outcome = await notifications.notifyWhenReplyReady(target, isCurrent: { true }) { tag, device in
                try await session.notifyWhenDone(run, tag: tag, device: device)
            }
            let request = try #require(await fixture.transport.requests.last)
            #expect(request.route == .notify)
            // This device alone is notified.
            #expect(request.json["device"] as? String == "fcm-token")
            return (outcome, try #require(request.json["tag"] as? String))
        }

        let (confirmed, kept) = try await notify(answer: Answers.json([:]))
        #expect(confirmed == .confirmed)
        #expect(tags.target(of: kept) == target)
        #expect(await devices.calls.first == .register(token: "fcm-token", userId: "user-1", replacing: nil))
        let (lost, pending) = try await notify { _ in
            throw HarnessError(HarnessErrorBody.unreachable, urlErrorCode: .networkConnectionLost)
        }
        #expect(lost == .unconfirmed)
        #expect(tags.target(of: pending) == target)
        let (malformed, unknown) = try await notify(answer: Answers.json(200, ""))
        #expect(malformed == .unconfirmed)
        #expect(tags.target(of: unknown) == target)

        // A run that is ending or over needs no notification, and one the
        // chat service refused will send none: no push carries their tags.
        for (answer, expected) in [
            (Answers.refusal(404, code: HarnessErrorCode.runNotFound, action: "reload"), ReplyNotificationOutcome.unneeded),
            (Answers.refusal(409, code: HarnessErrorCode.runInFlight, action: "reload"), .unneeded),
            (Answers.refusal(503, code: HarnessErrorCode.upstreamRefused, action: "retry"), .failed),
        ] {
            let (outcome, tag) = try await notify(answer: answer)
            #expect(outcome == expected)
            #expect(tags.target(of: tag) == nil)
        }
        #expect(tags.target(of: kept) == target)

        ended.yield(())
        #expect(await sending.value)
    }

    enum ChatPlace: CaseIterable { case stored, device, temporary }

    @Test(arguments: ChatPlace.allCases)
    func onlyAStoredChatsReplyCanBeNotified(place: ChatPlace) async throws {
        let fixture = Fixture(userId: "user-1", answers: [])
        let session = fixture.session
        session.newChat(local: place == .device)
        if place == .temporary { session.setTemporary(true) }
        let (release, ended) = AsyncStream<Void>.makeStream()
        await fixture.transport.push { request in
            let id = request.json["threadId"] as? String ?? ""
            return try heldRun([
                ["type": "RUN_STARTED", "threadId": id, "runId": "run_7", "instance": "i"],
                ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_8", "role": "assistant", "delta": "Half"],
            ], then: [
                ["type": "RUN_FINISHED", "threadId": id, "runId": "run_7", "metadata": [:]],
            ], until: release)(request)
        }
        let sending = Task { await session.send(TurnFields(kind: .send, content: "hello")) }
        for await state in session.controller.$view.values where state.status == .streaming && state.messages.last?.id == "msg_8" { break }

        #expect(session.notifiableRun?.runId == (place == .stored ? "run_7" : nil))

        ended.yield(())
        _ = await sending.value
        #expect(session.notifiableRun == nil)
    }

    @Test func aReplyTheModelRanOutOfRoomForIsNamedUntilAContinuationFinishesIt() async throws {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(firstQuestionWindow)])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "Half"],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [
                "cancelled": false, "truncated": true, "messages": [["id": "msg_6", "isInterrupted": true]],
            ]],
        ]))

        #expect(await session.send(TurnFields(kind: .send, content: "again")))

        #expect(session.controller.truncated == ["msg_6"])
        #expect(session.controller.canceled.isEmpty)
        #expect(session.endsOnStoppedReply)

        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_4", "instance": "i", "messageId": "msg_6"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": " and the rest."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_4", "metadata": ["messages": [["id": "msg_6", "isInterrupted": false]]]],
        ]))
        let reply = try #require(session.state.messages.lastIndex { $0.id == "msg_6" })
        #expect(await session.continueReply(at: reply))

        let request = try #require(await fixture.transport.requests.last)
        #expect(request.json["kind"] as? String == "continue")
        #expect(request.json["messageId"] as? String == "msg_6")
        #expect(session.controller.truncated.isEmpty)
        #expect(!session.endsOnStoppedReply)
    }

    /// A stored chat of two exchanges, as the harness opens it.
    private static let twoExchangeWindow: [String: Any] = summary(messageCount: 4).merging([
        "revision": "rev-1", "presetId": NSNull(), "flagged": false,
        "messages": [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"],
            ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "timeline": [["id": "b1", "type": "content", "content": "first answer"]]],
            ["id": "u2", "role": "user", "createdAt": "2026-01-01T00:00:02Z", "content": "second question"],
            ["id": "a2", "role": "assistant", "createdAt": "2026-01-01T00:00:03Z", "timeline": [["id": "b2", "type": "content", "content": "second answer"]]],
        ],
        "hasOlder": false,
    ]) { $1 }

    /// A compaction the user asks for, which summarizes both exchanges into
    /// a marker at the end of the chat.
    private static let compactionStarted: [[String: Any]] = [
        ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
        ["type": "COMPACTION_START", "messageId": "c", "beforeMessageId": chatEndMarkerKey],
    ]

    private static let compactionFailed: [String: Any] = ["type": "COMPACTION_END", "messageId": "c", "beforeMessageId": chatEndMarkerKey, "outcome": "failed"]

    private static let wholeChatMarker: [String: Any] = [
        "id": "c", "role": "compaction", "createdAt": "2026-01-01T00:00:04Z", "content": "## Goals and context\nTwo questions.",
        "compaction": ["messages": 4, "startedAt": 1767225600000, "endedAt": 1767225601000, "model": "gpt-oss-120b", "version": 2],
    ]

    private static let compactionCompleted: [String: Any] = ["type": "COMPACTION_END", "messageId": "c", "beforeMessageId": chatEndMarkerKey, "outcome": "completed", "marker": wholeChatMarker]

    /// A stored chat of two exchanges, open on a harness that compacts a
    /// chat on request, its latest exchange too unless told otherwise.
    private static func compactableChat(compactsLatest: Bool = true) async throws -> Fixture {
        let opened = signedInSession.merging(["features": ["manualCompaction": true, "compactLatest": compactsLatest]]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(opened), Answers.json(twoExchangeWindow)])
        _ = try await fixture.account.loadedSession()
        #expect(try await fixture.session.openChat(threadId, local: false) == .opened)
        return fixture
    }

    /// Compacting a chat on request is a Premium feature, which a free
    /// session does not offer: a chat with messages to summarize offers it
    /// only while the session does.
    @Test(arguments: [true, false])
    func aChatOffersCompactionOnlyWhileTheSessionDoes(offered: Bool) async throws {
        let opened = signedInSession.merging(["user": ["id": "", "anonymous": true], "features": ["manualCompaction": offered]]) { $1 }
        let fixture = Fixture(answers: [Answers.json(opened)])
        try await fixture.account.refresh()
        let stored = try #require(StoredThread(json: record(messages: [
            Self.questionRecord("u1"), Self.replyRecord("a1"), Self.questionRecord("u2"), Self.replyRecord("a2"),
        ])))
        _ = try await fixture.session.device.add(stored, originals: [:])
        fixture.session.list.reloadDevice()
        #expect(try await fixture.session.openChat(threadId, local: true) == .opened)
        let viewModel = ChatViewModel(session: fixture.session)

        #expect(fixture.session.canCompact)
        // The composer shows the Compact button only while the session
        // offers compaction, and it compacts only then.
        #expect(viewModel.compactsChatsOnRequest == offered)
        #expect(viewModel.canCompactChat == offered)
    }

    @Test func aHarnessThatKeepsTheLatestExchangeIsNotAskedToCompactIt() async throws {
        let fixture = try await Self.compactableChat(compactsLatest: false)
        let session = fixture.session
        #expect(session.canCompact)
        var kept = Self.wholeChatMarker
        kept["compaction"] = ["messages": 2, "startedAt": 1767225600000, "endedAt": 1767225601000, "model": "gpt-oss-120b", "version": 2] as [String: Any]
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "COMPACTION_START", "messageId": "c", "beforeMessageId": "u2"],
            ["type": "COMPACTION_END", "messageId": "c", "beforeMessageId": "u2", "outcome": "completed", "marker": kept],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]))

        #expect(await session.compact())

        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.json["kind"] as? String == "compact")
        #expect(turn.json["compactLatest"] == nil)
        // The exchange the harness kept is all that follows its marker.
        #expect(session.state.markers.mapValues(\.id) == ["u2": "c"])
        #expect(!session.canCompact)
    }

    @Test func aMessageSentWhileTheChatCompactsWaitsInTheQueueAndIsAnsweredOnceItEnds() async throws {
        let fixture = try await Self.compactableChat()
        let session = fixture.session
        let (compaction, compacted) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun(Self.compactionStarted, then: [
            Self.compactionCompleted,
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ], until: compaction))
        let queued: [String: Any] = ["queueId": "run_4", "kind": "send", "content": "third question", "quote": NSNull(), "attachments": [], "createdAt": "2026-01-01T00:00:05Z"]
        let (queue, started) = AsyncStream<Void>.makeStream()
        let compactedMessages = (Self.twoExchangeWindow["messages"] as? [[String: Any]] ?? []) + [
            Self.wholeChatMarker,
            ["id": "u3", "role": "user", "createdAt": "2026-01-01T00:00:05Z", "content": "third question"],
        ]
        await fixture.transport.push(heldRun([
            ["type": "STATE_DELTA", "threadId": threadId, "runId": "run_4", "delta": [["op": "add", "path": "/queue/-", "value": queued]]],
        ], then: [
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_4", "instance": "i"],
            ["type": "MESSAGES_SNAPSHOT", "messages": compactedMessages, "hasOlder": false],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_7", "role": "assistant", "delta": "Third answer."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_4", "metadata": [:]],
        ], until: queue))
        let compacting = Task { await session.compact() }
        for await state in session.controller.$view.values where state.markers[chatEndMarkerKey] != nil { break }

        #expect(session.acceptsTurn)
        let sending = Task { await session.send(TurnFields(kind: .send, content: "third question")) }
        for await state in session.controller.$view.values where !state.snapshot.queue.isEmpty { break }

        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.json["kind"] as? String == "send")
        #expect(turn.json["content"] as? String == "third question")
        #expect(session.compacting)
        // A compaction streams no reply to be notified of.
        #expect(session.notifiableRun == nil)
        compacted.yield(())
        _ = await compacting.value
        #expect(!session.compacting)
        started.yield(())
        _ = await sending.value
        #expect(session.state.messages.last?.timeline?.first?.content == "Third answer.")
        // The marker that ended the chat sits above the question it queued.
        #expect(session.state.markers.mapValues(\.id) == ["u3": "c"])
        // The message it queued does not hide that the chat was compacted.
        #expect(session.state.compacted == "c")
    }

    @Test func aCompactionTheUserAsksForThatFailsCompactsAgainWhenRetried() async throws {
        let fixture = try await Self.compactableChat()
        let session = fixture.session
        #expect(session.canCompact)
        let (release, failed) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun(Self.compactionStarted, then: [
            Self.compactionFailed,
            ["type": "RUN_ERROR", "threadId": threadId, "runId": "run_3", "code": HarnessErrorCode.compactionFailed, "message": "failed", "action": "retry"],
        ], until: release))
        let compacting = Task { await session.compact() }
        for await state in session.controller.$view.values where state.markers[chatEndMarkerKey] != nil { break }

        #expect(session.compacting)
        #expect(!session.canCompact)
        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        #expect(turn.json["kind"] as? String == "compact")
        #expect(turn.json["compactLatest"] as? Bool == true)
        #expect(turn.json["content"] == nil)
        failed.yield(())
        _ = await compacting.value
        #expect(session.state.error?.code == HarnessErrorCode.compactionFailed)

        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_4", "instance": "i"],
            ["type": "COMPACTION_START", "messageId": "c", "beforeMessageId": chatEndMarkerKey],
            Self.compactionCompleted,
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_4", "metadata": [:]],
        ]))
        await session.retry()

        let retried = try #require(await fixture.transport.requests.last)
        #expect(retried.json["kind"] as? String == "compact")
        #expect(retried.json["compactLatest"] as? Bool == true)
        #expect(session.state.markers[chatEndMarkerKey]?.compaction?.messages == 4)
        #expect(session.state.summarizedIds == ["u1", "a1", "u2", "a2"])
        #expect(!session.canCompact)
        #expect(session.state.compacted == "c")

        // The next message the user sends puts the compaction behind them,
        // and the marker above it.
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_5", "instance": "i"],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_5", "metadata": [:]],
        ]))
        await session.send(TurnFields(kind: .send, content: "next question"))
        let sent = try #require(await fixture.transport.requests.last)
        let asked = try #require(sent.json["clientRequestId"] as? String)
        // Only a turn that may compact asks for the latest exchange too.
        #expect(sent.json["compactLatest"] == nil)
        #expect(session.state.compacted == nil)
        #expect(session.state.markers.mapValues(\.id) == [asked: "c"])
    }

    @Test func stoppingACompactionSaysNothingOfTheReplyBeforeIt() async throws {
        let fixture = try await Self.compactableChat()
        let session = fixture.session
        let (release, stopped) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun(Self.compactionStarted, then: [
            Self.compactionFailed,
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": ["cancelled": true, "messages": []]],
        ], until: release))
        await fixture.transport.push(Answers.json([:]))
        let compacting = Task { await session.compact() }
        for await state in session.controller.$view.values where state.markers[chatEndMarkerKey] != nil { break }

        try await session.cancel()

        #expect(session.stopping)
        #expect(session.controller.canceled.isEmpty)
        stopped.yield(())
        _ = await compacting.value
        #expect(session.controller.canceled.isEmpty)
        #expect(session.state.markers.isEmpty)
    }

    @Test func aStopThatArrivesAfterTheReplyEndedReadsTheChatAgainRatherThanFailing() async throws {
        let window = firstQuestionWindow
        let (rereads, reread) = AsyncStream<HarnessRoute>.makeStream()
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(window),
            Answers.refusal(409, code: HarnessErrorCode.runInFlight, action: "reload"),
            { request in
                reread.yield(request.route)
                return try Answers.json(window)(request)
            },
        ])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        do { try await session.cancel() } catch { session.report(error) }
        try #require(session.open.failure == nil)
        var routes = rereads.makeAsyncIterator()
        #expect(await routes.next() == .get)
    }

    @Test func aTurnSentAgainThatTheHarnessHadAppliedShowsTheChatAndFollowsItsRun() async throws {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(firstQuestionWindow)])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        // The chat as stored once the first turn arrived, whose run another
        // instance of the harness runs.
        let applied: [String: Any] = summary(messageCount: 2).merging([
            "revision": "rev-2", "presetId": NSNull(), "flagged": false,
            "activeRun": ["runId": "run_3", "expiresAt": "2999-01-01T00:00:00Z", "instance": "other"],
            "messages": [
                ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"],
                ["id": "u2", "role": "user", "createdAt": "2026-01-01T00:00:02Z", "content": "again"],
            ],
            "hasOlder": false,
        ]) { $1 }
        await fixture.transport.push { _ in throw HarnessError(HarnessErrorBody.unreachable, urlErrorCode: .networkConnectionLost) }
        await fixture.transport.push(Answers.refusal(409, code: HarnessErrorCode.alreadyApplied, action: "reload"))
        await fixture.transport.push(Answers.json(applied))
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "other"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "Hi."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]))

        await session.send(TurnFields(kind: .send, content: "again"))
        for await state in session.controller.$view.values where state.messages.last?.id == "msg_6" && state.status == .idle { break }

        let requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.get, .turn, .turn, .get, .follow])
        let nonces = requests.filter { $0.route == .turn }.map { $0.json["clientRequestId"] as? String }
        #expect(nonces.count == 2 && nonces[0] != nil && nonces[0] == nonces[1])
        let follow = try #require(requests.last)
        #expect(follow.json["runId"] as? String == "run_3")
        #expect(follow.headers[HarnessHeader.instance] == "other")
        #expect(session.state.messages.map(\.id) == ["u1", "u2", "msg_6"])
        #expect(session.state.status == .idle)
        #expect(session.state.error == nil)
        #expect(session.open.failure == nil)
    }

    @Test func aStoredChatOpenedWhileItsReplyRunsKeepsTheTitleTheUserSet() async throws {
        // The user renamed the chat while its reply ran.
        let window: [String: Any] = summary(title: "Dogs", titleState: "manual").merging([
            "revision": "rev-2", "presetId": NSNull(), "flagged": false,
            "activeRun": ["runId": "run_3", "expiresAt": "2999-01-01T00:00:00Z", "instance": "i"],
            "messages": [["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"]],
            "hasOlder": false,
        ]) { $1 }
        let (end, endRun) = AsyncStream<Void>.makeStream()
        // Followed from its start, the run replays the chat as it started and
        // the title it generated before the rename.
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(window), heldRun([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "STATE_SNAPSHOT", "snapshot": ["thread": summary(messageCount: 2), "queue": [], "rateLimit": ["kind": NSNull()]]],
            ["type": "STATE_DELTA", "threadId": threadId, "delta": [
                ["op": "replace", "path": "/thread/title", "value": "Cats"],
                ["op": "replace", "path": "/thread/titleState", "value": "generated"],
            ]],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "Half"],
        ], then: [
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ], until: end)])
        let session = fixture.session

        #expect(try await session.openChat(threadId, local: false) == .opened)
        for await state in session.controller.$view.values where state.messages.last?.id == "msg_6" { break }

        #expect(session.state.snapshot.thread?.title == "Dogs")
        #expect(session.state.snapshot.thread?.titleState.value1 == .manual)
        #expect(session.state.snapshot.thread?.messageCount == 2)
        endRun.yield(())
        for await state in session.controller.$view.values where state.status == .idle { break }
        #expect(await fixture.transport.requests.map(\.route) == [.get, .follow])
    }

    @Test func olderMessagesAreReadPastAPageThisClientShowsNothingOf() async throws {
        func page(_ messages: [[String: Any]], hasOlder: Bool) -> [String: Any] {
            summary().merging(["revision": "rev-1", "presetId": NSNull(), "flagged": false, "messages": messages, "hasOlder": hasOlder]) { $1 }
        }
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(page([["id": "u3", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "third question"]], hasOlder: true)),
            Answers.json(page([["id": "n2", "role": "narrator", "createdAt": "2026-01-01T00:00:00Z", "content": "a later role"]], hasOlder: true)),
            Answers.json(page([["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"]], hasOlder: false)),
        ])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        try await session.older()
        #expect(session.state.messages.map(\.id) == ["u1", "u3"])
        #expect(!session.state.hasOlder)
        #expect(await fixture.transport.requests.map { $0.json["before"] as? String } == [nil, "u3", "n2"])
    }

    @Test func aStoredChatReadAgainAfterAReplyLoadsNoMessagesBeforeThoseShown() async throws {
        func question(_ id: String, _ content: String) -> [String: Any] {
            ["id": id, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": content]
        }
        func reply(_ id: String, _ content: String) -> [String: Any] {
            ["id": id, "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "timeline": [["id": "\(id)_content_0", "type": "content", "content": content]]]
        }
        let marker: [String: Any] = [
            "id": "c1", "role": "compaction", "createdAt": "2026-01-01T00:00:02Z", "content": "## Goals and context\nOne question.",
            "compaction": ["messages": 2, "startedAt": 1767225600000, "endedAt": 1767225601000, "model": "gpt-oss-120b", "version": 2],
        ]
        let (u2, a2, u3) = (question("u2", "second question"), reply("a2", "second answer"), question("u3", "third question"))
        let stored = [question("u1", "first question"), reply("a1", "first answer"), marker, u2, a2, u3, reply("msg_3", "Third answer.")]
        // The harness once the reply is stored, which reports the change. It
        // shows the chat in windows of its latest three messages, and the
        // messages before one in pages of three.
        let harness: ScriptedTransport.Answer = { request in
            switch request.route {
            case .list:
                return try Answers.json(["threads": [summary(messageCount: 6)], "nextCursor": NSNull()])(request)
            case .changes:
                return try Answers.json(["chats": "c2", "profile": "p2", "projects": "j2"])(request)
            case .profileGet:
                return try Answers.json([:])(request)
            default:
                let before = request.json["before"] as? String
                let end = before.flatMap { id in stored.firstIndex { $0["id"] as? String == id } } ?? stored.count
                return try Answers.json(summary(messageCount: 6).merging([
                    "revision": "rev-2", "presetId": NSNull(), "flagged": false,
                    "messages": Array(stored[max(0, end - 3)..<end]), "hasOlder": end > 3,
                ]) { $1 })(request)
            }
        }
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(signedInSession), Answers.json([:]),
            Answers.json(summary(messageCount: 4).merging([
                "revision": "rev-1", "presetId": NSNull(), "flagged": false, "messages": [marker, u2, a2], "hasOlder": true,
            ]) { $1 }),
        ])
        try await fixture.account.refresh()
        try #require(fixture.account.keyReady)
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "MESSAGES_SNAPSHOT", "messages": [u2, a2, u3], "hasOlder": true],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_3", "role": "assistant", "delta": "Third answer."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": ["messages": [["id": "msg_3", "isInterrupted": false]]]],
        ]))
        // The chats are listed as the reply ends and again once the change
        // is reported, around the chat's two reads.
        for _ in 0..<6 { await fixture.transport.push(harness) }
        #expect(await session.send(TurnFields(kind: .send, content: "third question")))
        try #require(session.state.messages.map(\.id) == ["u2", "a2", "u3", "msg_3"])

        await fixture.account.checkChanges()
        try #require(fixture.account.chatRevision == "c2")
        await session.refreshIfChanged()

        #expect(session.state.messages.map(\.id) == ["u2", "a2", "u3", "msg_3"])
        #expect(session.state.markers.mapValues(\.id) == ["u2": "c1"])
        #expect(session.state.hasOlder)
        let reads = await fixture.transport.requests.filter { $0.route == .get }.dropFirst()
        #expect(reads.map { $0.json["before"] as? String } == [nil, "a2"])
    }

    @Test(arguments: [false, true], [false, true])
    func deletingAReplyDoesNotMarkTheRemainingQuestionAsFailed(local: Bool, failedReply: Bool) async throws {
        let question: [String: Any] = ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Keep this question"]
        let reply: [String: Any] = ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "Delete this reply", "isError": failedReply]
        func window(_ messages: [[String: Any]]) -> [String: Any] {
            summary(messageCount: messages.count).merging([
                "revision": "rev-\(messages.count)", "presetId": NSNull(), "flagged": false,
                "messages": messages, "hasOlder": false,
            ]) { $1 }
        }
        let fixture = Fixture(userId: local ? nil : "user-1", answers: [])
        let session = fixture.session
        if local {
            let stored = try #require(StoredThread(json: record(messages: [question, reply])))
            _ = try await session.device.add(stored, originals: [:])
        } else {
            await fixture.transport.push(Answers.json(window([question, reply])))
        }
        #expect(try await session.openChat(threadId, local: local) == .opened)
        #expect(session.hasUnfinishedReply == failedReply)

        await fixture.transport.push(Answers.json(local ? ["thread": record(messages: [question])] : window([question])))
        await fixture.transport.hold()
        let deletion = Task { try await session.deleteMessage(at: 1) }
        await fixture.transport.arrived()
        #expect(session.state.messages.map(\.id) == ["u1"])
        #expect(!session.hasUnfinishedReply)
        await fixture.transport.release()
        try await deletion.value

        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .messageDelete)
        #expect(request.json["messageId"] as? String == "a1")
        #expect(session.state.messages.map(\.id) == ["u1"])
        #expect(!session.hasUnfinishedReply)
        #expect(session.open.failure == nil)
        #expect(session.state.error == nil)

        if !local { await fixture.transport.push(Answers.json(window([question]))) }
        let reopened = ChatSession(account: fixture.account, device: session.device, cache: ChatListCache(directory: nil), receipts: nil)
        #expect(try await reopened.openChat(threadId, local: local) == .opened)
        #expect(reopened.state.messages.map(\.id) == ["u1"])
        #expect(!reopened.hasUnfinishedReply)
    }

    @Test func theOnlyLoadedMessageCanBeDeletedWhileOlderMessagesRemain() async throws {
        func page(_ message: [String: Any], hasOlder: Bool) -> [String: Any] {
            summary(messageCount: hasOlder ? 2 : 1).merging([
                "revision": hasOlder ? "rev-1" : "rev-2", "presetId": NSNull(), "flagged": false,
                "messages": [message], "hasOlder": hasOlder,
            ]) { $1 }
        }
        let question: [String: Any] = ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Keep this question"]
        let reply: [String: Any] = ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "Delete this reply"]
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(page(reply, hasOlder: true)),
            Answers.json(page(question, hasOlder: false)),
        ])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        #expect(session.state.messages.map(\.id) == ["a1"])
        try #require(session.state.hasOlder)

        try await session.deleteMessage(at: 0)
        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .messageDelete)
        #expect(request.json["threadId"] as? String == threadId)
        #expect(request.json["messageId"] as? String == "a1")
        #expect(session.state.messages.map(\.id) == ["u1"])
        #expect(session.state.messages.first?.content == "Keep this question")
        #expect(!session.state.hasOlder)
        #expect(!session.hasUnfinishedReply)

        try await session.deleteMessage(at: 0)
        #expect(await fixture.transport.requests.map(\.route) == [.get, .messageDelete])
        #expect(session.state.messages.map(\.id) == ["u1"])
    }

    @Test func answersPickedWhileOneIsSavingAreSavedTogetherOnceItReturns() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        let question: [String: Any] = ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Quiz me"]
        let stored = try #require(StoredThread(json: record(messages: [question, questionsReply()])))
        _ = try await session.device.add(stored, originals: [:])
        #expect(try await session.openChat(threadId, local: true) == .opened)
        #expect(session.acceptsAnswers)

        await fixture.transport.push(Answers.json(["thread": record(messages: [question, questionsReply(answers: ["q1": ["b"]])])]))
        await fixture.transport.push(Answers.json(["thread": record(messages: [question, questionsReply(answers: ["q2": ["x", "y"]])])]))
        await fixture.transport.hold()
        session.answer(toolCallId: "q", questionId: "q1", optionIds: ["b"])
        await fixture.transport.arrived()
        // What is picked while the first write is under way shows at once,
        // and is saved once it returns, with the latest pick of each question.
        session.answer(toolCallId: "q", questionId: "q2", optionIds: ["x"])
        session.answer(toolCallId: "q", questionId: "q2", optionIds: ["x", "y"])
        session.answer(toolCallId: "q", questionId: "q1", optionIds: nil)
        #expect(session.answers(toolCallId: "q") == QuestionAnswers(picked: ["q2": ["x", "y"]]))
        #expect(session.answerSaveStatus(toolCallId: "q") == .saving)
        await fixture.transport.release()
        try await session.answersSaved(threadId)

        let requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.messageAnswer, .messageAnswer])
        let first = try #require(requests.first)
        #expect(first.json["local"] as? Bool == true)
        #expect(first.json["thread"] != nil)
        #expect(first.json["key"] == nil)
        #expect(first.json["messageId"] as? String == "a1")
        #expect(first.json["toolCallId"] as? String == "q")
        #expect(first.json["answers"] as? [String: [String]] == ["q1": ["b"]])
        let second = try #require(requests.last?.json["answers"] as? [String: Any])
        #expect(second["q2"] as? [String] == ["x", "y"])
        #expect(second["q1"] is NSNull)

        // The chat shows, and this device stores, the answers as saved.
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        #expect(session.answers(toolCallId: "q") == QuestionAnswers(picked: ["q2": ["x", "y"]]))
        #expect(session.state.messages.last?.timeline?.first?.answers?.additionalProperties == ["q2": ["x", "y"]])
        let saved = try #require(try await session.device.get(threadId))
        let block = saved.messages.last?.objectValue?["timeline"]?.arrayValue?.first?.objectValue
        #expect(block?["answers"] == .object(["q2": .array([.string("x"), .string("y")])]))
    }

    @Test func answersToAWidgetTheChatNoLongerHoldsAreDroppedAndTheChatIsReadAgain() async throws {
        let question: [String: Any] = ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Quiz me"]
        let window: [String: Any] = summary(messageCount: 2).merging([
            "revision": "rev-1", "presetId": NSNull(), "flagged": false,
            "messages": [question, questionsReply()], "hasOlder": false,
        ]) { $1 }
        let (rereads, reread) = AsyncStream<HarnessRoute>.makeStream()
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(window),
            Answers.refusal(409, code: HarnessErrorCode.revisionConflict, action: "reload"),
            { request in
                reread.yield(request.route)
                return try Answers.json(window)(request)
            },
        ])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        session.answer(toolCallId: "q", questionId: "q1", optionIds: ["a"])
        #expect(session.answers(toolCallId: "q") == QuestionAnswers(picked: ["q1": ["a"]]))
        try await session.answersSaved(threadId)

        let answer = try #require(await fixture.transport.requests.dropFirst().first)
        #expect(answer.route == .messageAnswer)
        #expect(answer.json["key"] as? String != nil)
        #expect(answer.json["local"] == nil)
        #expect(answer.json["answers"] as? [String: [String]] == ["q1": ["a"]])
        #expect(session.answers(toolCallId: "q") == QuestionAnswers())
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        #expect(session.open.failure == nil)
        var routes = rereads.makeAsyncIterator()
        #expect(await routes.next() == .get)
    }

    @Test func submittedAnswersAreAMessageOfTheirOwn() async throws {
        let question: [String: Any] = ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Quiz me"]
        let window: [String: Any] = summary(messageCount: 2).merging([
            "revision": "rev-1", "presetId": NSNull(), "flagged": false,
            "messages": [question, questionsReply(answers: ["q1": ["b"]])], "hasOlder": false,
        ]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(window)])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        #expect(QuestionAnswering.differ(QuestionAnswers(picked: ["q1": ["b"]]), from: session.sentAnswers(toolCallId: "q")))

        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]))
        await fixture.transport.hold()
        let submitted = Task { await session.submitAnswers(in: threadId) }
        await fixture.transport.arrived()
        // The message shows the answers it sends, without text of its own.
        let sent = try #require(session.state.messages.last)
        #expect(sent.role.value1 == .user)
        #expect(sent.content == "")
        #expect(sent.answers?.first?.questions.map(\.answered) == [true, false])
        #expect(sent.answers?.first?.questions.first?.selected.map(\.label) == ["Paris"])
        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        #expect(turn.json["kind"] as? String == "send")
        #expect(turn.json["content"] == nil)
        await fixture.transport.release()
        #expect(await submitted.value)
    }

    /// A chat whose reply asks the two questions, with the answers given
    /// saved, as its store answers with it: a stored chat's window, or the
    /// thread of a chat on this device.
    private static func questionsChat(local: Bool, answers: [String: [String]]? = nil, written: [String: String]? = nil) -> [String: Any] {
        let question: [String: Any] = ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Quiz me"]
        let messages = [question, questionsReply(answers: answers, written: written)]
        guard !local else { return ["thread": record(messages: messages)] }
        return summary(messageCount: 2).merging(["revision": "rev-1", "presetId": NSNull(), "flagged": false, "messages": messages, "hasOlder": false]) { $1 }
    }

    /// A session that shows a chat whose reply asks the two questions, with
    /// the answers given saved: an account's stored chat, or a signed-out
    /// caller's chat on this device. The harness takes written answers
    /// unless its features say otherwise.
    private static func showingQuestions(
        local: Bool = false,
        answers: [String: [String]]? = nil,
        written: [String: String]? = nil,
        features: [String: Bool] = ["writtenAnswers": true]
    ) async throws -> Fixture {
        let chat = questionsChat(local: local, answers: answers, written: written)
        var opened = signedInSession.merging(["features": features]) { $1 }
        if local { opened["user"] = ["id": "", "anonymous": true] }
        let fixture = Fixture(userId: local ? nil : "user-1", answers: local ? [Answers.json(opened)] : [Answers.json(opened), Answers.json(chat)])
        _ = try await fixture.account.loadedSession()
        if local {
            let thread = try #require(chat["thread"] as? [String: Any])
            let stored = try #require(StoredThread(json: thread))
            _ = try await fixture.session.device.add(stored, originals: [:])
        }
        #expect(try await fixture.session.openChat(threadId, local: local) == .opened)
        return fixture
    }

    /// Changes the widget's answers, which the chat's store saves as the
    /// chat given. Gives the answers the widget shows before they are
    /// saved, and the last request sent once they are: the one that saves
    /// them, when the change sends one.
    private static func change(_ fixture: Fixture, savedAs saved: [String: Any], _ make: () -> Void) async throws -> (shown: QuestionAnswers, request: HarnessRequest) {
        await fixture.transport.push(Answers.json(saved))
        make()
        let shown = try #require(fixture.session.answers(toolCallId: "q"))
        try await fixture.session.answersSaved(threadId)
        return (shown, try #require(await fixture.transport.requests.last))
    }

    @Test(arguments: [true, false])
    func anAnswerTheUserWritesIsSavedAsWrittenAlone(local: Bool) async throws {
        let fixture = try await Self.showingQuestions(local: local)
        let session = fixture.session
        #expect(session.takesWrittenAnswers)

        let saving = try await Self.change(fixture, savedAs: Self.questionsChat(local: local, written: ["q2": "and 5"])) {
            session.write(toolCallId: "q", questionId: "q2", text: " and 5\n")
        }
        // What the user wrote shows at once, without the white space around
        // it, and names its question in written alone.
        #expect(saving.shown == QuestionAnswers(written: ["q2": "and 5"]))
        #expect(saving.request.route == .messageAnswer)
        #expect(saving.request.json["messageId"] as? String == "a1")
        #expect(saving.request.json["toolCallId"] as? String == "q")
        #expect(saving.request.json["written"] as? NSDictionary == ["q2": "and 5"])
        #expect(saving.request.json["answers"] == nil)
        if local {
            #expect(saving.request.json["local"] as? Bool == true)
            #expect(saving.request.json["thread"] != nil)
            #expect(saving.request.json["key"] == nil)
        } else {
            #expect(saving.request.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
            #expect(saving.request.json["local"] == nil)
            #expect(saving.request.json["thread"] == nil)
        }

        // The chat shows, and this device stores, the answer as saved.
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        let call = try #require(session.state.messages.last?.timeline?.first)
        #expect(call.written?.additionalProperties == ["q2": "and 5"])
        #expect(call.answers == nil)
        #expect(session.answers(toolCallId: "q") == QuestionAnswers(written: ["q2": "and 5"]))
        if local {
            let stored = try #require(try await session.device.get(threadId))
            let block = stored.messages.last?.objectValue?["timeline"]?.arrayValue?.first?.objectValue
            #expect(block?["written"] == .object(["q2": .string("and 5")]))
        }
    }

    @Test func aSingleChoiceQuestionTakesAnOptionOrAWrittenAnswerAndAnyOtherTakesBoth() async throws {
        let fixture = try await Self.showingQuestions(answers: ["q1": ["b"], "q2": ["x"]])
        let session = fixture.session

        // Writing an answer to a single-choice question forgets its option.
        let wrote = try await Self.change(fixture, savedAs: Self.questionsChat(local: false, answers: ["q2": ["x"]], written: ["q1": "Marseille"])) {
            session.write(toolCallId: "q", questionId: "q1", text: "Marseille")
        }
        #expect(wrote.shown == QuestionAnswers(picked: ["q2": ["x"]], written: ["q1": "Marseille"]))
        #expect(wrote.request.json["written"] as? NSDictionary == ["q1": "Marseille"])
        #expect(wrote.request.json["answers"] as? NSDictionary == ["q1": NSNull()])

        // Picking an option of it takes back what was written.
        let picked = try await Self.change(fixture, savedAs: Self.questionsChat(local: false, answers: ["q1": ["a"], "q2": ["x"]])) {
            session.answer(toolCallId: "q", questionId: "q1", optionIds: ["a"])
        }
        #expect(picked.shown == QuestionAnswers(picked: ["q1": ["a"], "q2": ["x"]]))
        #expect(picked.request.json["answers"] as? NSDictionary == ["q1": ["a"]])
        #expect(picked.request.json["written"] as? NSDictionary == ["q1": NSNull()])

        // A checklist keeps what the user wrote beside its options, and each
        // is saved without the other.
        let added = try await Self.change(fixture, savedAs: Self.questionsChat(local: false, answers: ["q1": ["a"], "q2": ["x"]], written: ["q2": "and 5"])) {
            session.write(toolCallId: "q", questionId: "q2", text: "and 5")
        }
        #expect(added.shown == QuestionAnswers(picked: ["q1": ["a"], "q2": ["x"]], written: ["q2": "and 5"]))
        #expect(added.request.json["written"] as? NSDictionary == ["q2": "and 5"])
        #expect(added.request.json["answers"] == nil)
        let ticked = try await Self.change(fixture, savedAs: Self.questionsChat(local: false, answers: ["q1": ["a"], "q2": ["x", "y"]], written: ["q2": "and 5"])) {
            session.answer(toolCallId: "q", questionId: "q2", optionIds: ["x", "y"])
        }
        #expect(ticked.shown == QuestionAnswers(picked: ["q1": ["a"], "q2": ["x", "y"]], written: ["q2": "and 5"]))
        #expect(ticked.request.json["answers"] as? NSDictionary == ["q2": ["x", "y"]])
        #expect(ticked.request.json["written"] == nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func optionsAndWrittenAnswersGivenWhileOneIsSavingAreSavedTogether(writesLast: Bool) async throws {
        let fixture = try await Self.showingQuestions()
        let session = fixture.session
        let given = writesLast
            ? QuestionAnswers(picked: ["q2": ["x", "y"]], written: ["q1": "Marseille", "q2": "and 5"])
            : QuestionAnswers(picked: ["q1": ["a"], "q2": ["x", "y"]], written: ["q2": "and 5"])
        await fixture.transport.push(Answers.json(Self.questionsChat(local: false, answers: ["q2": ["x"]])))
        await fixture.transport.push(Answers.json(Self.questionsChat(local: false, answers: given.picked, written: given.written)))
        await fixture.transport.hold()
        session.answer(toolCallId: "q", questionId: "q2", optionIds: ["x"])
        await fixture.transport.arrived()
        session.answer(toolCallId: "q", questionId: "q2", optionIds: ["x", "y"])
        session.write(toolCallId: "q", questionId: "q2", text: "and 5")
        // The single-choice question keeps the later of its option and what
        // the user wrote.
        if writesLast {
            session.answer(toolCallId: "q", questionId: "q1", optionIds: ["a"])
            session.write(toolCallId: "q", questionId: "q1", text: "Marseille")
        } else {
            session.write(toolCallId: "q", questionId: "q1", text: "Marseille")
            session.answer(toolCallId: "q", questionId: "q1", optionIds: ["a"])
        }
        #expect(session.answers(toolCallId: "q") == given)
        await fixture.transport.release()
        try await session.answersSaved(threadId)

        let requests = await fixture.transport.requests.filter { $0.route == .messageAnswer }
        try #require(requests.count == 2)
        #expect(requests[0].json["answers"] as? NSDictionary == ["q2": ["x"]])
        #expect(requests[0].json["written"] == nil)
        // One request saves what was given meanwhile, and names no option
        // beside a written answer for the single-choice question.
        let options: NSDictionary = writesLast ? ["q1": NSNull(), "q2": ["x", "y"]] : ["q1": ["a"], "q2": ["x", "y"]]
        let written: NSDictionary = writesLast ? ["q1": "Marseille", "q2": "and 5"] : ["q1": NSNull(), "q2": "and 5"]
        #expect(requests[1].json["answers"] as? NSDictionary == options)
        #expect(requests[1].json["written"] as? NSDictionary == written)
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        #expect(session.answers(toolCallId: "q") == given)
    }

    @Test func aWrittenAnswerTakenBackIsSavedAsNullAndOneUnchangedOrBlankIsNotSaved() async throws {
        let fixture = try await Self.showingQuestions(written: ["q2": "and 5"])
        let session = fixture.session

        session.write(toolCallId: "q", questionId: "q2", text: "and 5")
        session.write(toolCallId: "q", questionId: "q2", text: "  and 5\n")
        session.write(toolCallId: "q", questionId: "q1", text: " \n")
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        try await session.answersSaved(threadId)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .get])

        let takenBack = try await Self.change(fixture, savedAs: Self.questionsChat(local: false)) {
            session.write(toolCallId: "q", questionId: "q2", text: "  ")
        }
        #expect(takenBack.shown == QuestionAnswers())
        #expect(takenBack.request.json["written"] as? NSDictionary == ["q2": NSNull()])
        #expect(takenBack.request.json["answers"] == nil)
        #expect(session.state.messages.last?.timeline?.first?.written == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrittenAnswerIsSentWithTheNextMessageAndNotAgainUntilItChanges() async throws {
        let fixture = try await Self.showingQuestions(answers: ["q2": ["y"]], written: ["q1": "Marseille"])
        let session = fixture.session
        #expect(QuestionAnswering.differ(try #require(session.answers(toolCallId: "q")), from: session.sentAnswers(toolCallId: "q")))

        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]))
        await fixture.transport.hold()
        let submitted = Task { await session.submitAnswers(in: threadId) }
        await fixture.transport.arrived()
        // The message shows the question answered in writing as answered,
        // with what the user wrote.
        let questions = try #require(session.state.messages.last?.answers?.first?.questions)
        #expect(questions.map(\.answered) == [true, true])
        #expect(questions.map(\.written) == ["Marseille", nil])
        #expect(questions.map { $0.selected.map(\.label) } == [[], ["3"]])
        await fixture.transport.release()
        #expect(await submitted.value)

        #expect(!QuestionAnswering.differ(try #require(session.answers(toolCallId: "q")), from: session.sentAnswers(toolCallId: "q")))
        _ = try await Self.change(fixture, savedAs: Self.questionsChat(local: false, answers: ["q2": ["y"]], written: ["q1": "Toulouse"])) {
            session.write(toolCallId: "q", questionId: "q1", text: "Toulouse")
        }
        #expect(QuestionAnswering.differ(try #require(session.answers(toolCallId: "q")), from: session.sentAnswers(toolCallId: "q")))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func whatTheUserTypedIsSavedBeforeTheTurnThatSendsIt(submitsAnswers: Bool) async throws {
        let fixture = try await Self.showingQuestions()
        let session = fixture.session
        session.typedAnswers.type(" Marseille", in: questionsWidget, questionId: "q1")
        // Typing saves nothing.
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        #expect(session.answers(toolCallId: "q") == QuestionAnswers())

        await fixture.transport.push(Answers.json(Self.questionsChat(local: false, written: ["q1": "Marseille"])))
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]))
        await fixture.transport.hold()
        let sending = Task {
            if submitsAnswers { return await session.submitAnswers(in: threadId) }
            return await session.send(TurnFields(kind: .send, content: "And this"))
        }
        await fixture.transport.arrived()
        // The turn waits for what was typed to be saved, and its message
        // shows it among the answers it sends.
        #expect(await fixture.transport.requests.map(\.route) == [.session, .get, .messageAnswer])
        #expect(session.typedAnswers.texts.isEmpty)
        let questions = try #require(session.state.messages.last?.answers?.first?.questions)
        #expect(questions.map(\.answered) == [true, false])
        #expect(questions.map(\.written) == ["Marseille", nil])
        await fixture.transport.release()
        #expect(await sending.value)

        let requests = await fixture.transport.requests
        try #require(requests.map(\.route) == [.session, .get, .messageAnswer, .turn])
        #expect(requests[2].json["written"] as? NSDictionary == ["q1": "Marseille"])
        #expect(requests[2].json["answers"] == nil)
        #expect(requests[3].json["kind"] as? String == "send")
        #expect(requests[3].json["content"] as? String == (submitsAnswers ? nil : "And this"))
    }

    @Test func whatTheUserTypedIsSavedWhenTheyLeaveItsFieldAndForgottenForAnOptionOfASingleChoiceQuestion() async throws {
        let fixture = try await Self.showingQuestions()
        let session = fixture.session
        session.typedAnswers.type("and 5", in: questionsWidget, questionId: "q2")
        let left = try await Self.change(fixture, savedAs: Self.questionsChat(local: false, written: ["q2": "and 5"])) {
            session.writeTyped(toolCallId: "q", questionId: "q2")
        }
        #expect(left.request.json["written"] as? NSDictionary == ["q2": "and 5"])
        #expect(left.request.json["answers"] == nil)
        #expect(session.typedAnswers.texts.isEmpty)
        // A field left as it was saved saves nothing.
        session.typedAnswers.type("and 5 ", in: questionsWidget, questionId: "q2")
        session.writeTyped(toolCallId: "q", questionId: "q2")
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        #expect(session.typedAnswers.texts.isEmpty)

        // An option of a single-choice question replaces what the user was
        // typing in answer to it, and leaves what is typed in another field.
        session.typedAnswers.type("Marseille", in: questionsWidget, questionId: "q1")
        session.typedAnswers.type("and 7", in: questionsWidget, questionId: "q2")
        let picked = try await Self.change(fixture, savedAs: Self.questionsChat(local: false, answers: ["q1": ["a"]], written: ["q2": "and 5"])) {
            session.answer(toolCallId: "q", questionId: "q1", optionIds: ["a"])
        }
        #expect(picked.request.json["answers"] as? NSDictionary == ["q1": ["a"]])
        #expect(picked.request.json["written"] == nil)
        #expect(session.typedAnswers.texts == [questionsWidget: ["q2": "and 7"]])
        session.writeTyped(toolCallId: "q", questionId: "q1")
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
    }

    @Test func aHarnessThatTakesNoWrittenAnswersIsSentNone() async throws {
        let fixture = try await Self.showingQuestions(written: ["q1": "Marseille"], features: [:])
        let session = fixture.session
        #expect(!session.takesWrittenAnswers)

        session.write(toolCallId: "q", questionId: "q2", text: "and 5")
        session.typedAnswers.type("Toulouse", in: questionsWidget, questionId: "q1")
        session.writeTyped(toolCallId: "q", questionId: "q1")
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        #expect(session.answers(toolCallId: "q") == QuestionAnswers(written: ["q1": "Marseille"]))

        // An option picked of a single-choice question the chat holds a
        // written answer to is saved without naming it in written.
        let picked = try await Self.change(fixture, savedAs: Self.questionsChat(local: false, answers: ["q1": ["a"]])) {
            session.answer(toolCallId: "q", questionId: "q1", optionIds: ["a"])
        }
        #expect(picked.request.json["answers"] as? NSDictionary == ["q1": ["a"]])
        #expect(picked.request.json["written"] == nil)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .get, .messageAnswer])
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrittenAnswerToAQuestionTheChatNoLongerAsksIsDroppedWithWhatIsTypedInItsWidget() async throws {
        let fixture = try await Self.showingQuestions()
        let session = fixture.session
        let (rereads, reread) = AsyncStream<HarnessRoute>.makeStream()
        let stored = Answers.json(Self.questionsChat(local: false))
        await fixture.transport.push(Answers.refusal(409, code: HarnessErrorCode.revisionConflict, action: "reload"))
        await fixture.transport.push { request in
            reread.yield(request.route)
            return try stored(request)
        }
        session.write(toolCallId: "q", questionId: "q1", text: "Marseille")
        // What the user types in the widget before the chat refuses it goes
        // with its answers.
        session.typedAnswers.type("and 5", in: questionsWidget, questionId: "q2")
        #expect(session.answers(toolCallId: "q") == QuestionAnswers(written: ["q1": "Marseille"]))
        try await session.answersSaved(threadId)

        let refused = try #require(await fixture.transport.requests.first { $0.route == .messageAnswer })
        #expect(refused.json["written"] as? NSDictionary == ["q1": "Marseille"])
        #expect(session.answers(toolCallId: "q") == QuestionAnswers())
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        #expect(session.typedAnswers.texts.isEmpty)
        #expect(session.open.failure == nil)
        var routes = rereads.makeAsyncIterator()
        #expect(await routes.next() == .get)
    }

    @Test func aWrittenAnswerThatCouldNotBeSavedIsKeptToTryAgain() async throws {
        let fixture = try await Self.showingQuestions(answers: ["q1": ["b"]])
        let session = fixture.session
        await fixture.transport.push(Answers.refusal(500, code: "INTERNAL", action: "retry"))
        session.write(toolCallId: "q", questionId: "q1", text: "Marseille")
        await #expect(throws: HarnessError.self) { try await session.answersSaved(threadId) }
        #expect(session.answerSaveStatus(toolCallId: "q") == .failed)
        #expect(session.answers(toolCallId: "q") == QuestionAnswers(written: ["q1": "Marseille"]))

        await fixture.transport.push(Answers.json(Self.questionsChat(local: false, written: ["q1": "Marseille"])))
        session.retryAnswers()
        try await session.answersSaved(threadId)

        let requests = await fixture.transport.requests.filter { $0.route == .messageAnswer }
        try #require(requests.count == 2)
        for request in requests {
            #expect(request.json["written"] as? NSDictionary == ["q1": "Marseille"])
            #expect(request.json["answers"] as? NSDictionary == ["q1": NSNull()])
        }
        #expect(session.answerSaveStatus(toolCallId: "q") == nil)
        #expect(session.answers(toolCallId: "q") == QuestionAnswers(written: ["q1": "Marseille"]))
    }

    @Test func aForkOpensOnceItsOpeningReturnsUnlessTheViewMoved() async throws {
        let forkId = "0000000000002_00000000-0000-4000-8000-000000000002"
        func window(_ id: String) -> [String: Any] {
            summary(id: id).merging([
                "revision": "rev-1", "presetId": NSNull(), "flagged": false,
                "messages": [["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"]],
                "hasOlder": false,
            ]) { $1 }
        }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(window(threadId)), Answers.json(summary(id: forkId)), Answers.json(window(forkId))])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        var shownWhileOpening: String?
        let forked = try await session.fork(at: 0) { _ in shownWhileOpening = session.open.id }
        #expect(forked == forkId)
        #expect(shownWhileOpening == threadId)
        #expect(session.open.id == forkId)

        await fixture.transport.push(Answers.json(summary(id: "0000000000003_00000000-0000-4000-8000-000000000003")))
        let moved = try await session.fork(at: 0) { _ in session.newChat() }
        #expect(moved == nil)
        #expect(session.open.id == nil)
        #expect(await fixture.transport.requests.map(\.route) == [.get, .fork, .get, .fork])
    }

    @Test func aRefusedTurnLeavesTheChatAsItWasWithTheError() async throws {
        let fixture = Fixture(answers: [Answers.refusal(429, code: "QUOTA_EXHAUSTED", action: "wait")])
        let session = fixture.session
        session.newChat()
        #expect(!(await session.send(TurnFields(kind: .send, content: "hello"))))
        #expect(session.state.error?.code == "QUOTA_EXHAUSTED")
        #expect(session.state.error?.action == .wait)
        #expect(session.state.status == .error)
        // The question stays, to be sent again, and the chat is kept on the
        // device from it.
        #expect(session.state.messages.map { $0.content } == ["hello"])
        #expect(session.open.unsaved == nil)
        #expect(session.controller.pending?.input.content == "hello")
        #expect(try await session.device.get(session.open.id!)?.messages.count == 1)
    }

    /// A message the free plan refused as too long says whether it was the
    /// chat's first, which a new chat would refuse as well.
    @Test func aMessageRefusedAsTooLongSaysWhetherItWasTheChatsFirst() async throws {
        let tooLong = Answers.json(413, #"{"error":{"code":"CONTEXT_TOO_LARGE","message":"refused","action":"revise","kind":"free_chat"}}"#)
        let fixture = try await Self.answeredChat()
        let session = fixture.session
        let viewModel = ChatViewModel(session: session)
        await fixture.transport.push(tooLong)
        #expect(!(await session.send(TurnFields(kind: .send, content: "And then?"))))
        #expect(session.state.error?.kind == "free_chat")
        #expect(!viewModel.lastTurnSentFirstMessage)

        session.newChat()
        await fixture.transport.push(tooLong)
        #expect(!(await session.send(TurnFields(kind: .send, content: "hello"))))
        #expect(session.state.error?.kind == "free_chat")
        #expect(viewModel.lastTurnSentFirstMessage)
    }

    @Test func aChatOnThisDeviceSendsWhileTheAccountsKeyIsRefused() async throws {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(signedInSession), Answers.refusal(409, code: HarnessErrorCode.keyMismatch, action: "unlock")])
        let session = fixture.session
        // A chat on this device sends with the settings this device kept,
        // while a stored chat waits for the account's.
        session.newChat(local: true)
        #expect(session.sendBlock == nil)
        session.newChat(local: false)
        #expect(session.sendBlock == .loading)
        try await fixture.account.refresh()
        #expect(fixture.account.keyLocked)
        #expect(session.sendBlock == .locked)
        session.newChat(local: true)
        #expect(session.sendBlock == nil)
        // A stored chat opened from this one would wait for the key.
        #expect(session.sendBlock(onDevice: false) == .locked)
        session.newChat(local: false)
        session.setTemporary(true)
        #expect(session.sendBlock == nil)
    }

    @Test func aStoredChatWaitsForSettingsThatFailedToLoad() async throws {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(signedInSession), Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry")])
        let session = fixture.session
        try await fixture.account.refresh()
        session.newChat(local: false)
        #expect(session.sendBlock == .failed)
        session.newChat(local: true)
        #expect(session.sendBlock == nil)
    }

    @Test func anAccountSignedOutOfSendsNothingMore() async throws {
        let fixture = Fixture(userId: "user", answers: [])
        fixture.account.dispose()
        await #expect(throws: CancellationError.self) {
            let _: RawJSON = try await fixture.account.post(.session, keyless: true)
        }
        #expect(await fixture.transport.requests.isEmpty)
    }

    @Test func anUploadIsTheAttachmentTheHarnessConvertedItTo() async throws {
        let sessionAnswer: [String: Any] = [
            "protocol": ["version": 1, "minimum": 1], "user": ["id": "", "anonymous": true], "rateLimit": ["kind": NSNull()],
            "models": [], "auto": ["default": "", "levels": []], "defaultModel": "gpt-oss-120b", "widgets": [], "profileDefaults": [:],
            "composer": ["attachments": [["accept": [".txt"], "maxBytes": 1000]], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
            "presets": [], "features": [:],
        ]
        let converted: [String: Any] = ["id": "att_1", "kind": "document", "fileName": "notes.txt", "mimeType": "text/plain", "textContent": "Notes"]
        let fixture = Fixture(answers: [Answers.json(sessionAnswer), Answers.json(["attachment": converted])])
        try await fixture.account.refresh()
        let attachment = try await fixture.session.upload(Data("Notes".utf8), fileName: "notes.txt", mimeType: "text/plain")
        #expect(attachment.id == "att_1")
        #expect(attachment.textContent == "Notes")
        #expect(await fixture.transport.requests.last?.route == .attachmentUpload)
    }

    @Test func aFilePickedBeforeTheSessionLoadsIsCheckedAgainstItOnceItHas() async throws {
        var opened = signedInSession
        opened["user"] = ["id": "", "anonymous": true]
        opened["composer"] = ["attachments": [["accept": [".txt"], "maxBytes": 1000]], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30]
        let converted: [String: Any] = ["id": "att_1", "kind": "document", "fileName": "notes.txt", "mimeType": "text/plain", "textContent": "Notes"]
        let fixture = Fixture(answers: [Answers.json(opened), Answers.json(["attachment": converted])])
        #expect(fixture.account.session == nil)
        let attachment = try await fixture.session.upload(Data("Notes".utf8), fileName: "notes.txt", mimeType: "text/plain")
        #expect(attachment.id == "att_1")
        #expect(await fixture.transport.requests.map(\.route) == [.session, .attachmentUpload])
        #expect(fixture.account.session != nil)
    }

    /// The session of an account whose composer takes text files and images.
    private static let composerSession: [String: Any] = signedInSession.merging([
        "composer": [
            "attachments": [["accept": [".txt"], "maxBytes": 1000], ["accept": [".png"], "maxBytes": 10_000, "imageMaxSide": 100]],
            "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30,
        ],
    ]) { $1 }

    /// Where an upload kept its file as it was uploaded.
    private static let keptFile: [String: Any] = ["id": "att_file", "encryptionKey": "file-key", "storageThreadId": "0000000000002_staged"]

    /// A text file as the harness converts it, with or without where it
    /// kept the file.
    private static func convertedFile(keepingFile: Bool) -> [String: Any] {
        var converted: [String: Any] = ["id": "att_1", "kind": "document", "fileName": "notes.txt", "mimeType": "text/plain", "textContent": "Notes"]
        if keepingFile { converted["original"] = keptFile }
        return converted
    }

    /// Whether the last request, an upload, carried the content key.
    private static func lastUploadCarriedTheKey(_ fixture: Fixture) async throws -> Bool {
        let upload = try #require(await fixture.transport.requests.last)
        #expect(upload.route == .attachmentUpload)
        return String(decoding: upload.body, as: UTF8.self).contains("name=\"key\"")
    }

    @Test func aFileAttachedToAStoredChatUploadsWithTheKeySoItsFileIsKept() async throws {
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(Self.composerSession), Answers.json([:]),
            Answers.json(["attachment": Self.convertedFile(keepingFile: true)]),
        ])
        try await fixture.account.refresh()
        #expect(fixture.account.keyReady)
        fixture.session.newChat(local: false)

        let attachment = try await fixture.session.upload(Data("Notes".utf8), fileName: "notes.txt", mimeType: "text/plain")

        let upload = try #require(await fixture.transport.requests.last)
        #expect(upload.route == .attachmentUpload)
        let key = Data(repeating: 7, count: 32).base64EncodedString()
        #expect(String(decoding: upload.body, as: UTF8.self).contains("name=\"key\"\r\n\r\n\(key)\r\n"))
        #expect(attachment.original == Components.Schemas.OriginalFile(id: "att_file", encryptionKey: "file-key", storageThreadId: "0000000000002_staged"))
    }

    @Test func aFileAChatOnThisDeviceMayTakeAndAnyImageUploadWithoutTheKey() async throws {
        let converted = Answers.json(["attachment": Self.convertedFile(keepingFile: false)])
        let image: [String: Any] = ["id": "att_2", "kind": "image", "fileName": "photo.png", "mimeType": "image/png", "base64": "QUJD"]
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(Self.composerSession), Answers.json([:]), converted, converted, Answers.json(["attachment": image]),
        ])
        try await fixture.account.refresh()
        let session = fixture.session
        let notes = Data("Notes".utf8)

        session.newChat(local: true)
        _ = try await session.upload(notes, fileName: "notes.txt", mimeType: "text/plain")
        #expect(!(try await Self.lastUploadCarriedTheKey(fixture)))

        session.newChat(local: false)
        session.setTemporary(true)
        _ = try await session.upload(notes, fileName: "notes.txt", mimeType: "text/plain")
        #expect(!(try await Self.lastUploadCarriedTheKey(fixture)))

        // An image uploads as the copy models read, so no other is kept.
        session.newChat(local: false)
        _ = try await session.upload(Data("pixels".utf8), fileName: "photo.png", mimeType: "image/png")
        #expect(!(try await Self.lastUploadCarriedTheKey(fixture)))

        // A signed-out caller has no key to send.
        let signedOut = Fixture(answers: [Answers.json(Self.composerSession.merging(["user": ["id": "", "anonymous": true]]) { $1 }), converted])
        signedOut.session.newChat()
        _ = try await signedOut.session.upload(notes, fileName: "notes.txt", mimeType: "text/plain")
        #expect(!(try await Self.lastUploadCarriedTheKey(signedOut)))
    }

    @Test func aFileAttachedBeforeTheAccountsKeyIsUnlockedUploadsWithoutIt() async throws {
        let fixture = Fixture(userId: "user-1", answers: [
            Answers.json(Self.composerSession), Answers.json(["attachment": Self.convertedFile(keepingFile: false)]),
        ])
        #expect(!fixture.account.keyReady)
        fixture.session.newChat(local: false)

        _ = try await fixture.session.upload(Data("Notes".utf8), fileName: "notes.txt", mimeType: "text/plain")

        #expect(!(try await Self.lastUploadCarriedTheKey(fixture)))
    }

    @Test func aTurnOfAStoredChatSendsBackWhereItsUploadKeptTheFile() async throws {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(firstQuestionWindow)])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        let attachment = try Components.Schemas.Attachment(jsonObject: Self.convertedFile(keepingFile: true))
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]))

        #expect(await session.send(TurnFields(kind: .send, content: "Read this", attachments: [.uploaded(attachment)])))

        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        let sent = try #require((turn.json["attachments"] as? [[String: Any]])?.first)
        #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: Self.convertedFile(keepingFile: true)))
    }

    @Test func aChatOnThisDeviceNeitherSendsNorKeepsWhereAnUploadKeptItsFile() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        session.newChat()
        // The file was attached while a stored chat was open.
        let attachment = try Components.Schemas.Attachment(jsonObject: Self.convertedFile(keepingFile: true))
        await fixture.transport.push { request in
            let turn = request.json
            return try Answers.events(deviceRun(id: turn["threadId"] as! String, question: "Read this", questionId: turn["clientRequestId"] as! String))(request)
        }
        await fixture.transport.hold()
        let sending = Task { await session.send(TurnFields(kind: .send, content: "Read this", attachments: [.uploaded(attachment)])) }
        await fixture.transport.arrived()

        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        let sent = try #require((turn.json["attachments"] as? [[String: Any]])?.first)
        #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: Self.convertedFile(keepingFile: false)))
        // Nor does the message this device keeps until the run returns the
        // chat, or what the open chat remembers of the upload.
        let opened = try #require(session.open.id)
        let kept = try #require(try await session.device.get(opened))
        #expect(kept.attachments.map(\.id) == ["att_1"])
        #expect(kept.attachments.first?.original == nil)
        #expect(session.attachments.uploads["att_1"]?.original == nil)
        await fixture.transport.release()
        #expect(await sending.value)
    }

    @Test func aStoredGIFLoadsItsAnimationAndReusesAPickedOriginal() async throws {
        let file = Data("stored GIF".utf8)
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(firstQuestionWindow), { _ in
            HarnessResponse.collected(status: 200, headers: ["content-type": "application/octet-stream"], sealed: true, body: file)
        }])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        let attachment = ChatViewMapping.attachment(Components.Schemas.AttachmentView(
            id: "att_gif", kind: .init(value1: .image), fileName: "movie.jpg", mimeType: "image/jpeg",
            hasOriginal: true, originalMimeType: "image/gif"
        ))
        #expect(attachment.shouldLoadGIF)
        #expect(try await session.image(attachment).data == file)
        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .attachmentGet)
        #expect(request.json["id"] as? String == attachment.id)
        #expect(request.json["original"] as? Bool == true)
        let picked = Data("picked GIF".utf8)
        session.attachments.keepOriginal(attachment.id, AttachmentOriginal(base64: picked.base64EncodedString(), mimeType: "image/gif"))
        #expect(try await session.image(attachment).data == picked)
        #expect(await fixture.transport.requests.count == 2)
    }

    @Test func aResizedGIFShowsAsOneOnlyWhereItsGIFIsHeld() async throws {
        let resized = ChatViewMapping.attachment(Components.Schemas.AttachmentView(
            id: "att_resized", kind: .init(value1: .image), fileName: "movie.gif", mimeType: "image/jpeg"
        ))
        #expect(resized.shouldLoadGIF)
        let cloud = Fixture(userId: "user-1", answers: [Answers.json(firstQuestionWindow)])
        #expect(try await cloud.session.openChat(threadId, local: false) == .opened)
        // The chat service kept only the copy the model was sent.
        #expect(!cloud.session.holdsGIF(resized))
        cloud.session.attachments.keepOriginal(resized.id, AttachmentOriginal(base64: "R0lGOA==", mimeType: "image/gif"))
        #expect(cloud.session.holdsGIF(resized))

        let device = Fixture(answers: [])
        _ = try await device.session.device.add(StoredThread(json: record(messages: []))!, originals: [:])
        device.session.list.reloadDevice()
        #expect(try await device.session.openChat(threadId, local: true) == .opened)
        #expect(device.session.holdsGIF(resized))
    }

    @Test func theFileAnAttachmentWasUploadedAsIsReadFromAStoredChatAlone() async throws {
        let file = Data([1, 2, 3])
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(firstQuestionWindow), { _ in
            HarnessResponse.collected(status: 200, headers: ["content-type": "application/octet-stream"], sealed: true, body: file)
        }])
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        let attachment = Attachment(id: "att_1", type: .document, fileName: "notes.pdf")

        #expect(try await session.originalFile(attachment) == file)

        let request = try #require(await fixture.transport.requests.last)
        #expect(request.route == .attachmentGet)
        #expect(request.json["id"] as? String == "att_1")
        #expect(request.json["threadId"] as? String == threadId)
        #expect(request.json["original"] as? Bool == true)
        #expect(request.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())

        // A chat on this device keeps no such file, and asks for none.
        session.newChat(local: true)
        await #expect(throws: HarnessError.self) { _ = try await session.originalFile(attachment) }
        #expect(await fixture.transport.requests.count == 2)
    }

    @Test func deepResearchAsksForTheNextQuestionAlone() async throws {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(researchSession)])
        _ = try await fixture.account.loadedSession()
        let session = fixture.session
        session.newChat()
        session.setResearch(true)
        func sentResearch() async -> Bool? {
            ((await fixture.transport.requests.last)?.json["options"] as? [String: Any])?["research"] as? Bool
        }

        // The question asks for deep research, which then turns off, though
        // the reply only asked what the research needs to know.
        await fixture.transport.push(researchRun("run_2", reply: "msg_3", researched: false))
        #expect(await session.send(TurnFields(kind: .send, content: "Compare lighthouses", options: TurnOptions(model: "kimi-k3"))))
        #expect(await sentResearch() == true)
        #expect(!session.researching)

        // The answers do not ask for it: the harness goes on with the research.
        await fixture.transport.push(researchRun("run_4", reply: "msg_5", researched: true))
        #expect(await session.send(TurnFields(kind: .send, content: "Maine and Vermont", options: TurnOptions(model: "kimi-k3"))))
        #expect(await sentResearch() == nil)

        // A question the harness refuses leaves deep research off.
        session.setResearch(true)
        await fixture.transport.push(Answers.refusal(429, code: HarnessErrorCode.researchLimitReached, action: "wait"))
        #expect(!(await session.send(TurnFields(kind: .send, content: "And Rhode Island?", options: TurnOptions(model: "kimi-k3")))))
        #expect(await sentResearch() == true)
        #expect(session.state.error?.code == HarnessErrorCode.researchLimitReached)
        #expect(!session.researching)
    }

    @Test func deepResearchLeavesTurnsThatAskNoQuestionAndEndsWithItsChat() async throws {
        let stoppedWindow = firstQuestionWindow.merging([
            "messages": [
                ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "first question"],
                ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "Half", "isInterrupted": true,
                 "timeline": [["id": "b1", "type": "content", "content": "Half"]]],
            ],
        ]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(researchSession), Answers.json(stoppedWindow)])
        _ = try await fixture.account.loadedSession()
        let session = fixture.session
        #expect(try await session.openChat(threadId, local: false) == .opened)
        session.setResearch(true)
        await fixture.transport.push(Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_5", "instance": "i", "messageId": "a1"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "a1", "role": "assistant", "delta": ", then the rest."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_5", "metadata": ["messages": [["id": "a1", "isInterrupted": false]]]],
        ]))

        #expect(await session.continueReply(at: 1, options: TurnOptions(model: "kimi-k3")))

        let request = try #require(await fixture.transport.requests.last)
        #expect(request.json["kind"] as? String == "continue")
        #expect((request.json["options"] as? [String: Any])?["research"] == nil)
        #expect(session.researching)
        session.newChat()
        #expect(!session.researching)
    }

    @Test func deepResearchTurnsOffWithWebSearchAndOnInAChatThatSearchesNothingElse() async throws {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(researchSession)])
        _ = try await fixture.account.loadedSession()
        let session = fixture.session
        session.newChat()
        session.setResearch(true)

        session.setWebSearch(false)
        #expect(!session.researching)

        // The chat still searches nothing, and its next question is researched.
        session.setResearch(true)
        #expect(session.researching)
        #expect(session.open.webSearch == false)
        session.setWebSearch(true)
        #expect(session.researching)
    }

    @Test func deepResearchRequiresAStoredCloudChatAndNeverSendsResearchOrBunkerOnDevice() async throws {
        let offered = signedInSession.merging([
            "features": [
                Constants.Research.feature: true,
                Constants.Bunker.feature: true,
                Constants.Bunker.managedKeysFeature: true,
                Constants.Connectors.feature: true,
            ],
        ]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(offered), Answers.json([:])])
        try await fixture.account.refresh()
        let session = fixture.session
        let viewModel = ChatViewModel(session: session)
        let question = TurnFields(kind: .send, content: "Compare lighthouses")

        session.newChat(local: false)
        #expect(session.researchOffered && session.researchAvailable)
        #expect(viewModel.researchOffered && viewModel.canResearch)
        session.setResearch(true)
        #expect(session.researching && viewModel.isResearchEnabled)

        session.setTemporary(true)
        #expect(!session.open.research)
        #expect(session.researchOffered && !session.researchAvailable && !session.researching)
        #expect(!session.offersBunker && !session.offersConnectors)
        #expect(viewModel.researchOffered && !viewModel.canResearch && !viewModel.isResearchEnabled)
        session.setResearch(true)
        #expect(!session.open.research && !session.researching)
        Self.assertRefusedLocally(try await Self.refusedTurn(fixture, question))
        session.setTemporary(false)
        #expect(!session.open.research && !session.researching)

        session.newChat(local: false)
        session.setResearch(true)
        #expect(session.researching)
        _ = try await session.device.add(Self.stoppedReplyChat, originals: [:])
        session.list.reloadDevice()
        #expect(try await session.openChat(threadId, local: true) == .opened)
        #expect(!session.open.research)
        #expect(session.researchOffered && !session.researchAvailable && !session.researching)
        #expect(!session.offersBunker && !session.offersConnectors)
        session.setResearch(true)
        #expect(!session.open.research && !session.researching)
        Self.assertRefusedLocally(try await Self.refusedTurn(fixture, question))

        await fixture.transport.push(Answers.json(firstQuestionWindow))
        #expect(try await session.openChat(threadId, local: false) == .opened)
        #expect(!session.open.onDevice && !session.openStore().local)
        session.setResearch(true)
        #expect(session.researching)
        await fixture.account.storageModeChanged(cloudSync: false)
        #expect(session.open.id == nil && session.open.local && session.open.onDevice && session.openStore().local)
        #expect(!session.open.research)
        #expect(session.researchOffered && !session.researchAvailable && !session.researching)
        #expect(!fixture.account.offersBunker && !session.offersBunker && !session.offersConnectors)
        #expect(viewModel.researchOffered && !viewModel.canResearch && !viewModel.isResearchEnabled)
        session.setResearch(true)
        #expect(!session.open.research && !session.researching)
        Self.assertRefusedLocally(try await Self.refusedTurn(fixture, question))
    }

    @Test func anEditedQuestionStillShowsItAskedForDeepResearch() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        let researched = StoredThread(json: record(messages: [
            ["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Compare lighthouses", "research": ["version": 1]],
            ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "Report", "research": ["version": 1],
             "timeline": [["id": "b1", "type": "content", "content": "Report"]]],
        ]))!
        _ = try await session.device.add(researched, originals: [:])
        session.list.reloadDevice()
        #expect(try await session.openChat(threadId, local: true) == .opened)
        await fixture.transport.push(Answers.refusal(429, code: HarnessErrorCode.researchLimitReached, action: "wait"))
        await fixture.transport.hold()

        let editing = Task { await session.send(TurnFields(kind: .edit, content: "Compare lighthouses in Maine", messageId: "u1")) }
        await fixture.transport.arrived()

        // The edit shows as the harness applies it, before it answers.
        #expect(session.state.messages.map(\.content) == ["Compare lighthouses in Maine"])
        #expect(session.state.messages.first?.research?.version == 1)
        await fixture.transport.release()
        #expect(!(await editing.value))
    }

    /// A session that shows a device chat holding one exchange, whose reply
    /// can be quoted.
    private static func answeredChat() async throws -> Fixture {
        let fixture = Fixture(answers: [])
        let stored = try #require(StoredThread(json: record(messages: [questionRecord("u1"), replyRecord("a1")])))
        _ = try await fixture.session.device.add(stored, originals: [:])
        fixture.session.list.reloadDevice()
        #expect(try await fixture.session.openChat(threadId, local: true) == .opened)
        return fixture
    }

    @Test func aMessageIsSentWithTheTextQuotedForItWhichGoesWithItAlone() async throws {
        let fixture = try await Self.answeredChat()
        let session = fixture.session
        session.setQuote("answer")
        // Quoting again quotes the new text instead.
        session.setQuote("answer a1")
        await fixture.transport.push(answeringRun)
        await fixture.transport.hold()

        // A quote alone is a message.
        let sending = Task { await session.send(TurnFields(kind: .send, content: "", quote: session.takeQuote())) }
        await fixture.transport.arrived()

        #expect(session.open.quote == nil)
        let turn = try #require(await fixture.transport.requests.last).json
        #expect(turn["kind"] as? String == "send")
        #expect(turn["content"] as? String == "")
        #expect(turn["quote"] as? String == "answer a1")
        // The message shows what it quotes as soon as it is sent.
        let sent = try #require(session.state.messages.last)
        #expect(sent.id == turn["clientRequestId"] as? String)
        #expect(ChatViewMapping.message(sent).quote == "answer a1")
        await fixture.transport.release()
        #expect(await sending.value)

        // The message after it quotes nothing.
        await fixture.transport.push(Answers.refusal(429, code: "QUOTA_EXHAUSTED", action: "wait"))
        #expect(!(await session.send(TurnFields(kind: .send, content: "And then?", quote: session.takeQuote()))))
        let next = try #require(await fixture.transport.requests.last).json
        #expect(next["content"] as? String == "And then?")
        #expect(next["quote"] == nil)
    }

    @Test func aQuoteStaysBehindWhenAnotherChatOrANewOneOpens() async throws {
        let otherId = "0000000000002_00000000-0000-4000-8000-000000000002"
        let fixture = try await Self.answeredChat()
        let session = fixture.session
        let other = try #require(StoredThread(json: record(id: otherId, messages: [Self.questionRecord("u2"), Self.replyRecord("a2")])))
        _ = try await session.device.add(other, originals: [:])
        session.list.reloadDevice()

        session.setQuote("answer a1")
        #expect(try await session.openChat(otherId, local: true) == .opened)
        #expect(session.open.quote == nil)

        session.setQuote("answer a2")
        session.newChat()
        #expect(session.open.quote == nil)
        // Nothing of either chat is sent with the new chat's first message.
        await fixture.transport.push(Answers.refusal(429, code: "QUOTA_EXHAUSTED", action: "wait"))
        #expect(!(await session.send(TurnFields(kind: .send, content: "hello", quote: session.takeQuote()))))
        #expect(try #require(await fixture.transport.requests.last).json["quote"] == nil)
    }

    @Test func anEditedQuestionKeepsTheTextItQuoted() async throws {
        let fixture = Fixture(answers: [])
        let session = fixture.session
        let quoting = try #require(StoredThread(json: record(messages: [
            Self.questionRecord("u1"), Self.replyRecord("a1"),
            ["id": "u2", "role": "user", "createdAt": "2026-01-01T00:00:02Z", "content": "Why?", "quote": "answer a1"],
            Self.replyRecord("a2"),
        ])))
        _ = try await session.device.add(quoting, originals: [:])
        session.list.reloadDevice()
        #expect(try await session.openChat(threadId, local: true) == .opened)
        await fixture.transport.push(Answers.refusal(429, code: "QUOTA_EXHAUSTED", action: "wait"))
        await fixture.transport.hold()

        let editing = Task { await session.send(TurnFields(kind: .edit, content: "Why exactly?", messageId: "u2")) }
        await fixture.transport.arrived()

        // The edit names no quote, and its message shows the one it had.
        #expect(try #require(await fixture.transport.requests.last).json["quote"] == nil)
        let edited = try #require(session.state.messages.last)
        #expect(edited.content == "Why exactly?")
        #expect(ChatViewMapping.message(edited).quote == "answer a1")
        await fixture.transport.release()
        #expect(!(await editing.value))
    }

    @Test func aMessageQueuedBehindAReplyKeepsTheTextItQuotes() async throws {
        let fixture = try await Self.answeredChat()
        let session = fixture.session
        let first = [Self.questionRecord("u1"), Self.replyRecord("a1")]
        let second = first + [Self.questionRecord("u2"), Self.replyRecord("a2")]
        let quoting: [String: Any] = ["id": "u3", "role": "user", "createdAt": "2026-01-01T00:00:04Z", "content": "", "quote": "answer a1"]
        let third = second + [quoting, Self.replyRecord("a3")]
        let (secondEnd, endSecond) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_2", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "a2", "role": "assistant", "delta": "answer"],
        ], then: [
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_2", "metadata": ["thread": record(messages: second)]],
        ], until: secondEnd))
        let replying = Task { await session.send(TurnFields(kind: .send, content: "question u2")) }
        for await state in session.controller.$view.values where state.status == .streaming { break }

        // The harness lists the turn it queued with what the turn quotes.
        session.setQuote("answer a1")
        let queued: [String: Any] = ["queueId": "run_3", "kind": "send", "content": "", "quote": "answer a1", "attachments": [], "createdAt": "2026-01-01T00:00:04Z"]
        let (thirdEnd, endThird) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun([
            ["type": "STATE_DELTA", "threadId": threadId, "runId": "run_3", "delta": [["op": "add", "path": "/queue/-", "value": queued]]],
        ], then: [
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "MESSAGES_SNAPSHOT", "messages": second + [quoting], "hasOlder": false],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": ["thread": record(messages: third)]],
        ], until: thirdEnd))
        let queueing = Task { await session.send(TurnFields(kind: .send, content: "", quote: session.takeQuote())) }
        for await state in session.controller.$view.values where !state.snapshot.queue.isEmpty { break }

        #expect(try #require(await fixture.transport.requests.last).json["quote"] as? String == "answer a1")
        #expect(session.open.quote == nil)
        // It waits in the queue with its quote, rather than among the messages.
        let waiting = session.state.snapshot.queue.map { ChatViewMapping.queuedMessage($0, originals: session.attachments.originals) }
        #expect(waiting.map(\.id) == ["run_3"])
        #expect(waiting.map(\.quote) == ["answer a1"])
        #expect(!session.state.messages.contains { $0.quote != nil })

        endSecond.yield(())
        _ = await replying.value
        endThird.yield(())
        _ = await queueing.value
        #expect(session.state.messages.compactMap(\.quote) == ["answer a1"])
    }

    /// The marker of a compaction that summarized a chat's first exchange.
    private static let compactionMarker: [String: Any] = [
        "id": "c", "role": "compaction", "createdAt": "2026-01-01T00:00:02Z", "content": "## Goals and context\nA first question.",
        "compaction": ["messages": 2, "startedAt": 1767225600000, "endedAt": 1767225601000, "model": "gpt-oss-120b", "version": 2],
    ]

    private static func questionRecord(_ id: String) -> [String: Any] {
        ["id": id, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "question \(id)"]
    }

    /// A reply, which holds a widget's call when one is named.
    private static func replyRecord(_ id: String, toolCallId: String? = nil) -> [String: Any] {
        var timeline: [[String: Any]] = [["id": "\(id)_content_0", "type": "content", "content": "answer \(id)"]]
        if let toolCallId {
            timeline.append(["id": toolCallId, "type": "tool_call", "toolCallId": toolCallId, "name": "render_chart", "arguments": "{}", "complete": true])
        }
        return ["id": id, "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "answer \(id)", "timeline": timeline]
    }

    /// A session that shows a device chat whose first exchange a compaction
    /// summarized, with the messages given after its marker. The harness
    /// takes a device chat from its latest compaction marker on unless its
    /// features say otherwise.
    private static func compactedChat(
        before summarized: [[String: Any]]? = nil,
        after messages: [[String: Any]],
        features: [String: Bool] = ["partialThread": true]
    ) async throws -> Fixture {
        let opened: [String: Any] = signedInSession.merging(["user": ["id": "", "anonymous": true], "features": features]) { $1 }
        let fixture = Fixture(answers: [Answers.json(opened)])
        try await fixture.account.refresh()
        let earlier = summarized ?? [questionRecord("u1"), replyRecord("a1")]
        let stored = try #require(StoredThread(json: record(messages: earlier + [compactionMarker] + messages)))
        _ = try await fixture.session.device.add(stored, originals: [:])
        fixture.session.list.reloadDevice()
        #expect(try await fixture.session.openChat(threadId, local: true) == .opened)
        return fixture
    }

    /// The ids of the messages of the chat a request carried.
    private static func sentIds(_ request: HarnessRequest) -> [String] {
        let thread = request.json["thread"] as? [String: Any]
        return (thread?["messages"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    private static func ids(_ thread: StoredThread) -> [String] {
        thread.messages.compactMap { $0.objectValue?["id"]?.stringValue }
    }

    @Test func aCompactedDeviceChatSendsATurnFromItsMarkerAndStoresItsRunAfterTheEarlierMessages() async throws {
        let fixture = try await Self.compactedChat(after: [Self.questionRecord("u2"), Self.replyRecord("a2")])
        let session = fixture.session
        await fixture.transport.push(answeringRun)

        #expect(await session.send(TurnFields(kind: .send, content: "third question")))

        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        #expect(Self.sentIds(turn) == ["c", "u2", "a2"])
        let asked = try #require(turn.json["clientRequestId"] as? String)
        // The chat shows, and this device stores, the messages the turn left
        // out before those its run returned.
        #expect(session.state.messages.map(\.id) == ["u1", "a1", "u2", "a2", asked, "msg_9"])
        #expect(session.state.markers["u2"]?.id == "c")
        let stored = try #require(try await session.device.get(threadId))
        #expect(Self.ids(stored) == ["u1", "a1", "c", "u2", "a2", asked, "msg_9"])
    }

    @Test func aCompactedDeviceChatIsSentWholeToAHarnessThatDoesNotTakeItFromItsMarker() async throws {
        let fixture = try await Self.compactedChat(after: [Self.questionRecord("u2"), Self.replyRecord("a2")], features: [:])
        await fixture.transport.push(answeringRun)

        #expect(await fixture.session.send(TurnFields(kind: .send, content: "third question")))

        let turn = try #require(await fixture.transport.requests.last)
        #expect(Self.sentIds(turn) == ["u1", "a1", "c", "u2", "a2"])
    }

    @Test func aRetrySendsTheWholeChatWhenItsLastQuestionIsTheFirstAfterTheMarker() async throws {
        let refused = Answers.refusal(429, code: "QUOTA_EXHAUSTED", action: "wait")
        let first = try await Self.compactedChat(after: [Self.questionRecord("u2")])
        await first.transport.push(refused)
        #expect(!(await first.session.retry()))
        let whole = try #require(await first.transport.requests.last)
        #expect(whole.json["kind"] as? String == "retry")
        #expect(Self.sentIds(whole) == ["u1", "a1", "c", "u2"])

        let later = try await Self.compactedChat(after: [Self.questionRecord("u2"), Self.replyRecord("a2"), Self.questionRecord("u3")])
        await later.transport.push(refused)
        #expect(!(await later.session.retry()))
        let partial = try #require(await later.transport.requests.last)
        #expect(partial.json["kind"] as? String == "retry")
        #expect(Self.sentIds(partial) == ["c", "u2", "a2", "u3"])
    }

    @Test func aTurnThatNamesAnAttachmentTheMarkerCoversSendsTheWholeChat() async throws {
        func withImage(_ message: [String: Any], _ id: String) -> [String: Any] {
            let image: [String: Any] = ["id": id, "kind": "image", "fileName": "\(id).png", "mimeType": "image/png", "base64": "QUJD"]
            return message.merging(["attachments": [image]]) { $1 }
        }
        let refused = Answers.refusal(429, code: "QUOTA_EXHAUSTED", action: "wait")
        func sent(naming attachmentId: String) async throws -> [String] {
            let fixture = try await Self.compactedChat(
                before: [withImage(Self.questionRecord("u1"), "early"), Self.replyRecord("a1")],
                after: [withImage(Self.questionRecord("u2"), "late"), Self.replyRecord("a2")]
            )
            await fixture.transport.push(refused)
            let ran = await fixture.session.send(TurnFields(kind: .send, content: "And this one?", attachments: [.held(id: attachmentId)]))
            #expect(!ran)
            let turn = try #require(await fixture.transport.requests.last)
            #expect((turn.json["attachments"] as? [[String: Any]])?.first?["id"] as? String == attachmentId)
            return Self.sentIds(turn)
        }

        let late = try await sent(naming: "late")
        #expect(late == ["c", "u2", "a2"])
        let early = try await sent(naming: "early")
        #expect(early == ["u1", "a1", "c", "u2", "a2"])
    }

    @Test func aWidgetsRetrySendsTheWholeChatUnlessAnEarlierQuestionFollowsTheMarkerToo() async throws {
        let fixture = try await Self.compactedChat(after: [
            Self.questionRecord("u2"), Self.replyRecord("a2", toolCallId: "call_1"), Self.questionRecord("u3"), Self.replyRecord("a3", toolCallId: "call_2"),
        ])
        let session = fixture.session
        let refused = Answers.refusal(409, code: HarnessErrorCode.toolUnavailable, action: "stop")

        await fixture.transport.push(refused)
        #expect(await session.retryToolCall("call_2")?.code == HarnessErrorCode.toolUnavailable)
        let later = try #require(await fixture.transport.requests.last)
        #expect(later.json["toolCallId"] as? String == "call_2")
        #expect(Self.sentIds(later) == ["c", "u2", "a2", "u3", "a3"])

        // The reply that holds the call answers the first question after the
        // marker, whose earlier exchange the marker covers.
        await fixture.transport.push(refused)
        #expect(await session.retryToolCall("call_1")?.code == HarnessErrorCode.toolUnavailable)
        let first = try #require(await fixture.transport.requests.last)
        #expect(first.json["toolCallId"] as? String == "call_1")
        #expect(Self.sentIds(first) == ["u1", "a1", "c", "u2", "a2", "u3", "a3"])
    }

    @Test func aCompactedDeviceChatIsReadAloudWholeOnlyWhenTheMarkerCoversTheMessage() async throws {
        let fixture = try await Self.compactedChat(after: [Self.questionRecord("u2"), Self.replyRecord("a2")])
        let audio: ScriptedTransport.Answer = { _ in .collected(status: 200, headers: ["content-type": Constants.Speech.contentType], sealed: true, body: Data([0, 0])) }

        await fixture.transport.push(audio)
        _ = try await fixture.session.speak("a2")
        let later = try #require(await fixture.transport.requests.last)
        #expect(Self.sentIds(later) == ["c", "u2", "a2"])

        await fixture.transport.push(audio)
        _ = try await fixture.session.speak("a1")
        let covered = try #require(await fixture.transport.requests.last)
        #expect(Self.sentIds(covered) == ["u1", "a1", "c", "u2", "a2"])
    }

    @Test func aCompactedDeviceChatIsRenamedFromItsMarkerAndChangesItsMessagesWhole() async throws {
        let fixture = try await Self.compactedChat(after: [Self.questionRecord("u2"), Self.replyRecord("a2")])
        let session = fixture.session
        await fixture.transport.push(renamed("Dogs"))

        let updated = try await session.update(threadId, ThreadPatch(title: "Dogs"))

        let rename = try #require(await fixture.transport.requests.last)
        #expect(rename.route == .update)
        #expect(Self.sentIds(rename) == ["c", "u2", "a2"])
        #expect(updated?.title == "Dogs")
        #expect(updated?.messageCount == 4)
        let kept = try #require(try await session.device.get(threadId))
        #expect(kept.title == "Dogs")
        #expect(Self.ids(kept) == ["u1", "a1", "c", "u2", "a2"])

        // A change of the chat's messages sends it whole.
        await fixture.transport.push { request in
            var thread = request.json["thread"] as? [String: Any] ?? [:]
            thread["messages"] = (thread["messages"] as? [[String: Any]] ?? []).filter { $0["id"] as? String != "a2" }
            return try Answers.json(["thread": thread])(request)
        }
        try await session.deleteMessage(at: 3)

        let deletion = try #require(await fixture.transport.requests.last)
        #expect(deletion.route == .messageDelete)
        #expect(Self.sentIds(deletion) == ["u1", "a1", "c", "u2", "a2"])
        let left = try #require(try await session.device.get(threadId))
        #expect(Self.ids(left) == ["u1", "a1", "c", "u2"])
    }

    /// A stored chat, open for an account on a chat service that offers the
    /// features named.
    private static func storedChat(features: [String: Bool]) async throws -> Fixture {
        let opened: [String: Any] = signedInSession.merging(["features": features]) { $1 }
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(opened), Answers.json(firstQuestionWindow)])
        _ = try await fixture.account.loadedSession()
        #expect(try await fixture.session.openChat(threadId, local: false) == .opened)
        return fixture
    }

    /// A turn of the open chat as the chat service was sent it, which it
    /// refuses.
    private static func refusedTurn(_ fixture: Fixture, _ fields: TurnFields) async throws -> [String: Any] {
        await fixture.transport.push(Answers.refusal(429, code: HarnessErrorCode.quotaExhausted, action: "wait"))
        #expect(!(await fixture.session.send(fields)))
        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        return turn.json
    }

    /// What a turn says of the account's connectors, if it says anything.
    private static func askedConnectors(_ turn: [String: Any]) -> Any? {
        (turn["options"] as? [String: Any])?["connectors"]
    }

    private static func assertRefusedLocally(
        _ turn: [String: Any],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(turn["local"] as? Bool == true, sourceLocation: sourceLocation)
        #expect(turn["bunker"] == nil, sourceLocation: sourceLocation)
        #expect((turn["options"] as? [String: Any])?["research"] == nil, sourceLocation: sourceLocation)
        #expect(askedConnectors(turn) == nil, sourceLocation: sourceLocation)
    }

    @Test func onlyATurnOfAStoredChatAsksForTheConnectorsTheChatServiceOffers() async throws {
        let question = TurnFields(kind: .send, content: "again")
        let offered = try await Self.storedChat(features: ["connectors": true])
        #expect(offered.session.offersConnectors)
        let stored = try await Self.refusedTurn(offered, question)
        #expect(stored["local"] == nil)
        #expect(Self.askedConnectors(stored) as? Bool == true)

        // The same account's chat on this device is sent with its turn, and
        // its replies call no connector.
        offered.session.newChat(local: true)
        #expect(!offered.session.offersConnectors)
        let onDevice = try await Self.refusedTurn(offered, question)
        #expect(onDevice["local"] as? Bool == true)
        #expect(Self.askedConnectors(onDevice) == nil)

        let notOffered = try await Self.storedChat(features: [:])
        #expect(!notOffered.session.offersConnectors)
        let plain = try await Self.refusedTurn(notOffered, question)
        #expect(plain["local"] == nil)
        #expect(Self.askedConnectors(plain) == nil)
    }

    @Test func aQuestionResearchedInDepthAsksForNoConnectors() async throws {
        let fixture = try await Self.storedChat(features: ["connectors": true, "research": true])
        let session = fixture.session
        #expect(session.offersConnectors)
        session.setResearch(true)
        try #require(session.researching)

        let turn = try await Self.refusedTurn(fixture, TurnFields(kind: .send, content: "Compare lighthouses"))

        #expect((turn["options"] as? [String: Any])?["research"] as? Bool == true)
        #expect(Self.askedConnectors(turn) == nil)
    }

    /// What a reply's call to a connector's tool shows, with the user's
    /// approval as it stands.
    private static func connectorDisplay(_ status: String, approval: [String: Any]) -> [String: Any] {
        let connector: [String: Any] = [
            "id": "conn-1", "name": "Fake", "url": "https://mcp.example.test/mcp", "tool": "create_page", "title": "Create a page",
            "approval": approval,
        ]
        return ["status": status, "sources": [], "connector": connector]
    }

    @Test func anApprovalAnswersTheCallOfTheRunThatWaitsForIt() async throws {
        let fixture = try await Self.storedChat(features: ["connectors": true])
        let session = fixture.session
        // No run of the chat waits for an answer yet.
        await #expect(throws: HarnessError.self) { try await session.approve("ap-1", approved: true) }
        #expect(await fixture.transport.requests.map(\.route) == [.session, .get])

        let pending: [String: Any] = ["id": "ap-1", "status": "pending", "expiresAt": "2999-01-01T00:00:00Z"]
        let asking: [[String: Any]] = [
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_3", "instance": "i"],
            ["type": "TOOL_CALL_START", "toolCallId": "app-call", "toolCallName": "fake__create_page", "parentMessageId": "msg_6"],
            ["type": "TOOL_CALL_ARGS", "toolCallId": "app-call", "delta": #"{"title":"Plans"}"#],
            ["type": "TOOL_CALL_END", "toolCallId": "app-call"],
            ["type": "ACTIVITY_SNAPSHOT", "messageId": "act_app-call", "activityType": "TOOL",
             "content": ["toolCallId": "app-call", "tool": "fake__create_page", "progress": 0, "output": []],
             "display": Self.connectorDisplay("running", approval: pending)],
        ]
        let approved: [String: Any] = ["status": "approved"]
        let running: [[String: Any]] = [
            ["type": "ACTIVITY_DELTA", "messageId": "act_app-call", "activityType": "TOOL", "patch": [],
             "display": Self.connectorDisplay("running", approval: approved)],
            ["type": "TOOL_CALL_RESULT", "messageId": "msg_7", "toolCallId": "app-call", "role": "tool", "content": ["output": "created Plans"],
             "display": Self.connectorDisplay("completed", approval: approved)],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_6", "role": "assistant", "delta": "done"],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_3", "metadata": [:]],
        ]
        let (release, answered) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun(asking, then: running, until: release))
        await fixture.transport.push(Answers.json(["accepted": true]))
        let replying = Task { await session.send(TurnFields(kind: .send, content: "again")) }
        for await state in session.controller.$view.values where state.messages.last?.timeline?.last?.display?.connector?.approval?.id == "ap-1" { break }
        let asked = try #require(session.state.messages.last)
        let waiting = try #require(ChatViewMapping.message(asked, streaming: true).connectorCalls.first)
        #expect(waiting.pendingApprovalId() == "ap-1")

        try await session.approve("ap-1", approved: true)

        // The answer names the run, and goes to the instance that holds it.
        let approval = try #require(await fixture.transport.requests.last)
        #expect(approval.route == .approve)
        #expect(approval.headers[HarnessHeader.instance] == "i")
        #expect(approval.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
        #expect(approval.json["threadId"] as? String == threadId)
        #expect(approval.json["runId"] as? String == "run_3")
        #expect(approval.json["approvalId"] as? String == "ap-1")
        #expect(approval.json["approved"] as? Bool == true)
        // The reply's stream then shows how the call went.
        answered.yield(())
        #expect(await replying.value)
        let reply = try #require(session.state.messages.last)
        let called = try #require(ChatViewMapping.message(reply).connectorCalls.first)
        #expect(called.status == .completed)
        #expect(called.approval == .approved)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .get, .turn, .approve])
    }
}

/// A stored chat closes as its key is retired or changes. What the user
/// wrote in it that the harness never accepted exists only on this device.
@Suite("Messages of a closed chat the harness never accepted")
@MainActor
struct UnacceptedMessageTests {
    private let refusal = Answers.refusal(409, code: HarnessErrorCode.keyMismatch, action: "unlock")
    private let running: [[String: Any]] = [
        ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_1", "instance": "i"],
        ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_1", "role": "assistant", "delta": "Answer"],
    ]

    /// An account that read its settings, with a stored chat open: one with
    /// a message in it, answered or not, or a new one.
    private func storedChat(new: Bool = false, answered: Bool = false) async throws -> (Fixture, ChatViewModel) {
        let fixture = Fixture(userId: "user-1", answers: [Answers.json(signedInSession), Answers.json([:])])
        try await fixture.account.refresh()
        fixture.session.newChat(local: false)
        if !new {
            var messages = [["role": "user", "id": "first", "createdAt": "2026-01-01T00:00:00Z", "content": "Earlier"]]
            if answered { messages.append(["role": "assistant", "id": "msg_0", "createdAt": "2026-01-01T00:00:01Z", "content": "Answered"]) }
            await fixture.transport.push(Answers.json(summary().merging(["messages": messages, "hasOlder": false, "revision": "one", "flagged": false]) { $1 }))
            #expect(try await fixture.session.openChat(threadId, local: false) == .opened)
        }
        return (fixture, ChatViewModel(session: fixture.session))
    }

    /// Answers for a run that ends: the app lists the chats again, beside
    /// the settings it reads as the chat closes, whose key is refused.
    private func scriptRunEnd(_ fixture: Fixture) async {
        let answer: ScriptedTransport.Answer = { [refusal] request in
            guard request.route == .list else { return try refusal(request) }
            return try Answers.json(["threads": [], "nextCursor": NSNull()])(request)
        }
        for _ in 0..<2 { await fixture.transport.push(answer) }
    }

    /// Closes the chat as the check that retires its key does.
    private func retireKey(_ fixture: Fixture, _ viewModel: ChatViewModel) async {
        await fixture.transport.push(refusal)
        await viewModel.clearRetiredKeyData()
        #expect(fixture.session.open.id == nil)
        #expect(fixture.session.state.messages.isEmpty)
    }

    private func until(_ reached: () -> Bool) async throws {
        for _ in 0..<500 where !reached() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(reached())
    }

    @Test(arguments: [true, false])
    func aRefusedMessageComesBackToTheComposer(new: Bool) async throws {
        let (fixture, viewModel) = try await storedChat(new: new)
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "Just written", quote: "Quoted"))
        // Until the chat closes, it shows the message with why it failed.
        #expect(fixture.session.state.messages.last?.content == "Just written")
        #expect(fixture.session.state.error?.code == HarnessErrorCode.keyMismatch)
        #expect(viewModel.returnedDraft == nil)

        await retireKey(fixture, viewModel)

        #expect(viewModel.takeReturnedDraft() == "Just written")
        #expect(fixture.session.open.quote == "Quoted")
        // It comes back once.
        await retireKey(fixture, viewModel)
        #expect(viewModel.returnedDraft == nil)
    }

    @Test func everyMessageRefusedInARowComesBackInOrder() async throws {
        let (fixture, viewModel) = try await storedChat()
        for text in ["One", "Two"] {
            await fixture.transport.push(refusal)
            await fixture.session.send(TurnFields(kind: .send, content: text))
        }

        await retireKey(fixture, viewModel)

        #expect(viewModel.takeReturnedDraft() == "One\n\nTwo")
    }

    /// The composer keeps the files and the quote of the message started
    /// since, after those that come back. A file's copy kept under the
    /// retired key is no longer named.
    @Test func filesComeBackAheadOfWhatTheComposerHolds() async throws {
        let (fixture, viewModel) = try await storedChat()
        let file = Components.Schemas.Attachment(
            id: "att_sent", kind: .named(.image), fileName: "photo.jpg", mimeType: "image/jpeg", thumbnail: "dGh1bWI=", base64: "Y29weQ==",
            original: Components.Schemas.OriginalFile(id: "file", encryptionKey: "k", storageThreadId: threadId)
        )
        let picked = AttachmentOriginal(base64: "cGlja2Vk", mimeType: "image/jpeg")
        fixture.session.attachments.keepOriginal(file.id, picked)
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "", quote: "Quoted", attachments: [.uploaded(file)]))
        let since = Components.Schemas.Attachment(id: "att_since", kind: .named(.image), fileName: "since.jpg", mimeType: "image/jpeg")
        viewModel.pendingAttachments = [ChatViewMapping.attachment(since)]
        viewModel.uploadedAttachments[since.id] = UploadedAttachment(attachment: since, forStoredChat: true)
        fixture.session.attachments.keepOriginal(since.id, picked)
        fixture.session.setQuote("Quoted since")

        await retireKey(fixture, viewModel)

        #expect(viewModel.pendingAttachments.map(\.id) == ["att_sent", "att_since"])
        #expect(viewModel.pendingAttachments.allSatisfy { $0.processingState == .completed })
        let sendable = try #require(viewModel.readyUploadedAttachments(for: viewModel.pendingAttachments, storedChat: true))
        #expect(sendable.first?.uploaded?.base64 == "Y29weQ==")
        #expect(sendable.first?.uploaded?.original == nil)
        #expect(fixture.session.attachments.originals == ["att_sent": picked, "att_since": picked])
        #expect(fixture.session.open.quote == "Quoted since")
        #expect(viewModel.returnedDraft == nil)
    }

    /// The harness stores a file from what the turn sends of it, so one that
    /// comes back carries its content, and nothing kept under the old key.
    @Test func aReturnedFileIsSentWholeWithoutWhereItWasKept() async throws {
        let (fixture, viewModel) = try await storedChat()
        let kept = Components.Schemas.OriginalFile(id: "file", encryptionKey: "k", storageThreadId: threadId)
        let image = Components.Schemas.Attachment(
            id: "att_image", kind: .named(.image), fileName: "photo.jpg", mimeType: "image/jpeg", description: "A cat", base64: "Y29weQ==", original: kept
        )
        let document = Components.Schemas.Attachment(
            id: "att_document", kind: .named(.document), fileName: "scan.pdf", mimeType: "application/pdf", textContent: "Read text",
            pages: [Components.Schemas.DocumentPage(image: "cGFnZQ==", isScanned: true, page: 1, text: "Page text")], original: kept
        )
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "Both", attachments: [.uploaded(image), .uploaded(document)]))
        await retireKey(fixture, viewModel)

        let returned = try #require(viewModel.readyUploadedAttachments(for: viewModel.pendingAttachments, storedChat: true))
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "Both", attachments: returned))

        let turn = try #require(await fixture.transport.requests.last { $0.route == .turn })
        let sent = try #require(turn.json["attachments"] as? [[String: Any]])
        #expect(sent.map { $0["kind"] as? String } == ["image", "document"])
        #expect(sent.allSatisfy { $0["original"] == nil })
        #expect(sent[0]["base64"] as? String == "Y29weQ==")
        #expect(sent[0]["description"] as? String == "A cat")
        #expect(sent[1]["textContent"] as? String == "Read text")
        let page = try #require((sent[1]["pages"] as? [[String: Any]])?.first)
        #expect(page["text"] as? String == "Page text")
        #expect(page["image"] as? String == "cGFnZQ==")
    }

    /// The key may be retired before the harness's refusal arrives.
    @Test func aMessageStillBeingSentComesBack() async throws {
        let (fixture, viewModel) = try await storedChat()
        await fixture.transport.hold(route: .turn)
        // The settings are read again with the turn in flight.
        for _ in 0..<2 { await fixture.transport.push(refusal) }
        let sending = Task { await fixture.session.send(TurnFields(kind: .send, content: "On its way")) }
        await fixture.transport.arrived()

        await viewModel.clearRetiredKeyData()
        await fixture.transport.release()
        _ = await sending.value

        #expect(viewModel.takeReturnedDraft() == "On its way")
        #expect(fixture.session.open.id == nil)
    }

    @Test func anAcceptedMessageDoesNotComeBack() async throws {
        let (fixture, viewModel) = try await storedChat()
        let (release, _) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun(running, then: [], until: release))
        let sending = Task { await fixture.session.send(TurnFields(kind: .send, content: "Accepted")) }
        try await until { fixture.session.state.status == .streaming }

        await retireKey(fixture, viewModel)
        _ = await sending.value

        #expect(viewModel.returnedDraft == nil)
    }

    /// Trying a refused message again sends the same turn, whose acceptance
    /// is the message's.
    @Test func aRefusedMessageAcceptedOnARetryDoesNotComeBack() async throws {
        let (fixture, viewModel) = try await storedChat()
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "Accepted later"))
        let (release, _) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun(running, then: [], until: release))
        let retrying = Task { await fixture.session.retry() }
        try await until { fixture.session.state.status == .streaming }

        await retireKey(fixture, viewModel)
        _ = await retrying.value

        #expect(viewModel.returnedDraft == nil)
    }

    /// What became of a message sent while a reply streams by the time the
    /// chat closes.
    enum QueuedMessage: CaseIterable {
        case refused
        /// The harness holds it, and has not stored it.
        case waiting
        /// Its run could not start, so it was never stored.
        case failedToStart
        case started
        /// Its stream was lost while it waited, and it started after.
        case startedOnceRejoined
        /// The user took it back, or stopped the reply before it.
        case removed

        var comesBack: Bool { [.refused, .waiting, .failedToStart].contains(self) }
    }

    @Test(arguments: QueuedMessage.allCases)
    func aMessageQueuedBehindAReplyComesBackUnlessItStartedOrWasRemoved(_ outcome: QueuedMessage) async throws {
        let (fixture, viewModel) = try await storedChat()
        let (release, _) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun(running, then: [], until: release))
        let sending = Task { await fixture.session.send(TurnFields(kind: .send, content: "Accepted")) }
        try await until { fixture.session.state.status == .streaming }

        let item: [String: Any] = ["queueId": "q", "kind": "send", "content": "Later", "quote": NSNull(), "attachments": [], "createdAt": "2026-01-01T00:00:00Z"]
        let queued: [String: Any] = ["type": "STATE_DELTA", "runId": "q", "delta": [["op": "add", "path": "/queue/-", "value": item]]]
        let started: [[String: Any]] = [
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "q", "instance": "i"],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_2", "role": "assistant", "delta": "Second"],
        ]
        let (queueRelease, _) = AsyncStream<Void>.makeStream()
        var ended = false
        let shown: () -> Bool
        switch outcome {
        case .refused:
            await fixture.transport.push(refusal)
            shown = { fixture.session.state.error != nil }
        case .waiting:
            await fixture.transport.push(heldRun([queued], then: [], until: queueRelease))
            shown = { !fixture.session.state.snapshot.queue.isEmpty }
        case .failedToStart:
            await fixture.transport.push(Answers.events([
                queued, ["type": "RUN_ERROR", "threadId": threadId, "runId": "q", "code": HarnessErrorCode.keyMismatch, "message": "refused", "action": "unlock"],
            ]))
            await scriptRunEnd(fixture)
            shown = { fixture.session.state.error != nil }
        case .started:
            await fixture.transport.push(heldRun([queued] + started, then: [], until: queueRelease))
            shown = { fixture.session.state.messages.contains { $0.id == "msg_2" } }
        case .startedOnceRejoined:
            await fixture.transport.push(Answers.events([queued]))
            await fixture.transport.push(heldRun([queued] + started, then: [], until: queueRelease))
            shown = { fixture.session.state.messages.contains { $0.id == "msg_2" } }
        case .removed:
            await fixture.transport.push(Answers.events([
                queued, ["type": "RUN_FINISHED", "threadId": threadId, "runId": "q", "metadata": ["cancelled": true]],
            ]))
            await scriptRunEnd(fixture)
            shown = { ended }
        }
        let waiting = Task {
            await fixture.session.send(TurnFields(kind: .send, content: "Later"))
            ended = true
        }
        try await until(shown)

        await retireKey(fixture, viewModel)
        _ = await (sending.value, waiting.value)

        #expect(viewModel.returnedDraft == (outcome.comesBack ? "Later" : nil))
    }

    /// A refusal that has the chat read again shows whether the harness
    /// stored the message, under the turn's nonce.
    @Test(arguments: [(HarnessErrorCode.revisionConflict, false, true), (HarnessErrorCode.revisionConflict, true, false), (HarnessErrorCode.alreadyApplied, false, false)])
    func aMessageWhoseChatIsReadAgainComesBackUnlessItWasStored(code: String, stored: Bool, comesBack: Bool) async throws {
        let (fixture, viewModel) = try await storedChat()
        let sentId = SentTurnId()
        await fixture.transport.push { request in
            sentId.value = request.json["clientRequestId"] as? String
            return try Answers.refusal(409, code: code, action: "reload")(request)
        }
        await fixture.transport.push { request in
            var messages: [[String: Any]] = [["role": "user", "id": "first", "createdAt": "2026-01-01T00:00:00Z", "content": "Earlier"]]
            if stored { messages.append(["role": "user", "id": sentId.value ?? "", "createdAt": "2026-01-01T00:00:01Z", "content": "Just written"]) }
            return try Answers.json(summary().merging(["messages": messages, "hasOlder": false, "revision": "two", "flagged": false]) { $1 })(request)
        }
        await fixture.session.send(TurnFields(kind: .send, content: "Just written"))
        #expect(await fixture.transport.requests.last?.route == .get)

        await retireKey(fixture, viewModel)

        #expect(viewModel.returnedDraft == (comesBack ? "Just written" : nil))
    }

    /// Answers sent alone add no text, but the chat goes on from them.
    @Test func acceptedAnswersSettleTheMessagesRefusedBefore() async throws {
        let (fixture, viewModel) = try await storedChat()
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "Refused"))
        let (release, _) = AsyncStream<Void>.makeStream()
        await fixture.transport.push(heldRun(running, then: [], until: release))
        let answering = Task { await fixture.session.submitAnswers(in: threadId) }
        try await until { fixture.session.state.status == .streaming }

        await retireKey(fixture, viewModel)
        _ = await answering.value

        #expect(viewModel.returnedDraft == nil)
    }

    /// The text of an edit is as much the user's. Asking again for a reply
    /// writes nothing, whether it names the reply or sends an unanswered
    /// message again as an edit.
    @Test(arguments: [true, false])
    func aRefusedRegenerationReturnsNothing(answered: Bool) async throws {
        let (fixture, viewModel) = try await storedChat(answered: answered)
        await fixture.transport.push(refusal)
        await fixture.session.regenerate(at: answered ? 1 : 0)
        let turn = try #require(await fixture.transport.requests.last)
        #expect(turn.route == .turn)
        #expect(turn.json["kind"] as? String == (answered ? "regenerate" : "edit"))
        #expect(fixture.session.state.error != nil)

        await retireKey(fixture, viewModel)

        #expect(viewModel.returnedDraft == nil)
        #expect(viewModel.pendingAttachments.isEmpty)
    }

    @Test func aRefusedEditComesBack() async throws {
        let (fixture, viewModel) = try await storedChat(answered: true)
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .edit, content: "Rewritten", messageId: "first"))

        await retireKey(fixture, viewModel)

        #expect(viewModel.takeReturnedDraft() == "Rewritten")
    }

    /// An edit saved while the turn before it stops waits for that, and keeps
    /// what the message it replaces was sent with.
    @Test func anEditThatWaitedForAStopKeepsTheQuoteOfTheRefusedMessage() async throws {
        let (fixture, viewModel) = try await storedChat()
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "First try", quote: "Quoted"))
        let sent = try #require(fixture.session.state.messages.last)
        await fixture.transport.hold(route: .turn)
        for _ in 0..<2 { await fixture.transport.push(refusal) }
        let first = Task { await fixture.session.send(TurnFields(kind: .edit, content: "Second try", messageId: sent.id)) }
        await fixture.transport.arrived()
        try await fixture.session.cancel()
        #expect(fixture.session.stopping)
        let shownId = try #require(fixture.session.state.messages.last?.id)
        let second = Task { await fixture.session.send(TurnFields(kind: .edit, content: "Third try", messageId: shownId)) }
        try await until { fixture.session.controller.holding }
        await fixture.transport.release()
        _ = await (first.value, second.value)

        await retireKey(fixture, viewModel)

        #expect(viewModel.takeReturnedDraft() == "Third try")
        #expect(fixture.session.open.quote == "Quoted")
    }

    @Test func aRefusedEditOfARefusedMessageTakesItsPlace() async throws {
        let (fixture, viewModel) = try await storedChat()
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "First try", quote: "Quoted"))
        let sent = try #require(fixture.session.state.messages.last)
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .edit, content: "Second try", messageId: sent.id))

        await retireKey(fixture, viewModel)

        #expect(viewModel.takeReturnedDraft() == "Second try")
        #expect(fixture.session.open.quote == "Quoted")
    }

    /// A chat on this device stays open, with its message and its retry.
    @Test func aRefusedMessageOfAChatOnThisDeviceStaysInIt() async throws {
        let (fixture, viewModel) = try await storedChat()
        fixture.session.newChat(local: true)
        await fixture.transport.push(Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry"))
        await fixture.session.send(TurnFields(kind: .send, content: "Kept here"))
        await fixture.transport.push(refusal)

        await viewModel.clearRetiredKeyData()

        #expect(fixture.session.state.messages.last?.content == "Kept here")
        #expect(viewModel.returnedDraft == nil)
    }

    /// The composer clears an edit of a message as its chat closes, which
    /// must not take the text that comes back with it.
    @Test(arguments: [true, false])
    func theComposerTakesTheTextBackAheadOfItsDraft(editing: Bool) async throws {
        let (fixture, model) = try await storedChat()
        let auth = AuthManager()
        auth.localUserData = ["id": "user-1"]
        auth.isAuthenticated = true
        model.authManager = auth
        await fixture.transport.push(refusal)
        await fixture.session.send(TurnFields(kind: .send, content: "Refused"))
        var draft = "Typed since"
        let host = UIHostingController(rootView: MessageInputView(messageText: Binding(get: { draft }, set: { draft = $0 }), viewModel: model).environmentObject(auth))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        if editing {
            model.beginMessageEdit(at: 0)
            try await until { draft == "Earlier" }
        }

        await retireKey(fixture, model)
        if editing {
            // The edit is given up as its message is no longer shown. The
            // text waits until then, rather than joining the edit.
            #expect(model.returnedDraft == "Refused")
            model.cancelMessageEdit()
        }

        try await until { draft.contains("Refused") }
        #expect(!draft.contains("Earlier"))
        if !editing { #expect(draft == "Refused\n\nTyped since") }
        #expect(model.returnedDraft == nil)
    }
}

/// The nonce of a turn as its answer reads it, for the answer after it.
private final class SentTurnId: @unchecked Sendable {
    var value: String?
}
