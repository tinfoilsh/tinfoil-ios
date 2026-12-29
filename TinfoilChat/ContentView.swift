//
//  ContentView.swift
//  TinfoilChat
//
//  Created on 07/11/25.
//  Copyright © 2025 Tinfoil. All rights reserved.


import SwiftUI
import StoreKit
import ClerkKit
import AVFoundation

struct ContentView: View {
    @Environment(Clerk.self) private var clerk
    @EnvironmentObject private var authManager: AuthManager
    @StateObject private var chatViewModel = TinfoilChat.ChatViewModel()
    @ObservedObject private var passkeyManager = PasskeyManager.shared
    @ObservedObject private var intentCoordinator = AppIntentCoordinator.shared
    @ObservedObject private var appLock = AppLock.shared
    @ObservedObject private var settings = SettingsManager.shared
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.requestReview) private var requestReview
    @State private var showKeyInputModal = false
    /// The workspace whose key the key import shown sets.
    @State private var keyImportWorkspace: String?
    /// Why adding a passkey on this device, as offered, did not.
    @State private var addPasskeyFailure: PasskeyFlowFailure?

    private struct SafeguardsRefreshID: Equatable {
        let userId: String?
        let sessionId: String?
        let isActive: Bool
    }

    private var safeguardsRefreshID: SafeguardsRefreshID {
        SafeguardsRefreshID(
            userId: authManager.isAuthenticated ? authManager.localUserId : nil,
            sessionId: clerk.session?.id,
            isActive: scenePhase == .active
        )
    }
    
    var body: some View {
        Group {
            if authManager.needsOnboarding {
                OnboardingView(onComplete: authManager.completeOnboarding)
                    .id(clerk.user?.id)
            } else if authManager.isLoading {
                LoadingScreen()
            } else {
                // Use the ChatContainer from ChatView.swift
                ChatContainer()
                    .environmentObject(chatViewModel)
            }
        }
        .task(id: safeguardsRefreshID) {
            guard scenePhase == .active, authManager.creditRefresh == .pending else { return }
            await authManager.refreshCreditPreference()
        }
        .task(id: safeguardsRefreshID) {
            authManager.safeguards.setSessionId(clerk.session?.id)
            guard safeguardsRefreshID.isActive,
                  safeguardsRefreshID.userId != nil else { return }

            while !Task.isCancelled {
                await authManager.safeguards.refresh()
                do {
                    try await Task.sleep(
                        for: .seconds(Constants.Safeguards.refreshIntervalSeconds)
                    )
                } catch {
                    return
                }
            }
        }
        .onAppear {
            chatViewModel.authManager = authManager
            refreshHomeScreenQuickActions()
            updateAppPresentationReadiness()
            authManager.setChatViewModel(chatViewModel)
            requestAppReviewIfEligible()
            importSharedAttachmentsIfReady()
            performPendingIntentActionsIfReady()

            // Initialize encryption with existing key only (no auto-creation)
            Task {
                await chatViewModel.initializeExistingEncryptionKeyIfAvailable()

                await MainActor.run {
                    chatViewModel.updateModelBasedOnAuthStatus(
                        isAuthenticated: authManager.isAuthenticated,
                        hasActiveSubscription: authManager.hasActiveSubscription
                    )
                }
            }
        }
        .sheet(isPresented: $showKeyInputModal, onDismiss: offerPasskeyOnThisDevice) {
            EncryptionKeyInputView(isPresented: $showKeyInputModal) { importedKey in
                do {
                    try await chatViewModel.setEncryptionKey(importedKey, mode: .recoverExisting, workspace: keyImportWorkspace)
                    await MainActor.run {
                        chatViewModel.handleSignIn()
                    }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
        }
        .sheet(
            isPresented: $passkeyManager.showPasskeyRecoveryChoice,
            onDismiss: {
                passkeyManager.recoveryChoiceDidDismiss()
                offerPasskeyOnThisDevice()
            }
        ) {
            PasskeyRecoveryChoiceView(
                wasResetElsewhere: passkeyManager.cloudSyncWasReset,
                onTryAgain: {
                    await chatViewModel.retryPasskeyRecovery()
                },
                onStartFresh: {
                    await chatViewModel.startFreshWithNewKey()
                },
                onSkip: {
                    passkeyManager.dismissRecoveryChoice()
                },
                onManualKeyEntry: {
                    passkeyManager.beginManualKeyRecovery()
                    chatViewModel.cloudSyncOnboardingMode = .recovery
                    chatViewModel.showCloudSyncOnboarding = true
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { chatViewModel.showWorkspaceChoice },
            set: { isShown in
                // Dismissing the choice keeps the workspace open.
                guard !isShown else { return }
                Task { await chatViewModel.chooseWorkspace(chatViewModel.workspace) }
            }
        )) {
            WorkspaceChoiceView(viewModel: chatViewModel)
        }
        .sheet(isPresented: $chatViewModel.showCloudSyncOnboarding, onDismiss: offerPasskeyOnThisDevice) {
            CloudSyncOnboardingView(
                mode: chatViewModel.cloudSyncOnboardingMode,
                wasResetElsewhere: passkeyManager.cloudSyncWasReset,
                onSetupComplete: { key, activationMode in
                    do {
                        try await chatViewModel.setEncryptionKey(key, mode: activationMode, workspace: chatViewModel.cloudSyncOnboardingWorkspace)
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                },
                onFinish: {
                    chatViewModel.showCloudSyncOnboarding = false
                    chatViewModel.resumeAfterManualKeySetup()
                },
                onDismissWithoutSetup: {
                    chatViewModel.showCloudSyncOnboarding = false
                }
            )
        }
        .alert(
            PasskeySetupFailurePresentation(
                chatViewModel.passkeySetupFailure ?? .registerFailed
            ).title,
            isPresented: Binding(
                get: { chatViewModel.passkeySetupFailure != nil },
                set: { if !$0 { chatViewModel.passkeySetupFailure = nil } }
            )
        ) {
            Button("Set Up Manually") {
                chatViewModel.passkeySetupFailure = nil
                chatViewModel.cloudSyncOnboardingMode = .setup
                chatViewModel.showCloudSyncOnboarding = true
            }
            Button("Not Now", role: .cancel) {
                chatViewModel.passkeySetupFailure = nil
            }
        } message: {
            Text(PasskeySetupFailurePresentation(
                chatViewModel.passkeySetupFailure ?? .registerFailed
            ).message)
        }
        .alert("Add a Passkey on This Device", isPresented: $passkeyManager.showAddPasskeyOffer) {
            Button("Add Passkey") {
                Task {
                    if case .failure(let failure) = await chatViewModel.createPasskeyBackup(), failure != .userCancelled {
                        addPasskeyFailure = failure
                    }
                }
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Your chats were unlocked with another device or your backup key. A passkey saved in iCloud Keychain lets this device unlock them on its own. Your other passkeys keep working.")
        }
        .alert(
            PasskeySetupFailurePresentation(addPasskeyFailure ?? .registerFailed).title,
            isPresented: Binding(
                get: { addPasskeyFailure != nil },
                set: { if !$0 { addPasskeyFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(PasskeySetupFailurePresentation(addPasskeyFailure ?? .registerFailed).message)
        }
        // Relay view model's request to show key import view
        .onChange(of: chatViewModel.shouldShowKeyImport) { _, shouldShow in
            if shouldShow {
                // Dismiss keyboard then present key import sheet
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                keyImportWorkspace = chatViewModel.workspace?.orgId
                showKeyInputModal = true
                // Reset the trigger on the next runloop to avoid re-entry
                DispatchQueue.main.async {
                    chatViewModel.shouldShowKeyImport = false
                }
            }
        }
        .onChange(of: appLock.locked) { updateAppPresentationReadiness() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                authManager.requireCreditRefresh()
                chatViewModel.enterBackground()
            }
            updateAppPresentationReadiness()

            if newPhase == .active {
                importSharedAttachmentsIfReady()
                performPendingIntentActionsIfReady()
            }
        }
        .onChange(of: authManager.needsOnboarding) { _, needsOnboarding in
            updateAppPresentationReadiness()
            if !needsOnboarding {
                importSharedAttachmentsIfReady()
                performPendingIntentActionsIfReady()
            }
        }
        .onChange(of: authManager.isAuthenticated) { _, isAuthenticated in
            refreshHomeScreenQuickActions()
            chatViewModel.updateModelBasedOnAuthStatus(
                isAuthenticated: isAuthenticated,
                hasActiveSubscription: authManager.hasActiveSubscription
            )

            if isAuthenticated {
                chatViewModel.handleSignIn()
            }
        }
        .onChange(of: authManager.isLoading) { _, isLoading in
            if !isLoading {
                importSharedAttachmentsIfReady()
                if authManager.isAuthenticated {
                    chatViewModel.handleSignIn()
                }
                performPendingIntentActionsIfReady()
            }
        }
        .onChange(of: canProcessPendingActions) { _, isReady in
            guard isReady else { return }
            importSharedAttachmentsIfReady()
            performPendingIntentActionsIfReady()
        }
        .onChange(of: intentCoordinator.pendingActions) { _, actions in
            guard !actions.isEmpty else { return }
            performPendingIntentActionsIfReady()
        }
        .onChange(of: chatViewModel.isLoading) { _, isLoading in
            guard !isLoading, !intentCoordinator.pendingActions.isEmpty else { return }
            performPendingIntentActionsIfReady()
        }
        .onChange(of: chatViewModel.canSendInNewChat) { _, canSend in
            guard canSend, !intentCoordinator.pendingActions.isEmpty else { return }
            performPendingIntentActionsIfReady()
        }
        .onChange(of: chatViewModel.hasAudioAccess) { _, _ in
            guard !intentCoordinator.pendingActions.isEmpty else { return }
            performPendingIntentActionsIfReady()
        }
        .onChange(of: chatViewModel.workspace) { _, _ in
            refreshHomeScreenQuickActions()
        }
        .onChange(of: chatViewModel.offersVoice) { _, _ in
            refreshHomeScreenQuickActions()
        }
        .onChange(of: settings.isCloudSyncEnabled) { _, _ in
            refreshHomeScreenQuickActions()
        }
        // A key entered for one workspace is never set for another.
        .onChange(of: chatViewModel.workspaceOwnerId) { _, _ in
            showKeyInputModal = false
        }
        .onChange(of: authManager.hasActiveSubscription) { _, hasSubscription in
            refreshHomeScreenQuickActions()
            // Update available models when subscription status changes
            chatViewModel.updateModelBasedOnAuthStatus(
                isAuthenticated: authManager.isAuthenticated,
                hasActiveSubscription: hasSubscription
            )
        }
    }

    /// Offers to add a passkey on this device once a sheet that may have
    /// unlocked the key with another device's passkey or the backup key is
    /// gone, so that the offer is not shown over it. While another such
    /// sheet is shown, as key entry chosen from the recovery choice, that
    /// one offers it as it goes.
    private func offerPasskeyOnThisDevice() {
        guard !showKeyInputModal, !passkeyManager.showPasskeyRecoveryChoice, !chatViewModel.showCloudSyncOnboarding else { return }
        Task { await passkeyManager.offerPasskeyOnThisDeviceIfNeeded() }
    }

    private func requestAppReviewIfEligible() {
        guard !authManager.needsOnboarding else { return }
        let defaults = UserDefaults.standard
        let launchCount = defaults.integer(forKey: Constants.StorageKeys.Settings.appLaunchCount) + 1
        defaults.set(launchCount, forKey: Constants.StorageKeys.Settings.appLaunchCount)

        guard launchCount > Constants.AppReview.minimumLaunchCount else { return }
        guard !defaults.bool(forKey: Constants.StorageKeys.Settings.hasSeenReviewPrompt) else { return }

        defaults.set(true, forKey: Constants.StorageKeys.Settings.hasSeenReviewPrompt)
        requestReview()
    }

    private func updateAppPresentationReadiness() {
        chatViewModel.setAppPresentationReady(scenePhase == .active && !appLock.locked && !authManager.needsOnboarding)
    }

    private var canProcessPendingActions: Bool {
        scenePhase == .active
            && !appLock.locked
            && authManager.creditRefresh != .pending
            && !authManager.isLoading
            && !authManager.needsOnboarding
            && AccountActionReadiness.canPerform(
                isTearingDown: chatViewModel.isAccountTeardownInProgress,
                isAuthenticated: authManager.isAuthenticated,
                userId: authManager.localUserId,
                readyUserId: chatViewModel.readyForAccountActionsUserId
            )
    }

    private func importSharedAttachmentsIfReady() {
        guard canProcessPendingActions else { return }
        SharedImportCoordinator.shared.importPendingAttachments(into: chatViewModel)
    }

    private func performPendingIntentActionsIfReady() {
        guard canProcessPendingActions else { return }
        while let action = intentCoordinator.peekNextAction() {
            // Stop draining at the first action that cannot run yet so queued
            // actions stay in order; the isLoading observer resumes the drain.
            guard canPerform(intentAction: action) else { return }
            intentCoordinator.popNextAction()
            perform(intentAction: action)
        }
    }

    private func canPerform(intentAction: AppIntentCoordinator.Action) -> Bool {
        switch intentAction {
        case .askQuestion:
            // The prompt is sent once a new chat could send it, or it would
            // be dropped. Signed-out users cannot get a fresh chat from
            // createNewChat, so their single chat must finish streaming
            // before the next prompt, otherwise sendMessage's isLoading guard
            // would drop it.
            return chatViewModel.canSendInNewChat && (chatViewModel.hasChatAccess || !chatViewModel.isLoading)
        case .newChat, .startDictation, .showProjects, .showFavorites, .openReplyChat:
            return true
        case .startVoiceConversation:
            return chatViewModel.voiceStatus != nil
                || chatViewModel.voiceSetup != nil
                || chatViewModel.canSendInNewChat
                || !chatViewModel.hasAudioAccess
        }
    }

    private func perform(intentAction: AppIntentCoordinator.Action) {
        switch intentAction {
        case .askQuestion(let prompt):
            // Signed-out users cannot create chats, so the prompt is sent to
            // their single session chat, same as typing it in the UI.
            chatViewModel.createNewChat(focusInput: false)
            guard chatViewModel.currentChat != nil else { return }
            chatViewModel.sendMessage(text: prompt)
        case .newChat:
            chatViewModel.createNewRootChat()
            chatViewModel.requestNavigation(to: .chat)
        case .startDictation:
            if chatViewModel.canUseAudioInput {
                chatViewModel.createNewChat(focusInput: false)
                Task {
                    await chatViewModel.startAudioRecording()
                }
            } else {
                // Audio input is a premium feature; fall back to a focused
                // text input so the intent still gives visible feedback.
                chatViewModel.createNewChat()
                chatViewModel.shouldFocusInput = true
            }
        case .startVoiceConversation(let requireConfirmation):
            if chatViewModel.voiceStatus != nil || chatViewModel.voiceSetup != nil {
                chatViewModel.requestNavigation(to: .chat)
                return
            }
            chatViewModel.createNewRootChat(focusInput: false)
            chatViewModel.requestNavigation(to: .chat)
            if chatViewModel.canRequestVoice {
                chatViewModel.requestVoice(requireConfirmation: requireConfirmation)
            } else {
                chatViewModel.shouldFocusInput = true
            }
        case .showProjects:
            guard chatViewModel.hasPremiumAccess, settings.isCloudSyncEnabled else { return }
            chatViewModel.requestNavigation(to: .projects)
        case .showFavorites:
            chatViewModel.requestNavigation(to: .favorites)
        case .openReplyChat(let tag, let switchedWorkspace):
            chatViewModel.openReplyChat(tag: tag, afterSwitchingWorkspace: switchedWorkspace)
        }
    }

    private func refreshHomeScreenQuickActions() {
        HomeScreenQuickActionSceneDelegate.refreshQuickActions(
            hasPremiumAccess: PremiumProjectPolicy.hasAccess(
                isAuthenticated: authManager.isAuthenticated,
                hasActiveSubscription: authManager.hasActiveSubscription,
                workspace: chatViewModel.workspace
            ),
            offersVoice: chatViewModel.offersVoice,
            isCloudSyncEnabled: settings.isCloudSyncEnabled
        )
    }
}

#Preview {
    ContentView()
        .environment(Clerk.shared)
}
