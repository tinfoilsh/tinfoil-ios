import Foundation
import Testing
import TinfoilPasskeyKit
import UIKit
@testable import TinfoilChat

/// A key is wrapped only under a passkey on this iPhone, a passkey whose
/// bundle the registry holds never has one sent again, and a start fresh
/// replaces only the key the user confirmed replacing.
@MainActor
@Suite("Wrapping a key only under this iPhone's passkey")
struct PasskeyLocalWrapTests {
    private let user = PasskeyUserInfo(userId: "user_1", userEmail: "ada@example.com", displayName: "Ada")
    private let cek = Data((0..<32).map(UInt8.init))
    private let thisIPhone = PRFResult(output: Data(repeating: 7, count: 32))
    private let overQR = PRFResult(output: Data(repeating: 9, count: 32))

    @Test func anExistingPasskeyIsAskedOfThisIPhoneAloneAndWrapsTheKey() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let registry = FakeRegistry(state: try registered())

        let result = await addBundle(source: .existing(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(ceremonies.askedOnThisDeviceOnly == [true])
        #expect(result.succeeded)
        let added = try #require(registry.added.first)
        #expect(added.credentialId == "AQ")
        #expect(try ceremonies.unwrap(added, with: thisIPhone) == cek)
    }

    @Test func aPasskeyAnsweringFromAnotherDeviceWrapsNothing() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: overQR, attachment: .crossPlatform))
        let registry = FakeRegistry(state: try registered())

        let result = await addBundle(source: .existing(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.failure == .noPasskeyOnThisDevice)
        #expect(registry.added.isEmpty)
    }

    @Test func noPasskeyOnThisIPhoneMakesNoneAndSendsNothing() async throws {
        let ceremonies = try FakeCeremonies(answer: .nothingOnThisDevice)
        let registry = FakeRegistry(state: try registered())

        let result = await addBundle(source: .existing(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.failure == .noPasskeyOnThisDevice)
        #expect(ceremonies.creations == 0)
        #expect(registry.added.isEmpty)
    }

    @Test func aNewKeyWithNoPasskeyOnThisIPhoneIsNotRegistered() async throws {
        let ceremonies = try FakeCeremonies(answer: .nothingOnThisDevice)
        let registry = FakeRegistry(state: unregistered())

        let result = await PasskeyKeyFlow.registerNewKeyWithPasskey(
            user: user, source: .existing(["AQ"]), ceremonies: ceremonies, registry: registry
        )

        #expect(result.failure == .noPasskeyOnThisDeviceForNewKey)
        #expect(registry.registrations.isEmpty)
    }

    @Test func aPasskeySavedOnAnotherDeviceIsNotUsed() async throws {
        let ceremonies = try FakeCeremonies(answer: .nothingOnThisDevice, creation: .made(.crossPlatform))
        let registry = FakeRegistry(state: unregistered())

        let result = await PasskeyKeyFlow.registerNewKeyWithPasskey(user: user, source: .create, ceremonies: ceremonies, registry: registry)

        #expect(result.failure == .passkeySavedElsewhere)
        #expect(registry.registrations.isEmpty)
    }

    @Test func aKnownPasskeyAnsweringOnThisIPhoneIsUsedBeforeOneIsMade() async throws {
        let ceremonies = try FakeCeremonies(
            answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform),
            creation: .made(.platform)
        )
        let registry = FakeRegistry(state: try registered())

        let result = await addBundle(source: .existingOrNew(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.succeeded)
        #expect(ceremonies.creations == 0)
        #expect(registry.added.map(\.credentialId) == ["AQ"])
    }

    @Test func aPasskeyIsMadeExcludingEveryKnownOneWhereNoneAnswersOnThisIPhone() async throws {
        let nothing = try FakeCeremonies(answer: .nothingOnThisDevice, creation: .made(.platform))
        let elsewhere = try FakeCeremonies(
            answer: .assertion(credentialId: "AQ", output: overQR, attachment: .crossPlatform),
            creation: .made(.platform)
        )

        for ceremonies in [nothing, elsewhere] {
            let registry = FakeRegistry(state: try registered())

            let result = await addBundle(source: .existingOrNew(["AQ", "Ag"]), ceremonies: ceremonies, registry: registry)

            #expect(result.succeeded)
            #expect(ceremonies.exclusions == [["AQ", "Ag"]])
            let added = try #require(registry.added.first)
            #expect(added.credentialId == FakeCeremonies.madeId)
            #expect(try ceremonies.unwrap(added, with: FakeCeremonies.madeOutput) == cek)
        }
    }

    @Test func aPasskeyThisIPhoneHoldsIsUsedWhenTheAuthenticatorWillNotMakeAnother() async throws {
        let ceremonies = try FakeCeremonies(
            answers: [.nothingOnThisDevice, .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform)],
            creation: .alreadyRegistered
        )
        let registry = FakeRegistry(state: try registered())

        let result = await addBundle(source: .existingOrNew(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.succeeded)
        #expect(ceremonies.askedOnThisDeviceOnly == [true, true])
        let added = try #require(registry.added.first)
        #expect(added.credentialId == "AQ")
        #expect(try ceremonies.unwrap(added, with: thisIPhone) == cek)
    }

    @Test func closingThePromptForAPasskeyThisIPhoneHoldsIsACancellation() async throws {
        let ceremonies = try FakeCeremonies(answer: .nothingOnThisDevice, creation: .alreadyRegistered)
        let registry = FakeRegistry(state: try registered())

        let result = await addBundle(source: .existingOrNew(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.failure == .userCancelled)
        #expect(registry.added.isEmpty)
    }

    @Test func anotherDevicesAnswerWhenThisIPhoneHoldsAPasskeyIsNotACancellation() async throws {
        let ceremonies = try FakeCeremonies(
            answers: [.nothingOnThisDevice, .assertion(credentialId: "AQ", output: overQR, attachment: .crossPlatform)],
            creation: .alreadyRegistered
        )
        let registry = FakeRegistry(state: try registered())

        let result = await addBundle(source: .existingOrNew(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.failure == .noPasskeyOnThisDevice)
        #expect(registry.added.isEmpty)
    }

    @Test func aNewBundleCarriesItsRemovalVerifierAndHowItsPasskeyIsAttached() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let registry = FakeRegistry(state: try registered())

        _ = await addBundle(source: .existing(["AQ"]), ceremonies: ceremonies, registry: registry)

        let added = try #require(registry.added.first)
        let stored = KeyState.Bundle(
            credentialId: added.credentialId, kekIv: added.kekIv, encryptedKeys: added.encryptedKeys,
            bundleVersion: nil, createdAt: nil, updatedAt: nil
        )
        #expect(added.removalVerifier == (try ceremonies.removal(of: stored, with: thisIPhone).verifierHex))
        #expect(added.authenticatorAttachment?.value1 == .platform)
    }

    @Test func anUnlockGivesTheBundleItOpenedTheRemovalVerifierItLacks() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let lacking = try ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone)
        var having = lacking
        having.hasRemovalVerifier = true
        let withoutVerifier = FakeRegistry(state: try registered(held: lacking))
        let withVerifier = FakeRegistry(state: try registered(held: having))
        let throughTheServer = FakeRegistry(state: try registered(held: lacking))

        let unlocked = await PasskeyKeyFlow.recoverFromRegistry(
            state: withoutVerifier.state, prefer: nil, immediatelyAvailable: false, ceremonies: ceremonies, registry: withoutVerifier
        )
        let unlockedWithVerifier = await PasskeyKeyFlow.recoverFromRegistry(
            state: withVerifier.state, prefer: nil, immediatelyAvailable: false, ceremonies: ceremonies, registry: withVerifier
        )
        let unlockedThroughTheServer = await PasskeyKeyFlow.unlockFromServer(ceremonies: ceremonies, registry: throughTheServer)

        let backfill = KeyBundleInput(
            credentialId: "AQ", kekIv: lacking.kekIv, encryptedKeys: lacking.encryptedKeys,
            removalVerifier: try ceremonies.removal(of: lacking, with: thisIPhone).verifierHex
        )
        #expect(unlocked.succeeded)
        #expect(unlockedWithVerifier.succeeded)
        #expect(unlockedThroughTheServer.succeeded)
        #expect(withoutVerifier.log == ["attach"])
        #expect(withoutVerifier.attached == [backfill])
        #expect(throughTheServer.log == ["attach"])
        #expect(throughTheServer.attached == [backfill])
        #expect(withVerifier.log.isEmpty)
    }

    /// A bundle removed while the passkey prompt was open, which the
    /// registry would store again with the verifier, is left removed; the
    /// unlock still succeeds with what it opened.
    @Test func aBundleRemovedWhileThePromptWasOpenIsNotStoredAgain() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let lacking = try ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone)
        let beforeThePrompt = try registered(held: lacking)
        let removedMeanwhile = FakeRegistry(state: try registered())

        let unlocked = await PasskeyKeyFlow.recoverFromRegistry(
            state: beforeThePrompt, prefer: nil, immediatelyAvailable: false, ceremonies: ceremonies, registry: removedMeanwhile
        )

        #expect(unlocked.succeeded)
        #expect(removedMeanwhile.log.isEmpty)
    }

    /// A bundle removed after the backfill read it is refused, and the
    /// backfill is dropped: the bundle is not added again.
    @Test func aBackfillForABundleRemovedSinceItWasReadIsDropped() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let lacking = try ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone)
        let registry = FakeRegistry(state: try registered(held: lacking))
        registry.attachRefusal = HarnessError(code: HarnessErrorCode.bundleNotFound, message: "gone", action: .stop, status: 404)

        let unlocked = await PasskeyKeyFlow.recoverFromRegistry(
            state: registry.state, prefer: nil, immediatelyAvailable: false, ceremonies: ceremonies, registry: registry
        )

        #expect(unlocked.succeeded)
        #expect(registry.log == ["attach"])
    }

    @Test func aBundleIsRemovedWithTheSecretItsPasskeyGivesWhereverThePasskeyIs() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: overQR, attachment: .crossPlatform))
        var bundle = try ceremonies.bundle(of: cek, credentialId: "AQ", under: overQR)
        bundle.hasRemovalVerifier = true
        let registry = FakeRegistry(state: try registered(held: bundle))

        try await PasskeyKeyFlow.removeBundleFromCurrentKey(
            cek: cek, keyIdHex: try ContentKeyBundle.deriveKeyIdHex(cek: cek), bundle: bundle, ceremonies: ceremonies, registry: registry
        )

        #expect(ceremonies.askedOnThisDeviceOnly == [false])
        #expect(registry.removals.map(\.credentialId) == ["AQ"])
        #expect(registry.removals.map(\.removalSecret) == [try ceremonies.removal(of: bundle, with: overQR).secretHex])
        #expect(registry.log == ["remove"])
    }

    @Test func aBundleWithoutARemovalVerifierGetsItBeforeItIsRemoved() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let bundle = try ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone)
        let registry = FakeRegistry(state: try registered(held: bundle))

        try await PasskeyKeyFlow.removeBundleFromCurrentKey(
            cek: cek, keyIdHex: try ContentKeyBundle.deriveKeyIdHex(cek: cek), bundle: bundle, ceremonies: ceremonies, registry: registry
        )

        #expect(registry.log == ["attach", "remove"])
        #expect(registry.attached.map(\.removalVerifier) == [try ceremonies.removal(of: bundle, with: thisIPhone).verifierHex])
        #expect(registry.attached.map(\.encryptedKeys) == [bundle.encryptedKeys])
    }

    /// A bundle without a verifier that another device removed meanwhile
    /// refuses the verifier: the removal ends there, as one already done,
    /// and its secret is never sent.
    @Test func aBundleGoneBeforeItsVerifierIsClaimedEndsItsRemoval() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let bundle = try ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone)
        let registry = FakeRegistry(state: try registered(held: bundle))
        let gone = HarnessError(code: HarnessErrorCode.bundleNotFound, message: "gone", action: .stop, status: 404)
        registry.attachRefusal = gone

        await #expect(throws: gone) {
            try await PasskeyKeyFlow.removeBundleFromCurrentKey(
                cek: cek, keyIdHex: try ContentKeyBundle.deriveKeyIdHex(cek: cek), bundle: bundle, ceremonies: ceremonies, registry: registry
            )
        }

        #expect(registry.log == ["attach"])
        #expect(registry.removals.isEmpty)
    }

    @Test func aBundleOpeningToAnotherKeyIsNotRemovedWithIt() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let bundle = try ceremonies.bundle(of: Data(repeating: 42, count: 32), credentialId: "AQ", under: thisIPhone)
        let registry = FakeRegistry(state: try registered(held: bundle))

        await #expect(throws: PasskeyBundleRemovalError.passkeyNeeded) {
            try await PasskeyKeyFlow.removeBundleFromCurrentKey(
                cek: cek, keyIdHex: try ContentKeyBundle.deriveKeyIdHex(cek: cek), bundle: bundle, ceremonies: ceremonies, registry: registry
            )
        }
        #expect(registry.log.isEmpty)
    }

    @Test func aPasskeyThatDoesNotOpenTheBundleRemovesNothing() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let bundle = try ceremonies.bundle(of: cek, credentialId: "AQ", under: overQR)
        let registry = FakeRegistry(state: try registered(held: bundle))

        await #expect(throws: PasskeyBundleRemovalError.passkeyNeeded) {
            try await PasskeyKeyFlow.removeBundleFromCurrentKey(
                cek: cek, keyIdHex: try ContentKeyBundle.deriveKeyIdHex(cek: cek), bundle: bundle, ceremonies: ceremonies, registry: registry
            )
        }
        #expect(registry.log.isEmpty)
    }

    @Test func aBundleAnotherRequestStoredMeanwhileIsDoneOnlyWhereThisPasskeyOpensIt() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let exists = HarnessError(code: HarnessErrorCode.bundleExists, message: "The key holds a bundle for this passkey", action: .stop)
        let opening = FakeRegistry(state: try registered())
        opening.addRefusal = exists
        opening.stateAfterAdding = try registered(held: ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone))
        let broken = FakeRegistry(state: try registered())
        broken.addRefusal = exists
        broken.stateAfterAdding = try registered(held: ceremonies.bundle(of: cek, credentialId: "AQ", under: overQR))

        let done = await addBundle(source: .existing(["AQ"]), registered: try registered(), ceremonies: ceremonies, registry: opening)
        let notDone = await addBundle(source: .existing(["AQ"]), registered: try registered(), ceremonies: ceremonies, registry: broken)

        let unreachable = FakeRegistry(state: try registered())
        unreachable.addRefusal = exists
        unreachable.readFailure = URLError(.notConnectedToInternet)
        let unknown = await addBundle(source: .existing(["AQ"]), registered: try registered(), ceremonies: ceremonies, registry: unreachable)

        #expect(done.succeeded)
        #expect(notDone.failure == .bundleBroken)
        #expect(unknown.failure == .enclaveUnavailable)
        #expect(opening.log == ["add"])
        #expect(broken.log == ["add"])
    }

    @Test func aPasskeyWhoseBundleTheRegistryHoldsIsNotSentAgain() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let registry = FakeRegistry(state: try registered(held: ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone)))

        let result = await addBundle(source: .existing(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.succeeded)
        #expect(registry.added.isEmpty)
    }

    @Test func aHeldBundleIsNotTakenAsBackedUpOnceTheKeyOrBundleChangedDuringThePrompt() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let held = try registered(held: ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone))
        // Another device started fresh under the same synced passkey.
        let replacement = try ceremonies.bundle(of: Data(repeating: 42, count: 32), credentialId: "AQ", under: thisIPhone)
        let replaced = FakeRegistry(state: KeyState(
            keyId: "another", etag: "since", bundles: ["AQ": replacement], createdVia: KeyOrigin.startFresh.rawValue, createdAt: nil, hasData: false
        ))
        let removed = FakeRegistry(state: try registered())

        let afterReplacing = await addBundle(source: .existing(["AQ"]), registered: held, ceremonies: ceremonies, registry: replaced)
        let afterRemoving = await addBundle(source: .existing(["AQ"]), registered: held, ceremonies: ceremonies, registry: removed)

        #expect(afterReplacing.failure == .keyChangedElsewhere)
        #expect(afterRemoving.failure == .keyChangedElsewhere)
        #expect(replaced.added.isEmpty)
        #expect(removed.added.isEmpty)
    }

    @Test func aHeldBundleThisIPhonesPasskeyDoesNotOpenIsLeftAsItIs() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let registry = FakeRegistry(state: try registered(held: ceremonies.bundle(of: cek, credentialId: "AQ", under: overQR)))

        let result = await addBundle(source: .existing(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.failure == .bundleBroken)
        #expect(registry.added.isEmpty)
    }

    @Test func aHeldBundleOpeningToAnotherKeyIsLeftAsItIs() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let otherKey = Data(repeating: 42, count: 32)
        let registry = FakeRegistry(state: try registered(held: ceremonies.bundle(of: otherKey, credentialId: "AQ", under: thisIPhone)))

        let result = await addBundle(source: .existing(["AQ"]), ceremonies: ceremonies, registry: registry)

        #expect(result.failure == .bundleBroken)
        #expect(registry.added.isEmpty)
    }

    @Test func aPasskeyOnAnotherDeviceStillUnlocks() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: overQR, attachment: .crossPlatform))
        let state = try registered(held: ceremonies.bundle(of: cek, credentialId: "AQ", under: overQR))

        let result = await PasskeyKeyFlow.recoverFromRegistry(
            state: state, prefer: nil, immediatelyAvailable: false, ceremonies: ceremonies, registry: FakeRegistry(state: state)
        )

        guard case .success(let recovered, _, _, _) = result else {
            Issue.record("A passkey answering over the cross-device flow should unlock the key")
            return
        }
        #expect(recovered == cek)
    }

    @Test func aPasskeyStartFreshReplacesOnlyTheKeyTheUserConfirmed() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let registry = FakeRegistry(state: try registered(etag: "registered-since"))

        let result = await PasskeyKeyFlow.registerNewKeyWithPasskey(
            user: user,
            createdVia: .startFresh,
            source: .existing(["AQ"]),
            confirmedEtag: "confirmed",
            ceremonies: ceremonies,
            registry: registry
        )

        #expect(registry.registrations.map(\.ifMatch) == ["confirmed"])
        #expect(registry.reads == 0)
        guard case .success(let newKey, _, _, _) = result else {
            Issue.record("A start fresh this iPhone's passkey answers for should register the new key")
            return
        }
        let sent = try #require(registry.registrations.first?.initialBundle)
        #expect(sent.credentialId == "AQ")
        #expect(try ceremonies.unwrap(sent, with: thisIPhone) == newKey)
    }

    @Test func aPasskeyStartFreshTheRegistryRefusesSaysTheKeyChanged() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let registry = FakeRegistry(state: try registered())
        registry.refusal = HarnessError(code: HarnessErrorCode.keyMismatch, message: "The key changed", action: .retry)

        let result = await PasskeyKeyFlow.registerNewKeyWithPasskey(
            user: user,
            createdVia: .startFresh,
            source: .existing(["AQ"]),
            confirmedEtag: "confirmed",
            ceremonies: ceremonies,
            registry: registry
        )

        #expect(result.failure == .keyChangedElsewhere)
    }

    @Test func aStartFreshWithAKeyReplacesOnlyTheKeyTheUserConfirmed() async throws {
        let registry = FakeRegistry(state: try registered(etag: "registered-since"))
        let newKey = Data(repeating: 42, count: 32)

        try await CloudKeyAuthorizationStore.registerStartFresh(cek: newKey, confirmedEtag: "confirmed", initialBundle: nil, registry: registry)

        #expect(registry.registrations.map(\.ifMatch) == ["confirmed"])
        #expect(registry.registrations.map(\.createdVia) == [.startFresh])
    }

    @Test func aStartFreshWithAKeyGoesInWithThisIPhonesBundle() async throws {
        let registry = FakeRegistry(state: try registered())
        let bundle = KeyBundleInput(credentialId: "AQ", kekIv: "00", encryptedKeys: "11")

        try await CloudKeyAuthorizationStore.registerStartFresh(
            cek: Data(repeating: 42, count: 32), confirmedEtag: "etag", initialBundle: bundle, registry: registry
        )

        #expect(registry.registrations.map(\.initialBundle) == [bundle])
    }

    @Test func aNewKeyIsRegisteredAsTheAccountsFirst() async throws {
        let registry = FakeRegistry(state: unregistered())

        try await CloudKeyAuthorizationStore.registerNewKey(cek: Data(repeating: 42, count: 32), registry: registry)

        #expect(registry.registrations.map(\.ifMatch) == [KeyRegistry.noKey])
        #expect(registry.registrations.map(\.createdVia) == [.manual])
    }

    @Test func aNewKeyTheRegistryTookThoughItsAnswerWasLostIsKept() async throws {
        let took = FakeRegistry(state: unregistered())
        took.stateAfterRegistering = try registered()
        took.refusal = URLError(.networkConnectionLost)
        let lost = FakeRegistry(state: unregistered())
        lost.refusal = URLError(.networkConnectionLost)

        try await CloudKeyAuthorizationStore.registerNewKey(cek: cek, registry: took)

        await #expect(throws: URLError.self) {
            try await CloudKeyAuthorizationStore.registerNewKey(cek: cek, registry: lost)
        }
    }

    @Test func aStartFreshTheRegistryTookThoughItsAnswerWasLostIsKept() async throws {
        let registry = FakeRegistry(state: KeyState(
            keyId: "replaced", etag: "confirmed", bundles: [:], createdVia: KeyOrigin.manual.rawValue, createdAt: nil, hasData: true
        ))
        registry.stateAfterRegistering = try registered()
        registry.refusal = URLError(.networkConnectionLost)

        try await CloudKeyAuthorizationStore.registerStartFresh(cek: cek, confirmedEtag: "confirmed", initialBundle: nil, registry: registry)
    }

    @Test func aBundleCountsAsHeldOnlyWhereTheRegistryHoldsItsPasskeyForTheKey() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))
        let withBundle = FakeRegistry(state: try registered(held: ceremonies.bundle(of: cek, credentialId: "AQ", under: thisIPhone)))
        let withoutBundle = FakeRegistry(state: try registered())
        let sent = KeyBundleInput(credentialId: "AQ", kekIv: "00", encryptedKeys: "11")

        #expect(await CloudKeyAuthorizationStore.holds(bundle: sent, of: cek, registry: withBundle))
        #expect(!(await CloudKeyAuthorizationStore.holds(bundle: sent, of: cek, registry: withoutBundle)))
        #expect(!(await CloudKeyAuthorizationStore.holds(bundle: sent, of: Data(repeating: 42, count: 32), registry: withBundle)))
    }

    @Test func aNewKeyTheRegistryRefusesSaysTheAccountHasAKey() async throws {
        let registry = FakeRegistry(state: try registered())
        registry.refusal = HarnessError(code: HarnessErrorCode.keyMismatch, message: "Another key", action: .retry)

        await #expect(throws: CloudKeyAuthorizationError.self) {
            try await CloudKeyAuthorizationStore.registerNewKey(cek: Data(repeating: 42, count: 32), registry: registry)
        }
    }

    @Test func aNewKeyIsWrappedUnderAPasskeyThatAnswersOnThisIPhone() async throws {
        let ceremonies = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: thisIPhone, attachment: .platform))

        let bundle = await PasskeyKeyFlow.bundleUnderLocalPasskey(cek: cek, user: user, source: .existing(["AQ"]), ceremonies: ceremonies)

        let held = try #require(bundle)
        #expect(ceremonies.askedOnThisDeviceOnly == [true])
        #expect(try ceremonies.unwrap(held, with: thisIPhone) == cek)
    }

    @Test func aNewKeyNoPasskeyOnThisIPhoneAnswersForStaysUnwrapped() async throws {
        let nothing = try FakeCeremonies(answer: .nothingOnThisDevice)
        let elsewhere = try FakeCeremonies(answer: .assertion(credentialId: "AQ", output: overQR, attachment: .crossPlatform))

        #expect(await PasskeyKeyFlow.bundleUnderLocalPasskey(cek: cek, user: user, source: .existing(["AQ"]), ceremonies: nothing) == nil)
        #expect(await PasskeyKeyFlow.bundleUnderLocalPasskey(cek: cek, user: user, source: .existing(["AQ"]), ceremonies: elsewhere) == nil)
        #expect(nothing.creations == 0)
    }

    @Test func aNewKeyIsWrappedUnderAPasskeyMadeExcludingTheKnownOnesWhereNoneAnswers() async throws {
        let ceremonies = try FakeCeremonies(answer: .nothingOnThisDevice, creation: .made(.platform))

        let bundle = await PasskeyKeyFlow.bundleUnderLocalPasskey(cek: cek, user: user, source: .existingOrNew(["AQ"]), ceremonies: ceremonies)

        let made = try #require(bundle)
        #expect(ceremonies.exclusions == [["AQ"]])
        #expect(try ceremonies.unwrap(made, with: FakeCeremonies.madeOutput) == cek)
    }

    /// Adds a bundle where the registry was read as `registered`, by
    /// default as it holds now.
    private func addBundle(
        source: PasskeySource,
        registered: KeyState? = nil,
        ceremonies: FakeCeremonies,
        registry: FakeRegistry
    ) async -> PasskeyFlowResult {
        await PasskeyKeyFlow.addBundleForCurrentKey(
            cek: cek,
            keyIdHex: (try? ContentKeyBundle.deriveKeyIdHex(cek: cek)) ?? "",
            user: user,
            source: source,
            registered: registered ?? registry.state,
            ceremonies: ceremonies,
            registry: registry
        )
    }

    private func unregistered() -> KeyState {
        KeyState(keyId: nil, etag: nil, bundles: [:], createdVia: nil, createdAt: nil, hasData: false)
    }

    /// The registry's state for `cek`, holding `held` if given.
    private func registered(held: KeyState.Bundle? = nil, etag: String = "etag") throws -> KeyState {
        KeyState(
            keyId: try ContentKeyBundle.deriveKeyIdHex(cek: cek),
            etag: etag,
            bundles: held.map { [$0.credentialId: $0] } ?? [:],
            createdVia: KeyOrigin.passkey.rawValue,
            createdAt: nil,
            hasData: true
        )
    }
}

