import Foundation
import Testing
import TinfoilPasskeyKit
import UIKit
@testable import TinfoilChat

@MainActor
@Suite("Passkey generic API composition")
struct PasskeyCompositionTests {
    @Test func tinfoilProfilePreservesProductionBytes() {
        let profile = TinfoilPasskeyProfile.current

        #expect(profile.version == 1)
        #expect(profile.relyingPartyId == "tinfoil.sh")
        #expect(profile.prfSalt == Data("tinfoil-chat-key-encryption".utf8))
        #expect(profile.hkdfInfo == Data("tinfoil-chat-kek-v1".utf8))
    }

    @Test func wrappedKeyAdapterRoundTripsEnclaveFields() {
        let fields = TinfoilWrappedKeyAdapter.EnclaveFields(
            credentialId: "AQID",
            kekIvHex: "000102030405060708090a0b",
            wrappedKeyHex: String(repeating: "ab", count: 48)
        )
        let wrapped = TinfoilWrappedKeyAdapter.wrappedKey(fields)

        let roundTrip = TinfoilWrappedKeyAdapter.enclaveFields(wrapped)

        #expect(roundTrip == fields)
        #expect(wrapped.profile == TinfoilPasskeyProfile.current)
    }

    @Test func canonicalCodecMatchesFinalNestedProfileRecord() throws {
        let wrapped = TinfoilWrappedKeyAdapter.wrappedKey(
            TinfoilWrappedKeyAdapter.EnclaveFields(
                credentialId: "AQID",
                kekIvHex: "000102030405060708090a0b",
                wrappedKeyHex: String(repeating: "ab", count: 48)
            )
        )
        let expected = "{\"version\":1,\"profile\":{\"version\":1,\"relyingPartyId\":\"tinfoil.sh\",\"prfSalt\":\"dGluZm9pbC1jaGF0LWtleS1lbmNyeXB0aW9u\",\"hkdfInfo\":\"dGluZm9pbC1jaGF0LWtlay12MQ\"},\"credentialId\":\"AQID\",\"kekIvHex\":\"000102030405060708090a0b\",\"wrappedKeyHex\":\"\(String(repeating: "ab", count: 48))\"}"

        let encoded = try encodeWrappedKeyRecord(wrapped)

        #expect(encoded == Data(expected.utf8))
        #expect(try decodeWrappedKeyRecord(encoded) == wrapped)
    }

    @Test func currentOnlyCandidatesUseGenericWrappedKeys() {
        let candidates = TinfoilWrappedKeyAdapter.partition(
            [bundle(id: "AQ", wrappedByteCount: 48)],
            preferredCredentialId: nil
        )

        #expect(candidates.current.map(\.bundle.credentialId) == ["AQ"])
    }

    @Test func wronglySizedBundlesAreNotCandidates() {
        let candidates = TinfoilWrappedKeyAdapter.partition(
            [bundle(id: "AQ", wrappedByteCount: 80)],
            preferredCredentialId: nil
        )

        #expect(candidates.current.isEmpty)
        #expect(candidates.credentialIds.isEmpty)
    }

    @Test func candidatesPutThePreferredCredentialFirst() {
        let candidates = TinfoilWrappedKeyAdapter.partition(
            [
                bundle(id: "AQ", wrappedByteCount: 48),
                bundle(id: "Ag", wrappedByteCount: 80),
                bundle(id: "Aw", wrappedByteCount: 48),
            ],
            preferredCredentialId: "Aw"
        )

        #expect(candidates.credentialIds == ["Aw", "AQ"])
        #expect(candidates.current(credentialId: "Ag") == nil)
    }

    @Test func immediateRecoveryMapsToFinalKitInteraction() {
        #expect(PasskeyService.interaction(immediatelyAvailable: true) == .immediatelyAvailable)
        #expect(PasskeyService.interaction(immediatelyAvailable: false) == .interactive)
    }

    @Test func presentationAnchorProviderUsesInjectedActiveWindow() throws {
        let window = UIWindow(frame: .zero)
        let provider = TinfoilPasskeyPresentationAnchorProvider { window }

        #expect(try provider.requirePresentationAnchor() === window)
        #expect(provider.presentationAnchor === window)
    }

