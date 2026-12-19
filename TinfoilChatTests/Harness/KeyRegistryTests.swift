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

/// What the key registry's bundle calls send the harness.
@MainActor
@Suite("Key registry requests")
struct KeyRegistryTests {
    private let bundle = KeyBundleInput(
        credentialId: "AQ",
        kekIv: String(repeating: "0", count: 24),
        encryptedKeys: String(repeating: "1", count: 96),
        removalVerifier: String(repeating: "a", count: 64)
    )

    /// A backfill asks the registry only to attach the verifier to the
    /// bundle as sent, so it never stores a bundle another device removed;
    /// an add never asks that.
    @Test func aBackfillAsksOnlyToAttachTheVerifierAndAnAddDoesNot() async throws {
        let transport = ScriptedTransport([Answers.json(["ok": true]), Answers.json(["ok": true])])
        // The registry holds its account weakly, as the account's session owns it.
        let account = account(transport)
        let registry = KeyRegistry(pinnedTo: account)

        try await registry.attachVerifier(keyId: "key-1", key: "a2V5", bundle)
        try await registry.addBundle(keyId: "key-1", key: "a2V5", bundle)
        withExtendedLifetime(account) {}

        let requests = await transport.requests
        #expect(requests.map(\.route) == [.keysAddBundle, .keysAddBundle])
        let attach = try #require(requests.first).json
        #expect(attach["attach_verifier_only"] as? Bool == true)
        #expect(attach["credential_id"] as? String == bundle.credentialId)
        #expect(attach["kek_iv"] as? String == bundle.kekIv)
        #expect(attach["encrypted_keys"] as? String == bundle.encryptedKeys)
        #expect(attach["removal_verifier"] as? String == bundle.removalVerifier)
        #expect(try #require(requests.last).json["attach_verifier_only"] == nil)
    }

    /// A signed-in account whose requests go to `transport`.
    private func account(_ transport: ScriptedTransport) -> HarnessAccount {
        let controlPlane = FreeKeyControlPlane()
        let credentials = HarnessCredentialProvider(
            identity: { _ in "jwt" },
            chatAccess: ChatAccessCache(controlPlane: controlPlane) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        let client = HarnessClient(credentials: credentials, transport: transport, languages: { ["en"] })
        return HarnessAccount(
            userId: "user-1",
            client: client,
            credentials: credentials,
            keyBytes: { nil },
            settings: MemoryProfileStorage(),
            cloudSync: true
        )
    }
}