private extension PasskeyFlowResult {
    var succeeded: Bool {
        if case .success = self { return true }
        return false
    }

    var failure: PasskeyFlowFailure? {
        if case .failure(let failure, _) = self { return failure }
        return nil
    }
}

/// Passkey ceremonies that answer as told, wrapping and unwrapping as the kit does.
@MainActor
private final class FakeCeremonies: PasskeyCeremonies {
    enum Answer {
        case assertion(credentialId: String, output: PRFResult, attachment: PasskeyAttachment)
        /// What Apple answers both when no passkey is on the device and when the user closes the prompt.
        case nothingOnThisDevice
    }

    enum Creation {
        /// A passkey `made` is saved with `attachment`, with `madeOutput` as its output.
        case made(PasskeyAttachment)
        /// The authenticator holds one of the passkeys excluded.
        case alreadyRegistered
        case closed
    }

    /// The output of the passkey a creation makes, whose id is `madeId`.
    static let madeOutput = PRFResult(output: Data(repeating: 3, count: 32))
    static let madeId = "Aw"

    private var answers: [Answer]
    private let creation: Creation
    private let manager: PasskeyKeyManager
    private(set) var askedOnThisDeviceOnly: [Bool] = []
    private(set) var exclusions: [[String]] = []
    var creations: Int { exclusions.count }

