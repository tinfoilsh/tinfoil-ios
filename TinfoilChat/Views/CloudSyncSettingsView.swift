//
//  CloudSyncSettingsView.swift
//  TinfoilChat
//
//  Settings view for managing cloud sync and encryption
//

import SwiftUI
import AVFoundation
import TinfoilIcons

struct CloudSyncSettingsView: View {
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accent) private var accent
    @ObservedObject var viewModel: ChatViewModel
    let onRequestCloseSettings: () -> Void
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var passkeyManager = PasskeyManager.shared

    private var cloudSyncBinding: Binding<Bool> {
        Binding(
            get: { settings.isCloudSyncEnabled },
            set: { newValue in
                if newValue {
                    if EncryptionService.shared.hasEncryptionKey() {
                        settings.isCloudSyncEnabled = true
                    } else {
                        Task { await enableCloudSync() }
                    }
                } else {
                    settings.isCloudSyncEnabled = false
                    viewModel.activeStorageTab = .local
                }
            }
        )
    }
    
    var localChatsBinding: Binding<Bool>? {
        guard settings.isLocalOnlyModeEnabled || viewModel.canEnableLocalChatsFromHistory else { return nil }
        let workspace = settings.workspace
        return Binding(
            get: { settings.isLocalOnlyModeEnabled },
            set: { enabled in
                guard workspace == settings.workspace, enabled != settings.isLocalOnlyModeEnabled,
                      !enabled || viewModel.canEnableLocalChatsFromHistory else { return }
                settings.isLocalOnlyModeEnabled = enabled
                if !enabled && settings.isCloudSyncEnabled { viewModel.switchStorageTab(to: .cloud) }
            }
        )
    }

    @State private var copiedToClipboard: Bool = false
    @State private var showBackupKeySheet: Bool = false
    @State private var showKeyQRCode: Bool = false
    @State private var isEnablingCloudSync = false
    @State private var cloudSyncSetupErrorTitle = "Couldn't Enable Cloud Sync"
    @State private var cloudSyncSetupError: String?
    @State private var cloudSyncSetupOffersManualSetup = false
    @State private var passkeyInventoryState = PasskeyBundleInventory(
        bundles: [],
        verification: .unverified
    )
    /// The workspace whose key the inventory shown lists.
    @State private var inventoryWorkspace: String?
    @State private var removingPasskeyId: String? = nil
    /// The bundle of another platform's passkey the user asked to remove,
    /// before they are told that passkey is needed.
    @State private var otherPlatformRemoval: String? = nil
    @State private var passkeyBundleError: String? = nil

    @State private var copiedRetiredKey: String?
    @State private var retiredKeyToDelete: RetiredKey?
    @State private var retiredKeyDeletionFailed = false

    private var passkeyBundles: [KeyState.Bundle] {
        passkeyInventoryState.bundles
    }
    
    var body: some View {
        List {
            Section {
                HStack {
                    Toggle("Cloud Sync", isOn: cloudSyncBinding)
                        .tint(accent.controlTrack)
                        .disabled(isEnablingCloudSync)
                    if isEnablingCloudSync {
                        ProgressView()
                    }
                }

                keyLockedRow
                syncStatusRow
            } footer: {
                Text("Encrypt and back up your chats so they sync across devices.")
                    .font(.caption)
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            if settings.isCloudSyncEnabled {
            // Encryption Key Section
            Section {
                    if let key = viewModel.getCurrentEncryptionKey() {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Current Key")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            
                            HStack {
                                Text(maskKey(key))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundColor(.primary)
                                
                                Spacer()
                                
                                Button(action: {
                                    SensitiveClipboard.copy(key)
                                    copiedToClipboard = true
                                    
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                        copiedToClipboard = false
                                    }
                                }) {
                                    Image(tinfoil: copiedToClipboard ? .checkmarkCircle : .copy)
                                        .foregroundColor(copiedToClipboard ? accent.highlight : .primary)
                                }
                                .accessibilityLabel(copiedToClipboard ? "Key copied" : "Copy key")
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity)
                            .background(Color.gray.opacity(0.1))
                            .cornerRadius(8)
                        }
                    }
                    
                    if passkeyManager.passkeyActive {
                        Button(action: {
                            showBackupKeySheet = true
                        }) {
                            Label("Reveal Backup Key", tinfoil: .key)
                                .foregroundColor(.primary)
                        }
                    } else if viewModel.getCurrentEncryptionKey() != nil {
                        Button(action: {
                            showKeyQRCode = true
                        }) {
                            Label("Show as QR Code", tinfoil: .qrCode)
                                .foregroundColor(.primary)
                        }
                    }
            } header: {
                Text("Encryption")
            } footer: {
                    Text(passkeyManager.passkeyActive
                         ? "Your passkey secures cloud sync on this device. Reveal the backup key only if you want a copy."
                         : "This key secures your cloud sync. Keep a copy somewhere safe.")
                        .font(.caption)
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
            } // end if settings.isCloudSyncEnabled

            passkeySection

            retiredKeysSection

            // Local-Only Mode Section
            if let localChatsBinding {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Enable local chats", isOn: localChatsBinding)
                            .tint(accent.controlTrack)
                        Text("Local chats will be permanently erased when you sign out. Treat local chats as temporary.")
                            .font(.caption)
                            .foregroundColor(accent.highlight)
                    }
                } header: {
                    Text("Local Chats")
                } footer: {
                    Text("Turning this off hides the Local tab. You can’t turn local chats back on.")
                        .font(.caption)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Cloud Sync Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: [settings.isCloudSyncEnabled, passkeyManager.passkeyActive]) {
            await refreshPasskeyBundles()
        }
        .alert(cloudSyncSetupErrorTitle, isPresented: Binding(
            get: { cloudSyncSetupError != nil },
            set: {
                if !$0 {
                    cloudSyncSetupErrorTitle = "Couldn't Enable Cloud Sync"
                    cloudSyncSetupError = nil
                    cloudSyncSetupOffersManualSetup = false
                }
            }
        )) {
            if cloudSyncSetupOffersManualSetup {
                Button("Set Up Manually") {
                    cloudSyncSetupOffersManualSetup = false
                    cloudSyncSetupError = nil
                    viewModel.cloudSyncOnboardingMode = .setup
                    viewModel.showCloudSyncOnboarding = true
                    onRequestCloseSettings()
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(cloudSyncSetupError ?? "Please try again.")
        }
        .alert(
            "Delete Old Key?",
            isPresented: Binding(
                get: { retiredKeyToDelete != nil },
                set: { if !$0 { retiredKeyToDelete = nil } }
            ),
            presenting: retiredKeyToDelete
        ) { retired in
            Button("Delete", role: .destructive) { deleteRetiredKey(retired) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This removes the key from this device for good. Without a copy of it, chats from before the reset can't be recovered.")
        }
        .alert("Couldn't Delete Old Key", isPresented: $retiredKeyDeletionFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The key is still on this device. Please try again.")
        }
        .sheet(isPresented: $showBackupKeySheet) {
            BackupEncryptionKeySheet()
        }
        .sheet(isPresented: $showKeyQRCode) {
            if let key = viewModel.getCurrentEncryptionKey() {
                CloudKeyQRCodeSheet(key: key)
            }
        }
    }

    @MainActor
    private func enableCloudSync() async {
        guard !isEnablingCloudSync else { return }
        isEnablingCloudSync = true
        cloudSyncSetupErrorTitle = "Couldn't Enable Cloud Sync"
        cloudSyncSetupError = nil
        cloudSyncSetupOffersManualSetup = false
        defer { isEnablingCloudSync = false }

        await handlePasskeyRecoveryResult(await viewModel.retryPasskeySetup())
    }

    @MainActor
    private func handlePasskeyRecoveryResult(_ result: PasskeyRecoveryResult?) async {
        switch result {
        case .some(.success), .some(.newUserSetupDone):
            guard EncryptionService.shared.hasEncryptionKey() else {
                cloudSyncSetupError = "The encryption key could not be loaded. Please try again."
                return
            }
            // Turning cloud sync on loads the account with the key; with
            // cloud sync already on, the view model loaded the key it set.
            if !settings.isCloudSyncEnabled {
                settings.isCloudSyncEnabled = true
            }
        case .some(.manualSetupRequired):
            viewModel.cloudSyncOnboardingMode = .setup
            viewModel.showCloudSyncOnboarding = true
            onRequestCloseSettings()
        case .some(.manualRecoveryRequired):
            viewModel.cloudSyncOnboardingMode = .recovery
            viewModel.showCloudSyncOnboarding = true
            onRequestCloseSettings()
        case .some(.temporarilyUnavailable):
            cloudSyncSetupError = "Passkey recovery is temporarily unavailable. Check your connection and try again."
        case .some(.setupFailed(let failure)):
            showPasskeySetupFailure(failure, offersManualSetup: true)
        case .some(.recoveryFailed):
            if passkeyManager.showPasskeyRecoveryChoice {
                onRequestCloseSettings()
            } else {
                PasskeyDiagnostics.report("settings: surfaced 'Passkey authentication failed' alert", kind: .settingsAlert)
                cloudSyncSetupError = "Passkey authentication failed. Try again or restore your encryption key manually."
            }
        case nil:
            cloudSyncSetupError = "Passkey recovery could not start. Please try again."
        }
    }
    
    /// The chat service refused this device's key for the account's
    /// stored data: the key is missing or another one sealed the data.
    @ViewBuilder
    private var keyLockedRow: some View {
        if viewModel.account?.keyLocked == true {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    viewModel.getCurrentEncryptionKey() == nil
                        ? "Sync is paused because your encryption key needs to be recovered."
                        : "This device's encryption key doesn't match your cloud data and needs to be recovered.",
                    tinfoil: .exclamationCircle
                )
                    .font(.caption)
                    .foregroundColor(accent.highlight)
                Button("Recover Key") {
                    viewModel.cloudSyncOnboardingMode = .recovery
                    viewModel.showCloudSyncOnboarding = true
                    onRequestCloseSettings()
                }
                .buttonStyle(StatusActionButtonStyle())
            }
        }
    }

    /// A refused key shows in the row above instead, as nothing syncs until
    /// it is recovered.
    @ViewBuilder
    private var syncStatusRow: some View {
        if settings.isCloudSyncEnabled, let account = viewModel.account, account.cloud, account.keyReady {
            CloudSyncStatusRow(status: account.syncStatus, loadFailed: account.profileFailed)
        }
    }

    @ViewBuilder
    private var passkeySection: some View {
        if passkeyManager.passkeyActive
            || !passkeyBundles.isEmpty
            || passkeyBundleError != nil
            || passkeyManager.passkeyAddDeviceAvailable
            || passkeyManager.passkeySetupAvailable
            || passkeyManager.recoverySkipped {
            Section {
                if passkeyManager.passkeyActive {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(tinfoil: .personKey)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                            Text("Sync and backup using Passkeys")
                                .font(.subheadline)
                                .foregroundColor(.primary)
                        }
                        Text("Use Face ID or Touch ID to sync chats across devices")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack(spacing: 4) {
                            Image(tinfoil: .shieldCheck)
                                .font(.caption)
                            Text("Passkey active")
                                .font(.caption)
                                .fontWeight(.medium)
                        }
                        .foregroundColor(accent.highlight)
                        .padding(.top, 2)
                    }
                    .padding(.vertical, 2)
                }

                if !passkeyBundles.isEmpty || passkeyBundleError != nil {
                    passkeyBundleInventory
                }

                if passkeyManager.recoverySkipped {
                    passkeyActionButton(
                        title: "Unlock Cloud Sync",
                        subtitle: "Use your passkey to unlock and resume syncing chats across devices."
                    ) {
                        await handlePasskeyRecoveryResult(await viewModel.reattemptPasskeyRecovery())
                    }
                } else if passkeyManager.passkeyAddDeviceAvailable && EncryptionService.shared.hasEncryptionKey() {
                    passkeyActionButton(
                        title: "Set Up Passkey on This Device",
                        subtitle: "Your other devices use a passkey already. Add one here for one-tap access."
                    ) {
                        showPasskeySetupFailureIfNeeded(await viewModel.createPasskeyBackup())
                    }
                } else if passkeyManager.passkeySetupAvailable && EncryptionService.shared.hasEncryptionKey() {
                    passkeyActionButton(
                        title: "Add Passkey for seamless sync",
                        subtitle: "Use Face ID or Touch ID to sync chats across devices"
                    ) {
                        showPasskeySetupFailureIfNeeded(await viewModel.createPasskeyBackup())
                    }
                } else if passkeyManager.passkeySetupAvailable && !EncryptionService.shared.hasEncryptionKey() {
                    passkeyActionButton(
                        title: "Add Passkey for seamless sync",
                        subtitle: "Create a passkey to sync chats across devices"
                    ) {
                        await handlePasskeyRecoveryResult(await viewModel.retryPasskeySetup())
                    }
                }
            } header: {
                Text("Passkeys")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
    }

    @ViewBuilder
    private var retiredKeysSection: some View {
        let retiredKeys = viewModel.getRetiredKeys()
        if !retiredKeys.isEmpty {
            Section {
                ForEach(retiredKeys) { retired in
                    retiredKeyRow(retired)
                }
            } header: {
                Text("Old Keys")
            } footer: {
                Text("These keys no longer sync. You may only need one to recover chats from before Cloud Sync was reset.")
                    .font(.caption)
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
    }

    private func retiredKeyRow(_ retired: RetiredKey) -> some View {
        let isCopied = copiedRetiredKey == retired.key
        return VStack(alignment: .leading, spacing: 8) {
            Text("Retired \(retired.retiredAt.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption)
                .foregroundColor(.secondary)
            Text(maskKey(retired.key))
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.primary)
                .lineLimit(1)
            HStack(spacing: 12) {
                Button(isCopied ? "Copied" : "Copy") { copyRetiredKey(retired) }
                Button("Delete", role: .destructive) { retiredKeyToDelete = retired }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func copyRetiredKey(_ retired: RetiredKey) {
        SensitiveClipboard.copy(retired.key)
        copiedRetiredKey = retired.key
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.Share.copyFeedbackDurationSeconds) {
            if copiedRetiredKey == retired.key { copiedRetiredKey = nil }
        }
    }

    private func deleteRetiredKey(_ retired: RetiredKey) {
        do {
            try EncryptionService.shared.deleteRetiredKey(retired.key)
        } catch {
            retiredKeyDeletionFailed = true
        }
    }

    private func showPasskeySetupFailureIfNeeded(_ result: PasskeyBackupResult) {
        guard case .failure(let failure) = result else { return }
        showPasskeySetupFailure(failure)
    }

    private func showPasskeySetupFailure(
        _ failure: PasskeyFlowFailure,
        offersManualSetup: Bool = false
    ) {
        let presentation = PasskeySetupFailurePresentation(failure)
        cloudSyncSetupErrorTitle = presentation.title
        cloudSyncSetupError = presentation.message
        cloudSyncSetupOffersManualSetup = offersManualSetup
    }

    private func passkeyActionButton(
        title: String,
        subtitle: String,
        action: @escaping () async -> Void
    ) -> some View {
        Button(action: {
            Task {
                await action()
            }
        }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(tinfoil: .personKey)
                        .font(.subheadline)
                        .foregroundColor(.primary)
                    Text(title)
                        .font(.subheadline)
                        .foregroundColor(.primary)
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 2)
        }
    }

    private var passkeyBundleInventory: some View {
        let localCredentialId = UserDefaults.standard.string(
            forKey: Constants.StorageKeys.Secret.passkeyEnclaveCredentialId
        )
        let sorted = passkeyBundles.sorted { a, b in
            if a.credentialId == localCredentialId { return true }
            if b.credentialId == localCredentialId { return false }
            return (a.createdAt ?? "") > (b.createdAt ?? "")
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Recovery methods (\(sorted.count))")
                .font(.caption)
                .fontWeight(.medium)
                .foregroundColor(.secondary)
                .textCase(.uppercase)
            Text(passkeyInventoryGuidance(bundleCount: sorted.count))
                .font(.caption)
                .foregroundColor(passkeyInventoryState.verification == .match ? .secondary : accent.highlight)
            ForEach(sorted, id: \.credentialId) { bundle in
                passkeyBundleRow(
                    bundle: bundle,
                    isCurrentPlatform: bundle.credentialId == localCredentialId
                )
            }
            if let passkeyBundleError {
                Text(passkeyBundleError)
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        .padding(.vertical, 4)
        .alert(
            "Remove With That Passkey",
            isPresented: Binding(
                get: { otherPlatformRemoval != nil },
                set: { if !$0 { otherPlatformRemoval = nil } }
            ),
            presenting: otherPlatformRemoval
        ) { credentialId in
            Button("Continue") {
                Task { await removeBundle(credentialId) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Only a device with this passkey can remove it. Next, use the passkey on the device that holds it, here or nearby through a QR code.")
        }
    }

    private func passkeyBundleRow(
        bundle: KeyState.Bundle,
        isCurrentPlatform: Bool
    ) -> some View {
        let credLabel = bundle.credentialId.count <= 12
            ? bundle.credentialId
            : "\(bundle.credentialId.prefix(6))…\(bundle.credentialId.suffix(4))"
        let dateLabel: String
        if let created = bundle.createdAt, !created.isEmpty {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let date = formatter.date(from: created)
                ?? ISO8601DateFormatter().date(from: created)
            if let date {
                let display = DateFormatter()
                display.dateStyle = .medium
                dateLabel = display.string(from: date)
            } else {
                dateLabel = "Date unknown"
            }
        } else {
            dateLabel = "Date unknown"
        }
        let isRemoving = removingPasskeyId == bundle.credentialId
        return HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(tinfoil: .personKey)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(isCurrentPlatform ? "This platform" : "Other platform")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                }
                Text("\(credLabel) · \(dateLabel)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: {
                if isCurrentPlatform {
                    Task { await removeBundle(bundle.credentialId) }
                } else {
                    otherPlatformRemoval = bundle.credentialId
                }
            }) {
                Text(isRemoving ? "Removing…" : "Remove")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(
                        isRemoving || passkeyInventoryState.verification != .match ? .secondary : .red
                    )
            }
            .disabled(removingPasskeyId != nil || passkeyInventoryState.verification != .match)
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func refreshPasskeyBundles() async {
        guard settings.isCloudSyncEnabled else {
            passkeyInventoryState = PasskeyBundleInventory(
                bundles: [],
                verification: .unverified
            )
            passkeyBundleError = nil
            return
        }
        let workspace = passkeyManager.workspace
        do {
            passkeyInventoryState = try await passkeyManager.passkeyBundleInventory()
            inventoryWorkspace = workspace
            passkeyBundleError = nil
        } catch {
            guard !Task.isCancelled else { return }
            // Keep the previous inventory: clearing it would make a
            // load failure indistinguishable from "no passkeys
            // registered" for a security-relevant list.
            passkeyInventoryState = passkeyInventoryState.preservingBundlesAsUnverified()
            passkeyBundleError = inventoryErrorMessage(for: error)
        }
    }

    private func removeBundle(_ credentialId: String) async {
        // One removal at a time: the in-flight UI state is single-valued
        // and concurrent deletes would race it and duplicate requests.
        guard removingPasskeyId == nil else { return }
        removingPasskeyId = credentialId
        defer { removingPasskeyId = nil }
        do {
            let result: PasskeyBundleRemovalResult = try await passkeyManager.removePasskeyBundle(
                credentialId: credentialId,
                workspace: inventoryWorkspace
            )
            passkeyInventoryState = result.inventory
            await refreshPasskeyBundles()
        } catch {
            if error as? PasskeyBundleRemovalError == .cancelled { return }
            if let removalError = error as? PasskeyBundleRemovalError,
               removalError == .keyMismatch || removalError == .unverifiable {
                passkeyInventoryState = passkeyInventoryState.preservingBundlesAsUnverified()
            }
            passkeyBundleError = removalErrorMessage(for: error)
        }
    }

    private func passkeyInventoryGuidance(bundleCount: Int) -> String {
        switch passkeyInventoryState.verification {
        case .match where bundleCount == 1:
            return "You can remove this final cloud recovery bundle. Cloud sync remains available on this device, but passkey recovery is unavailable until you add another. This does not delete the passkey stored by the platform."
        case .match:
            return "Remove revokes a platform's cloud recovery bundle and needs that platform's passkey to do so. It does not delete the passkey stored by that platform."
        case .mismatch:
            return "Removal is disabled because this device does not have the current cloud encryption key. Recover the current key first."
        case .unverified:
            return "Removal is disabled until this device and the current cloud encryption key can be verified."
        }
    }

    private func inventoryErrorMessage(for error: Error) -> String {
        switch PasskeyManager.passkeyBundleRemovalError(from: error) {
        case .authentication:
            return "Sign in again to verify registered passkeys."
        default:
            return "Couldn't verify registered passkeys. The previous list may be out of date."
        }
    }

    private func removalErrorMessage(for error: Error) -> String {
        guard let removalError = error as? PasskeyBundleRemovalError else {
            return "Couldn't remove the passkey. Please try again."
        }
        switch removalError {
        case .missing:
            return "This cloud recovery bundle was already removed."
        case .keyMismatch:
            return "The cloud encryption key changed. Recover the current key before removing a passkey."
        case .unverifiable:
            return "This device's encryption key couldn't be verified. Removal is disabled."
        case .authentication:
            return "Sign in again to manage registered passkeys."
        case .server:
            return "Couldn't remove the passkey because the server is unavailable. Please try again."
        case .passkeyNeeded:
            return "Only a device with this passkey can remove it."
        case .cancelled:
            return "The passkey wasn't removed."
        }
    }

    private func maskKey(_ key: String) -> String {
        guard key.count > 12 else { return key }
        let visibleChars = 12 // Show first 12 characters
        let prefix = String(key.prefix(visibleChars))
        let masked = String(repeating: "•", count: key.count - visibleChars)
        return "\(prefix)\(masked)"
    }
}

/// Whether this device reached the chats the cloud stores on its latest
/// try, and when it last did.
private struct CloudSyncStatusRow: View {
    @ObservedObject var status: CloudSyncStatus
    /// The account could not load from the cloud.
    let loadFailed: Bool
    @Environment(\.accent) private var accent

    private var paused: Bool { status.failing || loadFailed }

    var body: some View {
        TimelineView(.periodic(from: .now, by: Constants.CloudSync.statusTickSeconds)) { context in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(tinfoil: symbol)
                    .font(.subheadline)
                    .foregroundColor(symbolColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline(now: context.date))
                        .font(.subheadline)
                    if paused {
                        Text(detail(now: context.date))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var symbol: TinfoilIcon {
        if paused { return .warning }
        return status.lastSyncedAt == nil ? .cloudPlain : .checkmarkCircle
    }

    private var symbolColor: Color {
        if paused { return accent.highlight }
        return status.lastSyncedAt == nil ? .secondary : accent.highlight
    }

    private func headline(now: Date) -> String {
        if paused { return "Sync paused" }
        guard let lastSyncedAt = status.lastSyncedAt else { return "Checking sync…" }
        return "Synced \(Self.timeSince(lastSyncedAt, now: now))"
    }

    private func detail(now: Date) -> String {
        let detail = "Having trouble reaching the cloud. Retrying automatically."
        guard let lastSyncedAt = status.lastSyncedAt else { return detail }
        return "\(detail) Last synced \(Self.timeSince(lastSyncedAt, now: now))."
    }

    private static func timeSince(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= Constants.CloudSync.recentSyncSeconds else { return "just now" }
        let style = RelativeDateTimeFormatter()
        style.unitsStyle = .full
        return style.localizedString(for: date, relativeTo: now)
    }
}

/// Sheet that reveals the current encryption key as a backup. Shown only when
/// the user has an active passkey, since their passkey already wraps the key
/// and they don't need to handle a copy day-to-day.
private struct BackupEncryptionKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent
    @State private var isCopied: Bool = false
    @State private var showFullKey: Bool = false
    @State private var showQRCode: Bool = false

    private var key: String? {
        EncryptionService.shared.getKey()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(accent.highlight.opacity(0.15))
                        .frame(width: 64, height: 64)
                    Image(tinfoil: .key)
                        .font(.system(size: 28))
                        .foregroundColor(accent.highlight)
                }
                .padding(.top, 24)

                Text("Backup Encryption Key")
                    .font(.title2)
                    .fontWeight(.bold)

                Text("Your passkey already secures cloud sync on this device. Save a copy of this key only if you want a paper backup or need to sign in on a device without your passkey.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                if let key {
                    VStack(spacing: 12) {
                        Text(showFullKey ? key : maskedKey(key))
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundColor(.primary)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(UIColor.secondarySystemBackground))
                            .cornerRadius(10)
                            .textSelection(.enabled)
                            .animation(nil, value: showFullKey)
                            .concealedWhileCaptured()

                        HStack(spacing: 12) {
                            Button(action: {
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) {
                                    showFullKey.toggle()
                                }
                            }) {
                                Label(showFullKey ? "Hide" : "Reveal", tinfoil: showFullKey ? .eyeSlash : .eye)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color(UIColor.tertiarySystemBackground))
                                    .cornerRadius(10)
                            }

                            Button(action: { copyKey(key) }) {
                                Label(isCopied ? "Copied" : "Copy",
                                      tinfoil: isCopied ? .checkmark : .copy)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(isCopied ? Color.green.opacity(0.2) : Color(UIColor.tertiarySystemBackground))
                                    .cornerRadius(10)
                            }
                        }
                        .foregroundColor(.primary)

                        Button(action: { showQRCode = true }) {
                            Label("Show as QR Code", tinfoil: .qrCode)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color(UIColor.tertiarySystemBackground))
                                .cornerRadius(10)
                        }
                        .foregroundColor(.primary)
                    }
                    .padding(.horizontal)
                    .sheet(isPresented: $showQRCode) {
                        CloudKeyQRCodeSheet(key: key)
                    }
                } else {
                    Text("No encryption key found on this device.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Spacer()
            }
            .scrollsWhenShort()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func maskedKey(_ key: String) -> String {
        guard key.count > 16 else { return key }
        let prefix = String(key.prefix(8))
        let suffix = String(key.suffix(8))
        return "\(prefix)…\(suffix)"
    }

    private func copyKey(_ key: String) {
        SensitiveClipboard.copy(key)
        isCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            isCopied = false
        }
    }
}

/// What the cloud key's QR code holds: the key as Copy gives it, `key_` and
/// its letters, which every app's scanner takes as if typed.
enum CloudKeyQRCode {
    static func text(for key: String) -> String {
        key
    }
}

/// The current encryption key as a QR code, for another device to scan as
/// it restores the key. Hidden while the screen is recorded or shared.
private struct CloudKeyQRCodeSheet: View {
    let key: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Scan to Restore Your Key")
                    .font(.title2)
                    .fontWeight(.bold)
                    .padding(.top, 24)

                Text("On your other device, choose to restore your encryption key, then scan this code. Anyone who scans it can read your chats, so show it only to your own devices.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                QRCodeImage(
                    value: CloudKeyQRCode.text(for: key),
                    label: "Encryption key QR code",
                    loadingLabel: "Generating encryption key QR code"
                )
                .concealedWhileCaptured()

                Spacer()
            }
            .scrollsWhenShort()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
