import Foundation
import Testing
@testable import TinfoilChat

@Suite("Saved prompts")
struct SavedPromptTests {
    /// Prompts as other clients wrote them: dates as strings, and members
    /// this client does not read.
    private let stored: [[String: Any]] = [
        [
            "id": "user:a", "name": "Brief", "systemPrompt": "Be brief.", "model": "gpt-oss-120b",
            "createdAt": "2026-01-02T03:04:05Z", "updatedAt": "2026-01-02T03:04:05Z", "icon": "pencil",
        ],
        [
            "id": "user:b", "name": "Thorough", "createdAt": "2026-02-01T00:00:00.000Z", "updatedAt": 1_767_225_600_000,
            "tags": ["work"],
        ],
    ]

    @Test func anUpdateChangesOnlyTheMembersItNames() throws {
        let edits = PromptEdits(update: [
            ["id": "user:a", "name": "Short", "model": NSNull(), "webSearchEnabled": true, "updatedAt": 1_767_312_000_000.0],
            // A prompt another device deleted stays deleted.
            ["id": "user:gone", "name": "Back"],
        ])
        let updated = try #require(edits.applied(to: ["customPromptPresets": stored])["customPromptPresets"] as? [Any])

        #expect(updated.count == 2)
        let untouched = try #require(updated[1] as? [String: Any])
        #expect(NSDictionary(dictionary: untouched) == NSDictionary(dictionary: stored[1]))

        let edited = try #require(updated[0] as? [String: Any])
        #expect(edited["name"] as? String == "Short")
        #expect(edited["systemPrompt"] as? String == "Be brief.")
        #expect(edited["webSearchEnabled"] as? Bool == true)
        #expect(edited["updatedAt"] as? Double == 1_767_312_000_000)
        #expect(edited["model"] == nil)
        #expect(edited["createdAt"] as? String == "2026-01-02T03:04:05Z")
        #expect(edited["icon"] as? String == "pencil")
    }

    @Test func anUpdateSetsAndClearsReasoningOverrides() throws {
        var existing = stored
        existing[0]["thinkingEnabled"] = true
        existing[0]["reasoningEffort"] = "high"

        let clearEdits = PromptEdits(update: [
            ["id": "user:a", "thinkingEnabled": NSNull(), "reasoningEffort": NSNull()],
            ["id": "user:b", "thinkingEnabled": false, "reasoningEffort": "low"],
        ])
        let updated = try #require(clearEdits.applied(to: ["customPromptPresets": existing])["customPromptPresets"] as? [Any])

        let cleared = try #require(updated[0] as? [String: Any])
        #expect(cleared["thinkingEnabled"] == nil)
        #expect(cleared["reasoningEffort"] == nil)
        #expect(cleared["model"] as? String == "gpt-oss-120b")

        let set = try #require(updated[1] as? [String: Any])
        #expect(set["thinkingEnabled"] as? Bool == false)
        #expect(set["reasoningEffort"] as? String == "low")
    }

    @Test func promptPresetChangesTracksDoubleOptionalClear() {
        var changes = PromptPresetChanges()
        #expect(changes.isEmpty)

        changes.thinkingEnabled = .some(nil)
        #expect(!changes.isEmpty)

        var effortOnly = PromptPresetChanges()
        effortOnly.reasoningEffort = .some(nil)
        #expect(!effortOnly.isEmpty)
    }

    @Test func storedThreadPreservesReasoningSettings() throws {
        let raw: [String: Any] = [
            "id": "t-1", "title": "Chat", "titleState": "generated",
            "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z",
            "model": "gpt-oss-120b", "projectId": NSNull(), "presetId": "user:a",
            "pinned": false, "webSearchEnabled": true,
            "thinkingEnabled": false, "reasoningEffort": "low",
            "messages": [], "activeRun": NSNull(), "recordVersion": 1,
        ]
        var thread = try #require(StoredThread(json: raw))
        #expect(thread.thinkingEnabled == false)
        #expect(thread.reasoningEffort == "low")
        #expect(thread.summary.thinkingEnabled == false)
        #expect(thread.summary.reasoningEffort == "low")
        #expect(thread.window.thinkingEnabled == false)
        #expect(thread.window.reasoningEffort == "low")

        var updated = thread
        updated["thinkingEnabled"] = .bool(true)
        updated["reasoningEffort"] = .string("high")
        let changed = updated.changedSettings(from: thread)
        #expect(changed.contains("thinkingEnabled"))
        #expect(changed.contains("reasoningEffort"))

        thread.take(changed, from: updated)
        #expect(thread.thinkingEnabled == true)
        #expect(thread.reasoningEffort == "high")
    }

