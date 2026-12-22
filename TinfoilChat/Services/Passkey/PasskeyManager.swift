//
//  PasskeyManager.swift
//  TinfoilChat
//
//  Manages passkey lifecycle on top of the chat service's
//  key registry (/v1/keys/*). Mirrors the webapp's `usePasskeyBackup`
//  hook but exposes the same surface the iOS views already drive.
//

import ClerkKit
import CryptoKit
import Foundation

// MARK: - PasskeyRecoveryResult

enum PasskeyRecoveryResult {
    case success
    case newUserSetupDone
    case manualSetupRequired
    case manualRecoveryRequired
    case temporarilyUnavailable
    case setupFailed(PasskeyFlowFailure)
    case recoveryFailed
}

enum PasskeyBackupResult: Sendable {
    case success
    case failure(PasskeyFlowFailure)
}

struct PasskeySetupFailurePresentation: Equatable, Sendable {
    let title: String
    let message: String

    static let authenticationFailed = PasskeySetupFailurePresentation(
        title: "Passkey Authentication Failed",
        message: "You can try again or enter your encryption key manually."
    )

    private init(title: String, message: String) {
        self.title = title
        self.message = message
    }

    init(_ failure: PasskeyFlowFailure) {
        switch failure {
        case .prfUnsupported:
            title = "Passkey Provider Not Supported"
            message = "Your passkey provider doesn't support the security features required by Tinfoil. Try another passkey provider and try again."
        case .timedOut:
            title = "Passkey Setup Timed Out"
            message = "The passkey operation timed out. Please try again."
        case .presentationUnavailable:
            title = "Passkey Setup Unavailable"
            message = "Tinfoil couldn't open the passkey prompt. Return to the app and try again."
        case .enclaveUnavailable:
            title = "Cloud Sync Temporarily Unavailable"
            message = "Check your connection and try setting up your passkey again."
        case .userCancelled:
            title = "Passkey Setup Canceled"
            message = "Passkey setup was canceled. Try again when you're ready."
        case .unknownPasskeys:
            title = "Couldn't Check Your Passkeys"
            message = "Tinfoil checks which passkey your workspaces use before setting one up. Check your connection, open each of your workspaces once, and try again."
        case .noPasskeyOnThisDevice:
            title = "No Passkey on This iPhone"
            message = "Tinfoil found no passkey for your account on this iPhone, so it didn't change anything. Your encryption key is safe: the passkeys and backup key that unlocked it before still do."
        case .noPasskeyOnThisDeviceForNewKey:
            title = "No Passkey on This iPhone"
            message = "Tinfoil found no passkey for your account on this iPhone, so it didn't set up cloud sync with one. You can set up cloud sync with an encryption key instead."
        case .passkeySavedElsewhere:
            title = "Passkey Not Used"
            message = "The new passkey was saved on another device, so Tinfoil didn't use it, and it won't be listed for your account. To use a passkey here, save it on this iPhone. Nothing else was changed."
        case .bundleBroken:
            title = "Passkey Backup Doesn't Open"
            message = "The backup of your key saved for this iPhone's passkey doesn't open with it, so Tinfoil left it as it is. Your encryption key is safe: your other passkeys and your backup key still unlock it."
        case .keyChangedElsewhere:
            title = "Your Key Changed"
            message = CloudKeyPreflightValidator.keyChangedElsewhereMessage
        case .noRemoteBundle, .noRemoteKey, .bundleDecryptFailed, .registerFailed, .remoteKeyExists, .keyIdMismatch:
            title = "Couldn't Enable Cloud Sync"
            message = "Passkey setup failed. Please try again."
        }
    }
}

// MARK: - KeyMismatchResolution

/// Outcome of reconciling a loaded local CEK against the enclave's
/// registered key at launch.
enum KeyMismatchResolution {
    case noMismatch
    case resolvedSilently
    case passkeyPromptShown
    case manualRecoveryRequired
    /// The replaced key could not be retired yet, so it stays as it was and
    /// no other key is put in its place.
    case retirementDeferred
}

enum PasskeyBundleInventoryVerification: Equatable {
    case match
    case mismatch
    case unverified
}

struct PasskeyBundleInventory {
    let bundles: [KeyState.Bundle]
    let verification: PasskeyBundleInventoryVerification

    func preservingBundlesAsUnverified() -> PasskeyBundleInventory {
        PasskeyBundleInventory(
            bundles: bundles,
            verification: .unverified
        )
    }
}

enum PasskeyBundleRemovalOutcome: Equatable {
    case removed
    case alreadyMissing
}

struct PasskeyBundleRemovalResult {
    let outcome: PasskeyBundleRemovalOutcome
    let inventory: PasskeyBundleInventory
}

enum PasskeyBundleRemovalError: Error, Equatable {
    case missing
    case keyMismatch
    case unverifiable
    case authentication
    case server
    /// Only a device with the bundle's passkey removes it, and the passkey
    /// that answered does not open it.
    case passkeyNeeded
    /// The user closed the passkey prompt.
    case cancelled
}

enum PasskeyBundleRemovalDecision: Equatable {
    case remove
    case alreadyMissing
    case reject(PasskeyBundleRemovalError)
}

struct PasskeyBundleAvailability: Equatable {
    let active: Bool
    let setupAvailable: Bool
    let addDeviceAvailable: Bool
    let keyMatches: Bool
}

// MARK: - PasskeyManager

@MainActor
final class PasskeyManager: ObservableObject {
    static let shared = PasskeyManager()

    // MARK: - Published State

    @Published var passkeyActive: Bool = false
    @Published var passkeySetupAvailable: Bool = false
    /// True when the user's key has bundle(s) on the enclave but
    /// none of them belong to this device's last-known credential id.
    /// Surfaces a "Set Up Passkey on This Device" prompt so the user
    /// can enroll a second authenticator (e.g. Touch ID after already
    /// having Windows Hello on another device).
    @Published var passkeyAddDeviceAvailable: Bool = false
    @Published var showPasskeyRecoveryChoice: Bool = false
    /// The offer to add a passkey on this device is shown.
    @Published var showAddPasskeyOffer: Bool = false

    // MARK: - Callbacks

    /// Called after successful recovery/fresh-start to resume the sign-in flow.
    var onRecoveryComplete: (() -> Void)?

    /// Called when the periodic key check detects that another
    /// device started fresh and applied a new CEK to the enclave's
    /// key registry. The consumer should retry decryption of failed
    /// chats.
    var onKeyRefreshedFromBackup: (() -> Void)?

    /// Called once the key held here is retired, as a start fresh on
    /// another device replaced it. The consumer clears what this device
    /// cached of the data the key opened.
    var onHeldKeyRetired: (() async -> Void)?

    /// Called when the periodic key check finds that a start fresh on
    /// another device left a key no passkey unlocks, so the user must enter
    /// it. Returns whether the user is asked; while they cannot be, as
    /// another sheet is shown, the next check calls it again.
    var onNewKeyNeeded: (() -> Bool)?

    // MARK: - Private