    /// Assertions answer as `answers` do in turn, the last one again once all were given.
    init(answers: [Answer], creation: Creation = .closed) throws {
        self.answers = answers
        self.creation = creation
        manager = try PasskeyKeyManager(
            profile: TinfoilPasskeyProfile.current,
            relyingPartyName: Constants.Passkey.rpName,
            presentationAnchorProvider: AnchorProvider()
        )
    }

    convenience init(answer: Answer, creation: Creation = .closed) throws {
        try self.init(answers: [answer], creation: creation)
    }

    func createAndWrapKey(
        userId: String,
        userEmail: String,
        displayName: String,
        key: Data,
        excludeCredentialIds: [String]
    ) async throws -> CreatedWrappedKey {
        exclusions.append(excludeCredentialIds)
        switch creation {
        case .made(let attachment):
            let wrapped = try manager.wrapKeyWithPRFResult(keyMaterial: key, credentialId: Self.madeId, prfResult: Self.madeOutput)
            return CreatedWrappedKey(
                credentialId: Self.madeId,
                wrappedKey: wrapped,
                authenticatorAttachment: attachment,
                removalVerifierHex: try removal(of: wrapped, with: Self.madeOutput).verifierHex
            )
        case .alreadyRegistered:
            throw PasskeyError.alreadyRegistered
        case .closed:
            throw PasskeyError.userCancelled
        }
    }