    @Test func presentationAnchorProviderReportsMissingActiveWindow() {
        let provider = TinfoilPasskeyPresentationAnchorProvider { nil }

        do {
            _ = try provider.requirePresentationAnchor()
            Issue.record("Expected missing presentation anchor error")
        } catch PasskeyError.presentationAnchorUnavailable {
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func successfulRecoveryRetryDismissesAndResumesExactlyOnce() {
        var dismissCount = 0
        var resumeCount = 0

        let completed = PasskeyManager.finishRecoveryRetry(
            appliedResult: .success,
            isCurrentAccount: true,
            dismiss: { dismissCount += 1 },
            resume: { resumeCount += 1 }
        )
        let failed = PasskeyManager.finishRecoveryRetry(
            appliedResult: .recoveryFailed,
            isCurrentAccount: true,
            dismiss: { dismissCount += 1 },
            resume: { resumeCount += 1 }
        )
        let cancelled = PasskeyManager.finishRecoveryRetry(
            appliedResult: .success,
            isCurrentAccount: false,
            dismiss: { dismissCount += 1 },
            resume: { resumeCount += 1 }
        )

        #expect(completed)
        #expect(!failed)
        #expect(!cancelled)
        #expect(dismissCount == 1)
        #expect(resumeCount == 1)
    }

    @Test func currentRecoveryRejectsAccountOrKeyRotationDuringCeremony() {
        let expectedAccount = PasskeyManager.RecoveryAccountSnapshot(
            userId: "user-a",
            generation: 3
        )
        let rotatedState = currentKeyState(keyId: "rotated-key", credentialIds: ["AQ"])
        let currentState = currentKeyState(keyId: "current-key", credentialIds: ["AQ"])

        #expect(!PasskeyManager.canApplyCurrentRecovery(
            recoveredKeyId: "current-key",
            credentialId: "AQ",
            currentState: rotatedState,
            expectedAccount: expectedAccount,
            currentUserId: "user-a",
            currentGeneration: 3
        ))
        #expect(!PasskeyManager.canApplyCurrentRecovery(
            recoveredKeyId: "current-key",
            credentialId: "AQ",
            currentState: currentState,
            expectedAccount: expectedAccount,
            currentUserId: "user-b",
            currentGeneration: 4
        ))
    }

    @Test func recoveryCompletionRunsExactlyOnce() {
        var completionCount = 0
        var completion: (() -> Void)? = { completionCount += 1 }

        PasskeyManager.takeRecoveryCompletion(&completion)?()
        PasskeyManager.takeRecoveryCompletion(&completion)?()
        #expect(completionCount == 1)
        #expect(completion == nil)
    }

    @Test func recoveryAccountGuardRejectsStaleAccount() {
        let expected = PasskeyManager.RecoveryAccountSnapshot(
            userId: "user-a",
            generation: 4
        )

        #expect(!PasskeyManager.isExpectedRecoveryAccount(
            expected,
            currentUserId: "user-b",
            currentGeneration: 5
        ))
    }

    @Test func recoveryAccountGuardMatchesCurrentAccount() {
        let expected = PasskeyManager.RecoveryAccountSnapshot(
            userId: "user-a",
            generation: 4
        )

        #expect(PasskeyManager.isExpectedRecoveryAccount(
            expected,
            currentUserId: "user-a",
            currentGeneration: 4
        ))
    }

    @Test func cachelessManagerRecoversDirectlyFromEvaluatedPRF() throws {
        let manager = try PasskeyKeyManager(
            profile: TinfoilPasskeyProfile.current,
            relyingPartyName: Constants.Passkey.rpName,
            presentationAnchorProvider: FakePasskeyPresentationAnchorProvider()
        )
        let key = Data((0..<32).map(UInt8.init))
        let prfResult = PRFResult(output: Data(repeating: 7, count: 32))
        let wrapped = try manager.wrapKeyWithPRFResult(
            keyMaterial: key,
            credentialId: "AQ",
            prfResult: prfResult
        )

        #expect(try manager.recoverKeyFromCache(wrappedKeys: [wrapped]) == nil)
        #expect(try manager.unwrapKeyWithPRFResult(
            wrappedKey: wrapped,
            prfResult: prfResult
        ) == key)
    }

    @Test func failingStorageDoesNotBlockDirectPRFRecovery() throws {
        let manager = try PasskeyKeyManager(
            profile: TinfoilPasskeyProfile.current,
            relyingPartyName: Constants.Passkey.rpName,
            storage: FailingPasskeyStorage(),
            presentationAnchorProvider: FakePasskeyPresentationAnchorProvider()
        )
        let key = Data((0..<32).map { UInt8($0 + 10) })
        let prfResult = PRFResult(output: Data(repeating: 9, count: 32))
        let wrapped = try manager.wrapKeyWithPRFResult(
            keyMaterial: key,
            credentialId: "Ag",
            prfResult: prfResult
        )

        #expect(try manager.recoverKeyFromCache(wrappedKeys: [wrapped]) == nil)
        #expect(try manager.unwrapKeyWithPRFResult(
            wrappedKey: wrapped,
            prfResult: prfResult
        ) == key)
    }

    @Test func bundleInventoryVerificationUsesLocalAndRemoteKeyIds() {
        let state = currentKeyState(keyId: "current-key", credentialIds: ["AQ"])

        let matching = PasskeyManager.passkeyBundleInventory(
            state: state,
            localKeyId: "current-key"
        )
        let mismatching = PasskeyManager.passkeyBundleInventory(
            state: state,
            localKeyId: "rotated-key"
        )
        let unverified = PasskeyManager.passkeyBundleInventory(
            state: state,
            localKeyId: nil
        )

        #expect(matching.verification == .match)
        #expect(mismatching.verification == .mismatch)
        #expect(unverified.verification == .unverified)
    }

    @Test func failedInventoryRefreshPreservesBundlesButDisablesRemoval() {
        let inventory = PasskeyManager.passkeyBundleInventory(
            state: currentKeyState(keyId: "current-key", credentialIds: ["AQ", "Ag"]),
            localKeyId: "current-key"
        )

        let failedRefresh = inventory.preservingBundlesAsUnverified()

        #expect(Set(failedRefresh.bundles.map(\.credentialId)) == Set(["AQ", "Ag"]))
        #expect(failedRefresh.verification == .unverified)
    }

    @Test func passkeyRemovalRejectsRotationBetweenInventoryAndMutation() {
        let inventoryState = currentKeyState(keyId: "old-key", credentialIds: ["AQ"])
        let mutationState = currentKeyState(keyId: "rotated-key", credentialIds: ["AQ"])

        #expect(PasskeyManager.passkeyBundleInventory(
            state: inventoryState,
            localKeyId: "old-key"
        ).verification == .match)
        #expect(PasskeyManager.passkeyBundleRemovalDecision(
            credentialId: "AQ",
            state: mutationState,
            localKeyId: "old-key"
        ) == .reject(.keyMismatch))
    }

    @Test func mismatchedKeyCannotReportPasskeyActive() {
        let state = currentKeyState(keyId: "rotated-key", credentialIds: ["AQ"])

        let availability = PasskeyManager.passkeyBundleAvailability(
            state: state,
            localKeyId: "old-key"
        )
        let emptyMismatch = PasskeyManager.passkeyBundleAvailability(
            state: currentKeyState(keyId: "rotated-key", credentialIds: []),
            localKeyId: "old-key"
        )

        #expect(!availability.active)
        #expect(!availability.setupAvailable)
        #expect(!availability.addDeviceAvailable)
        #expect(!availability.keyMatches)
        #expect(!emptyMismatch.setupAvailable)
    }

    @Test func passkeyRemovalAllowsFinalBundleWithoutBackupGate() {
        let state = currentKeyState(keyId: "current-key", credentialIds: ["AQ"])

        #expect(PasskeyManager.passkeyBundleRemovalDecision(
            credentialId: "AQ",
            state: state,
            localKeyId: "current-key"
        ) == .remove)
    }

    @Test func finalBundleRemovalStaysInactiveWhenRefreshFails() {
        let state = currentKeyState(keyId: "current-key", credentialIds: ["AQ"])
        let updatedState = PasskeyManager.removingPasskeyBundle(
            credentialId: "AQ",
            from: state
        )

        let deterministicAvailability = PasskeyManager.passkeyBundleAvailability(
            state: updatedState,
            localKeyId: "current-key"
        )

        #expect(updatedState.bundles.isEmpty)
        #expect(!deterministicAvailability.active)
        #expect(deterministicAvailability.setupAvailable)
        #expect(!deterministicAvailability.addDeviceAvailable)
    }

    @Test func otherDeviceCurrentBundleOffersLocalPasskeySetup() {
        let state = currentKeyState(keyId: "current-key", credentialIds: ["other-device"])

        let availability = PasskeyManager.passkeyBundleAvailability(
            state: state,
            localKeyId: "current-key",
            localCredentialId: "this-device"
        )

        #expect(!availability.active)
        #expect(!availability.setupAvailable)
        #expect(availability.addDeviceAvailable)
    }

    @Test func missingPasskeyBundleRemovalIsIdempotent() {
        let state = currentKeyState(keyId: "current-key", credentialIds: ["Ag"])

        #expect(PasskeyManager.passkeyBundleRemovalDecision(
            credentialId: "AQ",
            state: state,
            localKeyId: "current-key"
        ) == .alreadyMissing)
        #expect(PasskeyManager.passkeyBundleRemovalError(from: HarnessError(
            code: HarnessErrorCode.threadNotFound, message: "missing", action: .stop, status: 404
        )) == .missing)
    }

    @Test func bundleMissingAfterRotationRemainsIdempotent() {
        let rotatedState = currentKeyState(keyId: "rotated-key", credentialIds: ["Ag"])

        #expect(PasskeyManager.passkeyBundleRemovalDecision(
            credentialId: "AQ",
            state: rotatedState,
            localKeyId: "old-key"
        ) == .alreadyMissing)
    }

    @Test func absentFinalBundleProducesInactiveSetupState() {
        let state = currentKeyState(keyId: "current-key", credentialIds: [])

        #expect(PasskeyManager.passkeyBundleRemovalDecision(
            credentialId: "AQ",
            state: state,
            localKeyId: "current-key"
        ) == .alreadyMissing)

        let availability = PasskeyManager.passkeyBundleAvailability(
            state: state,
            localKeyId: "current-key"
        )
        #expect(!availability.active)
        #expect(availability.setupAvailable)
    }

    @Test func absentBundlePreservesActiveRemainingLocalBundle() {
        let state = currentKeyState(keyId: "current-key", credentialIds: ["Ag"])

        #expect(PasskeyManager.passkeyBundleRemovalDecision(
            credentialId: "AQ",
            state: state,
            localKeyId: "current-key"
        ) == .alreadyMissing)

        let availability = PasskeyManager.passkeyBundleAvailability(
            state: state,
            localKeyId: "current-key",
            localCredentialId: "Ag"
        )
        #expect(availability.active)
        #expect(!availability.setupAvailable)
    }

    @Test func passkeyRemovalErrorsRemainTyped() {
        #expect(PasskeyManager.passkeyBundleRemovalError(from: HarnessError.unauthenticated) == .authentication)
        #expect(PasskeyManager.passkeyBundleRemovalError(from: HarnessError(
            code: HarnessErrorCode.keyMismatch, message: "rotated", action: .unlock, status: 409
        )) == .keyMismatch)
        #expect(PasskeyManager.passkeyBundleRemovalError(from: HarnessError(
            code: HarnessErrorCode.upstreamRefused, message: "unavailable", action: .retry, status: 503
        )) == .server)
        #expect(PasskeyManager.passkeyBundleRemovalError(from: HarnessError(
            code: HarnessErrorCode.bundleProofFailed, message: "no proof", action: .stop, status: 403
        )) == .passkeyNeeded)
        #expect(PasskeyManager.passkeyBundleRemovalError(from: HarnessError(
            code: HarnessErrorCode.bundleNotFound, message: "gone", action: .stop
        )) == .missing)
        #expect(PasskeyManager.passkeyBundleRemovalError(from: PasskeyBundleRemovalError.passkeyNeeded) == .passkeyNeeded)
        #expect(PasskeyManager.passkeyBundleRemovalError(from: PasskeyError.userCancelled) == .cancelled)
        #expect(PasskeyManager.passkeyBundleRemovalError(from: PasskeyError.timedOut) == .passkeyNeeded)
    }

    @Test func keyIdentifierMatchesTinfoilVector() throws {
        let cek = Data((0..<32).map(UInt8.init))

        let keyId = try ContentKeyBundle.deriveKeyIdHex(cek: cek)

        #expect(keyId == "960e28ca37b723e7abc19995dbef143f")
    }

    @Test func stableKitErrorsMapToExistingFlowCategories() {
        let unsupported = PasskeyService.mapError(PasskeyKeyError.unsupported())
        let cancelled = PasskeyService.mapError(PasskeyKeyError.cancelled())
        let timeout = PasskeyService.mapError(PasskeyKeyError.timeout())
        let invalid = PasskeyService.mapError(PasskeyKeyError.invalidInput())
        let missingAnchor = PasskeyError.presentationAnchorUnavailable
        guard case .alreadyRegistered = PasskeyService.mapError(PasskeyKeyError.alreadyRegistered()) else {
            Issue.record("A creation the authenticator refused for an excluded passkey should say so")
            return
        }

        #expect(PasskeyKeyFlow.failureFromPasskeyError(unsupported) == .prfUnsupported)
        #expect(PasskeyKeyFlow.failureFromPasskeyError(cancelled) == .userCancelled)
        #expect(PasskeyKeyFlow.failureFromPasskeyError(timeout) == .timedOut)
        #expect(PasskeyKeyFlow.failureFromPasskeyError(invalid) == .registerFailed)
        #expect(PasskeyKeyFlow.failureFromPasskeyError(missingAnchor) == .presentationUnavailable)
    }

    @Test func passkeySetupFailuresProvideActionableMessages() {
        let unsupported = PasskeySetupFailurePresentation(.prfUnsupported)
        let timeout = PasskeySetupFailurePresentation(.timedOut)

        #expect(unsupported.title == "Passkey Provider Not Supported")
        #expect(unsupported.message.contains("another passkey provider"))
        #expect(timeout.title == "Passkey Setup Timed Out")
        #expect(timeout.message.contains("try again"))
    }

    @Test func passkeySetupPreservesRegistryFailureCategories() {
        let offline = HarnessError(code: HarnessErrorCode.connection, message: "offline", action: .retry)
        let refused = HarnessError(code: HarnessErrorCode.upstreamRefused, message: "busy", action: .retry, status: 503)
        let taken = HarnessError(code: HarnessErrorCode.keyMismatch, message: "another key", action: .unlock, status: 409)

        #expect(PasskeyKeyFlow.failureFromRegistryError(offline) == .enclaveUnavailable)
        #expect(PasskeyKeyFlow.failureFromRegistryError(HarnessError(HarnessErrorBody.unverified)) == .enclaveUnavailable)
        #expect(PasskeyKeyFlow.failureFromRegistryError(refused) == .enclaveUnavailable)
        #expect(PasskeyKeyFlow.failureFromRegistryError(taken) == .remoteKeyExists)
        #expect(PasskeyKeyFlow.failureFromRegistryError(HarnessError.unauthenticated) == .registerFailed)
    }

    /// A passkey made for the user replaces the one they have, stranding
    /// every key wrapped under it: any workspace's key is wrapped under a
    /// passkey the user has, once one is known, and one is made only
    /// excluding every one known, once every registry was read.
    @Test func aKeyIsWrappedUnderAPasskeyTheUserHasWheneverOneIsKnown() {
        #expect(PasskeySource.choose(
            localCredentialId: "AQ", requiredRegistries: [["Ag", "AQ"], nil],
            otherCredentialIds: ["Aw"], workspacesListed: false
        ) == .existing(["AQ", "Ag", "Aw"]))
        #expect(PasskeySource.choose(
            localCredentialId: nil, requiredRegistries: [["Ag"]],
            otherCredentialIds: [], workspacesListed: false
        ) == .existing(["Ag"]))
        #expect(PasskeySource.choose(
            localCredentialId: "AQ", requiredRegistries: [[], ["Ag"]],
            otherCredentialIds: [], workspacesListed: true
        ) == .existingOrNew(["AQ", "Ag"]))
        // A key of a workspace no longer listed, whose bundles stay.
        #expect(PasskeySource.choose(
            localCredentialId: nil, requiredRegistries: [[]],
            otherCredentialIds: ["Aw"], workspacesListed: true
        ) == .existingOrNew(["Aw"]))
    }

    /// Each active workspace's registry is read before a passkey is made: a
    /// passkey another device added to one since this device last read it
    /// is excluded, and a registry that cannot be read keeps one from being
    /// made.
    @Test func everyActiveRegistryIsReadBeforeAPasskeyIsMade() async {
        let personal = currentKeyState(keyId: "k", credentialIds: ["AQ"])
        let addedSince = currentKeyState(keyId: "k2", credentialIds: ["Ag"])
        var reads: [String?] = []

        let source = await PasskeySource.reading(
            localCredentialId: nil,
            activeWorkspaces: ["org_b"],
            bound: (workspace: nil, state: personal),
            rememberedCredentialIds: ["Aw"],
            read: { workspace in
                reads.append(workspace)
                return workspace == "org_b" ? addedSince : nil
            }
        )
        let unreadable = await PasskeySource.reading(
            localCredentialId: nil,
            activeWorkspaces: ["org_b"],
            bound: (workspace: nil, state: personal),
            rememberedCredentialIds: [],
            read: { _ in nil }
        )

        #expect(source == .existingOrNew(["AQ", "Ag", "Aw"]))
        #expect(reads == ["org_b"])
        #expect(unreadable == .existing(["AQ"]))
    }

    /// An operation on the account's key gives nothing where another
    /// account, another workspace or a stop of the account's operations came
    /// while it waited, and doesn't run while they are closed.
    @Test func anAccountOperationGivesNothingOnceItsAccountChanged() async {
        typealias Context = PasskeyManager.AccountOperationContext
        let open = Context(userId: "user_1", workspace: nil, generation: 1, open: true)
        var context = open
        func run(becoming next: Context) async -> String? {
            context = open
            return await PasskeyManager.whileCurrent({ context }) {
                context = next
                return "read"
            }
        }
        var ran = false
        let closed = Context(userId: "user_1", workspace: nil, generation: 1, open: false)

        let unchanged = await run(becoming: open)
        let otherWorkspace = await run(becoming: Context(userId: "user_1", workspace: "org_b", generation: 1, open: true))
        let stoppedAndReopened = await run(becoming: Context(userId: "user_1", workspace: nil, generation: 2, open: true))
        let otherAccount = await run(becoming: Context(userId: "user_2", workspace: nil, generation: 1, open: true))
        let nowClosed = await run(becoming: closed)
        context = closed
        let whileClosed = await PasskeyManager.whileCurrent({ context }) { () -> String in
            ran = true
            return "read"
        }

        #expect(unchanged == "read")
        #expect(otherWorkspace == nil)
        #expect(stoppedAndReopened == nil)
        #expect(otherAccount == nil)
        #expect(nowClosed == nil)
        #expect(whileClosed == nil)
        #expect(!ran)
    }

    @Test func aPasskeyIsMadeOnlyForAUserKnownToHaveNone() {
        #expect(PasskeySource.choose(
            localCredentialId: nil, requiredRegistries: [[], []],
            otherCredentialIds: [], workspacesListed: true
        ) == .create)
        // The workspaces could not be listed.
        #expect(PasskeySource.choose(
            localCredentialId: nil, requiredRegistries: [[]],
            otherCredentialIds: [], workspacesListed: false
        ) == nil)
        // A listed workspace's registry was never read on this device.
        #expect(PasskeySource.choose(
            localCredentialId: nil, requiredRegistries: [[], nil],
            otherCredentialIds: [], workspacesListed: true
        ) == nil)
    }

    @Test func eachKeysPasskeysAreRememberedByTheAccountWhoseKeyItIs() throws {
        let suiteName = "PasskeyCompositionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(KnownPasskeys.credentialIds(owner: "user-a", defaults: defaults) == nil)
        KnownPasskeys.remember(currentKeyState(keyId: nil, credentialIds: []), owner: "user-a", defaults: defaults)
        #expect(KnownPasskeys.credentialIds(owner: "user-a", defaults: defaults) == [])
        KnownPasskeys.remember(currentKeyState(keyId: "k", credentialIds: ["Ag", "AQ"]), owner: "user-a~org_b", defaults: defaults)
        #expect(KnownPasskeys.credentialIds(owner: "user-a~org_b", defaults: defaults) == ["AQ", "Ag"])
        #expect(KnownPasskeys.credentialIds(owner: "user-a", defaults: defaults) == [])
        #expect(KnownPasskeys.credentialIds(owner: "user-b", defaults: defaults) == nil)
        KnownPasskeys.forget(owner: "user-a~org_b", defaults: defaults)
        #expect(KnownPasskeys.credentialIds(owner: "user-a~org_b", defaults: defaults) == nil)
    }

    /// Declining the offer to add a passkey on this device keeps it from
    /// coming back for the same key; a new key is offered again.
    @Test func addingAPasskeyOnThisDeviceIsOfferedOncePerKey() throws {
        let suiteName = "PasskeyCompositionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AddPasskeyOffer.take(keyId: "k1", defaults: defaults, name: "offered"))
        #expect(!AddPasskeyOffer.take(keyId: "k1", defaults: defaults, name: "offered"))
        #expect(AddPasskeyOffer.take(keyId: "k1", defaults: defaults, name: "offered~org_b"))
        #expect(AddPasskeyOffer.take(keyId: "k2", defaults: defaults, name: "offered"))
    }

    @Test func accountGenerationRejectsPasskeyCompletionFromPriorAccount() {
        var fence = AccountOperationFence()
        let passkeyOperation = fence.begin(userId: "user-a", workspace: nil)
        _ = fence.begin(userId: "user-b", workspace: nil)

        #expect(!fence.isCurrent(passkeyOperation, currentUserId: "user-b", currentWorkspace: nil))
    }

    private func bundle(id: String, wrappedByteCount: Int) -> KeyState.Bundle {
        KeyState.Bundle(
            credentialId: id,
            kekIv: String(repeating: "0", count: 24),
            encryptedKeys: String(repeating: "0", count: wrappedByteCount * 2),
            bundleVersion: nil,
            createdAt: nil,
            updatedAt: nil
        )
    }

    private func currentKeyState(
        keyId: String?,
        credentialIds: [String]
    ) -> KeyState {
        KeyState(
            keyId: keyId,
            etag: nil,
            bundles: Dictionary(uniqueKeysWithValues: credentialIds.map { id in
                (id, bundle(id: id, wrappedByteCount: 48))
            }),
            createdVia: nil,
            createdAt: nil,
            hasData: false
        )
    }
}

@MainActor
private final class FailingPasskeyStorage: PasskeyKeyStorage {
    struct Failure: Error {}

    func loadCachedPRFResult() throws -> CachedPRFResult? { throw Failure() }
    func saveCachedPRFResult(_ result: CachedPRFResult) throws { throw Failure() }
    func loadLocalCredentialId() throws -> String? { throw Failure() }
    func saveLocalCredentialId(_ credentialId: String) throws { throw Failure() }
    func clear() throws { throw Failure() }
}

@MainActor
private final class FakePasskeyPresentationAnchorProvider: PasskeyPresentationAnchorProviding {
    let presentationAnchor = UIWindow(frame: .zero)
}