    // MARK: - Helpers for account/session/view-model tests

    private struct StaticControlPlane: ControlPlaneTransport {
        func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
            let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
            return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
        }
    }

    private static let toggleAndEffortModel: [String: Any] = [
        "id": "deepseek-v4", "label": "DeepSeek V4", "shortLabel": "DeepSeek", "compactLabel": "DS V4",
        "icon": "deepseek.png", "description": "Reasoning model", "badges": [],
        "reasoning": ["toggle": true, "effort": true, "defaultEnabled": true], "deprecated": false, "multimodal": true,
    ]

    private static let effortOnlyModel: [String: Any] = [
        "id": "gpt-oss-120b", "label": "GPT-OSS 120B", "shortLabel": "GPT-OSS", "compactLabel": "GPT-OSS",
        "icon": "openai.png", "description": "Effort model", "badges": [],
        "reasoning": ["toggle": false, "effort": true, "defaultEnabled": true], "deprecated": false, "multimodal": true,
    ]

    private static func sessionPayload(
        userId: String?,
        features: [String: Bool] = ["promptPresetEdits": true, "promptPresetUpdates": true, "promptPresetReasoning": true],
        models: [[String: Any]] = [toggleAndEffortModel, effortOnlyModel]
    ) -> [String: Any] {
        [
            "protocol": ["version": 1, "minimum": 1],
            "user": ["id": userId ?? "", "anonymous": userId == nil],
            "rateLimit": ["kind": NSNull()],
            "models": models,
            "auto": ["default": "", "levels": []],
            "defaultModel": "deepseek-v4",
            "widgets": [],
            "profileDefaults": [:],
            "composer": ["attachments": [], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
            "presets": [],
            "features": features,
        ]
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

    @MainActor
    private static func makeFixture(
        userId: String? = "user-1",
        cloudSync: Bool = true,
        answers: [ScriptedTransport.Answer],
        settings: MemoryProfileStorage = MemoryProfileStorage()
    ) -> (account: HarnessAccount, session: ChatSession, transport: ScriptedTransport) {
        let queue = RouteQueue(answers)
        let transport = ScriptedTransport(Array(repeating: { try queue.answer($0) }, count: max(answers.count + 16, 24)))
        let controlPlane = StaticControlPlane()
        let credentials = HarnessCredentialProvider(
            identity: { _ in userId == nil ? nil : "jwt" },
            chatAccess: ChatAccessCache(controlPlane: controlPlane) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        let client = HarnessClient(credentials: credentials, transport: transport, languages: { ["en"] })
        let account = HarnessAccount(
            userId: userId,
            client: client,
            credentials: credentials,
            keyBytes: { Data(repeating: 7, count: 32) },
            settings: settings,
            cloudSync: cloudSync
        )
        let session = ChatSession(account: account, device: DeviceThreadStore(directory: nil), cache: ChatListCache(directory: nil), receipts: nil)
        return (account, session, transport)
    }

    @Test @MainActor
    func presetReasoningGatingFollowsStorageModeAndSessionFeature() async throws {
        // Cloud without feature -> false
        let (cloudWithout, _, _) = Self.makeFixture(
            userId: "user-1",
            cloudSync: true,
            answers: [Answers.json(Self.sessionPayload(userId: "user-1", features: [:])), Answers.json([:])]
        )
        try await cloudWithout.refresh()
        #expect(!cloudWithout.supportsPromptPresetReasoning)

        // Cloud with feature -> true
        let (cloudWith, _, _) = Self.makeFixture(
            userId: "user-1",
            cloudSync: true,
            answers: [Answers.json(Self.sessionPayload(userId: "user-1", features: ["promptPresetReasoning": true])), Answers.json([:])]
        )
        try await cloudWith.refresh()
        #expect(cloudWith.supportsPromptPresetReasoning)

        // Local/device mode without feature -> true
        let (localAccount, _, _) = Self.makeFixture(
            userId: nil,
            cloudSync: false,
            answers: [Answers.json(Self.sessionPayload(userId: nil, features: [:]))]
        )
        try await localAccount.refresh()
        #expect(localAccount.supportsPromptPresetReasoning)
    }

    @Test @MainActor
    func profileManagerCreatesUpdatesAndClearsPresetReasoningOverrides() async throws {
        let presetBefore: [String: Any] = [
            "id": "user:existing", "name": "Deep", "description": "", "systemPrompt": "<system>\nDeep\n</system>",
            "thinkingEnabled": true, "reasoningEffort": "high",
            "createdAt": 1_000.0, "updatedAt": 1_000.0,
        ]
        let presetAfterClear: [String: Any] = [
            "id": "user:existing", "name": "Deep", "description": "", "systemPrompt": "<system>\nDeep\n</system>",
            "createdAt": 1_000.0, "updatedAt": 2_000.0,
        ]
        let (account, _, transport) = Self.makeFixture(
            userId: "user-1",
            cloudSync: true,
            answers: [
                Answers.json(Self.sessionPayload(userId: "user-1")),
                Answers.json(["customPromptPresets": [presetBefore]]),
                Answers.json(["customPromptPresets": [presetBefore]]),
                Answers.json(["customPromptPresets": [presetAfterClear]]),
            ]
        )
        let manager = ProfileManager()
        manager.bind(account)
        try await account.refresh()
        for _ in 0..<20 where manager.customPromptPresets.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(manager.canOverridePresetReasoning)
        #expect(manager.customPromptPresets.first?.thinkingEnabled == true)
        #expect(manager.customPromptPresets.first?.reasoningEffort == "high")

        // Create a preset with reasoning overrides
        let created = manager.createPromptPreset(
            name: "Fast",
            description: "Quick",
            systemPrompt: "<system>\nBe quick.\n</system>",
            thinkingEnabled: false,
            reasoningEffort: nil
        )
        #expect(created.thinkingEnabled == false)
        #expect(created.reasoningEffort == nil)

        for _ in 0..<40 where await transport.requests.filter({ $0.route == .profileUpdate }).count < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let createReq = try #require(await transport.requests.last { $0.route == .profileUpdate })
        #expect(createReq.route == .profileUpdate)
        let savedList = try #require(createReq.json["savePromptPresets"] as? [[String: Any]])
        #expect(savedList.first?["thinkingEnabled"] as? Bool == false)
        #expect(savedList.first?["reasoningEffort"] == nil)

        // Clear thinkingEnabled and reasoningEffort via .some(nil) -> NSNull
        var clear = PromptPresetChanges()
        clear.thinkingEnabled = .some(nil)
        clear.reasoningEffort = .some(nil)
        manager.updatePromptPreset(id: "user:existing", clear)

        for _ in 0..<40 where await transport.requests.filter({ $0.route == .profileUpdate }).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let updateReq = try #require(await transport.requests.last { $0.route == .profileUpdate })
        #expect(updateReq.route == .profileUpdate)
        let updates = try #require(updateReq.json["updatePromptPresets"] as? [[String: Any]])
        let firstUpdate = try #require(updates.first)
        #expect(firstUpdate["id"] as? String == "user:existing")
        #expect(firstUpdate["thinkingEnabled"] is NSNull)
        #expect(firstUpdate["reasoningEffort"] is NSNull)
    }

    @Test @MainActor
    func blankChatPreviewsPresetReasoningWithoutMutatingProfileAndOmitsInFirstTurn() async throws {
        let preset: [String: Any] = [
            "id": "user:effort", "name": "Hard", "description": "", "systemPrompt": "Think hard.",
            "reasoningEffort": "high",
            "createdAt": 1_000.0, "updatedAt": 1_000.0,
        ]
        let (account, session, transport) = Self.makeFixture(
            userId: "user-1",
            cloudSync: true,
            answers: [
                Answers.json(Self.sessionPayload(userId: "user-1")),
                Answers.json(["thinkingEnabled": false, "reasoningEffort": "low", "customPromptPresets": [preset]]),
                { request in
                    let threadId = request.json["threadId"] as! String
                    return try Answers.events([
                        ["type": "RUN_STARTED", "threadId": threadId, "runId": "run-1", "instance": "i"],
                        ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run-1", "metadata": ["messages": []]],
                    ])(request)
                },
            ]
        )
        try await account.refresh()
        let viewModel = ChatViewModel(session: session)
        viewModel.currentModel = try #require(viewModel.findSelectableModel(id: "deepseek-v4"))
        viewModel.thinkingEnabled = false
        viewModel.reasoningEffort = .low

        try await session.selectPreset("user:effort")

        // Preset sets reasoningEffort without thinkingEnabled on toggle+effort model while profile thinking is false:
        // previews thinking active (true) and effort high without mutating global profile.
        #expect(viewModel.effectiveReasoningEffort == .high)
        #expect(viewModel.effectiveThinkingEnabled == true)
        #expect(viewModel.thinkingEnabled == false)
        #expect(viewModel.reasoningEffort == .low)

        // First turn leaves reasoningEffort and thinking to preset (omitted from TurnOptions).
        _ = await session.send(TurnFields(
            kind: .send,
            content: "Hello",
            options: TurnOptions(model: "deepseek-v4", reasoningEffort: viewModel.effectiveReasoningEffort.rawValue, thinking: viewModel.effectiveThinkingEnabled)
        ))
        let turnReq = try #require(await transport.requests.last { $0.route == .turn })
        let options = try #require(turnReq.json["options"] as? [String: Any])
        #expect(options["reasoningEffort"] == nil)
        #expect(options["thinking"] == nil)
        #expect(turnReq.json["presetId"] as? String == "user:effort")
    }

    @Test @MainActor
    func manualOverrideOnBlankChatWithPresetSendsExplicitOptionsWithoutMutatingProfile() async throws {
        let preset: [String: Any] = [
            "id": "user:effort", "name": "Hard", "description": "", "systemPrompt": "Think hard.",
            "reasoningEffort": "high",
            "createdAt": 1_000.0, "updatedAt": 1_000.0,
        ]
        let (account, session, transport) = Self.makeFixture(
            userId: "user-1",
            cloudSync: true,
            answers: [
                Answers.json(Self.sessionPayload(userId: "user-1")),
                Answers.json(["thinkingEnabled": false, "reasoningEffort": "medium", "customPromptPresets": [preset]]),
                { request in
                    let threadId = request.json["threadId"] as! String
                    return try Answers.events([
                        ["type": "RUN_STARTED", "threadId": threadId, "runId": "run-1", "instance": "i"],
                        ["type": "RUN_FINISHED", "threadId": threadId, "runId": "run-1", "metadata": ["messages": []]],
                    ])(request)
                },
            ]
        )
        try await account.refresh()
        let viewModel = ChatViewModel(session: session)
        viewModel.currentModel = try #require(viewModel.findSelectableModel(id: "deepseek-v4"))
        viewModel.thinkingEnabled = false
        viewModel.reasoningEffort = .medium

        try await session.selectPreset("user:effort")
        // User overrides effort to low on blank chat: thinking stays active (true) and global profile is unchanged.
        viewModel.setReasoningEffort(.low)

        #expect(viewModel.effectiveReasoningEffort == .low)
        #expect(viewModel.effectiveThinkingEnabled == true)
        #expect(viewModel.reasoningEffort == .medium)
        #expect(viewModel.thinkingEnabled == false)
        #expect(session.open.reasoningEffortChosen)
        #expect(session.open.thinkingChosen)

        _ = await session.send(TurnFields(
            kind: .send,
            content: "Hello",
            options: TurnOptions(model: "deepseek-v4", reasoningEffort: viewModel.effectiveReasoningEffort.rawValue, thinking: viewModel.effectiveThinkingEnabled)
        ))
        let turnReq = try #require(await transport.requests.last { $0.route == .turn })
        let options = try #require(turnReq.json["options"] as? [String: Any])
        #expect(options["reasoningEffort"] as? String == "low")
        #expect(options["thinking"] as? Bool == true)
    }

    @Test @MainActor
    func openChatWithThreadReasoningUpdatesThreadAndSelectPresetAdoptsReturnedSummary() async throws {
        let threadId = "0000000000001_00000000-0000-4000-8000-000000000099"
        let baseSummary: [String: Any] = [
            "id": threadId, "title": "Existing", "titleState": "manual",
            "createdAt": "2026-01-01T00:00:00Z", "updatedAt": NSNull(),
            "activityAt": "2026-01-01T00:00:00Z", "projectId": NSNull(),
            "model": "deepseek-v4", "webSearchEnabled": true, "pinned": false,
            "contextUsage": NSNull(), "activeRun": NSNull(), "messageCount": 1,
        ]
        let openedWindow = baseSummary.merging([
            "revision": "rev-1", "presetId": "user:a", "flagged": false,
            "thinkingEnabled": false, "reasoningEffort": "low",
            "messages": [["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Hi"]],
            "hasOlder": false,
        ]) { $1 }
        let afterToggle = baseSummary.merging(["thinkingEnabled": true, "reasoningEffort": "low"]) { $1 }
        let afterPresetSwitch = baseSummary.merging(["thinkingEnabled": true, "reasoningEffort": "high"]) { $1 }
        let emptyList: [String: Any] = ["threads": [], "pinned": [], "nextCursor": ""]

        let routeAnswer: ScriptedTransport.Answer = { request in
            switch request.route {
            case .session:
                return try Answers.json(Self.sessionPayload(userId: "user-1"))(request)
            case .profileGet:
                return try Answers.json(["thinkingEnabled": true, "reasoningEffort": "medium"])(request)
            case .get:
                return try Answers.json(openedWindow)(request)
            case .list:
                return try Answers.json(emptyList)(request)
            case .update:
                if request.json["presetId"] != nil {
                    return try Answers.json(afterPresetSwitch)(request)
                }
                return try Answers.json(afterToggle)(request)
            default:
                Issue.record("unexpected route \(request.route.rawValue)")
                return try Answers.json([:])(request)
            }
        }
        let (account, session, transport) = Self.makeFixture(
            userId: "user-1",
            cloudSync: true,
            answers: Array(repeating: routeAnswer, count: 10)
        )
        try await account.refresh()
        let viewModel = ChatViewModel(session: session)
        viewModel.currentModel = try #require(viewModel.findSelectableModel(id: "deepseek-v4"))
        viewModel.thinkingEnabled = true
        viewModel.reasoningEffort = .medium

        _ = try await session.openChat(threadId, local: false)
        #expect(viewModel.effectiveThinkingEnabled == false)
        #expect(viewModel.effectiveReasoningEffort == .low)

        // Toggling thinking updates the thread via /v1/threads/update instead of mutating global profile.
        viewModel.setThinkingEnabled(true)
        for _ in 0..<40 where await !transport.requests.contains(where: { $0.route == .update }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let updateReq = try #require(await transport.requests.last { $0.route == .update })
        #expect(updateReq.json["id"] as? String == threadId)
        #expect(updateReq.json["thinkingEnabled"] as? Bool == true)
        #expect(viewModel.effectiveThinkingEnabled == true)
        #expect(viewModel.thinkingEnabled == true)
        #expect(viewModel.reasoningEffort == .medium)

        // Switching presets on the existing chat adopts thinkingEnabled & reasoningEffort from summary.
        try await session.selectPreset("user:b")
        #expect(session.open.threadThinkingEnabled == true)
        #expect(session.open.threadReasoningEffort == .high)
        #expect(viewModel.effectiveThinkingEnabled == true)
        #expect(viewModel.effectiveReasoningEffort == .high)
    }

    @Test @MainActor
    func openChatWithoutThreadReasoningReadsAndWritesGlobalProfile() async throws {
        let threadId = "0000000000001_00000000-0000-4000-8000-000000000098"
        let openedWindow: [String: Any] = [
            "id": threadId, "title": "Plain", "titleState": "manual",
            "createdAt": "2026-01-01T00:00:00Z", "updatedAt": NSNull(),
            "activityAt": "2026-01-01T00:00:00Z", "projectId": NSNull(),
            "model": "deepseek-v4", "webSearchEnabled": true, "pinned": false,
            "contextUsage": NSNull(), "activeRun": NSNull(), "messageCount": 1,
            "revision": "rev-1", "presetId": NSNull(), "flagged": false,
            "messages": [["id": "u1", "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": "Hi"]],
            "hasOlder": false,
        ]
        let (account, session, transport) = Self.makeFixture(
            userId: "user-1",
            cloudSync: true,
            answers: [
                Answers.json(Self.sessionPayload(userId: "user-1")),
                Answers.json(["thinkingEnabled": true, "reasoningEffort": "medium"]),
                Answers.json(openedWindow),
            ]
        )
        try await account.refresh()
        let viewModel = ChatViewModel(session: session)
        viewModel.currentModel = try #require(viewModel.findSelectableModel(id: "deepseek-v4"))
        viewModel.thinkingEnabled = true
        viewModel.reasoningEffort = .medium

        _ = try await session.openChat(threadId, local: false)
        #expect(!session.open.hasThreadReasoningOverride)
        #expect(viewModel.effectiveThinkingEnabled == true)
        #expect(viewModel.effectiveReasoningEffort == .medium)

        viewModel.setReasoningEffort(.high)
        #expect(viewModel.reasoningEffort == .high)
        #expect(viewModel.effectiveReasoningEffort == .high)
        #expect(await transport.requests.filter { $0.route == .update }.isEmpty)
    }
}
