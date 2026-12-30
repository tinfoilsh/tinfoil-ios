import Foundation
import SwiftUI
import Testing
import UIKit
@testable import TinfoilChat

/// A control plane that issues one free key.
private struct FreeKeyControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

/// A control plane that mints a chat token for an organization's workspace,
/// and only for that organization.
struct WorkspaceTokenControlPlane: ControlPlaneTransport {
    let organization: String

    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        guard path == Constants.API.SessionToken.chatPath,
              query == [URLQueryItem(name: Constants.API.SessionToken.workspaceQuery, value: organization)] else {
            Issue.record("a workspace asked for access other than its organization's chat token: \(path) \(query)")
            throw HarnessError(code: HarnessErrorCode.connection, message: "unexpected", action: .stop)
        }
        let body = #"{"key":"tok_org","is_free_tier":false,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

/// The content key a test account reads, which a test can change.
@MainActor
private final class HeldKey {
    var bytes: Data? = Data(repeating: 7, count: 32)
    /// The key cannot be read, as while the device is locked.
    var unreadable = false
}

/// How many times the app was asked to show the sign-in.
private final class SignInPrompts: @unchecked Sendable {
    var count = 0
}

private let sessionAnswer: [String: Any] = [
    "protocol": ["version": 1, "minimum": 1], "user": ["id": "", "anonymous": true], "rateLimit": ["kind": NSNull()],
    "models": [], "auto": ["default": "", "levels": []], "defaultModel": "gpt-oss-120b", "widgets": [], "profileDefaults": [:],
    "composer": ["attachments": [["accept": [".txt"], "maxBytes": 1000]], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
    "presets": [], "features": [:],
]

@MainActor
private func makeAccount(
    userId: String?,
    workspace: String? = nil,
    answers: [ScriptedTransport.Answer],
    key: HeldKey? = nil,
    settings: MemoryProfileStorage = MemoryProfileStorage(),
    cloudSync: Bool = true,
    sessionEnded: Bool = false
) -> (account: HarnessAccount, transport: ScriptedTransport) {
    let key = key ?? HeldKey()
    let transport = ScriptedTransport(answers)
    let controlPlane: ControlPlaneTransport
    if let workspace {
        controlPlane = WorkspaceTokenControlPlane(organization: workspace)
    } else {
        controlPlane = FreeKeyControlPlane()
    }
    // An account whose session ended still holds the token last issued, and
    // is issued no other.
    let credentials = HarnessCredentialProvider(
        identity: { refresh in userId == nil || (refresh && sessionEnded) ? nil : "jwt" },
        chatAccess: ChatAccessCache(controlPlane: controlPlane, workspace: workspace) { _ in },
        anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
    )
    let client = HarnessClient(credentials: credentials, transport: transport, workspace: workspace, languages: { ["en"] })
    let account = HarnessAccount(
        userId: userId,
        workspace: workspace,
        client: client,
        credentials: credentials,
        keyBytes: {
            if key.unreadable { throw KeychainError.unavailable }
            return key.bytes
        },
        settings: settings,
        cloudSync: cloudSync
    )
    return (account, transport)
}

@Suite("Harness account")
@MainActor
struct HarnessAccountTests {
    @Test func restoringCloudSyncOnlyShowsLocalChatsWhenChosenAndEnabled() throws {
        let (account, _) = makeAccount(userId: "user-1", answers: [], cloudSync: false)
        defer { account.dispose() }
        let session = ChatSession(account: account, device: DeviceThreadStore(directory: nil), cache: ChatListCache(directory: nil), receipts: nil)
        let model = ChatViewModel(session: session)
        let page = CloudSyncSettingsView(viewModel: model, onRequestCloseSettings: {})
        let settings = SettingsManager.shared
        let previous = settings.workspace
        let workspace = Constants.Workspaces.organizationIdPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let defaults = UserDefaults.standard
        let sync = ChatWorkspaceStore.scoped(Constants.StorageKeys.Settings.cloudSyncEnabled, workspace: workspace)
        let local = ChatWorkspaceStore.scoped(Constants.StorageKeys.Settings.localOnlyModeEnabled, workspace: workspace)
        let tab = ChatWorkspaceStore.scoped(Constants.StorageKeys.Settings.cloudSyncActiveTab, workspace: workspace)
        defer {
            settings.bindWorkspace(previous)
            for key in [sync, local, tab] { defaults.removeObject(forKey: key) }
        }

        defaults.set(false, forKey: sync)
        settings.bindWorkspace(workspace)
        model.restoreStorageTab()
        #expect(model.activeStorageTab == .local)

        settings.bindWorkspace(previous)
        defaults.set(true, forKey: sync)
        settings.bindWorkspace(workspace)
        model.restoreStorageTab()
        #expect(model.activeStorageTab == .cloud)
        #expect(defaults.object(forKey: tab) == nil)
        #expect(page.localChatsBinding == nil)

        session.list.deviceEdits.add(try ThreadSummary(jsonObject: [
            "id": "t", "title": "Device chat", "titleState": "generated", "activityAt": "2026-01-01T00:00:00Z",
            "model": "gpt-oss-120b", "webSearchEnabled": true, "pinned": false, "messageCount": 1,
        ]))
        let existing = try #require(page.localChatsBinding)
        #expect(!existing.wrappedValue)
        existing.wrappedValue = true
        #expect(defaults.object(forKey: local) as? Bool == true)
        settings.bindWorkspace(previous)
        defaults.set(ChatStorageTab.local.rawValue, forKey: tab)
        settings.bindWorkspace(workspace)
        model.restoreStorageTab()
        #expect(model.activeStorageTab == .local)

        let toggle = try #require(page.localChatsBinding)
        #expect(toggle.wrappedValue)
        toggle.wrappedValue = false
        #expect(model.activeStorageTab == .cloud)
        #expect(page.localChatsBinding == nil)
        #expect(session.list.deviceListed.map(\.id) == ["t"])
        toggle.wrappedValue = true
        #expect(defaults.object(forKey: local) as? Bool == false)
        settings.bindWorkspace(previous)
        settings.bindWorkspace(workspace)
        defaults.set(ChatStorageTab.local.rawValue, forKey: tab)
        model.restoreStorageTab()
        #expect(page.localChatsBinding == nil)
        #expect(model.activeStorageTab == .cloud)
    }

    @Test func remoteImagesUseTheHarnessBodyAndNeedNoContentKey() async throws {
        let bytes = Data([1, 2, 3])
        let (account, transport) = makeAccount(userId: "user-1", answers: [Answers.json([
            "image_bytes": bytes.base64EncodedString(), "image_content_type": "image/png",
        ])], cloudSync: false)
        let imageURL = "https://images.example/private-token.png"
        let result = try await HarnessMetadata.image(account, url: imageURL)
        #expect(result == bytes)
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.route == .remoteImage)
        #expect(request.json["url"] as? String == imageURL)
        #expect(request.json["animated"] as? Bool == true)
        #expect(request.json["key"] == nil)
        #expect(!request.headers.values.contains { $0.contains(imageURL) })
        account.dispose()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemoteGIFPlaysDistinctFrames() async throws {
        let gif = "R0lGODlhAgACAPAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQAFAAAACwAAAAAAgACAAACAoRRACH5BAAUAAAALAAAAAACAAIAgP///wAAAAIChFEAOw=="
        let (account, _) = makeAccount(userId: nil, answers: [Answers.json([
            "image_bytes": gif, "image_content_type": "image/gif",
        ])], cloudSync: false)
        defer { account.dispose() }
        let data = try await HarnessMetadata.image(account, url: "https://images.example/animation")
        let frames = GIFPlayback.frames(in: data)
        var iterator = frames.makeAsyncIterator()
        let first = try #require(await iterator.next())
        let second = try #require(await iterator.next())
        let firstPixels = try #require(UIImage(cgImage: first).pngData())
        let secondPixels = try #require(UIImage(cgImage: second).pngData())
        #expect(firstPixels != secondPixels)
    }

    @Test func projectsListInTheHarnesssOrderEachLastActiveWhenItSays() async throws {
        let (account, transport) = makeAccount(userId: "user-1", answers: [
            Answers.json(["projects": [[
                "id": "used", "name": "Taxes", "description": "", "systemInstructions": "", "color": NSNull(),
                "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z", "activityAt": "2026-01-09T00:00:00Z",
            ]], "nextCursor": "c2"]),
            Answers.json(["projects": [[
                "id": "edited", "name": "Trips", "description": "", "systemInstructions": "", "color": "blue",
                "createdAt": "2026-01-02T00:00:00Z", "updatedAt": "2026-01-05T00:00:00Z", "activityAt": "2026-01-05T00:00:00Z",
            ]], "nextCursor": ""]),
        ])

        let projects = try await HarnessProjects.list(account).map(Project.init)

        // The project whose chat was used last lists first, though the other
        // was created and changed after it.
        #expect(projects.map(\.id) == ["used", "edited"])
        #expect(projects.first?.lastActive == ISO8601DateFormatter().date(from: "2026-01-09T00:00:00Z"))
        let requests = await transport.requests
        #expect(requests.map(\.route) == [.projectsList, .projectsList])
        #expect(requests.map { $0.json["cursor"] as? String } == [nil, "c2"])
        account.dispose()
    }

    @Test func aDocumentThatReplacesAnotherNamesItBeforeItsFile() async throws {
        var session = sessionAnswer
        var composer = try #require(session["composer"] as? [String: Any])
        composer["projectDocuments"] = [["accept": [".txt"], "maxBytes": 1000]]
        session["composer"] = composer
        let stored: [String: Any] = [
            "id": "doc-1", "projectId": "project-1", "filename": "notes.txt", "contentType": "text/plain", "sizeBytes": 5, "hasFile": true,
        ]
        let (account, transport) = makeAccount(userId: "user-1", answers: [Answers.json(session), Answers.json(stored)])

        let document = try await HarnessProjects.uploadDocument(
            account, projectId: "project-1", replacing: "doc-1", file: Data("Notes".utf8), fileName: "notes.txt", mimeType: "text/plain"
        )

        #expect(document.id == "doc-1")
        #expect(ProjectDocument(document).hasFile)
        let upload = try #require(await transport.requests.last)
        #expect(upload.route == .projectDocumentUpload)
        let form = String(decoding: upload.body, as: UTF8.self)
        let file = try #require(form.range(of: "name=\"file\""))
        for field in ["documentId", "key", "projectId"] {
            let named = try #require(form.range(of: "name=\"\(field)\""))
            #expect(named.upperBound < file.lowerBound)
        }
        #expect(form.contains("name=\"documentId\"\r\n\r\ndoc-1\r\n"))
        #expect(form.contains("name=\"projectId\"\r\n\r\nproject-1\r\n"))
        account.dispose()
    }

    @Test func aNewDocumentNamesNoDocumentToReplace() async throws {
        var session = sessionAnswer
        var composer = try #require(session["composer"] as? [String: Any])
        composer["projectDocuments"] = [["accept": [".txt"], "maxBytes": 1000]]
        session["composer"] = composer
        let stored: [String: Any] = [
            "id": "doc-2", "projectId": "project-1", "filename": "notes.txt", "contentType": "text/plain", "sizeBytes": 5,
        ]
        let (account, transport) = makeAccount(userId: "user-1", answers: [Answers.json(session), Answers.json(stored)])

        let document = try await HarnessProjects.uploadDocument(
            account, projectId: "project-1", file: Data("Notes".utf8), fileName: "notes.txt", mimeType: "text/plain"
        )

        #expect(!ProjectDocument(document).hasFile)
        let upload = try #require(await transport.requests.last)
        #expect(!String(decoding: upload.body, as: UTF8.self).contains("documentId"))
        account.dispose()
    }

    @Test func aDocumentsFileIsDownloadedWithTheContentKey() async throws {
        let file = Data([1, 2, 3])
        let (account, transport) = makeAccount(userId: "user-1", answers: [{ _ in
            HarnessResponse.collected(status: 200, headers: ["content-type": "application/octet-stream"], sealed: true, body: file)
        }])

        let downloaded = try await HarnessProjects.downloadDocument(account, projectId: "project-1", documentId: "doc-1")

        #expect(downloaded == file)
        let request = try #require(await transport.requests.first)
        #expect(request.route == .projectDocumentDownload)
        #expect(request.json["projectId"] as? String == "project-1")
        #expect(request.json["documentId"] as? String == "doc-1")
        #expect(request.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
        account.dispose()
    }

    @Test func artifactsAreListedByProjectAndCursorWithTheContentKey() async throws {
        let listed: [String: Any] = [
            "artifacts": [[
                "artifactId": "art-1", "threadId": "thread-1", "threadTitle": "Plans", "projectId": NSNull(), "messageId": "msg-1", "toolCallId": "call-1",
                "title": "", "sourceType": "slides", "createdAt": "2026-01-01T00:00:00Z",
            ]],
            "nextCursor": "c2",
            "indexing": true,
        ]
        let (account, transport) = makeAccount(userId: "user-1", answers: [
            Answers.json(listed), Answers.json(["artifacts": [], "nextCursor": "", "indexing": false]),
        ])

        let page = try await HarnessArtifacts.list(account, projectId: "project-1", cursor: "c1")

        #expect(page.nextCursor == "c2")
        #expect(page.indexing)
        let artifact = try #require(page.artifacts.first)
        #expect(artifact.projectId == nil)
        // A kind a later harness adds shows as a generic artifact.
        #expect(artifact.kind == nil)
        #expect(artifact.sourceType.value2 == "slides")
        let request = try #require(await transport.requests.first)
        #expect(request.route == .artifactsList)
        #expect(request.json["projectId"] as? String == "project-1")
        #expect(request.json["cursor"] as? String == "c1")
        #expect(request.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())

        // The first page of every chat's artifacts names neither.
        let all = try await HarnessArtifacts.list(account)
        #expect(all.artifacts.isEmpty)
        #expect(!all.indexing)
        let first = try #require(await transport.requests.last)
        #expect(first.json["projectId"] == nil)
        #expect(first.json["cursor"] == nil)
        account.dispose()
    }

    @Test func aFileArtifactIsReadAsItsReplyGaveItFromItsChat() async throws {
        let file = Data("%PDF-1.7 the report".utf8)
        let (account, transport) = makeAccount(userId: "user-1", answers: [{ _ in
            HarnessResponse.collected(status: 200, headers: ["content-type": "application/octet-stream"], sealed: true, body: file)
        }])

        #expect(try await HarnessArtifacts.file(account, threadId: "thread-1", attachmentId: "att-1") == file)

        let request = try #require(await transport.requests.first)
        #expect(request.route == .attachmentGet)
        #expect(request.json["id"] as? String == "att-1")
        #expect(request.json["threadId"] as? String == "thread-1")
        #expect(request.json["original"] as? Bool == true)
        account.dispose()
    }

    @Test func anArtifactOpensByItsIdAtItsLatestVersionWithTheArgumentsItsWidgetReads() async throws {
        let latest: [String: Any] = [
            "artifactId": "art-1", "threadId": "thread-2", "threadTitle": "Plans", "projectId": "project-1", "messageId": "msg-7", "toolCallId": "call-3",
            "title": "Plan", "sourceType": "markdown", "createdAt": "2026-01-02T00:00:00Z",
        ]
        // A call that revises an artifact names it among its arguments.
        let arguments = ##"{"artifactId":"art-1","title":"Plan","source":{"type":"markdown","markdown":"# Plan"}}"##
        let (account, transport) = makeAccount(userId: "user-1", answers: [Answers.json(["artifact": latest, "arguments": arguments])])
        let listed = try JSONDecoder().decode(ListedArtifact.self, from: JSONSerialization.data(withJSONObject: latest))
        #expect(listed.kind == .markdown)

        let opened = try await HarnessArtifacts.get(account, artifactId: "art-1")

        #expect(opened.artifact == listed)
        let args = try JSONDecoder().decode(ArtifactPreviewWidget.Args.self, from: Data(opened.arguments.utf8))
        #expect(args.title == "Plan")
        #expect(args.source.type == .markdown)
        #expect(args.source.markdown == "# Plan")
        let request = try #require(await transport.requests.first)
        #expect(request.route == .artifactGet)
        #expect(request.json["artifactId"] as? String == "art-1")
        #expect(request.json["threadId"] == nil)
        #expect(request.json["messageId"] == nil)
        #expect(request.json["toolCallId"] == nil)
        #expect(request.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
        account.dispose()
    }

    @Test func aChatsArtifactsAreReadByItsIdWithTheLatestVersionOfThoseRevisedSince() async throws {
        let latest: [String: Any] = [
            "artifactId": "art-1", "threadId": "thread-2", "threadTitle": "Plans", "projectId": NSNull(), "messageId": "msg-7", "toolCallId": "call-3",
            "title": "Plan v2", "sourceType": "html", "createdAt": "2026-01-02T00:00:00Z",
        ]
        let (account, transport) = makeAccount(userId: "user-1", answers: [Answers.json(["artifacts": [
            ["messageId": "msg-1", "toolCallId": "call-1", "artifactId": "art-1", "latest": latest],
            ["messageId": "msg-1", "toolCallId": "call-2", "artifactId": "art-2"],
        ]])])

        let drawn = try await HarnessArtifacts.thread(account, threadId: "thread-1")

        #expect(drawn.map(\.call) == [ArtifactCall(messageId: "msg-1", toolCallId: "call-1"), ArtifactCall(messageId: "msg-1", toolCallId: "call-2")])
        #expect(drawn.map(\.artifactId) == ["art-1", "art-2"])
        let revised = try #require(drawn.first?.latest)
        #expect(revised.threadId == "thread-2")
        #expect(revised.title == "Plan v2")
        #expect(revised.kind == .html)
        #expect(drawn.last?.latest == nil)
        let request = try #require(await transport.requests.first)
        #expect(request.route == .artifactsThread)
        #expect(request.json["threadId"] as? String == "thread-1")
        #expect(request.json["key"] as? String == Data(repeating: 7, count: 32).base64EncodedString())
        account.dispose()
    }

    @Test func malformedRemoteImagesAreRefused() async throws {
        let (account, transport) = makeAccount(userId: nil, answers: [Answers.json([
            "image_bytes": "not-base64", "image_content_type": "image/png",
        ])], cloudSync: false)
        await #expect(throws: LinkMetadataError.self) {
            try await HarnessMetadata.image(account, url: "https://images.example/photo.png")
        }
        #expect(await transport.requests.count == 1)
        account.dispose()
    }

    @Test func aCanceledImageWaiterStillWarmsItsAccountsCache() async throws {
        let bytes = Data([1, 2, 3])
        let (account, transport) = makeAccount(userId: nil, answers: [Answers.json([
            "image_bytes": bytes.base64EncodedString(), "image_content_type": "image/png",
        ])], cloudSync: false)
        let service = LinkMetadataService()
        await service.bind(account)
        await transport.hold()
        let pending = Task { try await service.image(for: "https://images.example/photo.png") }
        await transport.arrived()
        pending.cancel()
        await transport.release()
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(try await service.image(for: "https://images.example/photo.png") == bytes)
        #expect(await transport.requests.count == 1)
        account.dispose()
    }

    @Test func anImageFromAnOldAccountCannotReplaceTheNewAccountsCache() async throws {
        let original = Data([1, 2, 3])
        let replacement = Data([4, 5, 6])
        let (first, firstTransport) = makeAccount(userId: nil, answers: [Answers.json([
            "image_bytes": original.base64EncodedString(), "image_content_type": "image/png",
        ])], cloudSync: false)
        let (second, secondTransport) = makeAccount(userId: nil, answers: [Answers.json([
            "image_bytes": replacement.base64EncodedString(), "image_content_type": "image/png",
        ])], cloudSync: false)
        let service = LinkMetadataService()
        await service.bind(first)
        await firstTransport.hold()
        let pending = Task { try await service.image(for: "https://images.example/photo.png") }
        await firstTransport.arrived()
        await service.bind(second)
        #expect(try await service.image(for: "https://images.example/photo.png") == replacement)
        await firstTransport.release()
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(try await service.image(for: "https://images.example/photo.png") == replacement)
        #expect(await secondTransport.requests.count == 1)
        first.dispose()
        second.dispose()
    }

    @Test func settingsReadWithTheHeldKeyNeedNoReloadUntilTheKeyChanges() async throws {
        let key = HeldKey()
        let (account, _) = makeAccount(userId: "user-1", answers: [Answers.json(sessionAnswer), Answers.json(["language": "French"])], key: key)
        // An account opened with the key held reads with it before its
        // settings have loaded.
        #expect(account.readsHeldKey)
        try await account.refresh()
        #expect(account.keyReady)
        #expect(account.readsHeldKey)
        key.bytes = Data(repeating: 8, count: 32)
        #expect(!account.readsHeldKey)
        key.bytes = Data(repeating: 7, count: 32)
        account.invalidateKey()
        #expect(!account.readsHeldKey)
    }

    @Test func aKeySetAfterTheAccountOpenedWithoutOneLoadsItAgain() async throws {
        let key = HeldKey()
        key.bytes = nil
        let (account, _) = makeAccount(userId: "user-1", answers: [], key: key)
        #expect(account.readsHeldKey)
        key.bytes = Data(repeating: 7, count: 32)
        #expect(!account.readsHeldKey)
    }

    @Test func aRefusedKeyIsNotAskedForAgainUntilAnotherIsHeld() async throws {
        let key = HeldKey()
        let (account, _) = makeAccount(userId: "user-1", answers: [Answers.json(sessionAnswer), Answers.refusal(409, code: HarnessErrorCode.keyMismatch, action: "unlock")], key: key)
        try await account.refresh()
        #expect(account.keyLocked)
        #expect(!account.profileFailed)
        #expect(account.readsHeldKey)
        key.bytes = nil
        #expect(!account.readsHeldKey)
    }

    @Test func aKeyTheLockedDeviceCannotReadIsNotTakenForAMissingOne() async throws {
        let key = HeldKey()
        key.unreadable = true
        let (account, _) = makeAccount(userId: "user-1", answers: [
            Answers.json(sessionAnswer),
            Answers.json(sessionAnswer), Answers.json(["language": "French"]),
        ], key: key)
        try await account.refresh()
        #expect(!account.keyLocked)
        #expect(account.profileFailed)
        key.unreadable = false
        try await account.refresh(credentials: true)
        #expect(!account.profileFailed)
        #expect(account.keyReady)
        #expect(account.profile["language"] as? String == "French")
    }

    @Test func aKeyRefusedWhenTheSettingsAreReadAgainInTheBackgroundIsLocked() async throws {
        let (account, _) = makeAccount(userId: "user-1", answers: [
            Answers.json(sessionAnswer), Answers.json(["language": "French"]),
            Answers.refusal(409, code: HarnessErrorCode.keyMismatch, action: "unlock"),
        ])
        try await account.refresh()
        #expect(account.keyReady)
        await account.refreshProfile(background: true)
        #expect(account.keyLocked)
        #expect(!account.keyReady)
        #expect(account.profile["language"] as? String == "French")
    }

    @Test func aFailedCheckForChangesKeepsTheLastSyncUntilACheckSucceeds() async throws {
        let tokens: [String: Any] = ["chats": "c1", "profile": "p1", "projects": "j1"]
        let (account, _) = makeAccount(userId: "user-1", answers: [
            Answers.json(sessionAnswer), Answers.json([:]),
            Answers.json(tokens), Answers.json([:]),
            Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry"),
            Answers.json(tokens),
        ])
        try await account.refresh()
        #expect(account.syncStatus.lastSyncedAt == nil)

        await account.checkChanges()
        let synced = try #require(account.syncStatus.lastSyncedAt)
        #expect(!account.syncStatus.failing)

        await account.checkChanges()
        #expect(account.syncStatus.failing)
        #expect(account.syncStatus.lastSyncedAt == synced)

        await account.checkChanges()
        #expect(!account.syncStatus.failing)
        #expect(try #require(account.syncStatus.lastSyncedAt) > synced)

        account.invalidateKey()
        #expect(account.syncStatus.lastSyncedAt == nil)
    }

    @Test func aChangeOfTheAccountsConnectorsShowsAsTheirRevision() async throws {
        let (account, transport) = makeAccount(userId: "user-1", answers: [
            Answers.json(sessionAnswer), Answers.json([:]),
            Answers.json(["chats": "c1", "profile": "p1", "projects": "j1", "connectors": "n1"]), Answers.json([:]),
            Answers.json(["chats": "c1", "profile": "p1", "projects": "j1", "connectors": "n2"]),
        ])
        try await account.refresh()
        #expect(account.connectorRevision == nil)

        await account.checkChanges()
        #expect(account.connectorRevision == "n1")

        // Only the connectors changed, so nothing else is read again.
        await account.checkChanges()
        #expect(account.connectorRevision == "n2")
        #expect(account.chatRevision == "c1")
        #expect(await transport.requests.map(\.route) == [.session, .profileGet, .changes, .profileGet, .changes])
    }

    @Test func aChatServiceThatKeepsNoConnectorsNamesNoRevisionOfThem() async throws {
        let (account, _) = makeAccount(userId: "user-1", answers: [
            Answers.json(sessionAnswer), Answers.json([:]),
            Answers.json(["chats": "c1", "profile": "p1", "projects": "j1"]), Answers.json([:]),
        ])
        try await account.refresh()

        await account.checkChanges()

        #expect(account.syncStatus.lastSyncedAt != nil)
        #expect(!account.syncStatus.failing)
        #expect(account.chatRevision == "c1")
        #expect(account.projectRevision == "j1")
        #expect(account.connectorRevision == nil)
    }

    @Test func settingsTheHarnessRefusesAnAccountWhoseSessionEndedAskForASignIn() async throws {
        let prompts = SignInPrompts()
        let observer = NotificationCenter.default.addObserver(forName: .chatAuthenticationRequired, object: nil, queue: nil) { _ in prompts.count += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        let refused = Answers.refusal(401, code: HarnessErrorCode.unauthenticated, action: "reauthenticate")
        let (account, _) = makeAccount(userId: "user-1", answers: [Answers.json(sessionAnswer), refused, refused], sessionEnded: true)
        try await account.refresh()
        #expect(prompts.count == 1)
        await #expect(throws: HarnessError.self) { try await account.updateProfile(["language": "French"]) }
        #expect(prompts.count == 2)
    }

    @Test func settingsThisDeviceHoldsShowBeforeTheSessionLoads() async throws {
        let settings = MemoryProfileStorage()
        settings.local = ["language": "French", "reasoningEffort": "high"]
        let (signedOut, transport) = makeAccount(userId: nil, answers: [], settings: settings)
        #expect(signedOut.profileReady)
        #expect(signedOut.keyReady)
        #expect(signedOut.profile["language"] as? String == "French")
        #expect(signedOut.effectiveProfile.reasoningEffort == "high")
        #expect(await transport.requests.isEmpty)

        let (withoutSync, _) = makeAccount(userId: "user-1", answers: [], settings: settings, cloudSync: false)
        #expect(withoutSync.profileReady)
        #expect(!withoutSync.keyReady)
        #expect(withoutSync.profile["language"] as? String == "French")
    }

    @Test func theModelsTheLastSessionOfferedShowUntilTheSessionLoadsWhichKeepsItsOwn() async throws {
        let settings = MemoryProfileStorage()
        settings.keptModels = [Components.Schemas.SessionModel(id: "kimi-k3", label: "Kimi K3", shortLabel: "Kimi", compactLabel: "K3", icon: "moonshot.png", description: "", badges: [], deprecated: false, multimodal: false)]
        var opened = sessionAnswer
        opened["models"] = [
            ["id": "auto", "label": "Auto", "shortLabel": "Auto", "compactLabel": "Auto", "icon": "", "description": "", "badges": [], "reasoning": NSNull(), "deprecated": false, "multimodal": true, "auto": true],
            ["id": "gpt-oss-120b", "label": "GPT-OSS 120B", "shortLabel": "GPT-OSS", "compactLabel": "GPT-OSS", "icon": "openai.png", "description": "", "badges": [], "reasoning": NSNull(), "deprecated": false, "multimodal": false],
        ]
        let (account, _) = makeAccount(userId: nil, answers: [Answers.json(opened)], settings: settings)
        #expect(account.models.map(\.id) == ["kimi-k3"])

        try await account.refresh()

        #expect(account.models.map(\.id) == ["auto", "gpt-oss-120b"])
        #expect(settings.keptModels == account.session?.models)
    }

    @Test func aQuotaOfAKindThisClientDoesNotKnowClearsADailyQuotaButLeavesAnHourlyBudget() async throws {
        let (account, _) = makeAccount(userId: nil, answers: [])
        let monthly = try JSONDecoder().decode(HarnessRateLimit.self, from: Data(#"{"kind":"monthly","maxRequests":100,"remaining":50}"#.utf8))

        account.reportRateLimit(HarnessRateLimit(kind: .named(.freeDaily), maxRequests: 20, remaining: 3))
        account.reportRateLimit(monthly)
        #expect(account.rateLimit.flatMap(RateLimitInfo.init) == nil)

        let hourly = HarnessRateLimit(kind: .named(.hourly), inputTokens: .init(max: 2_000_000, used: 500_000, remaining: 1_500_000))
        account.reportMintedRateLimit(ChatQuota(hourly))
        account.reportRateLimit(monthly)
        #expect(account.rateLimit == hourly)
    }

    @Test func onlyTheControlPlaneCanReplaceSharedProUsage() throws {
        let (account, _) = makeAccount(userId: "user-1", answers: [])
        let hourly = HarnessRateLimit(kind: .named(.hourly))
        let windows = UsageWindow.ID.allCases.map { UsageWindow(id: $0, usedPercent: 50, resetsAt: .distantFuture, resetsInFull: true) }
        let plan = try #require(UsagePlan(wireValue: "pro", name: "Tinfoil Plus"))
        account.reportMintedRateLimit(ChatQuota(hourly, usagePlan: plan, usageWindows: windows))
        account.reportRateLimit(HarnessRateLimit(kind: .named(.hourly), inputTokens: .init(max: 100, used: 30, remaining: 70)))
        account.reportUsage(.init(promptTokens: 5, completionTokens: 3, totalTokens: 8))
        #expect(account.quota?.usagePlan == plan)
        #expect(account.quota?.usageWindows == windows)
        #expect(account.rateLimit == hourly)
        account.reportMintedRateLimit(ChatQuota(hourly))
        #expect(account.quota?.usagePlan == nil)
        #expect(account.quota?.usageWindows == [])
    }

    @Test func aThemeOrFontThisClientDoesNotKnowLeavesTheOtherSettingsShown() async throws {
        let settings = MemoryProfileStorage()
        settings.local = ["themeMode": "sepia", "chatFont": "handwritten", "reasoningEffort": "high"]
        let (account, _) = makeAccount(userId: nil, answers: [], settings: settings)
        #expect(account.effectiveProfile.reasoningEffort == "high")
        #expect(account.profile["themeMode"] as? String == "sepia")
    }

    @Test func settingsThatFailedForAnotherReasonLoadOnTheNextRefresh() async throws {
        let (account, _) = makeAccount(userId: "user-1", answers: [
            Answers.json(sessionAnswer), Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry"),
            Answers.json(sessionAnswer), Answers.json(["language": "French"]),
        ])
        try await account.refresh()
        #expect(account.profileFailed)
        #expect(!account.keyLocked)
        try await account.refresh(credentials: true)
        #expect(!account.profileFailed)
        #expect(account.profileReady)
        #expect(account.profile["language"] as? String == "French")
    }

    @Test func aSavedPromptIsSentAloneSoPromptsThisDeviceHasNotLoadedStay() async throws {
        var session = sessionAnswer
        session["features"] = ["promptPresetEdits": true]
        let stored: [String: Any] = ["customPromptPresets": [["id": "user:a", "name": "A"], ["id": "user:b", "name": "B"], ["id": "user:c", "name": "C"]]]
        let (account, transport) = makeAccount(userId: "user-1", answers: [
            Answers.json(session), Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry"), Answers.json(stored),
        ])
        try await account.refresh()
        #expect(!account.profileReady)

        try await account.editPrompts(PromptEdits(save: [["id": "user:c", "name": "C"]]))

        let update = try #require(await transport.requests.last)
        #expect(update.route == .profileUpdate)
        let saved = try #require(update.json["savePromptPresets"] as? [[String: Any]])
        #expect(saved.map { $0["id"] as? String } == ["user:c"])
        #expect(update.json["patch"] == nil)
        #expect((account.profile["customPromptPresets"] as? [Any])?.count == 3)
    }

    @Test(arguments: [true, false])
    func aChangedPromptIsSentAsTheChangeOrWholeAsThisDeviceHasIt(updates: Bool) async throws {
        var session = sessionAnswer
        session["features"] = ["promptPresetEdits": true, "promptPresetUpdates": updates]
        let preset: [String: Any] = ["id": "user:a", "name": "A", "model": "kimi-k3", "webSearchEnabled": false]
        var renamed = preset
        renamed["name"] = "A2"
        let (account, transport) = makeAccount(userId: "user-1", answers: [
            Answers.json(session), Answers.json(["customPromptPresets": [preset]]), Answers.json(["customPromptPresets": [renamed]]),
        ])
        try await account.refresh()

        try await account.editPrompts(PromptEdits(update: [["id": "user:a", "name": "A2"]]))

        let update = try #require(await transport.requests.last)
        #expect(update.route == .profileUpdate)
        if updates {
            // Only what changed, so what another device saved since stays.
            let sent = try #require(update.json["updatePromptPresets"] as? [[String: Any]])
            #expect(sent.count == 1)
            #expect(NSDictionary(dictionary: sent[0]) == NSDictionary(dictionary: ["id": "user:a", "name": "A2"]))
            #expect(update.json["savePromptPresets"] == nil)
        } else {
            let sent = try #require(update.json["savePromptPresets"] as? [[String: Any]])
            #expect(sent.count == 1)
            #expect(NSDictionary(dictionary: sent[0]) == NSDictionary(dictionary: ["id": "user:a", "name": "A2", "model": "kimi-k3", "webSearchEnabled": false]))
            #expect(update.json["updatePromptPresets"] == nil)
        }
        let shown = try #require((account.profile["customPromptPresets"] as? [[String: Any]])?.first)
        #expect(NSDictionary(dictionary: shown) == NSDictionary(dictionary: renamed))
    }

    @Test func aSignedOutCallersSettingsFromThePreviousAppUpgradeAsTheProfileTheHarnessAnswers() async throws {
        let settings = MemoryProfileStorage()
        settings.local = ["language": "Français", "customPromptPresets": [["id": "user:a", "name": "A"]]]
        let upgraded: [String: Any] = ["language": "French", "customPromptPresets": [["id": "user:a", "name": "A", "systemPrompt": ""]]]
        let (account, _) = makeAccount(userId: nil, answers: [Answers.json(sessionAnswer), Answers.json(["profile": upgraded])], settings: settings)

        try await account.refresh()

        #expect(settings.localProfileUpgraded)
        #expect(settings.local["profile"] == nil)
        #expect(settings.local["language"] as? String == "French")
        #expect((settings.local["customPromptPresets"] as? [Any])?.count == 1)
        #expect(account.profile["language"] as? String == "French")
    }

    @Test func aChatServiceWithoutPromptEditsIsSentNoPromptListBeforeTheSettingsLoad() async throws {
        let (account, transport) = makeAccount(userId: "user-1", answers: [
            Answers.json(sessionAnswer), Answers.refusal(503, code: "UPSTREAM_UNAVAILABLE", action: "retry"),
        ])
        try await account.refresh()
        let sent = await transport.requests.count

        await #expect(throws: HarnessError.self) {
            try await account.editPrompts(PromptEdits(save: [["id": "user:c", "name": "C"]]))
        }

        #expect(await transport.requests.count == sent)
        #expect(account.profile["customPromptPresets"] == nil)
    }

    /// A chat service that ignores the workspace serves the user's personal
    /// account instead, whose data the workspace must never show or change.
    @Test func aWorkspaceAsksNothingOfASessionServingAnotherAccount() async throws {
        var personal = sessionAnswer
        personal["user"] = ["id": "user-1", "anonymous": false] as [String: Any]
        let (account, transport) = makeAccount(userId: "user-1~org_b", workspace: "org_b", answers: [Answers.json(personal)])

        do {
            let _: RawJSON = try await account.post(.changes, keyless: true)
            Issue.record("the workspace asked a session serving another account")
        } catch {
            #expect((error as? HarnessError)?.code == HarnessErrorCode.workspaceMismatch)
        }

        #expect(await transport.requests.map(\.route) == [.session])
        #expect(account.session == nil)
        account.dispose()
    }

    @Test func aWorkspaceAsksAboutItsDataOnceItsSessionNamesIt() async throws {
        var workspace = sessionAnswer
        workspace["user"] = ["id": "user-1", "anonymous": false, "org": "org_b"] as [String: Any]
        let (account, transport) = makeAccount(userId: "user-1~org_b", workspace: "org_b", answers: [
            Answers.json(workspace), Answers.json(["chats": "1", "profile": "1", "projects": "1"]),
        ])

        let _: RawJSON = try await account.post(.changes, keyless: true)

        let requests = await transport.requests
        #expect(requests.map(\.route) == [.session, .changes])
        #expect(requests.allSatisfy { $0.headers[HarnessHeader.workspace] == "org_b" && $0.headers[HarnessHeader.inferenceKey] == "tok_org" })
        account.dispose()
    }

    @Test func aPersonalSessionNamingAWorkspaceIsRefused() async throws {
        var workspace = sessionAnswer
        workspace["user"] = ["id": "user-1", "anonymous": false, "org": "org_b"] as [String: Any]
        let (account, _) = makeAccount(userId: "user-1", answers: [Answers.json(workspace)])

        do {
            try await account.refresh()
            Issue.record("a personal account took a session naming a workspace")
        } catch {
            #expect((error as? HarnessError)?.code == HarnessErrorCode.workspaceMismatch)
        }
        #expect(account.session == nil)
    }
}
