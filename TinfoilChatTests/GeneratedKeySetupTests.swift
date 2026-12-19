import Foundation
import Testing
@testable import TinfoilChat

/// A key generated here is never held only in this iPhone's Keychain, and
/// is shown as the backup key only once the registry holds it.
@MainActor
@Suite("Setting up a key generated on this iPhone")
struct GeneratedKeySetupTests {
    private let key = "key_new"
    private let bundle = KeyBundleInput(credentialId: "AQ", kekIv: "00", encryptedKeys: "11")

    @Test func aNewKeyIsRegisteredBeforeItIsShown() async {
        var activated: [CloudKeyActivationMode] = []

        let outcome = await run(startFresh: false, passkeyActive: false) { _, mode in
            activated.append(mode)
            return nil
        }

        #expect(activated == [.newKey])
        #expect(outcome == .showKey(key))
    }

    @Test func aNewKeyTheRegistryRefusesIsNeverShown() async {
        let outcome = await run(startFresh: false, passkeyActive: false) { _, _ in "refused" }

        #expect(outcome == .failed("refused"))
    }

    @Test func aStartFreshWithAPasskeyActiveGoesInUnderThisIPhonesPasskeyAndIsNotShown() async {
        var activated: [CloudKeyActivationMode] = []

        let outcome = await run(startFresh: true, passkeyActive: true, bundle: bundle) { _, mode in
            activated.append(mode)
            return nil
        }

        #expect(activated == [.explicitStartFresh(confirmedEtag: "confirmed", initialBundle: bundle)])
        #expect(outcome == .keptByPasskey)
    }

    @Test func aStartFreshWhoseBundleTheRegistryDoesNotHoldIsShown() async {
        let outcome = await run(startFresh: true, passkeyActive: true, bundle: bundle, registryHolds: false) { _, _ in nil }

        #expect(outcome == .showKey(key))
    }

    @Test func aStartFreshNoPasskeyOnThisIPhoneAnswersForIsShownOnceRegistered() async {
        var activated: [CloudKeyActivationMode] = []

        let outcome = await run(startFresh: true, passkeyActive: true, bundle: nil) { _, mode in
            activated.append(mode)
            return nil
        }

        #expect(activated == [.explicitStartFresh(confirmedEtag: "confirmed", initialBundle: nil)])
        #expect(outcome == .showKey(key))
    }

    @Test func aStartFreshWithoutAnActivePasskeyAsksForNoneAndIsShownOnceRegistered() async {
        var asked = 0

        let outcome = await GeneratedKeySetup.run(
            key: key,
            startFresh: true,
            confirmedEtag: "confirmed",
            passkeyActive: false,
            bundleUnderThisDevicesPasskey: { _ in
                asked += 1
                return bundle
            },
            activate: { _, _ in nil },
            registryHolds: { _, _ in true }
        )

        #expect(asked == 0)
        #expect(outcome == .showKey(key))
    }

    @Test func aStartFreshTheRegistryRefusesIsNeverShown() async {
        let outcome = await run(startFresh: true, passkeyActive: true, bundle: nil) { _, _ in "refused" }

        #expect(outcome == .failed("refused"))
    }

    @Test func aKeyTheRegistryHoldsStaysInUseWhereTheKeychainRefusesIt() async throws {
        let (keys, cleanup) = try unboundKeys()
        defer { cleanup() }
        let generated = keys.generateKey()

        try await CloudKeyAuthorizationStore.registerStaged(generated, discardingHistory: false, keys: keys, checkAccount: {}, register: {})

        #expect(keys.getKey() == generated)
    }

    @Test func aKeyTheRegistryDidNotTakeIsDropped() async throws {
        let (keys, cleanup) = try unboundKeys()
        defer { cleanup() }

        await #expect(throws: URLError.self) {
            try await CloudKeyAuthorizationStore.registerStaged(
                keys.generateKey(), discardingHistory: false, keys: keys, checkAccount: {}, register: { throw URLError(.networkConnectionLost) }
            )
        }

        #expect(keys.getKey() == nil)
    }

    /// Keys bound to no account, which the Keychain therefore refuses to
    /// store, kept under defaults of their own removed when the test ends.
    private func unboundKeys() throws -> (EncryptionService, () -> Void) {
        let name = "GeneratedKeySetupTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (EncryptionService(keychainService: name, defaults: defaults), { defaults.removePersistentDomain(forName: name) })
    }

    /// Sets up `key`, checking that every step is given that key, and the
    /// registry's check the bundle made for it.
    private func run(
        startFresh: Bool,
        passkeyActive: Bool,
        bundle: KeyBundleInput? = nil,
        registryHolds: Bool = true,
        activate: (String, CloudKeyActivationMode) async -> String?
    ) async -> GeneratedKeyOutcome {
        await GeneratedKeySetup.run(
            key: key,
            startFresh: startFresh,
            confirmedEtag: "confirmed",
            passkeyActive: passkeyActive,
            bundleUnderThisDevicesPasskey: { wrapped in
                #expect(wrapped == key)
                return bundle
            },
            activate: { activated, mode in
                #expect(activated == key)
                return await activate(activated, mode)
            },
            registryHolds: { held, heldBundle in
                #expect(held == key)
                #expect(heldBundle == bundle)
                return registryHolds
            }
        )
    }
}
