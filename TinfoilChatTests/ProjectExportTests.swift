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

        init(_ answers: [ScriptedTransport.Answer]) {
            self.queued = answers
        }

        func answer(_ request: HarnessRequest) throws -> HarnessResponse {
            if request.route == .list {
                return try Answers.json(["threads": [], "pinned": [], "nextCursor": ""])(request)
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
        answers: [ScriptedTransport.Answer]
    ) -> (account: HarnessAccount, session: ChatSession, transport: ScriptedTransport, viewModel: ChatViewModel, auth: AuthManager) {
        let queue = RouteQueue(answers)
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

    @Test func contentDispositionFilenameExtractionAndFallbacks() {
        #expect(
            HarnessProjects.exportFileName(
                from: #"attachment; filename="q4-roadmap-export.zip""#,
                fallbackName: "Q4 Roadmap"
            ) == "q4-roadmap-export.zip"
        )
        #expect(
            HarnessProjects.exportFileName(
                from: "attachment; filename=notes-export.zip",
                fallbackName: "Notes"
            ) == "notes-export.zip"
        )
        #expect(
            HarnessProjects.exportFileName(
                from: #"attachment; filename="fallback.zip"; filename*=UTF-8''Caf%C3%A9%20Plan-export.zip"#,
                fallbackName: "Cafe"
            ) == "Café Plan-export.zip"
        )
        #expect(
            HarnessProjects.exportFileName(
                from: #"attachment; filename="../../escape.zip""#,
                fallbackName: "Safe"
            ) == "escape.zip"
        )
        #expect(
            HarnessProjects.exportFileName(
                from: #"attachment; filename="""#,
                fallbackName: "My Research / Plan!"
            ) == "my-research-plan-export.zip"
        )
        #expect(
            HarnessProjects.exportFileName(
                from: nil,
                fallbackName: "   "
            ) == "project-export.zip"
        )
    }

    @Test @MainActor
    func exportProjectSendsMultipartOptionsAndExtractsHeaderFilename() async throws {
        let (account, _, transport, _, _) = Self.makeFixture(answers: [
            Answers.json(Self.sessionPayload(features: ["projectExport": true])),
            Answers.json([:]),
            { _ in
                .collected(
                    status: 200,
                    headers: [
                        "content-type": "application/zip",
                        "content-disposition": #"attachment; filename="alpha-project-export.zip""#,
                    ],
                    sealed: true,
                    body: Self.zipMagic
                )
            },
        ])
        try await account.refresh()

        let result = try await HarnessProjects.exportProject(account, projectId: "proj-42", fallbackName: "Alpha Project")
        #expect(result.data == Self.zipMagic)
        #expect(result.fileName == "alpha-project-export.zip")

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
    }
}