    func evaluateCredential(
        credentialIds: [String],
        preferredCredentialId: String?,
        immediatelyAvailable: Bool
    ) async throws -> EvaluatedCredential {
        askedOnThisDeviceOnly.append(immediatelyAvailable)
        let answer = answers.count > 1 ? answers.removeFirst() : answers[0]
        guard case .assertion(let credentialId, let output, let attachment) = answer else { throw PasskeyError.userCancelled }
        return EvaluatedCredential(credentialId: credentialId, prfResult: output, authenticatorAttachment: attachment)
    }

    /// The first of `wrappedKeys` the passkey that answers opens, as the kit recovers one.
    func recoverKey(wrappedKeys: [WrappedKey], preferredCredentialId: String?, immediatelyAvailable: Bool) async throws -> RecoveredKey {
        let evaluated = try await evaluateCredential(
            credentialIds: wrappedKeys.map(\.credentialId),
            preferredCredentialId: preferredCredentialId,
            immediatelyAvailable: immediatelyAvailable
        )
        for wrapped in wrappedKeys where wrapped.credentialId == evaluated.credentialId {
            guard let key = try? unwrapKeyWithPRFResult(wrappedKey: wrapped, prfResult: evaluated.prfResult) else { continue }
            return RecoveredKey(
                credentialId: evaluated.credentialId,
                key: key,
                wrappedKey: wrapped,
                authenticatorAttachment: evaluated.authenticatorAttachment,
                removalVerifierHex: try removal(of: wrapped, with: evaluated.prfResult).verifierHex
            )
        }
        throw PasskeyError.userCancelled
    }

