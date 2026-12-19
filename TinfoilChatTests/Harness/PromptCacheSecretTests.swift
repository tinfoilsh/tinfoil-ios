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

/// The content key an account holds.
private let contentKey = Data(repeating: 7, count: 32)

/// The content key a test account reads.
@MainActor
private final class HeldKey {
    var bytes: Data? = contentKey
    /// The key cannot be read, as while the device is locked.
    var unreadable = false
}

/// The session a harness opens, offering the features named.
private func session(features: [String: Bool]) -> ScriptedTransport.Answer {
    Answers.json([
        "protocol": ["version": 1, "minimum": 1], "user": ["id": "user-1", "anonymous": false], "rateLimit": ["kind": NSNull()],
        "models": [], "auto": ["default": "", "levels": []], "defaultModel": "gpt-oss-120b", "widgets": [], "profileDefaults": [:],
        "composer": ["attachments": [], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
        "presets": [], "features": features,
    ])
}

/// A harness whose profile keeps the prompt cache secret.
private let keepsSecret = ["promptCacheSecret": true]

/// The harness's answer to a profile update: the profile it stored, under
/// the update's patch.
private func saved(over stored: [String: Any]) -> ScriptedTransport.Answer {
    { request in
        let patch = request.json["patch"] as? [String: Any] ?? [:]
        return try Answers.json(stored.merging(patch) { $1 })(request)
    }
}

/// A secret the account's profile holds, as another device saved it.
private let accountSecret = String(repeating: "ab", count: 32)

/// A turn's run through its end.
private let finishedRun: [[String: Any]] = [
    ["type": "RUN_STARTED", "timestamp": "2026-01-01T00:00:00Z", "threadId": "t", "runId": "run_1", "instance": "i"],
    ["type": "TEXT_MESSAGE_CHUNK", "timestamp": "2026-01-01T00:00:01Z", "messageId": "msg_1", "role": "assistant", "delta": "Hi."],
    ["type": "RUN_FINISHED", "timestamp": "2026-01-01T00:00:02Z", "threadId": "t", "runId": "run_1", "metadata": [:]],
]

@MainActor
private struct Fixture {
    /// An account no other test keeps a secret for, or nil for a signed-out
    /// caller.
    let userId: String?
    let settings = MemoryProfileStorage()
    let transport: ScriptedTransport
    let account: HarnessAccount

    /// An account with cloud sync whose key is held, unless told otherwise,
    /// that starts with the settings this device holds and those it kept of
    /// the harness's.
    init(
        signedIn: Bool = true,
        cloudSync: Bool = true,
        key held: Data? = contentKey,
        deviceLocked: Bool = false,
        local: ProfileFields = [:],
        kept: ProfileFields = [:],
        answers: [ScriptedTransport.Answer]
    ) {
        let userId = signedIn ? "user-\(UUID().uuidString)" : nil
        self.userId = userId
        let key = HeldKey()
        key.bytes = held
        key.unreadable = deviceLocked
        settings.local = local
        settings.localProfileUpgraded = true
        if let userId, !kept.isEmpty { settings.cloudCache[userId] = kept }
        transport = ScriptedTransport(answers)
        let controlPlane = FreeKeyControlPlane()
        let credentials = HarnessCredentialProvider(
            identity: { _ in signedIn ? "jwt" : nil },
            chatAccess: ChatAccessCache(controlPlane: controlPlane) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        account = HarnessAccount(
            userId: userId,
            client: HarnessClient(credentials: credentials, transport: transport, languages: { ["en"] }),
            credentials: credentials,
            keyBytes: {
                if key.unreadable { throw KeychainError.unavailable }
                return key.bytes
            },
            settings: settings,
            cloudSync: cloudSync
        )
    }

    /// The secret this device drew for the account.
    var ownSecret: String? {
        PromptCacheSecret.secret(userId: userId)
    }

    func script(_ answers: ScriptedTransport.Answer...) async {
        for answer in answers { await transport.push(answer) }
    }

    /// Reads the profile again, as when another device changed it, and waits
    /// for what the read saves.
    func readProfileAgain() async {
        #expect(await account.refreshProfile(background: true))
        await account.promptCacheSecretSave?.value
    }

    /// Sends a turn of a chat on this device, which every caller can send
    /// whatever its settings, or of a stored chat, and returns the cache
    /// secret the turn carried beside what else it asked of the model.
    func turnSecret(stored: Bool = false) async throws -> String? {
        await transport.push(Answers.events(finishedRun))
        let controller = RunController(account: account, receipts: nil)
        let turn = Turn(
            key: stored ? contentKey.base64EncodedString() : nil, clientRequestId: UUID().uuidString.lowercased(), threadId: "t",
            local: stored ? nil : true, content: "Hello", options: TurnOptions(model: "gpt-oss-120b")
        )
        try #require(await controller.run(.turn, .turn(turn)))
        let request = try #require(await transport.requests.last)
        try #require(request.route == .turn)
        let options = try #require(request.json["options"] as? [String: Any])
        #expect(options["model"] as? String == "gpt-oss-120b")
        return options["cacheSecret"] as? String
    }

    /// Forgets the secret the test's account kept on this device.
    func end() {
        account.dispose()
        if let userId { PromptCacheSecret.forget(userId: userId) }
    }
}

@Suite("Prompt cache secret")
@MainActor
struct PromptCacheSecretTests {
    /// The body of a profile update that saves a secret and nothing else.
    private static func update(saving secret: String) -> NSDictionary {
        NSDictionary(dictionary: ["key": contentKey.base64EncodedString(), "patch": ["promptCacheSecret": secret]])
    }

    /// The profile read holds the secret whether or not the harness that
    /// answered it names the field: a harness keeps a member it does not
    /// name, which the account's other devices go on sending.
    @Test(arguments: [true, false])
    func turnsCarryTheSecretTheStoredProfileHoldsNotThisDevicesOwn(harnessKeeps: Bool) async throws {
        let fixture = Fixture(answers: [
            session(features: ["promptCacheSecret": harnessKeeps]), Answers.json(["language": "French", "promptCacheSecret": accountSecret]),
        ])
        defer { fixture.end() }
        #expect(fixture.ownSecret != accountSecret)

        try await fixture.account.refresh()
        await fixture.account.promptCacheSecretSave?.value

        #expect(try await fixture.turnSecret(stored: true) == accountSecret)
        #expect(try await fixture.turnSecret() == accountSecret)
        // A profile that holds a secret is saved none.
        #expect(await fixture.transport.requests.map(\.route) == [.session, .profileGet, .turn, .turn])
    }

    @Test func aStoredProfileReadWithoutASecretIsSavedThisDevicesOwnOnce() async throws {
        let fixture = Fixture(answers: [])
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)
        // A turn sent before the profile is read carries this device's own.
        #expect(try await fixture.turnSecret() == own)

        let stored: [String: Any] = ["language": "French"]
        await fixture.script(session(features: keepsSecret), Answers.json(stored), saved(over: stored))
        try await fixture.account.refresh()
        await fixture.account.promptCacheSecretSave?.value

        let requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.turn, .session, .profileGet, .profileUpdate])
        #expect(NSDictionary(dictionary: try #require(requests.last).json) == Self.update(saving: own))
        #expect(NSDictionary(dictionary: fixture.account.profile) == NSDictionary(dictionary: ["language": "French", "promptCacheSecret": own]))
        // The turns after it carry the same secret, so the cache this device
        // warmed is the one the account's other devices join.
        #expect(try await fixture.turnSecret() == own)

        // The profile read again holds the secret, and is saved none.
        await fixture.script(Answers.json(stored.merging(["promptCacheSecret": own]) { $1 }))
        await fixture.readProfileAgain()
        #expect(try await fixture.turnSecret() == own)
        #expect(await fixture.transport.requests.map(\.route) == [.turn, .session, .profileGet, .profileUpdate, .turn, .profileGet, .turn])
    }

    @Test func aRefusedSaveShowsNoErrorAndIsMadeAgainOnlyOnceTheProfileIsReadAgain() async throws {
        let stored: [String: Any] = ["language": "French"]
        let fixture = Fixture(answers: [
            session(features: keepsSecret), Answers.json(stored), Answers.refusal(400, code: "BAD_REQUEST", action: "stop"),
        ])
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)

        try await fixture.account.refresh()
        await fixture.account.promptCacheSecretSave?.value

        // The settings show as the harness answered them, without an error.
        #expect(fixture.account.error == nil)
        #expect(fixture.account.profileReady)
        #expect(fixture.account.keyReady)
        #expect(NSDictionary(dictionary: fixture.account.profile) == NSDictionary(dictionary: stored))
        // Turns go on carrying this device's own, and nothing saves it again
        // meanwhile.
        #expect(try await fixture.turnSecret() == own)
        #expect(try await fixture.turnSecret() == own)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .profileGet, .profileUpdate, .turn, .turn])

        // The profile read again without a secret is saved it again, once.
        await fixture.script(Answers.json(stored), saved(over: stored))
        await fixture.readProfileAgain()
        let requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.session, .profileGet, .profileUpdate, .turn, .turn, .profileGet, .profileUpdate])
        #expect(NSDictionary(dictionary: try #require(requests.last).json) == Self.update(saving: own))
        #expect(fixture.account.profile["promptCacheSecret"] as? String == own)
    }

    /// A harness that does not name the field refuses a patch that does.
    @Test(arguments: [nil, false] as [Bool?])
    func aHarnessThatDoesNotKeepTheSecretIsSavedNone(offered: Bool?) async throws {
        let features = offered.map { ["promptCacheSecret": $0] } ?? [:]
        let fixture = Fixture(answers: [session(features: features), Answers.json(["language": "French"])])
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)

        try await fixture.account.refresh()
        await fixture.account.promptCacheSecretSave?.value

        #expect(try await fixture.turnSecret() == own)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .profileGet, .turn])
        #expect(fixture.account.profile["promptCacheSecret"] == nil)
    }

    enum Unshared: CaseIterable { case cloudSyncOff, keyRefused, keyMissing, deviceLocked, signedOut }

    /// The settings this device holds, and those it kept of the harness's
    /// while it cannot read them, may name a secret the harness once stored.
    /// Neither is the account's stored profile, so neither names the secret
    /// a turn carries, nor is saved one.
    @Test(arguments: Unshared.allCases)
    func aCallerThatDoesNotReadTheStoredProfileSendsThisDevicesOwnAndSavesNone(state: Unshared) async throws {
        let held: [String: Any] = ["language": "French", "promptCacheSecret": accountSecret]
        var answers = [session(features: keepsSecret)]
        if state == .keyRefused { answers.append(Answers.refusal(409, code: HarnessErrorCode.keyMismatch, action: "unlock")) }
        let fixture = Fixture(
            signedIn: state != .signedOut, cloudSync: state != .cloudSyncOff, key: state == .keyMissing ? nil : contentKey,
            deviceLocked: state == .deviceLocked, local: held, kept: held, answers: answers
        )
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)
        #expect(own != accountSecret)

        try await fixture.account.refresh()
        await fixture.account.promptCacheSecretSave?.value

        #expect(fixture.account.promptCacheSecretSave == nil)
        #expect(try await fixture.turnSecret() == own)
        #expect(await fixture.transport.requests.map(\.route) == [.session] + (state == .keyRefused ? [.profileGet] : []) + [.turn])
        #expect(NSDictionary(dictionary: fixture.settings.local) == NSDictionary(dictionary: held))
        #expect(fixture.settings.changes.isEmpty)
        if let userId = fixture.userId {
            #expect(NSDictionary(dictionary: fixture.settings.cloudCache[userId] ?? [:]) == NSDictionary(dictionary: held))
        } else {
            #expect(fixture.settings.cloudCache.isEmpty)
        }
    }

    /// A key refused as the profile is read again while the app runs leaves
    /// the settings last read showing. They name the secret a turn carries
    /// no more than the settings kept while a key is refused as the account
    /// opens.
    @Test(arguments: zip([409, 401], [HarnessErrorCode.keyMismatch, HarnessErrorCode.keyRequired]))
    func aKeyRefusedAsTheProfileIsReadAgainSendsThisDevicesOwnUntilTheKeyIsAccepted(status: Int, code: String) async throws {
        let stored: [String: Any] = ["language": "French", "promptCacheSecret": accountSecret]
        let read = NSDictionary(dictionary: ["key": contentKey.base64EncodedString()])
        let fixture = Fixture(answers: [session(features: keepsSecret), Answers.json(stored)])
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)
        #expect(own != accountSecret)
        try await fixture.account.refresh()
        #expect(try await fixture.turnSecret() == accountSecret)

        // The profile changed on another device, and the harness refuses the
        // key it is read again with.
        await fixture.script(Answers.json(["chats": "c1", "profile": "p1", "projects": "j1"]), Answers.refusal(status, code: code, action: "unlock"))
        await fixture.account.checkChanges()

        #expect(fixture.account.keyLocked)
        #expect(fixture.account.profileReady)
        #expect(NSDictionary(dictionary: fixture.account.profile) == NSDictionary(dictionary: stored))
        #expect(try await fixture.turnSecret() == own)
        // The profile is saved nothing while its key is refused.
        #expect(fixture.account.promptCacheSecretSave == nil)
        var requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.session, .profileGet, .turn, .changes, .profileGet, .turn])
        #expect(NSDictionary(dictionary: requests[4].json) == read)

        // The harness accepts the key again, as once the user unlocks it,
        // and the profile is read with it.
        await fixture.script(Answers.json(stored))
        fixture.account.invalidateKey()
        #expect(await fixture.account.refreshProfile())
        await fixture.account.promptCacheSecretSave?.value

        #expect(try await fixture.turnSecret() == accountSecret)
        requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.session, .profileGet, .turn, .changes, .profileGet, .turn, .profileGet, .turn])
        #expect(NSDictionary(dictionary: requests[6].json) == read)
    }

    /// The harness takes a turn's secret only as 64 lowercase hex characters,
    /// and refuses a turn that carries any other.
    @Test(arguments: [
        String(repeating: "AB", count: 32), String(repeating: "ab", count: 31), String(repeating: "ab", count: 33),
        String(repeating: "g", count: 64), String(repeating: "\u{FF41}", count: 64), "",
    ], [true, false])
    func aSecretOfAnotherFormInTheStoredProfileIsNotSentAndIsReplacedWhereTheHarnessKeepsOne(value: String, harnessKeeps: Bool) async throws {
        let stored: [String: Any] = ["promptCacheSecret": value]
        let fixture = Fixture(answers: [session(features: harnessKeeps ? keepsSecret : [:]), Answers.json(stored)] + (harnessKeeps ? [saved(over: stored)] : []))
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)

        try await fixture.account.refresh()
        await fixture.account.promptCacheSecretSave?.value

        let requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.session, .profileGet] + (harnessKeeps ? [.profileUpdate] : []))
        if harnessKeeps {
            #expect(NSDictionary(dictionary: try #require(requests.last).json) == Self.update(saving: own))
        }
        #expect(try await fixture.turnSecret() == own)
    }

    @Test func theProfileMergedAsCloudSyncIsTurnedOnIsSavedTheSecretTheSettingsOnThisDeviceNeverHeld() async throws {
        let local: [String: Any] = ["language": "French"]
        let fixture = Fixture(cloudSync: false, local: local, answers: [session(features: keepsSecret)])
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)
        try await fixture.account.refresh()
        #expect(try await fixture.turnSecret() == own)

        await fixture.script(Answers.json(local), saved(over: local))
        await fixture.account.storageModeChanged(cloudSync: true)
        await fixture.account.promptCacheSecretSave?.value

        let requests = await fixture.transport.requests
        #expect(requests.map(\.route) == [.session, .turn, .profileMerge, .profileUpdate])
        // The merge sends the settings this device held, which never took
        // the secret, so the account's own would stand over it.
        #expect(NSDictionary(dictionary: requests[2].json) == NSDictionary(dictionary: ["key": contentKey.base64EncodedString(), "profile": local, "changedFields": [String]()]))
        #expect(NSDictionary(dictionary: requests[3].json) == Self.update(saving: own))
        #expect(NSDictionary(dictionary: fixture.settings.local) == NSDictionary(dictionary: local))
        #expect(try await fixture.turnSecret() == own)
    }

    @Test func turningCloudSyncOffBeforeTheSaveBeginsLeavesTheSettingsOnThisDeviceWithoutTheSecret() async throws {
        let stored: [String: Any] = ["language": "French"]
        let fixture = Fixture(answers: [session(features: keepsSecret), Answers.json(stored)])
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)

        try await fixture.account.refresh()
        // Cloud sync is turned off before the save the read asked for begins,
        // so a save would go to the settings this device holds, whose changes
        // win when they merge into the account's.
        await fixture.account.storageModeChanged(cloudSync: false)
        await fixture.account.promptCacheSecretSave?.value

        #expect(NSDictionary(dictionary: fixture.settings.local) == NSDictionary(dictionary: stored))
        #expect(fixture.settings.changes.isEmpty)
        #expect(try await fixture.turnSecret() == own)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .profileGet, .turn])
    }

    @Test func theSecretAnotherDeviceSavedSinceIsSentOnceTheProfileIsReadAgain() async throws {
        let fixture = Fixture(answers: [session(features: keepsSecret), Answers.json([:]), saved(over: [:])])
        defer { fixture.end() }
        let own = try #require(fixture.ownSecret)
        try await fixture.account.refresh()
        await fixture.account.promptCacheSecretSave?.value
        #expect(try await fixture.turnSecret() == own)

        // Another device read the profile without a secret too, and saved
        // its own after this one did.
        await fixture.script(Answers.json(["promptCacheSecret": accountSecret]))
        await fixture.readProfileAgain()

        #expect(try await fixture.turnSecret() == accountSecret)
        #expect(await fixture.transport.requests.map(\.route) == [.session, .profileGet, .profileUpdate, .turn, .profileGet, .turn])
    }
}
