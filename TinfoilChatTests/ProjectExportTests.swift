import Foundation
import Testing
@testable import TinfoilChat

@Suite("Project export")
struct ProjectExportTests {
    private struct StaticControlPlane: ControlPlaneTransport {
        func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
            let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
            return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
        }
    }

    private final class RouteQueue: @unchecked Sendable {
        private let lock = NSLock()
        private var queued: [ScriptedTransport.Answer]
        private let pinned: [[String: Any]]

        init(_ answers: [ScriptedTransport.Answer], pinned: [[String: Any]] = []) {
            self.queued = answers
            self.pinned = pinned
        }

        func answer(_ request: HarnessRequest) throws -> HarnessResponse {
            if request.route == .list {
                return try Answers.json(["threads": [], "pinned": pinned, "nextCursor": ""])(request)
            }
            lock.lock()
            let next = queued.isEmpty ? nil : queued.removeFirst()
            lock.unlock()
            guard let next else {
                Issue.record("unscripted request to \(request.route.rawValue)")
                throw HarnessError(code: HarnessErrorCode.connection, message: "unscripted", action: .stop)
            }
            return try next(request)
        }
    }

    private static let keyBytes = Data(repeating: 9, count: 32)
    private static let zipMagic = Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])

    private static func sessionPayload(features: [String: Bool]) -> [String: Any] {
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

    @MainActor
    private static func makeFixture(
        cloudSync: Bool = true,
        pinned: [[String: Any]] = [],
        answers: [ScriptedTransport.Answer]
    ) -> (account: HarnessAccount, session: ChatSession, transport: ScriptedTransport, viewModel: ChatViewModel, auth: AuthManager) {
        let queue = RouteQueue(answers, pinned: pinned)
        let transport = ScriptedTransport(Array(repeating: { try queue.answer($0) }, count: max(answers.count + 16, 24)))
        let controlPlane = StaticControlPlane()
        let credentials = HarnessCredentialProvider(
            identity: { _ in "jwt" },
            chatAccess: ChatAccessCache(controlPlane: controlPlane) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        let client = HarnessClient(credentials: credentials, transport: transport, languages: { ["en"] })
        let account = HarnessAccount(
            userId: "user-1",
            client: client,
            credentials: credentials,
            keyBytes: { Self.keyBytes },
            settings: MemoryProfileStorage(),
            cloudSync: cloudSync
        )
        let session = ChatSession(account: account, device: DeviceThreadStore(directory: nil), cache: ChatListCache(directory: nil), receipts: nil)
        let viewModel = ChatViewModel(session: session)
        let auth = AuthManager()
        auth.localUserData = ["id": "user-1"]
        auth.isAuthenticated = true
        auth.hasActiveSubscription = true
        viewModel.authManager = auth
        return (account, session, transport, viewModel, auth)
    }

    /// Extracts the JSON dictionary carried in the `options` field of a
    /// multipart/form-data request body.
    private static func optionsJSON(from request: HarnessRequest) throws -> [String: Any] {
        let contentType = try #require(request.headers["Content-Type"])
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        let bodyString = String(decoding: request.body, as: UTF8.self)
        let marker = "--\(boundary)\r\nContent-Disposition: form-data; name=\"options\"\r\n\r\n"
        let start = try #require(bodyString.range(of: marker)).upperBound
        let end = try #require(bodyString.range(of: "\r\n--\(boundary)", range: start..<bodyString.endIndex)).lowerBound
        let raw = Data(bodyString[start..<end].utf8)
        return try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    }

    @Test func exportFileNameDerivesSafeSlugFromProjectName() {
        #expect(HarnessProjects.exportFileName(for: "Q4 Roadmap") == "q4-roadmap-export.zip")
        #expect(HarnessProjects.exportFileName(for: "My Research / Plan!") == "my-research-plan-export.zip")
        #expect(HarnessProjects.exportFileName(for: "   ") == "project-export.zip")
    }

    @Test(arguments: [true, false]) @MainActor
    func textOnlyDocumentDownloadsOnDemandWhenOffered(metadata: Bool) async throws {
        let document: [String: Any] = [
            "projectId": "work", "id": "notes", "filename": "notes.pdf", "contentType": "application/pdf",
            "sizeBytes": 100, "updatedAt": "2026-01-01T00:00:00Z",
        ]
        let full = document.merging(["content": "# Notes"]) { _, new in new }
        let summary = document.merging(["hasText": true]) { _, new in new }
        let project: [String: Any] = [
            "id": "work", "name": "Work", "description": "", "systemInstructions": "",
            "documents": [metadata ? summary : full],
        ]
        var answers = [
            Answers.json(Self.sessionPayload(features: metadata ? ["projectDocumentMetadata": true] : [:])),
            Answers.json([:]), Answers.json(project),
        ]
        if metadata {
            answers.append(Answers.json(full))
            answers.append(Answers.json(full.merging(["updatedAt": "2026-01-02T00:00:00Z"]) { _, new in new }))
        }
        let (account, _, transport, viewModel, _) = Self.makeFixture(answers: answers)
        try await account.refresh()
        let opened = try await HarnessProjects.get(account, id: "work")
        viewModel.activeProject = Project(opened)
        let selected = ProjectDocument(try #require(opened.documents?.first))
        let list = try #require(await transport.requests.first { $0.route == .projectsGet })
        let body = try #require(try JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        #expect(body["id"] as? String == "work")
        #expect(body["metadataOnly"] as? Bool == (metadata ? true : nil))
        #expect(await transport.requests.allSatisfy { $0.route != .projectDocumentGet })
        let file = try #require(await viewModel.exportProjectDocument(selected))
        defer { file.remove() }
        #expect(file.url.lastPathComponent == "notes.pdf.md")
        #expect(try Data(contentsOf: file.url) == Data("# Notes".utf8))
        let reads = await transport.requests.filter { $0.route == .projectDocumentGet }
        #expect(reads.count == (metadata ? 1 : 0))
        if metadata {
            let read = try #require(reads.first)
            let request = try #require(try JSONSerialization.jsonObject(with: read.body) as? [String: String])
            #expect(request == ["projectId": "work", "documentId": "notes", "key": Self.keyBytes.base64EncodedString()])
            #expect(await viewModel.exportProjectDocument(selected) == nil)
            #expect(viewModel.projectError != nil)
        }
    }

    @Test @MainActor
    func exportProjectStreamsArchiveToFileAndDerivesLocalFilename() async throws {
        let firstChunk = Data([0x50, 0x4B, 0x03, 0x04])
        let secondChunk = Data([0x14, 0x00, 0x08, 0x00])
        var continuationBox: AsyncThrowingStream<Data, Error>.Continuation?
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            continuationBox = continuation
        }
        let (account, _, transport, _, _) = Self.makeFixture(answers: [
            Answers.json(Self.sessionPayload(features: ["projectExport": true])),
            Answers.json([:]),
            { _ in
                HarnessResponse(
                    status: 200,
                    headers: [
                        "content-type": "application/zip",
                        "content-disposition": #"attachment; filename="tinfoil-project-export.zip""#,
                    ],
                    sealed: true,
                    body: stream
                )
            },
        ])
        try await account.refresh()

        let existingDirs = Set(
            (try? FileManager.default.contentsOfDirectory(
                at: ExportedFile.exportsDirectory,
                includingPropertiesForKeys: nil
            )) ?? []
        )
        let exportTask = Task {
            try await HarnessProjects.exportProject(account, projectId: "proj-42", projectName: "Alpha Project")
        }

        let continuation = try #require(continuationBox)
        continuation.yield(firstChunk)

        // Wait until the first chunk is written to disk while the stream is still open.
        var partialFileURL: URL?
        for _ in 0..<200 {
            let currentDirs = (try? FileManager.default.contentsOfDirectory(
                at: ExportedFile.exportsDirectory,
                includingPropertiesForKeys: nil
            )) ?? []
            if let created = currentDirs.first(where: { !existingDirs.contains($0) }) {
                let candidate = created.appendingPathComponent("alpha-project-export.zip")
                if let data = try? Data(contentsOf: candidate), data == firstChunk {
                    partialFileURL = candidate
                    break
                }
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(partialFileURL != nil)

        continuation.yield(secondChunk)
        continuation.finish()

        let file = try await exportTask.value
        defer { file.remove() }
        #expect(try Data(contentsOf: file.url) == firstChunk + secondChunk)
        #expect(file.url.lastPathComponent == "alpha-project-export.zip")

        let request = try #require(await transport.requests.last { $0.route == .export })
        let options = try Self.optionsJSON(from: request)
        #expect(options["format"] as? String == "project")
        #expect(options["projectId"] as? String == "proj-42")
        #expect(options["key"] as? String == Self.keyBytes.base64EncodedString())
    }

    @Test @MainActor
    func canExportProjectRequiresFeatureCloudKeyAndPremium() async throws {
        let (withoutFeature, _, _, vmWithout, _) = Self.makeFixture(answers: [
            Answers.json(Self.sessionPayload(features: [:])),
            Answers.json([:]),
        ])
        try await withoutFeature.refresh()
        #expect(!vmWithout.canExportProject)

        let (withFeature, _, _, vmWith, authWith) = Self.makeFixture(answers: [
            Answers.json(Self.sessionPayload(features: ["projectExport": true])),
            Answers.json([:]),
        ])
        try await withFeature.refresh()
        #expect(vmWith.canExportProject)

        authWith.hasActiveSubscription = false
        #expect(!vmWith.canExportProject)
    }

    @Test @MainActor
    func exportActiveProjectWritesExportedFileAndHandlesFailures() async throws {
        let project = Project(ProjectView(
            id: "proj-9",
            name: "Legal Review",
            description: "",
            systemInstructions: ""
        ))

        let (account, _, _, viewModel, _) = Self.makeFixture(answers: [
            Answers.json(Self.sessionPayload(features: ["projectExport": true])),
            Answers.json([:]),
            { _ in
                .collected(
                    status: 200,
                    headers: ["content-type": "application/zip"],
                    sealed: true,
                    body: Self.zipMagic
                )
            },
            Answers.refusal(500, code: "EXPORT_FAILED", action: "retry"),
        ])
        try await account.refresh()
        viewModel.activeProject = project

        let exported = try #require(await viewModel.exportActiveProject())
        defer { exported.remove() }
        #expect(exported.url.lastPathComponent == "legal-review-export.zip")
        #expect(try Data(contentsOf: exported.url) == Self.zipMagic)
        #expect(viewModel.projectError == nil)

        // Failure surfaces error on projectError and returns nil.
        let failed = await viewModel.exportActiveProject()
        #expect(failed == nil)
        #expect(viewModel.projectError == "refused")

        // Export is refused while account teardown is active.
        viewModel.projectError = nil
        viewModel.isAccountTeardownInProgress = true
        let duringTeardown = await viewModel.exportActiveProject()
        #expect(duringTeardown == nil)
        #expect(viewModel.projectError == nil)
    }

    @Test @MainActor
    func disablingCloudSyncClearsActiveProjectAndBlocksProjectActions() async throws {
        let project = Project(ProjectView(
            id: "proj-cloud",
            name: "Cloud Only",
            description: "",
            systemInstructions: ""
        ))
        let (account, session, _, viewModel, _) = Self.makeFixture(answers: [
            Answers.json(Self.sessionPayload(features: ["projectExport": true])),
            Answers.json([:]),
        ])
        try await account.refresh()
        viewModel.projects = [project]
        viewModel.activeProject = project
        #expect(session.open.projectId == "proj-cloud")

        await account.storageModeChanged(cloudSync: false)
        await viewModel.loadProjects()

        #expect(viewModel.projects.isEmpty)
        #expect(viewModel.activeProject == nil)
        #expect(session.open.projectId == nil)
        #expect(!viewModel.canExportProject)
        #expect(await viewModel.createProject(name: "Should Not Create") == nil)
    }

    @Test @MainActor
    func projectFavoritesIncludeOnlyChatsInTheActiveProjectWhileMainFavoritesKeepAll() async throws {
        func pinnedRow(id: String, title: String, projectId: String?) -> [String: Any] {
            [
                "id": id,
                "title": title,
                "titleState": "manual",
                "createdAt": "2026-01-01T00:00:00Z",
                "updatedAt": "2026-01-01T00:00:00Z",
                "activityAt": "2026-01-01T00:00:00Z",
                "model": "gpt-oss-120b",
                "projectId": projectId ?? NSNull(),
                "pinned": true,
                "webSearchEnabled": false,
                "messageCount": 2,
                "contextUsage": NSNull(),
                "activeRun": NSNull(),
            ]
        }
        let pinned = [
            pinnedRow(id: "main-fav", title: "Main favorite", projectId: nil),
            pinnedRow(id: "other-fav", title: "Other project favorite", projectId: "proj-other"),
            pinnedRow(id: "work-fav", title: "Work favorite", projectId: "proj-work"),
        ]
        let (account, session, _, viewModel, _) = Self.makeFixture(
            pinned: pinned,
            answers: [
                Answers.json(Self.sessionPayload(features: [:])),
                Answers.json([:]),
            ]
        )
        try await account.refresh()
        try await session.list.refresh()
        viewModel.activeProject = Project(ProjectView(
            id: "proj-work",
            name: "Work",
            description: "",
            systemInstructions: ""
        ))

        #expect(Constants.ChatFavorites.maxChats == 100)
        #expect(viewModel.favoriteChats.map(\.id) == ["work-fav", "other-fav", "main-fav"])
        #expect(viewModel.activeProjectFavoriteChats.map(\.id) == ["work-fav"])
    }

    @Test @MainActor
    func promotesAttachmentAndArtifactIntoProjectDocuments() async throws {
        let project = Project(ProjectView(
            id: "proj-promote",
            name: "Analysis",
            description: "",
            systemInstructions: ""
        ))
        let csvDoc: [String: Any] = [
            "id": "doc-csv",
            "promotedFrom": ["threadId": "chat-1", "attachmentId": "att-1"],
            "projectId": "proj-promote",
            "filename": "results.csv",
            "contentType": "text/csv",
            "sizeBytes": 42,
            "createdAt": "2026-01-01T00:00:00Z",
            "updatedAt": "2026-01-01T00:00:00Z",
            "hasFile": true,
            "hasText": true,
        ]
        let mdDoc: [String: Any] = [
            "id": "doc-md",
            "promotedFrom": ["threadId": "chat-1", "messageId": "reply", "toolCallId": "draw"],
            "projectId": "proj-promote",
            "filename": "Report.md",
            "contentType": "text/markdown",
            "sizeBytes": 64,
            "createdAt": "2026-01-01T00:01:00Z",
            "updatedAt": "2026-01-01T00:01:00Z",
            "hasFile": true,
            "hasText": true,
        ]
        let projectAfterCsv: [String: Any] = [
            "id": "proj-promote", "name": "Analysis", "description": "", "systemInstructions": "",
            "documents": [csvDoc],
        ]
        let projectAfterMd: [String: Any] = [
            "id": "proj-promote", "name": "Analysis", "description": "", "systemInstructions": "",
            "documents": [csvDoc, mdDoc],
        ]
        let (account, _, transport, viewModel, _) = Self.makeFixture(answers: [
            Answers.json(Self.sessionPayload(features: ["projectDocumentPromote": true])),
            Answers.json([:]),
            Answers.json(csvDoc),
            Answers.json(projectAfterCsv),
            Answers.json(mdDoc),
            Answers.json(projectAfterMd),
        ])
        try await account.refresh()
        viewModel.activeProject = project
        #expect(viewModel.canPromoteToProjectDocuments)

        let attachment = ProjectDocumentPromoteSource(threadId: "chat-1", attachmentId: "att-1")
        let promotedAttachment = try await viewModel.promoteToProjectDocuments(source: attachment)
        #expect(promotedAttachment.id == "doc-csv")
        #expect(viewModel.projectDocuments.map(\.id) == ["doc-csv"])
        #expect(viewModel.projectFileSave(attachment, projectId: project.id)?.isSaved == true)

        let drawing = ProjectDocumentPromoteSource(threadId: "chat-1", messageId: "reply", toolCallId: "draw")
        let card = try #require(viewModel.projectFileSave(drawing, projectId: project.id))
        let sheet = try #require(viewModel.projectFileSave(drawing, projectId: project.id))
        #expect(!sheet.isSaved)
        await transport.hold(route: .projectDocumentPromote)
        let saving = Task { try await card() }
        await transport.arrived()
        #expect(sheet.isSaving)
        await #expect(throws: CancellationError.self) { try await sheet() }
        await transport.release()
        try await saving.value
        #expect(!sheet.isSaving)
        #expect(sheet.isSaved)
        try await sheet()
        #expect(!card.forDrawing(.init(threadId: "chat-1", messageId: "edited", toolCallId: "draw")).isSaved)
        #expect(viewModel.projectDocuments.map(\.id) == ["doc-csv", "doc-md"])
        viewModel.projectDocuments.removeLast()
        #expect(!card.isSaved)

        let promoteRequests = await transport.requests.filter { $0.route == .projectDocumentPromote }
        #expect(promoteRequests.count == 2)
        let firstBody = try #require(try JSONSerialization.jsonObject(with: promoteRequests[0].body) as? [String: Any])
        #expect(firstBody["projectId"] as? String == "proj-promote")
        #expect(firstBody["threadId"] as? String == "chat-1")
        #expect(firstBody["attachmentId"] as? String == "att-1")
        let secondBody = try #require(try JSONSerialization.jsonObject(with: promoteRequests[1].body) as? [String: Any])
        #expect(secondBody["projectId"] as? String == "proj-promote")
        #expect(secondBody["threadId"] as? String == "chat-1")
        #expect(secondBody["messageId"] as? String == "reply")
        #expect(secondBody["toolCallId"] as? String == "draw")
        #expect(secondBody["artifactId"] == nil)
    }
}