    func wrapKeyWithPRFResult(key: Data, credentialId: String, prfResult: PRFResult) throws -> WrappedKey {
        try manager.wrapKeyWithPRFResult(keyMaterial: key, credentialId: credentialId, prfResult: prfResult)
    }

    func unwrapKeyWithPRFResult(wrappedKey: WrappedKey, prfResult: PRFResult) throws -> Data {
        try manager.unwrapKeyWithPRFResult(wrappedKey: wrappedKey, prfResult: prfResult)
    }

    /// The registry's bundle of `cek` for `credentialId`, wrapped with `output`.
    func bundle(of cek: Data, credentialId: String, under output: PRFResult) throws -> KeyState.Bundle {
        let fields = TinfoilWrappedKeyAdapter.enclaveFields(try wrapKeyWithPRFResult(key: cek, credentialId: credentialId, prfResult: output))
        return KeyState.Bundle(
            credentialId: credentialId,
            kekIv: fields.kekIvHex,
            encryptedKeys: fields.wrappedKeyHex,
            bundleVersion: nil,
            createdAt: nil,
            updatedAt: nil
        )
    }

    /// The removal secret `output` gives `bundle`, and its verifier.
    func removal(of bundle: KeyState.Bundle, with output: PRFResult) throws -> (secretHex: String, verifierHex: String) {
        try removal(of: wrappedKey(credentialId: bundle.credentialId, kekIv: bundle.kekIv, encryptedKeys: bundle.encryptedKeys), with: output)
    }