    private var syncCheckTask: Task<Void, Never>?
    /// How long the periodic key check waits between reads.
    var syncCheckInterval: Duration = .seconds(Constants.Passkey.syncCheckIntervalSeconds)
    /// The registered key the user was last asked to enter by hand, which
    /// the periodic key check does not ask for again.
    private var askedNewKeyId: String?
    private var accountOperationsEnabled = true
    private var accountGeneration = 0
    private let accountOperationTracker = AccountOperationTracker()
    private let passkeyService = PasskeyService.shared

    /// Remote keyId currently surfaced in the recovery-choice sheet,
    /// captured so a "Skip for Now" can record exactly which keyId the
    /// user dismissed.
    private var pendingRecoveryKeyId: String?
    /// The etag of the key the recovery-choice sheet is for, which a start
    /// fresh chosen there replaces, and no key registered since.
    private var pendingRecoveryEtag: String?

    /// True when the user skipped recovery for the current remote key
    /// and has not since regained a usable key. Mirrors the webapp's
    /// persistent recovery-dismissed flag and drives the Settings /
    /// sidebar "unlock cloud sync" affordances.
    @Published private(set) var recoverySkipped: Bool = false

    /// A start fresh on another device replaced the key held here, and this
    /// device does not hold the account's new key yet.
    @Published private(set) var cloudSyncWasReset: Bool = false

    /// The start freshes this device is making, during which the registry
    /// may name a new key that is not held here yet.
    private var startFreshesInProgress = 0

    /// The organization whose workspace's key the passkeys back up, or nil
    /// for the personal workspace's. Each workspace keeps the key id it
    /// last saw and the recovery it skipped; the passkey made on this
    /// device is the user's, in every workspace.
    private(set) var workspace: String?
    /// The organizations whose workspace the user holds a seat in, as the
    /// control plane last listed them, whose keys the user's passkeys wrap
    /// too; nil when they could not be listed.
    var listedWorkspaces: [String]?

    private init() {
        recoverySkipped = dismissedRecoveryKeyId != nil
        cloudSyncWasReset = storedCloudSyncWasReset
    }

    /// The name the bound workspace keeps a passkey record under.
    private func workspaceKey(_ key: String) -> String {
        ChatWorkspaceStore.scoped(key, workspace: workspace)
    }

