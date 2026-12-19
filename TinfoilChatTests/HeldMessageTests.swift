import Combine
import Foundation
import Testing
@testable import TinfoilChat

private typealias Attachment = TinfoilChat.Attachment

/// A control plane that issues one free key.
private struct FreeKeyControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

/// The session the harness opens for a signed-out caller whose composer
/// takes text files.
private let composerSession: [String: Any] = [
    "protocol": ["version": 1, "minimum": 1], "user": ["id": "", "anonymous": true], "rateLimit": ["kind": NSNull()],
    "models": [], "auto": ["default": "", "levels": []], "defaultModel": "gpt-oss-120b", "widgets": [], "profileDefaults": [:],
    "composer": ["attachments": [["accept": [".txt"], "maxBytes": 1000], ["accept": [".gif"], "maxBytes": 1000, "imageMaxSide": 100]], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
    "presets": [], "features": [:],
]

/// A text file as the harness converts it.
private func uploaded(_ id: String, fileName: String) -> [String: Any] {
    ["attachment": ["id": id, "kind": "document", "fileName": fileName, "mimeType": "text/plain", "textContent": fileName]]
}

/// An answer the harness gives only once the test opens its gate. It says
/// when its request arrived, and whether that request gave up on it first.
private struct GatedAnswer {
    let answer: ScriptedTransport.Answer
    let arrivals: AsyncStream<Void>
    let canceled: AsyncStream<Bool>
    let open: () -> Void
}

private func gated(status: Int = 200, _ body: [String: Any]) -> GatedAnswer {
    let (gate, opener) = AsyncStream<Void>.makeStream()
    let (arrivals, arrived) = AsyncStream<Void>.makeStream()
    let (canceled, ended) = AsyncStream<Bool>.makeStream()
    let data = try! JSONSerialization.data(withJSONObject: body)
    let answer: ScriptedTransport.Answer = { _ in
        arrived.yield()
        return HarnessResponse(status: status, headers: ["content-type": "application/json"], sealed: true, body: AsyncThrowingStream { continuation in
            let task = Task {
                for await _ in gate { break }
                continuation.yield(data)
                continuation.finish()
            }
            continuation.onTermination = { termination in
                task.cancel()
                if case .cancelled = termination { ended.yield(true) } else { ended.yield(false) }
            }
        })
    }
    return GatedAnswer(answer: answer, arrivals: arrivals, canceled: canceled, open: { opener.yield() })
}

/// A run that answers a turn of a chat on this device at once, and hands
/// the turn to the test.
private func answeringTurn(_ turns: AsyncStream<HarnessRequest>.Continuation) -> ScriptedTransport.Answer {
    { request in
        turns.yield(request)
        let turn = request.json
        let threadId = turn["threadId"] as? String ?? ""
        let question: [String: Any] = ["id": turn["clientRequestId"] as? String ?? "", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": turn["content"] as? String ?? ""]
        let reply: [String: Any] = ["id": "msg_1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z", "content": "Answer.",
                                    "timeline": [["id": "msg_1_content_0", "type": "content", "content": "Answer."]]]
        let thread: [String: Any] = ["id": threadId, "title": "Files", "titleState": "generated", "createdAt": "2026-01-01T00:00:00Z", "model": "gpt-oss-120b",
                                     "projectId": NSNull(), "presetId": NSNull(), "pinned": false, "webSearchEnabled": false, "messages": [question, reply],
                                     "activeRun": NSNull(), "recordVersion": 1]
        return try Answers.events([
            ["type": "RUN_STARTED", "threadId": threadId, "runId": "run_1", "instance": "i"],
            ["type": "MESSAGES_SNAPSHOT", "messages": [question], "hasOlder": false],
            ["type": "TEXT_MESSAGE_CHUNK", "messageId": "msg_1", "role": "assistant", "delta": "Answer."],
            ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run_1", "metadata": ["messages": [["id": "msg_1", "isInterrupted": false]], "thread": thread]],
        ])(request)
    }
}

/// The ids of the attachments a turn sent, in order.
private func sentAttachmentIds(_ turn: HarnessRequest) -> [String] {
    (turn.json["attachments"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
}

/// A signed-out caller's new chat on this device, shown by a view model.
@MainActor
private struct Fixture {
    let transport: ScriptedTransport
    let session: ChatSession
    let viewModel: ChatViewModel
    let files: URL
    let turns: AsyncStream<HarnessRequest>
    let turnArrived: AsyncStream<HarnessRequest>.Continuation

    init() async throws {
        transport = ScriptedTransport([Answers.json(composerSession)])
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
        session.newChat()
        viewModel = ChatViewModel(session: session)
        files = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        (turns, turnArrived) = AsyncStream<HarnessRequest>.makeStream()
    }

    /// Attaches a text file, whose upload the harness answers as scripted.
    func attach(_ fileName: String, sharedImportRequestID: UUID? = nil) throws {
        let url = files.appendingPathComponent(fileName)
        try Data(fileName.utf8).write(to: url)
        viewModel.addDocumentAttachment(url: url, fileName: fileName, sharedImportRequestID: sharedImportRequestID)
    }

    /// Attaches a text file whose upload the harness answers at once, and
    /// waits until it has uploaded.
    func attachUploaded(_ fileName: String, id: String) async throws {
        await transport.push(Answers.json(uploaded(id, fileName: fileName)))
        try attach(fileName)
        await composer { $0.last?.processingState == .completed }
    }

    /// Waits until the composer's attachments are as the test expects.
    func composer(_ condition: ([Attachment]) -> Bool) async {
        for await attachments in viewModel.$pendingAttachments.values where condition(attachments) { break }
    }

    /// Waits until no message waits for its files.
    func heldMessageGone() async {
        for await held in viewModel.$heldMessage.values where held == nil { break }
    }

    /// Answers the turn the action leads to, and returns it once it arrives.
    func nextTurn(after action: () -> Void) async throws -> HarnessRequest {
        await transport.push(answeringTurn(turnArrived))
        action()
        var arrived = turns.makeAsyncIterator()
        return try #require(await arrived.next())
    }

    func sentTurns() async -> [HarnessRequest] {
        await transport.requests.filter { $0.route == .turn }
    }
}

@Suite("Messages sent while their files upload")
@MainActor
struct HeldMessageTests {
    @Test(.timeLimit(.minutes(1)))
    func previewsOpenByRowAndLeaveTheTurnWithOnlyTheFilesKept() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        let name = "notes.txt"
        try await fixture.attachUploaded(name, id: "att_first")
        let first = try #require(viewModel.pendingAttachments.first?.id)
        let upload = gated(["attachment": [
            "id": "att_second", "kind": "document", "fileName": name, "mimeType": "text/plain",
            "pages": [
                ["page": 1, "text": "Final draft", "is_scanned": false, "image": ""],
                ["page": 2, "text": "", "is_scanned": true, "image": "c2Nhbg=="],
            ],
        ]])
        await fixture.transport.push(upload.answer)
        try fixture.attach(name)
        let second = try #require(viewModel.pendingAttachments.last?.id)
        #expect(viewModel.pendingFilePreview(id: second) == nil)
        upload.open()
        await fixture.composer { $0.last?.processingState == .completed }

        guard case .document(_, let initial, _, _) = viewModel.pendingFilePreview(id: first)?.content,
              case .document(_, let text, let truncated, let pages) = viewModel.pendingFilePreview(id: second)?.content else {
            Issue.record("Expected two document previews")
            return
        }
        #expect(initial == name)
        #expect(text == "Final draft")
        #expect(!truncated)
        #expect(pages.map(\.image) == ["c2Nhbg=="])
        viewModel.removePendingAttachment(id: first)
        #expect(viewModel.pendingFilePreview(id: first) == nil)
        #expect(await fixture.sentTurns().isEmpty)
        let turn = try await fixture.nextTurn { _ = viewModel.sendMessage(text: "Review the final draft") }
        #expect(sentAttachmentIds(turn) == ["att_second"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLongDocumentPreviewsOnlyItsBeginning() async throws {
        let fixture = try await Fixture()
        let limit = Constants.Attachments.previewTextMaxCharacters
        let log = String(repeating: "request served\n", count: limit)
        await fixture.transport.push(Answers.json(["attachment": [
            "id": "att_log", "kind": "document", "fileName": "server.log", "mimeType": "text/plain", "textContent": log,
        ]]))
        try fixture.attach("server.log")
        await fixture.composer { $0.last?.processingState == .completed }
        let id = try #require(fixture.viewModel.pendingAttachments.last?.id)
        guard case .document(_, let text, let truncated, _) = fixture.viewModel.pendingFilePreview(id: id)?.content else {
            Issue.record("Expected a document preview")
            return
        }
        #expect(text == String(log.prefix(limit)))
        #expect(truncated)
    }

    @Test(.timeLimit(.minutes(1)))
    func theDraftGalleryOpensTheSelectedOriginalAndSendsTheProcessedCopies() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        let original = "R0lGODlhAgACAPAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQAFAAAACwAAAAAAgACAAACAoRRACH5BAAUAAAALAAAAAACAAIAgP///wAAAAIChFEAOw=="
        let picked = try #require(Data(base64Encoded: original))
        let processed = Data("model copy".utf8).base64EncodedString()
        for id in ["att_a", "att_b"] {
            await fixture.transport.push(Answers.json(["attachment": [
                "id": id, "kind": "image", "fileName": "blink.gif", "mimeType": "image/gif",
                "base64": processed, "thumbnail": "dGh1bWI=",
            ]]))
            viewModel.addImageAttachment(data: picked, fileName: "blink.gif")
            await fixture.composer { $0.last?.processingState == .completed }
        }
        let selected = try #require(viewModel.pendingAttachments.last?.id)
        guard case .images(let images, let index) = viewModel.pendingFilePreview(id: selected)?.content else {
            Issue.record("Expected an image gallery")
            return
        }
        #expect(images.map(\.id) == viewModel.pendingAttachments.map(\.id))
        #expect(index == 1)
        #expect(images.map(\.base64) == [original, original])
        let turn = try await fixture.nextTurn { _ = viewModel.sendMessage(text: "") }
        let sent = try #require(turn.json["attachments"] as? [[String: Any]])
        #expect(sent.compactMap { $0["base64"] as? String } == [processed, processed])
    }

    @Test(.timeLimit(.minutes(1)))
    func aMessageWaitsForItsFilesThenGoesOnceWithAllOfThemInOrder() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        try await fixture.attachUploaded("a.txt", id: "att_a")
        let upload = gated(uploaded("att_b", fileName: "b.txt"))
        await fixture.transport.push(upload.answer)
        try fixture.attach("b.txt")
        #expect(viewModel.pendingAttachments.map(\.processingState) == [.completed, .processing])

        #expect(viewModel.sendMessage(text: "  Compare these  "))

        // The composer clears, and the message shows waiting for its files,
        // in the one place the queue has.
        #expect(viewModel.pendingAttachments.isEmpty)
        let held = try #require(viewModel.queuedMessages.first)
        #expect(viewModel.queuedMessages.count == 1)
        #expect(held.waitsForUploads)
        #expect(held.text == "Compare these")
        #expect(held.attachments.map(\.fileName) == ["a.txt", "b.txt"])
        #expect(viewModel.isMessageQueueFull)
        #expect(!viewModel.sendMessage(text: "Another question"))
        // No turn is scripted yet: one sent before the upload finishes is
        // refused as unscripted.
        for await _ in upload.arrivals { break }
        #expect(await fixture.sentTurns().isEmpty)

        let turn = try await fixture.nextTurn { upload.open() }

        #expect(turn.json["content"] as? String == "Compare these")
        #expect(sentAttachmentIds(turn) == ["att_a", "att_b"])
        #expect(viewModel.queuedMessages.isEmpty)
        #expect(await fixture.sentTurns().count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func filesAloneGoOnceTheyHaveUploaded() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        let upload = gated(uploaded("att_b", fileName: "b.txt"))
        await fixture.transport.push(upload.answer)
        let share = UUID()
        try fixture.attach("b.txt", sharedImportRequestID: share)

        #expect(viewModel.sendMessage(text: ""))

        #expect(viewModel.pendingAttachments.isEmpty)
        #expect(viewModel.queuedMessages.map { $0.attachments.map(\.fileName) } == [["b.txt"]])
        // A shared file waiting with the message is not imported again.
        #expect(viewModel.sharedImportRequestIDs == [share])

        let turn = try await fixture.nextTurn { upload.open() }

        #expect((turn.json["content"] as? String ?? "").isEmpty)
        #expect(sentAttachmentIds(turn) == ["att_b"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aMessageWhoseFileFailsComesBackToTheComposerUnsent() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        try await fixture.attachUploaded("a.txt", id: "att_a")
        let upload = gated(status: 415, ["error": ["code": "ATTACHMENT_UNSUPPORTED", "message": "b.txt is not a supported file type.", "action": "revise"]])
        await fixture.transport.push(upload.answer)
        try fixture.attach("b.txt")
        #expect(viewModel.sendMessage(text: "Read both"))

        upload.open()
        await fixture.heldMessageGone()

        // Its text and files are back for the user, with the failure shown.
        #expect(viewModel.queuedMessages.isEmpty)
        #expect(viewModel.pendingAttachments.map(\.fileName) == ["a.txt", "b.txt"])
        #expect(viewModel.pendingAttachments.map(\.processingState) == [.completed, .failed])
        #expect(viewModel.takeReturnedDraft() == "Read both")
        #expect(viewModel.attachmentError == "b.txt is not a supported file type.")
        #expect(await fixture.sentTurns().isEmpty)
        #expect(!viewModel.sendMessage(text: "Read both"))

        // It goes once the failed file is taken away.
        viewModel.removePendingAttachment(id: viewModel.pendingAttachments[1].id)
        let turn = try await fixture.nextTurn { #expect(viewModel.sendMessage(text: "Read both")) }

        #expect(turn.json["content"] as? String == "Read both")
        #expect(sentAttachmentIds(turn) == ["att_a"])
        #expect(await fixture.sentTurns().count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMessageIsNotSentWithoutAFileItsBatchDropped() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        try await fixture.attachUploaded("a.txt", id: "att_a")
        let upload = gated(status: 415, ["error": ["code": "ATTACHMENT_UNSUPPORTED", "message": "b.txt is not a supported file type.", "action": "revise"]])
        await fixture.transport.push(upload.answer)
        var reported: [String] = []
        // A file of a batch that fails leaves the composer, and its batch
        // reports it.
        viewModel.addImageAttachment(data: Data("pixels".utf8), fileName: "b.txt") { reported.append($0.fileName) }
        #expect(viewModel.sendMessage(text: "Both please"))

        upload.open()
        await fixture.heldMessageGone()

        #expect(reported == ["b.txt"])
        #expect(viewModel.pendingAttachments.map(\.fileName) == ["a.txt"])
        #expect(viewModel.takeReturnedDraft() == "Both please")
        #expect(await fixture.sentTurns().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAWaitingMessageStopsItsUploadAndSendsNothing() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        let upload = gated(uploaded("att_b", fileName: "b.txt"))
        await fixture.transport.push(upload.answer)
        try fixture.attach("b.txt")
        #expect(viewModel.sendMessage(text: "Never mind"))
        for await _ in upload.arrivals { break }

        let held = try #require(viewModel.queuedMessages.first)
        viewModel.removeQueuedMessage(id: held.id)

        // Removed as a queued message is, it does not come back.
        #expect(viewModel.queuedMessages.isEmpty)
        #expect(viewModel.pendingAttachments.isEmpty)
        #expect(viewModel.takeReturnedDraft() == nil)
        upload.open()
        var endings = upload.canceled.makeAsyncIterator()
        #expect(await endings.next() == true)

        // The next message goes alone.
        let turn = try await fixture.nextTurn { #expect(viewModel.sendMessage(text: "Something else")) }

        #expect(turn.json["content"] as? String == "Something else")
        #expect(sentAttachmentIds(turn).isEmpty)
        #expect(await fixture.sentTurns().count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWaitingMessageIsNeverSentIntoAnotherChat() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        try await fixture.attachUploaded("a.txt", id: "att_a")
        let upload = gated(uploaded("att_b", fileName: "b.txt"))
        await fixture.transport.push(upload.answer)
        try fixture.attach("b.txt")
        #expect(viewModel.sendMessage(text: "About the first chat"))

        viewModel.createNewChat()
        await fixture.heldMessageGone()

        // It comes back to the composer, for the user to send where they
        // choose, and its upload goes on there.
        #expect(viewModel.queuedMessages.isEmpty)
        #expect(viewModel.pendingAttachments.map(\.fileName) == ["a.txt", "b.txt"])
        #expect(viewModel.takeReturnedDraft() == "About the first chat")
        upload.open()
        await fixture.composer { $0.last?.processingState == .completed }
        #expect(await fixture.sentTurns().isEmpty)

        let turn = try await fixture.nextTurn { #expect(viewModel.sendMessage(text: "Asked here")) }

        #expect(turn.json["content"] as? String == "Asked here")
        #expect(sentAttachmentIds(turn) == ["att_a", "att_b"])
        #expect(await fixture.sentTurns().count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWaitingMessageLeftForAnotherChatComesBackAfterTheNavigationClearsTheComposer() async throws {
        let fixture = try await Fixture()
        let viewModel = fixture.viewModel
        let upload = gated(uploaded("att_b", fileName: "b.txt"))
        await fixture.transport.push(upload.answer)
        try fixture.attach("b.txt")
        #expect(viewModel.sendMessage(text: "Keep me"))

        // As a tapped notification opens another chat.
        viewModel.createNewChat()
        viewModel.requestNavigation(to: .chat)
        await fixture.heldMessageGone()

        #expect(viewModel.takeReturnedDraft() == nil)
        let request = try #require(viewModel.navigationRequest)
        viewModel.consumeNavigationRequest(id: request.id)
        #expect(viewModel.takeReturnedDraft() == "Keep me")
        upload.open()
        await fixture.composer { $0.last?.processingState == .completed }
    }

    @Test func aMessageThatComesBackGoesAheadOfWhatWasTypedSince() {
        #expect(composerDraft(returning: "Read both", before: "") == "Read both")
        #expect(composerDraft(returning: "Read both", before: " \n") == "Read both")
        #expect(composerDraft(returning: "Read both", before: "And this one") == "Read both\n\nAnd this one")
    }
}