    func unwrap(_ bundle: KeyBundleInput, with output: PRFResult) throws -> Data {
        try unwrapKeyWithPRFResult(
            wrappedKey: wrappedKey(credentialId: bundle.credentialId, kekIv: bundle.kekIv, encryptedKeys: bundle.encryptedKeys),
            prfResult: output
        )
    }

    /// The removal secret `output` gives `wrapped`, and its verifier, as the kit derives them.
    private func removal(of wrapped: WrappedKey, with output: PRFResult) throws -> (secretHex: String, verifierHex: String) {
        let secret = try deriveRemovalSecret(profile: TinfoilPasskeyProfile.current, prfOutput: output.output, wrapped: wrapped)
        return (try removalSecretHex(removalSecret: secret), try removalVerifierHex(removalSecret: secret))
    }

    /// The wrapped key a registry bundle's fields describe.
    private func wrappedKey(credentialId: String, kekIv: String, encryptedKeys: String) -> WrappedKey {
        TinfoilWrappedKeyAdapter.wrappedKey(.init(credentialId: credentialId, kekIvHex: kekIv, wrappedKeyHex: encryptedKeys))
    }
}

/// A key registry holding `state`, which records what is sent to it.
@MainActor
final class FakeRegistry: KeyRegistryCalls {
    struct Registration {
        let ifMatch: String
        let createdVia: KeyOrigin
        let initialBundle: KeyBundleInput?
    }

