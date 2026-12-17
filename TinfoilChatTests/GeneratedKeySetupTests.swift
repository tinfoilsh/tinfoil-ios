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
            activate: { _, _ in nil }
        )

        #expect(asked == 0)
        #expect(outcome == .showKey(key))
    }

    @Test func aStartFreshTheRegistryRefusesIsNeverShown() async {
        let outcome = await run(startFresh: true, passkeyActive: true, bundle: nil) { _, _ in "refused" }

        #expect(outcome == .failed("refused"))
    }

    private func run(
        startFresh: Bool,
        passkeyActive: Bool,
        bundle: KeyBundleInput? = nil,
        activate: (String, CloudKeyActivationMode) async -> String?
    ) async -> GeneratedKeyOutcome {
        await GeneratedKeySetup.run(
            key: key,
            startFresh: startFresh,
            confirmedEtag: "confirmed",
            passkeyActive: passkeyActive,
            bundleUnderThisDevicesPasskey: { _ in bundle },
            activate: activate
        )
    }
}