    /// Remote keyId the user explicitly skipped, persisted so the
    /// recovery sheet stays dismissed across app launches (matching the
    /// webapp). The periodic key check must not re-surface the sheet
    /// for this keyId; a genuinely new keyId (another start_fresh) is
    /// not suppressed.
    private var dismissedRecoveryKeyId: String? {
        UserDefaults.standard.string(
            forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyRecoveryDismissedKeyId)
        )
    }

    private func setDismissedRecoveryKeyId(_ keyId: String?) {
        if let keyId {
            UserDefaults.standard.set(
                keyId,
                forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyRecoveryDismissedKeyId)
            )
        } else {
            UserDefaults.standard.removeObject(
                forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyRecoveryDismissedKeyId)
            )
        }
        recoverySkipped = keyId != nil
    }

    private var storedCloudSyncWasReset: Bool {
        UserDefaults.standard.bool(forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyResetElsewhere))
    }

    private func setCloudSyncWasReset(_ wasReset: Bool) {
        let key = workspaceKey(Constants.StorageKeys.Secret.passkeyResetElsewhere)
        if wasReset {
            UserDefaults.standard.set(true, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        cloudSyncWasReset = wasReset
    }

    /// Backs up the key of another workspace. Its passkey state loads as
    /// its account signs in.
    func bindWorkspace(_ workspace: String?) {
        self.workspace = workspace
        recoverySkipped = dismissedRecoveryKeyId != nil
        cloudSyncWasReset = storedCloudSyncWasReset
    }

    // MARK: - Sign-Out Reset

    func reset() async {
        await stopAccountOperations()
        setDismissedRecoveryKeyId(nil)
        setCloudSyncWasReset(false)
        passkeyService.clearLocalCredential()
        UserDefaults.standard.removeObject(forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyEnclaveKeyId))
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Secret.passkeyEnclaveCredentialId)
        UserDefaults.standard.removeObject(forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyOfferedKeyId))
    }

    /// Stops the passkey work of the workspace being left, a ceremony in
    /// progress included, keeping what this device stored for it.
    func suspendForWorkspaceSwitch() async {
        passkeyService.cancelActiveCeremony()
        await stopAccountOperations()
    }

    private func stopAccountOperations() async {
        accountOperationsEnabled = false
        accountGeneration &+= 1
        await accountOperationTracker.closeAndWait()
        let canceledSyncCheckTask = syncCheckTask
        canceledSyncCheckTask?.cancel()
        syncCheckTask = nil
        await canceledSyncCheckTask?.value

        passkeyActive = false
        passkeySetupAvailable = false
        passkeyAddDeviceAvailable = false
        showPasskeyRecoveryChoice = false
        showAddPasskeyOffer = false
        pendingRecoveryKeyId = nil
        pendingRecoveryEtag = nil
        onRecoveryComplete = nil
        onKeyRefreshedFromBackup = nil
        onHeldKeyRetired = nil
        onNewKeyNeeded = nil
        askedNewKeyId = nil
    }

    /// Forgets the key ids and skipped recovery an organization's workspace
    /// kept, as when the account signs out.
    static func forgetWorkspace(_ workspace: String) {
        UserDefaults.standard.removeObject(forKey: ChatWorkspaceStore.scoped(Constants.StorageKeys.Secret.passkeyEnclaveKeyId, workspace: workspace))
        UserDefaults.standard.removeObject(forKey: ChatWorkspaceStore.scoped(Constants.StorageKeys.Secret.passkeyRecoveryDismissedKeyId, workspace: workspace))
        UserDefaults.standard.removeObject(forKey: ChatWorkspaceStore.scoped(Constants.StorageKeys.Secret.passkeyResetElsewhere, workspace: workspace))
        UserDefaults.standard.removeObject(forKey: ChatWorkspaceStore.scoped(Constants.StorageKeys.Secret.passkeyOfferedKeyId, workspace: workspace))
    }

    func resumeAccountOperations() {
        accountOperationsEnabled = true
        accountOperationTracker.reopen()
    }

    // MARK: - Start Fresh on Another Device

    /// Reads the registry's state, retiring the key held here where a start
    /// fresh on another device replaced it, with what this device cached of
    /// the data that key opened.
    private func registryStateRetiringReplacedKey() async throws -> (state: KeyState, outcome: CloudSyncReset.Outcome) {
        let began = operationContext
        let read = try await CloudSyncReset.check(
            registry: KeyRegistry.shared,
            keys: EncryptionService.shared,
            mayRetire: { began.open && operationContext == began && startFreshesInProgress == 0 }
        )
        guard read.outcome != .none else { return read }
        setCloudSyncWasReset(true)
        guard read.outcome == .retired else { return read }
        PasskeyDiagnostics.step("reset: retired the held key, replaced by keyId=\(PasskeyDiagnostics.keyIdPrefix(read.state.keyId))")
        UserDefaults.standard.removeObject(forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyEnclaveKeyId))
        passkeyActive = false
        passkeySetupAvailable = false
        passkeyAddDeviceAvailable = false
        await onHeldKeyRetired?()
        return read
    }

    /// Runs a start fresh this device makes, which is not taken for another
    /// device's while it runs.
    func whileStartingFresh<T>(_ work: () async throws -> T) async rethrows -> T {
        startFreshesInProgress += 1
        defer { startFreshesInProgress -= 1 }
        return try await work()
    }

    // MARK: - Recovery Flow

    /// Attempt to recover encryption keys via passkey, or auto-generate for new users.
    func attemptPasskeyKeyRecovery() async -> PasskeyRecoveryResult {
        let state: KeyState
        let reset: CloudSyncReset.Outcome
        do {
            (state, reset) = try await registryStateRetiringReplacedKey()
        } catch {
            PasskeyDiagnostics.failure(
                "attemptRecovery: keyCurrent failed",
                detail: PasskeyDiagnostics.describe(error)
            )
            return canMutateAccountKey ? .temporarilyUnavailable : .recoveryFailed
        }
        guard canMutateAccountKey else { return .recoveryFailed }
        guard reset != .retirementFailed else { return .temporarilyUnavailable }

        let candidates = PasskeyRecoveryCandidates(
            bundles: Array(state.bundles.values),
            preferredCredentialId: localCredentialId
        )

        if !candidates.credentialIds.isEmpty {
            guard let recoveryAccount = recoveryAccountSnapshot() else {
                PasskeyDiagnostics.failure("attemptRecovery: no account snapshot (signed out?)")
                return .recoveryFailed
            }
            let result = await PasskeyKeyFlow.recoverFromRegistry(
                state: state,
                prefer: localCredentialId,
                immediatelyAvailable: true
            )
            guard canMutateAccountKey else { return .recoveryFailed }
            switch result {
            case .success:
                if await applyValidatedCurrentRecovery(
                    result,
                    expectedAccount: recoveryAccount
                ) {
                    PasskeyDiagnostics.step("attemptRecovery: silent recovery succeeded")
                    return .success
                }
                PasskeyDiagnostics.failure("attemptRecovery: recovered key failed validation")
            case .failure(let failure, let message):
                PasskeyDiagnostics.failure(
                    "attemptRecovery: silent ceremony failed (\(failure.rawValue))",
                    detail: message
                )
            }
            surfaceRecoveryChoice(for: state)
            return .recoveryFailed
        }

        // No usable v2 bundle. A brand-new user (no enclave key and no
        // remote data) gets the auto-generate flow. A legacy user whose
        // chats predate the key registry reports no key but has_data, so
        // exclude them here and let them fall through to recovery — a
        // fresh key would strand their un-migrated data.
        guard canMutateAccountKey else { return .recoveryFailed }
        if state.keyId == nil, !state.hasData {
            // The registry is read again right before a fresh key is
            // registered: data or a key another device stored meanwhile
            // must not be stranded.
            let current: KeyState
            do {
                current = try await KeyRegistry.shared.current()
            } catch {
                PasskeyDiagnostics.failure(
                    "attemptRecovery: keyCurrent failed before setup",
                    detail: PasskeyDiagnostics.describe(error)
                )
                return canMutateAccountKey ? .temporarilyUnavailable : .recoveryFailed
            }
            guard canMutateAccountKey else { return .recoveryFailed }
            guard current.keyId == nil, !current.hasData else {
                PasskeyDiagnostics.failure("attemptRecovery: the account gained a key or data during setup")
                passkeySetupAvailable = true
                return .manualRecoveryRequired
            }
            let result = await attemptNewUserPasskeySetup(registry: current)
            if case .failure = result {
                // No enclave key exists at all, so a leftover
                // "passkey active" flag from a prior session is stale.
                passkeyActive = false
                passkeySetupAvailable = true
            }
            switch result {
            case .success:
                return .newUserSetupDone
            case .failure(let failure):
                return .setupFailed(failure)
            }
        }

        passkeySetupAvailable = true
        askedNewKeyId = state.keyId
        return .manualRecoveryRequired
    }

    /// Reconcile a loaded local CEK that derives a different key id
    /// than the enclave's registered key. A stale device in that state
    /// can never write or migrate, so route it onto the registered key:
    /// try a silent passkey unlock first, surface the recovery-choice
    /// sheet when the key has bundles but the silent ceremony failed,
    /// and report `manualRecoveryRequired` when the key was adopted
    /// bundleless (e.g. by the migration path on another device) so the
    /// caller can open manual key entry. The replaced local key is kept
    /// in the key history, so the next migration sweep can still rewrap
    /// rows sealed under it. One a start fresh replaced is retired instead,
    /// as no row sealed under it remains.
    func resolveKeyMismatchAtLaunch() async -> KeyMismatchResolution {
        guard let cek = try? EncryptionService.shared.getKeyBytesOrThrow(),
              let localKeyId = try? ContentKeyBundle.deriveKeyIdHex(cek: cek) else {
            return .noMismatch
        }
        guard let (state, reset) = try? await registryStateRetiringReplacedKey(),
              let remoteKeyId = state.keyId,
              remoteKeyId != localKeyId else {
            return .noMismatch
        }
        guard canMutateAccountKey else { return .noMismatch }
        guard reset != .retirementFailed else { return .retirementDeferred }
        PasskeyDiagnostics.step(
            "launchMismatch: local=\(PasskeyDiagnostics.keyIdPrefix(localKeyId)) "
            + "remote=\(PasskeyDiagnostics.keyIdPrefix(remoteKeyId)) bundles=\(state.bundles.count)"
        )

        guard !state.bundles.isEmpty else {
            PasskeyDiagnostics.failure("launchMismatch: remote key has no bundles, manual recovery required")
            askedNewKeyId = remoteKeyId
            return .manualRecoveryRequired
        }

        let result = await PasskeyKeyFlow.unlockFromServer(
            prefer: UserDefaults.standard.string(
                forKey: Constants.StorageKeys.Secret.passkeyEnclaveCredentialId
            ),
            silent: true
        )
        guard canMutateAccountKey else { return .noMismatch }
        if case .success(let recoveredCek, let keyIdHex, _, _) = result {
            do {
                try await applyRecoveredCek(cek: recoveredCek)
            } catch {
                guard canMutateAccountKey else { return .noMismatch }
                surfaceRecoveryChoice(for: state)
                return .passkeyPromptShown
            }
            guard canMutateAccountKey else { return .noMismatch }
            persistEnclaveKeyId(keyIdHex)
            activatePasskey()
            onKeyRefreshedFromBackup?()
            return .resolvedSilently
        }
        surfaceRecoveryChoice(for: state)
        return .passkeyPromptShown
    }

    private func applyValidatedCurrentRecovery(
        _ result: PasskeyFlowResult,
        expectedAccount: RecoveryAccountSnapshot
    ) async -> Bool {
        guard case .success(let cek, let keyIdHex, let credentialId, _) = result else {
            return false
        }
        guard let currentState = try? await KeyRegistry.shared.current(),
              canMutateAccountKey,
              Self.canApplyCurrentRecovery(
                  recoveredKeyId: keyIdHex,
                  credentialId: credentialId,
                  currentState: currentState,
                  expectedAccount: expectedAccount,
                  currentUserId: Clerk.shared.user?.id,
                  currentGeneration: accountGeneration
              ) else {
            PasskeyDiagnostics.failure(
                "applyRecovery: post-unlock validation failed "
                + "(key rotated mid-flight, credential removed, or account changed)"
            )
            return false
        }
        do {
            try await applyRecoveredCek(cek: cek)
        } catch {
            PasskeyDiagnostics.failure(
                "applyRecovery: applying recovered key failed",
                detail: PasskeyDiagnostics.describe(error)
            )
            return false
        }
        guard canMutateAccountKey,
              Self.isExpectedRecoveryAccount(
                  expectedAccount,
                  currentUserId: Clerk.shared.user?.id,
                  currentGeneration: accountGeneration
              ) else {
            PasskeyDiagnostics.failure("applyRecovery: account changed while applying key")
            return false
        }
        persistEnclaveKeyId(keyIdHex)
        activatePasskey()
        return true
    }

    /// Auto-generate a key and create a passkey for a brand new user, or
    /// wrap it under the passkey the user has.
    @discardableResult
    private func attemptNewUserPasskeySetup(
        createdVia: KeyOrigin = .passkey,
        registry state: KeyState? = nil,
        confirmedEtag: String? = nil
    ) async -> PasskeyBackupResult {
        guard let user = userInfo() else { return .failure(.registerFailed) }
        guard let read = await Self.whileCurrent({ operationContext }, { await passkeySource(registry: state) }) else {
            return .failure(.userCancelled)
        }
        guard let source = read else { return .failure(.unknownPasskeys) }

        let result = await PasskeyKeyFlow.registerNewKeyWithPasskey(
            user: user,
            createdVia: createdVia,
            source: source,
            confirmedEtag: confirmedEtag
        )
        guard canMutateAccountKey else { return .failure(.userCancelled) }
        switch result {
        case .success(let cek, let keyIdHex, _, _):
            do {
                try await applyFreshCek(cek: cek, retiringReplaced: createdVia == .startFresh)
                guard canMutateAccountKey else { throw CancellationError() }
                persistEnclaveKeyId(keyIdHex)
                activatePasskey()
                return .success
            } catch {
                #if DEBUG
                print("[PasskeyManager] applyFreshCek failed: \(error)")
                #endif
                return .failure(.registerFailed)
            }
        case .failure(let reason, _):
            #if DEBUG
            print("[PasskeyManager] registerNewKeyWithPasskey failed: \(reason)")
            #endif
            return .failure(reason)
        }
    }

    // MARK: - Recovery Choice Presentation

    /// Surface the recovery-choice sheet for a given remote keyId,
    /// unless the user already skipped recovery for that same keyId.
    /// Records the keyId so a later Skip can suppress re-prompting.
    private func surfaceRecoveryChoice(for state: KeyState) {
        let keyId = state.keyId
        if let keyId, keyId == dismissedRecoveryKeyId {
            PasskeyDiagnostics.warn(
                "recoveryChoice: suppressed, user previously skipped keyId=\(PasskeyDiagnostics.keyIdPrefix(keyId))"
            )
            return
        }
        // A sheet already shown stays for the key it was shown for: a start
        // fresh chosen there replaces only that key, and is refused if
        // another device changed it since, rather than replacing a key the
        // user never saw.
        guard !showPasskeyRecoveryChoice else { return }
        PasskeyDiagnostics.step(
            "recoveryChoice: presenting sheet for keyId=\(PasskeyDiagnostics.keyIdPrefix(keyId))"
        )
        pendingRecoveryKeyId = keyId
        pendingRecoveryEtag = state.etag
        showPasskeyRecoveryChoice = true
    }

    /// Dismiss the recovery-choice sheet and remember which keyId the
    /// user skipped so the periodic key check stops re-presenting it.
    func dismissRecoveryChoice() {
        // Only persist a concrete keyId. Skipping a sheet with no pending
        // keyId must not clear an existing skip, or the periodic check
        // would re-present recovery for a keyId the user already skipped.
        if let keyId = pendingRecoveryKeyId {
            setDismissedRecoveryKeyId(keyId)
        }
        pendingRecoveryKeyId = nil
        showPasskeyRecoveryChoice = false
    }

    func beginManualKeyRecovery() {
        pendingRecoveryKeyId = nil
        showPasskeyRecoveryChoice = false
    }

    func recoveryChoiceDidDismiss() {
        if let keyId = pendingRecoveryKeyId {
            setDismissedRecoveryKeyId(keyId)
        }
        pendingRecoveryKeyId = nil
    }

    /// Clear a persisted recovery skip and re-run the recovery decision
    /// tree. Backs the Settings and sidebar "unlock cloud sync"
    /// affordances so a user who previously skipped can re-open
    /// recovery. Mirrors the webapp's `showPasskeyRecoveryPrompt`.
    /// Returns the recovery result so the caller can route the manual
    /// setup / recovery cases to the onboarding sheet.
    func reenableRecoveryPrompt() async -> PasskeyRecoveryResult {
        pendingRecoveryKeyId = nil
        setDismissedRecoveryKeyId(nil)
        guard EncryptionService.shared.hasEncryptionKey() else {
            return await attemptPasskeyKeyRecovery()
        }
        // A local key is present but it may be stale (rotated away by a
        // `start_fresh` on another device). Re-run the mismatch resolver
        // so a stale device re-enters recovery instead of being treated
        // as already unlocked.
        switch await resolveKeyMismatchAtLaunch() {
        case .manualRecoveryRequired:
            return .manualRecoveryRequired
        case .retirementDeferred:
            return .temporarilyUnavailable
        case .noMismatch:
            await checkPasskeyStateForExistingKey()
            return .success
        case .resolvedSilently:
            return .success
        case .passkeyPromptShown:
            return .recoveryFailed
        }
    }

    // MARK: - Recovery Choice Actions

    func retryPasskeyRecovery() async -> Bool {
        let state: KeyState
        let reset: CloudSyncReset.Outcome
        do {
            (state, reset) = try await registryStateRetiringReplacedKey()
        } catch {
            PasskeyDiagnostics.failure(
                "retryRecovery: keyCurrent failed",
                detail: PasskeyDiagnostics.describe(error)
            )
            return false
        }
        guard canMutateAccountKey, reset != .retirementFailed else { return false }
        let candidates = PasskeyRecoveryCandidates(
            bundles: Array(state.bundles.values),
            preferredCredentialId: localCredentialId
        )
        guard !candidates.credentialIds.isEmpty,
              let recoveryAccount = recoveryAccountSnapshot() else {
            PasskeyDiagnostics.failure(
                "retryRecovery: no candidates (bundles=\(state.bundles.count)) or no account"
            )
            return false
        }
        let result = await PasskeyKeyFlow.recoverFromRegistry(
            state: state,
            prefer: localCredentialId,
            immediatelyAvailable: false
        )
        guard canMutateAccountKey else { return false }
        switch result {
        case .success:
            guard await applyValidatedCurrentRecovery(
                result,
                expectedAccount: recoveryAccount
            ) else {
                PasskeyDiagnostics.report("retryRecovery: recovered key failed validation", kind: .recoveredKeyInvalid)
                return false
            }
            PasskeyDiagnostics.step("retryRecovery: interactive recovery succeeded")
            return Self.finishRecoveryRetry(
                appliedResult: .success,
                isCurrentAccount: canMutateAccountKey,
                dismiss: { self.showPasskeyRecoveryChoice = false },
                resume: { Self.takeRecoveryCompletion(&self.onRecoveryComplete)?() }
            )
        case .failure(let failure, let message):
            // A prompt the user cancelled, or left until it timed out, is a
            // normal outcome, not an error worth a Sentry event; keep it as
            // a breadcrumb only.
            switch failure {
            case .userCancelled:
                PasskeyDiagnostics.step("retryRecovery: interactive ceremony cancelled by user")
            case .timedOut:
                PasskeyDiagnostics.step("retryRecovery: interactive ceremony timed out")
            default:
                PasskeyDiagnostics.report(
                    "retryRecovery: interactive ceremony failed (\(failure.rawValue)): \(message ?? "-")",
                    kind: .ceremony(failure)
                )
            }
            return false
        }
    }

    /// Replaces the key the recovery-choice sheet is for with a new one,
    /// as the user confirmed there. A key another device registered since
    /// is not replaced: the sheet is then for that key.
    func startFreshWithNewKey() async -> PasskeyBackupResult {
        let result = await whileStartingFresh {
            await attemptNewUserPasskeySetup(createdVia: .startFresh, confirmedEtag: pendingRecoveryEtag)
        }
        switch result {
        case .success:
            showPasskeyRecoveryChoice = false
            Self.takeRecoveryCompletion(&onRecoveryComplete)?()
        case .failure(.keyChangedElsewhere):
            if let (state, _) = try? await registryStateRetiringReplacedKey(), canMutateAccountKey {
                pendingRecoveryKeyId = state.keyId
                pendingRecoveryEtag = state.etag
            }
        case .failure:
            break
        }
        return result
    }

    // MARK: - Setup & Backup

    /// Retry passkey setup. When an encryption key already exists,
    /// adds a new passkey bundle for the current CEK. When no key
    /// exists, runs the new-user flow that generates a key and
    /// registers it server-side in one step.
    func retryPasskeySetup() async -> PasskeyRecoveryResult {
        if EncryptionService.shared.hasEncryptionKey() {
            guard await ensureCurrentPrimaryKeyAuthorized() else {
                PasskeyDiagnostics.failure("retrySetup: local key not approved for cloud writes")
                passkeySetupAvailable = true
                return .manualRecoveryRequired
            }
            switch await createPasskeyBackup() {
            case .success:
                return .success
            case .failure(.enclaveUnavailable):
                PasskeyDiagnostics.failure("retrySetup: enclave unavailable")
                return .temporarilyUnavailable
            case .failure(let failure):
                PasskeyDiagnostics.failure("retrySetup: backup failed (\(failure.rawValue))")
                return .setupFailed(failure)
            }
        }
        PasskeyDiagnostics.step("retrySetup: no local key, falling through to recovery")
        // An explicit user request to enable sync overrides a stale
        // "Skip for Now": if the silent ceremony fails, the recovery
        // choice sheet must be allowed to appear so the user can run
        // an interactive unlock instead of dead-ending on a generic
        // failure alert.
        pendingRecoveryKeyId = nil
        setDismissedRecoveryKeyId(nil)
        return await attemptPasskeyKeyRecovery()
    }

    /// Check passkey state for users who already have keys loaded.
    func checkPasskeyStateForExistingKey(preserveStateOnFailure: Bool = false) async {
        do {
            let state = try await KeyRegistry.shared.current()
            guard canMutateAccountKey else { return }
            applyPasskeyAvailability(
                state: state,
                localKeyId: localKeyIdHex()
            )
        } catch {
            guard canMutateAccountKey else { return }
            guard !preserveStateOnFailure else { return }
            passkeyActive = false
            passkeySetupAvailable = false
            passkeyAddDeviceAvailable = false
        }
    }

    /// Re-evaluate per-device bundle state without prompting any
    /// passkey UI. Safe to call any time the enclave's bundle map
    /// may have changed (e.g. legacy-blob migration completed,
    /// another device just added a bundle).
    func refreshBundleState() async {
        guard accountOperationsEnabled else { return }
        guard EncryptionService.shared.hasEncryptionKey() else { return }
        await checkPasskeyStateForExistingKey()
    }

    /// Fetch one enclave snapshot and verify it against the local CEK.
    /// Used by Settings so stale inventory can remain visible without
    /// being actionable when the current state cannot be verified.
    func passkeyBundleInventory() async throws -> PasskeyBundleInventory {
        let state: KeyState = try await KeyRegistry.shared.current()
        let localKeyId: String? = localKeyIdHex()
        return Self.passkeyBundleInventory(
            state: state,
            localKeyId: localKeyId
        )
    }

    /// Remove a passkey bundle from the enclave's current key, then
    /// re-evaluate the local passkey state. The bundle is removed only from
    /// the key of the workspace whose inventory listed it: the same passkey
    /// may wrap every workspace's key.
    func removePasskeyBundle(credentialId: String, workspace expected: String?) async throws -> PasskeyBundleRemovalResult {
        guard accountOperationsEnabled, workspace == expected else { throw CancellationError() }
        let operationTask: Task<PasskeyBundleRemovalResult, Error> = Task {
            try Task.checkCancellation()
            let currentState: KeyState
            do {
                currentState = try await KeyRegistry.shared.current()
            } catch {
                if error is CancellationError { throw error }
                throw Self.passkeyBundleRemovalError(from: error)
            }
            try Task.checkCancellation()
            guard accountOperationsEnabled, workspace == expected else { throw CancellationError() }

            guard currentState.bundles.values.contains(where: { $0.credentialId == credentialId }) else {
                let localKeyId: String? = localKeyIdHex()
                applyPasskeyAvailability(
                    state: currentState,
                    localKeyId: localKeyId
                )
                let result = PasskeyBundleRemovalResult(
                    outcome: .alreadyMissing,
                    inventory: Self.passkeyBundleInventory(
                        state: currentState,
                        localKeyId: localKeyId
                    )
                )
                await checkPasskeyStateForExistingKey(preserveStateOnFailure: true)
                return result
            }

            let cek: Data
            let keyIdHex: String
            do {
                cek = try EncryptionService.shared.getKeyBytesOrThrow()
                keyIdHex = try ContentKeyBundle.deriveKeyIdHex(cek: cek)
            } catch {
                throw PasskeyBundleRemovalError.unverifiable
            }

            switch Self.passkeyBundleRemovalDecision(
                credentialId: credentialId,
                state: currentState,
                localKeyId: keyIdHex
            ) {
            case .remove:
                break
            case .alreadyMissing:
                applyPasskeyAvailability(
                    state: currentState,
                    localKeyId: keyIdHex
                )
                let result = PasskeyBundleRemovalResult(
                    outcome: .alreadyMissing,
                    inventory: Self.passkeyBundleInventory(
                        state: currentState,
                        localKeyId: keyIdHex
                    )
                )
                await checkPasskeyStateForExistingKey(preserveStateOnFailure: true)
                return result
            case .reject(let error):
                throw error
            }

            let outcome: PasskeyBundleRemovalOutcome
            guard let bundle = currentState.bundles.values.first(where: { $0.credentialId == credentialId }) else {
                throw PasskeyBundleRemovalError.missing
            }
            do {
                try await PasskeyKeyFlow.removeBundleFromCurrentKey(
                    cek: cek,
                    keyIdHex: keyIdHex,
                    bundle: bundle
                )
                outcome = .removed
            } catch {
                if error is CancellationError { throw error }
                let removalError = Self.passkeyBundleRemovalError(from: error)
                guard removalError == .missing else { throw removalError }
                outcome = .alreadyMissing
            }
            try Task.checkCancellation()
            guard accountOperationsEnabled, workspace == expected else { throw CancellationError() }
            let updatedState = Self.removingPasskeyBundle(
                credentialId: credentialId,
                from: currentState
            )
            applyPasskeyAvailability(
                state: updatedState,
                localKeyId: keyIdHex
            )
            let result = PasskeyBundleRemovalResult(
                outcome: outcome,
                inventory: Self.passkeyBundleInventory(
                    state: updatedState,
                    localKeyId: keyIdHex
                )
            )
            return result
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            operationTask.cancel()
            throw CancellationError()
        }
        defer { accountOperationTracker.end(operationToken) }

        return try await operationTask.value
    }

    /// Create a passkey bundle for the user's existing CEK. Used by
    /// "Add this device to passkey backup" in Settings.
    func createPasskeyBackup() async -> PasskeyBackupResult {
        guard canMutateAccountKey else { return .failure(.userCancelled) }
        guard let user = userInfo() else { return .failure(.registerFailed) }
        guard await ensureCurrentPrimaryKeyAuthorized() else { return .failure(.registerFailed) }
        guard canMutateAccountKey else { return .failure(.userCancelled) }
        let cek: Data
        do {
            cek = try EncryptionService.shared.getKeyBytesOrThrow()
        } catch {
            return .failure(.registerFailed)
        }
        let keyIdHex: String
        do {
            keyIdHex = try ContentKeyBundle.deriveKeyIdHex(cek: cek)
        } catch {
            return .failure(.registerFailed)
        }

        // Determine whether to register-key or add-bundle by probing
        // the enclave first. A 404 / nil key_id means "first time
        // ever", in which case we register the existing local CEK
        // with an initial bundle — never generate a fresh CEK here,
        // or we'd silently strand every local chat sealed under the
        // existing key.
        do {
            let state = try await KeyRegistry.shared.current()
            guard canMutateAccountKey else { return .failure(.userCancelled) }
            guard let read = await Self.whileCurrent({ operationContext }, { await passkeySource(registry: state) }) else {
                return .failure(.userCancelled)
            }
            guard let source = read else { return .failure(.unknownPasskeys) }
            if state.keyId == nil {
                let result = await PasskeyKeyFlow.registerExistingKeyWithPasskey(
                    existingCek: cek,
                    user: user,
                    createdVia: .recovery,
                    source: source
                )
                guard canMutateAccountKey else { return .failure(.userCancelled) }
                switch result {
                case .success:
                    persistEnclaveKeyId(keyIdHex)
                    activatePasskey()
                    return .success
                case .failure(let failure, _):
                    return .failure(failure)
                }
            }

            // Existing key — enroll a new passkey for it.
            let result = await PasskeyKeyFlow.addBundleForCurrentKey(
                cek: cek,
                keyIdHex: keyIdHex,
                user: user,
                source: source,
                registered: state
            )
            guard canMutateAccountKey else { return .failure(.userCancelled) }
            switch result {
            case .success:
                persistEnclaveKeyId(keyIdHex)
                activatePasskey()
                return .success
            case .failure(let failure, _):
                return .failure(failure)
            }
        } catch let error as HarnessError {
            // Leave state unchanged while preserving the service failure category.
            return .failure(PasskeyKeyFlow.failureFromRegistryError(error))
        } catch {
            return .failure(.enclaveUnavailable)
        }
    }

    /// Offers, once per key, to add a passkey on this device where it holds
    /// the account's key but none of its passkeys wraps it while another
    /// device's does, as after unlocking with another device's passkey or the
    /// backup key. Adding one runs as Settings' does, reusing a passkey on
    /// this device before making one.
    func offerPasskeyOnThisDeviceIfNeeded() async {
        guard await Self.whileCurrent({ operationContext }, { await refreshBundleState() }) != nil,
              passkeyAddDeviceAvailable, let keyId = localKeyIdHex(),
              AddPasskeyOffer.take(keyId: keyId, defaults: .standard, name: workspaceKey(Constants.StorageKeys.Secret.passkeyOfferedKeyId))
        else { return }
        showAddPasskeyOffer = true
    }

    /// `key`, made for a start fresh, wrapped under a passkey on this device:
    /// one of the user's as this device answers for it, or one made for it
    /// where every registry was read, excluding every one known. Nil where
    /// there is none.
    func bundleUnderThisDevicesPasskey(forKey key: String) async -> KeyBundleInput? {
        guard let user = userInfo(),
              let cek = try? EncryptionService.shared.getAlternativeKeyBytes(key),
              let read = await Self.whileCurrent({ operationContext }, { await passkeySource(registry: nil) }),
              let source = read
        else { return nil }
        // A bundle made for an account or workspace left meanwhile is not used.
        let bundle = await Self.whileCurrent({ operationContext }) {
            await PasskeyKeyFlow.bundleUnderLocalPasskey(cek: cek, user: user, source: source)
        }
        return bundle ?? nil
    }

    // MARK: - Private Helpers

    private func activatePasskey() {
        SettingsManager.shared.isCloudSyncEnabled = true
        passkeyActive = true
        passkeyAddDeviceAvailable = false
        passkeySetupAvailable = false
        startSyncCheck()
    }

    static func passkeyBundleInventory(
        state: KeyState,
        localKeyId: String?
    ) -> PasskeyBundleInventory {
        let verification: PasskeyBundleInventoryVerification = {
            if let localKeyId, let remoteKeyId = state.keyId {
                return localKeyId == remoteKeyId ? .match : .mismatch
            }
            return .unverified
        }()
        return PasskeyBundleInventory(
            bundles: Array(state.bundles.values),
            verification: verification
        )
    }

    static func passkeyBundleRemovalDecision(
        credentialId: String,
        state: KeyState,
        localKeyId: String?
    ) -> PasskeyBundleRemovalDecision {
        guard state.bundles.values.contains(where: { $0.credentialId == credentialId }) else {
            return .alreadyMissing
        }
        guard let localKeyId, let remoteKeyId = state.keyId else {
            return .reject(.unverifiable)
        }
        guard localKeyId == remoteKeyId else {
            return .reject(.keyMismatch)
        }
        return .remove
    }

    static func passkeyBundleAvailability(
        state: KeyState,
        localKeyId: String?,
        localCredentialId: String? = nil
    ) -> PasskeyBundleAvailability {
        guard let remoteKeyId = state.keyId else {
            return PasskeyBundleAvailability(
                active: false,
                setupAvailable: true,
                addDeviceAvailable: false,
                keyMatches: false
            )
        }
        guard let localKeyId, localKeyId == remoteKeyId else {
            return PasskeyBundleAvailability(
                active: false,
                setupAvailable: false,
                addDeviceAvailable: false,
                keyMatches: false
            )
        }
        guard !state.bundles.isEmpty else {
            return PasskeyBundleAvailability(
                active: false,
                setupAvailable: true,
                addDeviceAvailable: false,
                keyMatches: true
            )
        }
        let hasLocalBundle = localCredentialId.map { credentialId in
            state.bundles.values.contains { $0.credentialId == credentialId }
        } ?? false
        return PasskeyBundleAvailability(
            active: hasLocalBundle,
            setupAvailable: false,
            addDeviceAvailable: !hasLocalBundle,
            keyMatches: true
        )
    }

    static func removingPasskeyBundle(
        credentialId: String,
        from state: KeyState
    ) -> KeyState {
        KeyState(
            keyId: state.keyId,
            etag: state.etag,
            bundles: state.bundles.filter { $0.value.credentialId != credentialId },
            createdVia: state.createdVia,
            createdAt: state.createdAt,
            hasData: state.hasData
        )
    }

    static func passkeyBundleRemovalError(from error: Error) -> PasskeyBundleRemovalError {
        if let removalError = error as? PasskeyBundleRemovalError { return removalError }
        if case PasskeyError.userCancelled = error { return .cancelled }
        // Any other passkey failure is this device's, not the server's.
        if error is PasskeyError { return .passkeyNeeded }
        guard let registryError = error as? HarnessError else { return .server }
        if registryError.code == HarnessErrorCode.bundleProofFailed {
            return .passkeyNeeded
        }
        if registryError.code == HarnessErrorCode.bundleNotFound {
            return .missing
        }
        if registryError.code == HarnessErrorCode.unauthenticated || registryError.action == .reauthenticate {
            return .authentication
        }
        if registryError.isKeyMismatch {
            return .keyMismatch
        }
        if registryError.status == Constants.Harness.Keys.notFoundStatus {
            return .missing
        }
        return .server
    }

    private func localKeyIdHex() -> String? {
        guard let cek = try? EncryptionService.shared.getKeyBytesOrThrow() else { return nil }
        return try? ContentKeyBundle.deriveKeyIdHex(cek: cek)
    }

    private var localCredentialId: String? {
        UserDefaults.standard.string(
            forKey: Constants.StorageKeys.Secret.passkeyEnclaveCredentialId
        )
    }

    /// The passkey a new bundle of the bound workspace's key is wrapped
    /// under, given the registry state read for it, or nil when none may be
    /// made and none is known. The personal registry and each active
    /// workspace's are read now; one that cannot be read keeps any passkey
    /// from being made.
    private func passkeySource(registry state: KeyState?) async -> PasskeySource? {
        guard let userId = Clerk.shared.user?.id else { return nil }
        let listed = listedWorkspaces
        let unlisted = ChatWorkspaceStore.opened(userId: userId).filter { !(listed ?? []).contains($0) }
        let remembered = unlisted.flatMap { KnownPasskeys.credentialIds(owner: ChatWorkspaceStore.scoped(userId, workspace: $0)) ?? [] }
        let boundWorkspace = workspace
        let others = try? WorkspaceKeyRegistries(userId: userId)
        return await PasskeySource.reading(
            localCredentialId: localCredentialId,
            activeWorkspaces: listed,
            bound: state.map { (boundWorkspace, $0) },
            rememberedCredentialIds: remembered,
            read: { readWorkspace in
                if readWorkspace == boundWorkspace { return try? await KeyRegistry.shared.pinnedToBoundAccount().current() }
                return try? await others?.current(workspace: readWorkspace)
            }
        )
    }

    private func applyPasskeyAvailability(
        state: KeyState,
        localKeyId: String?
    ) {
        let availability = Self.passkeyBundleAvailability(
            state: state,
            localKeyId: localKeyId,
            localCredentialId: localCredentialId
        )
        passkeyActive = availability.active
        passkeySetupAvailable = availability.setupAvailable
        passkeyAddDeviceAvailable = availability.addDeviceAvailable

        if state.keyId != nil, localKeyId != nil || !state.bundles.isEmpty {
            startSyncCheck()
        } else {
            syncCheckTask?.cancel()
            syncCheckTask = nil
        }
        guard availability.keyMatches, let remoteKeyId = state.keyId else { return }
        // The device is genuinely on the current key, so the user is no
        // longer in a locked/skipped state. Persist a baseline for the
        // periodic rotation check and clear any prior recovery skip.
        setDismissedRecoveryKeyId(nil)
        setCloudSyncWasReset(false)
        UserDefaults.standard.set(
            remoteKeyId,
            forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyEnclaveKeyId)
        )
    }

    static func finishRecoveryRetry(
        appliedResult: PasskeyRecoveryResult,
        isCurrentAccount: Bool,
        dismiss: () -> Void,
        resume: (() -> Void)?
    ) -> Bool {
        guard case .success = appliedResult, isCurrentAccount else { return false }
        dismiss()
        resume?()
        return true
    }

    struct RecoveryAccountSnapshot {
        let userId: String
        let generation: Int
    }

    static func canApplyCurrentRecovery(
        recoveredKeyId: String,
        credentialId: String,
        currentState: KeyState,
        expectedAccount: RecoveryAccountSnapshot,
        currentUserId: String?,
        currentGeneration: Int
    ) -> Bool {
        recoveredKeyId == currentState.keyId
            && currentState.bundles.values.contains { $0.credentialId == credentialId }
            && expectedAccount.userId == currentUserId
            && expectedAccount.generation == currentGeneration
    }

    /// The account an operation on its key runs for: who is signed in, the
    /// workspace open, how often the account's operations stopped, as each
    /// sign-out and workspace switch stops them, and whether they are open.
    struct AccountOperationContext: Equatable {
        let userId: String?
        let workspace: String?
        let generation: Int
        let open: Bool
    }

    /// What `work` gives, where `context` reads the same after it as before,
    /// with account operations open; nil where they were closed, or where
    /// another account, another workspace or a stop of the account's
    /// operations came while it ran, so nothing begun for the account left
    /// goes on.
    static func whileCurrent<T>(_ context: () -> AccountOperationContext, _ work: () async -> T) async -> T? {
        let began = context()
        guard began.open else { return nil }
        let result = await work()
        guard context() == began else { return nil }
        return result
    }

    private var operationContext: AccountOperationContext {
        AccountOperationContext(userId: Clerk.shared.user?.id, workspace: workspace, generation: accountGeneration, open: canMutateAccountKey)
    }

    private func recoveryAccountSnapshot() -> RecoveryAccountSnapshot? {
        guard let userId = Clerk.shared.user?.id else { return nil }
        return RecoveryAccountSnapshot(userId: userId, generation: accountGeneration)
    }

    static func isExpectedRecoveryAccount(
        _ expectedAccount: RecoveryAccountSnapshot,
        currentUserId: String?,
        currentGeneration: Int
    ) -> Bool {
        expectedAccount.userId == currentUserId
            && expectedAccount.generation == currentGeneration
    }

    static func takeRecoveryCompletion(_ completion: inout (() -> Void)?) -> (() -> Void)? {
        let callback = completion
        completion = nil
        return callback
    }

    private var canMutateAccountKey: Bool {
        accountOperationsEnabled && !Task.isCancelled
    }

    private func applyRecoveredCek(cek: Data) async throws {
        guard canMutateAccountKey else { throw CancellationError() }
        let bytes = try await snapshotCurrentKeys()
        guard canMutateAccountKey else { throw CancellationError() }
        do {
            try await EncryptionService.shared.setKeyBytes(cek)
            guard canMutateAccountKey else {
                throw CancellationError()
            }
        } catch {
            try EncryptionService.shared.replaceKeyBundle(
                primary: bytes.primary,
                alternatives: bytes.alternatives
            )
            throw error
        }

        guard canMutateAccountKey else { throw CancellationError() }
        try await CloudKeyAuthorizationStore.shared.validateCurrentPrimaryKey(rollingBackTo: bytes)
        guard canMutateAccountKey else {
            try EncryptionService.shared.replaceKeyBundle(
                primary: bytes.primary,
                alternatives: bytes.alternatives
            )
            throw CancellationError()
        }
    }

    /// Puts a key the registry just registered in place. A start-fresh
    /// retires the keys it replaces, as the registry deleted their rows.
    private func applyFreshCek(cek: Data, retiringReplaced: Bool) async throws {
        guard canMutateAccountKey else { throw CancellationError() }
        let bytes = try await snapshotCurrentKeys()
        guard canMutateAccountKey else { throw CancellationError() }
        do {
            try await EncryptionService.shared.setKeyBytes(cek, retiringReplaced: retiringReplaced)
            guard canMutateAccountKey else {
                throw CancellationError()
            }
        } catch {
            try EncryptionService.shared.replaceKeyBundle(
                primary: bytes.primary,
                alternatives: bytes.alternatives
            )
            throw error
        }
    }

    private func snapshotCurrentKeys() async throws -> CloudKeySnapshot {
        return try EncryptionService.shared.getAllKeys()
    }

    private func ensureCurrentPrimaryKeyAuthorized() async -> Bool {
        await CloudKeyPreflightValidator.shared.validateCurrentPrimaryKey().canWrite
    }

    private func userInfo() -> PasskeyUserInfo? {
        guard let user = Clerk.shared.user else { return nil }
        let email = user.emailAddresses.first?.emailAddress ?? ""
        let displayName = [user.firstName, user.lastName]
            .compactMap { $0 }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return PasskeyUserInfo(
            userId: user.id,
            userEmail: email,
            displayName: displayName.isEmpty ? email : displayName
        )
    }

    /// The registry's key_id is derived from the local CEK by HKDF —
    /// it's safe to cache locally and lets the periodic key check
    /// detect a remote `start_fresh` rotation. The credential id is
    /// persisted separately by `PasskeyService` after a successful
    /// WebAuthn ceremony, gated on `.platform` attachment.
    private func persistEnclaveKeyId(_ keyIdHex: String) {
        UserDefaults.standard.set(keyIdHex, forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyEnclaveKeyId))
        // A successful unlock clears any prior skip so a future genuine
        // mismatch can prompt again.
        pendingRecoveryKeyId = nil
        setDismissedRecoveryKeyId(nil)
        setCloudSyncWasReset(false)
    }

    /// The registered key was set for `workspace` without a passkey, by hand
    /// or made here: this device holds the account's key as of now, without
    /// waiting for the registry to be read again.
    func registeredKeySet(workspace expected: String?) {
        guard workspace == expected, let keyId = localKeyIdHex() else { return }
        persistEnclaveKeyId(keyId)
    }

    private func cachedKeyIdHex() -> String? {
        UserDefaults.standard.string(forKey: workspaceKey(Constants.StorageKeys.Secret.passkeyEnclaveKeyId))
    }

    // MARK: - Periodic Key Check

    /// Periodically calls `/v1/keys/current` and detects when another
    /// device wiped + re-registered the user's key. When the keyId
    /// changes, the local CEK is invalidated and a fresh recovery
    /// flow is required.
    func startSyncCheck() {
        guard accountOperationsEnabled else { return }
        syncCheckTask?.cancel()
        syncCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.syncCheckInterval ?? .zero)
                guard !Task.isCancelled, let self else { break }
                await self.refreshKeyFromEnclave()
            }
        }
    }

    private func refreshKeyFromEnclave() async {
        guard canMutateAccountKey else { return }
        do {
            let (state, reset) = try await registryStateRetiringReplacedKey()
            guard canMutateAccountKey, startFreshesInProgress == 0, reset != .retirementFailed else { return }
            guard let remoteKeyId = state.keyId else { return }
            let storedKeyId = cachedKeyIdHex()
            if let storedKeyId, storedKeyId == remoteKeyId {
                return
            }
            // The user entered the registered key since it was last read.
            if localKeyIdHex() == remoteKeyId {
                applyPasskeyAvailability(state: state, localKeyId: remoteKeyId)
                return
            }
            // No passkey unlocks the new key, so only the user can enter it.
            if cloudSyncWasReset, state.bundles.isEmpty {
                askForNewKey(remoteKeyId)
                return
            }

            // The keyId on the server changed — that only happens via
            // a `start_fresh` wipe. The local CEK is now stale; the
            // user must re-authenticate a passkey to unwrap the new
            // CEK. Surface this as a recovery prompt.
            if let credentialId = UserDefaults.standard.string(
                forKey: Constants.StorageKeys.Secret.passkeyEnclaveCredentialId
            ),
               !state.bundles.values.contains(where: { $0.credentialId == credentialId }) {
                // Our credential is gone too — the only path forward
                // is a fresh recovery from another device.
                surfaceRecoveryChoice(for: state)
                return
            }

            // Silent ceremony only: this runs from the background sync
            // loop, which must never pop interactive system passkey UI.
            let result = await PasskeyKeyFlow.unlockFromServer(
                prefer: UserDefaults.standard.string(forKey: Constants.StorageKeys.Secret.passkeyEnclaveCredentialId),
                silent: true
            )
            guard canMutateAccountKey else { return }
            switch result {
            case .success(let cek, let keyIdHex, _, _):
                do {
                    try await applyRecoveredCek(cek: cek)
                    guard canMutateAccountKey else { return }
                    persistEnclaveKeyId(keyIdHex)
                    onKeyRefreshedFromBackup?()
                } catch {
                    guard canMutateAccountKey else { return }
                    surfaceRecoveryChoice(for: state)
                }
            case .failure(.enclaveUnavailable, _):
                // Transient enclave/network failure — the keyId is
                // still mismatched, so the next tick retries the
                // refresh instead of jumping straight to the
                // recovery / start-fresh prompt.
                break
            case .failure:
                surfaceRecoveryChoice(for: state)
            }
        } catch {
            // Non-fatal — try again on the next tick.
        }
    }

    private func askForNewKey(_ keyId: String) {
        guard keyId != askedNewKeyId, keyId != dismissedRecoveryKeyId, onNewKeyNeeded?() == true else { return }
        askedNewKeyId = keyId
    }
}

/// The offer to add a passkey on this device, made once per key.
enum AddPasskeyOffer {
    /// Whether to offer one for the key `keyId`, recording that it was
    /// offered under `name`: an offer declined is not made again for the
    /// same key, which Settings still offers to add a passkey for.
    static func take(keyId: String, defaults: UserDefaults, name: String) -> Bool {
        guard defaults.string(forKey: name) != keyId else { return false }
        defaults.set(keyId, forKey: name)
        return true
    }
}