    private(set) var state: KeyState
    /// What the registry holds once a registration reaches it, whatever
    /// the answer, as when the answer is lost on the way back.
    var stateAfterRegistering: KeyState?
    var refusal: Error?
    private(set) var reads = 0
    private(set) var registrations: [Registration] = []
    private(set) var added: [KeyBundleInput] = []
    private(set) var migrations: [[String]] = []
    private(set) var removals: [(credentialId: String, removalSecret: String)] = []
    /// The registry's bundle calls in the order they came.
    private(set) var log: [String] = []
    var addRefusal: Error?
    private(set) var attached: [KeyBundleInput] = []
    var attachRefusal: Error?
    var readFailure: Error?
    /// What the registry holds once an added bundle reaches it.
    var stateAfterAdding: KeyState?

    init(state: KeyState) {
        self.state = state
    }

    func current() async throws -> KeyState {
        reads += 1
        if let readFailure { throw readFailure }
        return state
    }

    func register(key: String, ifMatch: String, createdVia: KeyOrigin, initialBundle: KeyBundleInput?) async throws -> String {
        if let stateAfterRegistering { state = stateAfterRegistering }
        if let refusal { throw refusal }
        registrations.append(Registration(ifMatch: ifMatch, createdVia: createdVia, initialBundle: initialBundle))
        return "registered"
    }

    func addBundle(keyId: String, key: String, _ bundle: KeyBundleInput) async throws {
        log.append("add")
        if let stateAfterAdding { state = stateAfterAdding }
        if let addRefusal { throw addRefusal }
        added.append(bundle)
    }

    func attachVerifier(keyId: String, key: String, _ bundle: KeyBundleInput) async throws {
        log.append("attach")
        if let attachRefusal { throw attachRefusal }
        attached.append(bundle)
    }

    func removeBundle(keyId: String, key: String, credentialId: String, removalSecret: String) async throws {
        log.append("remove")
        removals.append((credentialId, removalSecret))
    }

    func migrateAll(keys: [String], target: String) async throws {
        migrations.append(keys)
    }
}

@MainActor
private final class AnchorProvider: PasskeyPresentationAnchorProviding {
    let presentationAnchor = UIWindow(frame: .zero)
}
