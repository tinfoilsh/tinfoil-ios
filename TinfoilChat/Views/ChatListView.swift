//
//  ChatListView.swift
//  TinfoilChat
//
//  UITableView-based chat list wrapper
//

import SwiftUI
import TinfoilIcons

struct ChatListView: View {
    @EnvironmentObject private var authManager: AuthManager
    @Environment(\.accent) private var accent
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isDarkMode: Bool
    let isLoading: Bool
    var isSidebarShown: Bool = false
    var onToggleTemporaryMode: () -> Void = {}
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    @ObservedObject private var passkeyManager = PasskeyManager.shared
    @ObservedObject private var replyNotifications = ReplyNotifications.shared
    @ObservedObject private var profileManager = ProfileManager.shared
    @Binding var messageText: String

    @State private var isAtBottom = true
    @State private var isInputExpanded = false
    @State private var showSafeguardsSettings = false
    @State private var showPlugins = false
    @State private var announcementUserId: String?
    @State private var bunkerAnnouncementUserId: String?
    @State private var isKeyboardVisible = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var scrollTrigger = UUID()
    @State private var scrollToUserTrigger = UUID()
    @State private var tableOpacity = 1.0
    /// The first message shown, by which messages loaded before it are told
    /// apart from messages added after the last.
    @State private var shownFirstMessageId: String?
    /// A chat that opens stays behind the loading spinner until its messages
    /// have been laid out and scrolled into place.
    @State private var isPlacingOpenedChat = false
    /// The questions the welcome screen suggests, picked again for each new
    /// chat, and kept here so they stay the same while the keyboard comes
    /// and goes.
    @State private var suggestedQuestions = SuggestedQuestion.randomSelection()

    /// Whether the composer holds a draft, which a suggested question would
    /// be sent with, as a quote or attachments are, or would leave behind,
    /// as typed or dictated text is.
    private var composerHasDraft: Bool {
        hasNonWhitespaceContent(messageText)
            || viewModel.pendingQuote != nil
            || !viewModel.pendingAttachments.isEmpty
            || viewModel.isRecording
            || viewModel.isTranscribing
    }

    private var isCurrentChatReadOnly: Bool {
        viewModel.isCurrentChatSafeguardFlagged
    }

    private struct ReplyNotificationOffered: Equatable {
        let run: NotifiableRun?
        let offerable: Bool
        /// A confirmation offers to always notify on a harness that keeps
        /// the setting, while it is off.
        let offersAlways: Bool
        let automatic: Bool
    }

    /// The reply a notification can be offered for, whether one may be, and
    /// whether it is set up without an offer: the account always asks to be
    /// notified, on a harness that keeps the setting and so offers the switch
    /// that turns it off. The setting follows the account to every device, so
    /// a device the user has not yet let show notifications asks for that
    /// permission as it sets the run up, rather than offering again.
    private var replyNotificationOffered: ReplyNotificationOffered {
        ReplyNotificationOffered(
            run: viewModel.notifiableRun,
            offerable: ReplyNotificationOffer.isOfferable(userId: viewModel.currentUserId, permissionDenied: replyNotifications.permissionDenied),
            offersAlways: viewModel.currentUserId != nil && viewModel.offersAlwaysNotify && !profileManager.alwaysNotifyEnabled,
            automatic: viewModel.offersAlwaysNotify && profileManager.alwaysNotifyEnabled
        )
    }

    private var isShowingChatLoading: Bool {
        viewModel.hydratingChatId != nil || (isPlacingOpenedChat && tableOpacity == 0)
    }

    private var messages: [Message] {
        viewModel.messages
    }

    private var idleBlankChatUserId: String? {
        guard scenePhase == .active, messages.isEmpty, viewModel.currentChat?.id.isEmpty == true,
              !isShowingChatLoading, viewModel.chatHydrationError == nil, !isCurrentChatReadOnly,
              !isInputExpanded, !composerHasDraft, viewModel.voiceStatus == nil,
              !viewModel.showWorkspaceChoice, !viewModel.showCloudSyncOnboarding,
              !passkeyManager.showPasskeyRecoveryChoice, viewModel.passkeySetupFailure == nil,
              !viewModel.showSidebarSettings, !viewModel.showVerifierSheet, !viewModel.showImageViewer,
              !viewModel.showAddSheet, !viewModel.showModelSelectorSheet, !viewModel.showDocumentPicker,
              !viewModel.showPhotoPicker, !viewModel.showCamera, !viewModel.showDocumentScanner,
              !viewModel.showMessageSheet, !viewModel.showMicrophonePermissionAlert,
              viewModel.voiceSetup == nil, viewModel.sharedAttachmentFile == nil,
              !showPlugins, !showSafeguardsSettings,
              viewModel.account?.keyReady == true,
              let userId = viewModel.currentUserId,
              viewModel.workspaceOwnerId == viewModel.account?.userId,
              userId == viewModel.readyForAccountActionsUserId else { return nil }
        return userId
    }

    /// The account for which an already-open Bunker sheet may stay open:
    /// clears when navigating into a chat, losing Bunker eligibility, or
    /// switching accounts, while staying open if the scene dips inactive
    /// when opening the security documentation link.
    private var bunkerSheetEligibleUserId: String? {
        guard messages.isEmpty, viewModel.currentChat?.id.isEmpty == true,
              !isShowingChatLoading, viewModel.chatHydrationError == nil, !isCurrentChatReadOnly,
              viewModel.voiceStatus == nil, !viewModel.showWorkspaceChoice,
              !viewModel.showCloudSyncOnboarding, !passkeyManager.showPasskeyRecoveryChoice,
              viewModel.account?.keyReady == true, viewModel.chatUsesBunker,
              let userId = viewModel.currentUserId,
              viewModel.workspaceOwnerId == viewModel.account?.userId,
              userId == viewModel.readyForAccountActionsUserId else { return nil }
        return userId
    }

    private var bunkerWelcomeUserId: String? {
        guard let userId = idleBlankChatUserId, viewModel.chatUsesBunker else { return nil }
        return userId
    }

    private var connectorsWelcomeUserId: String? {
        guard bunkerAnnouncementUserId == nil,
              let userId = idleBlankChatUserId,
              viewModel.chatUsesConnectors, viewModel.connectors.usable,
              !(bunkerWelcomeUserId == userId && authManager.willShowBunkerAnnouncement(for: userId)) else { return nil }
        return userId
    }

    private var showsEmptyChatStage: Bool {
        messages.isEmpty && !isShowingChatLoading && viewModel.chatHydrationError == nil
    }

    var body: some View {
        TranscriptObserver(transcript: viewModel.transcript) {
            MessageTableView(
                messages: messages,
                isDarkMode: isDarkMode,
                isLoading: isLoading,
                viewModel: viewModel,
                isAtBottom: $isAtBottom,
                scrollTrigger: scrollTrigger,
                scrollToUserTrigger: scrollToUserTrigger,
                tableOpacity: $tableOpacity,
                keyboardHeight: keyboardHeight
            )
        }
        .opacity(tableOpacity)
        .overlay {
            if showsEmptyChatStage {
                EmptyChatStageView(
                    authManager: authManager,
                    viewModel: viewModel,
                    isDarkMode: isDarkMode,
                    isSidebarShown: isSidebarShown,
                    onToggleTemporaryMode: onToggleTemporaryMode
                )
            }
        }
        .background {
            ZStack {
                Color.chatBackground(isDarkMode: isDarkMode, isTemporary: viewModel.isTemporaryMode)
                if let status = viewModel.voiceStatus, !showsEmptyChatStage {
                    let call = viewModel.session?.voice
                    VoiceDither(status: status, microphoneMuted: call?.microphoneMuted == true) { call?.levels ?? .zero }
                        .transition(VoiceTransition.rise(reduceMotion: reduceMotion))
                } else if messages.isEmpty && viewModel.voiceStatus == nil {
                    GridTexture(isDarkMode: isDarkMode, tinted: viewModel.isTemporaryMode)
                        .ignoresSafeArea(edges: .bottom)
                }
            }
            .animation(VoiceTransition.animation(reduceMotion: reduceMotion), value: viewModel.voiceStatus != nil)
            .animation(VoiceTransition.animation(reduceMotion: reduceMotion), value: showsEmptyChatStage)
        }
        .overlay(alignment: .bottom) {
            if !isAtBottom && !messages.isEmpty && !isKeyboardVisible {
                Group {
                    if #available(iOS 26, *) {
                        Button(action: {
                            scrollTrigger = UUID()
                        }) {
                            Image(tinfoil: .arrowDown)
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: Constants.UI.scrollToBottomButtonSize, height: Constants.UI.scrollToBottomButtonSize)
                        }
                        .buttonStyle(.glass)
                        .clipShape(Circle())
                        .accessibilityLabel(Constants.Accessibility.scrollToLatestMessage)
                    } else {
                        Button(action: {
                            scrollTrigger = UUID()
                        }) {
                            Image(tinfoil: .arrowDownCircle)
                                .font(.system(size: 24))
                                .foregroundColor(.white)
                                .padding(8)
                                .background(Color.gray.opacity(0.8))
                                .clipShape(Circle())
                        }
                        .accessibilityLabel(Constants.Accessibility.scrollToLatestMessage)
                    }
                }
                .padding(.bottom, 16)
                .transition(.opacity)
            }
        }
        // Covers the messages only: the input stays in place below it.
        .overlay {
            if isShowingChatLoading || viewModel.chatHydrationError != nil {
                VStack(spacing: 12) {
                    if isShowingChatLoading {
                        ProgressView()
                    }
                    if let error = viewModel.chatHydrationError {
                        chatLoadErrorBox(error)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.chatBackground(isDarkMode: isDarkMode, isTemporary: viewModel.isTemporaryMode))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(viewModel.chatHydrationError ?? "Loading conversation")
                .transition(.opacity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let announcementUserId, announcementUserId == connectorsWelcomeUserId {
                    ConnectorsAnnouncementCard {
                        self.announcementUserId = nil
                        showPlugins = true
                    } onDismiss: {
                        self.announcementUserId = nil
                    }
                }
                // A chat that is opening, or failed to, is not a new chat.
                if !authManager.isAuthenticated && messages.isEmpty && !isShowingChatLoading && viewModel.chatHydrationError == nil
                    && !isInputExpanded && !isKeyboardVisible && !isCurrentChatReadOnly {
                    BalancedTextLayout {
                        Text("By using this chat, you agree to our [Terms of Service](\(Constants.Legal.termsOfServiceURL.absoluteString)) and [Privacy Policy](\(Constants.Legal.privacyPolicyURL.absoluteString)).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .tint(accent.highlight)
                            .multilineTextAlignment(.center)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal)
                    .padding(.bottom)

                    // None is sent while a message waits for its files.
                    if !suggestedQuestions.isEmpty && !composerHasDraft && viewModel.heldMessage == nil {
                        PromptSuggestionsBar(viewModel: viewModel, questions: suggestedQuestions)
                            .transition(.opacity)
                    }
                }
                if authManager.isAuthenticated, let chatId = viewModel.currentChat?.id {
                    SafeguardFlagBanner(
                        store: authManager.safeguards,
                        chatId: chatId,
                        onOpenSettings: { showSafeguardsSettings = true }
                    )
                    .id(chatId)
                }
                if viewModel.isReplyReportSentShown {
                    ReplyReportSentNotice(isDarkMode: isDarkMode, onDismiss: viewModel.dismissReplyReportSent)
                        .transition(.opacity)
                }
                if !isCurrentChatReadOnly {
                    if viewModel.isCompactionRunning {
                        CompactionStatusView(isDarkMode: isDarkMode)
                            .transition(.opacity)
                    } else if let messageCount = viewModel.compactedMessageCount {
                        CompactedNoticeView(messageCount: messageCount, isDarkMode: isDarkMode) {
                            viewModel.dismissCompactedNotice()
                        }
                        .transition(.opacity)
                    }
                    MessageQueueView(
                        queue: viewModel.queuedMessages,
                        pendingSteers: viewModel.activePendingResearchSteers,
                        steeringQueueIds: viewModel.steeringQueueIds,
                        canSteerResearch: viewModel.canSteerResearch,
                        activeSteerKind: viewModel.activeSteerKind,
                        isDarkMode: isDarkMode,
                        onSteer: { viewModel.steerQueuedMessage(id: $0) },
                        onRemove: { viewModel.removeQueuedMessage(id: $0) }
                    )
                    ReplyNotificationBannerView(
                        offer: viewModel.replyNotificationOffer,
                        isDarkMode: isDarkMode,
                        onNotify: viewModel.requestReplyNotification,
                        onNotifyAlways: { viewModel.setAlwaysNotifyEnabled(true) }
                    )
                    MessageInputView(
                        messageText: $messageText,
                        viewModel: viewModel,
                        isInputExpanded: $isInputExpanded,
                        isKeyboardVisible: isKeyboardVisible
                    )
                    .disabled(isForkingCurrentChat)
                    .environmentObject(viewModel.authManager ?? AuthManager())
                }
            }
            .frame(maxWidth: Constants.UI.composerMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: bunkerWelcomeUserId, initial: true) { _, userId in
            guard let userId, bunkerAnnouncementUserId == nil else { return }
            if authManager.presentBunkerAnnouncement(for: userId) {
                bunkerAnnouncementUserId = userId
            }
        }
        .onChange(of: bunkerSheetEligibleUserId) { _, userId in
            if bunkerAnnouncementUserId != userId {
                bunkerAnnouncementUserId = nil
            }
        }
        .onChange(of: connectorsWelcomeUserId, initial: true) { _, userId in
            announcementUserId = userId.flatMap { authManager.presentConnectorsAnnouncement(for: $0) ? $0 : nil }
        }
        .sheet(
            isPresented: Binding(
                get: { bunkerAnnouncementUserId != nil },
                set: { isPresented in
                    if !isPresented, let userId = bunkerAnnouncementUserId {
                        bunkerAnnouncementUserId = nil
                        authManager.retryBunkerAnnouncementSaveIfNeeded(for: userId)
                    }
                }
            )
        ) {
            BunkerAnnouncementView {
                if let userId = bunkerAnnouncementUserId {
                    bunkerAnnouncementUserId = nil
                    authManager.retryBunkerAnnouncementSaveIfNeeded(for: userId)
                }
            }
            .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: $showPlugins) {
            NavigationStack {
                ConnectorsSettingsView(store: viewModel.connectors, viewModel: viewModel)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showPlugins = false }
                        }
                    }
            }
            .id(viewModel.workspaceOwnerId)
        }
        .sheet(isPresented: $showSafeguardsSettings) {
            NavigationStack {
                SafeguardsSettingsView(
                    store: authManager.safeguards,
                    onOpenChat: { showSafeguardsSettings = false }
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showSafeguardsSettings = false }
                    }
                }
            }
        }
        .task(id: viewModel.hasActiveStreams) {
            guard !viewModel.hasActiveStreams, authManager.isAuthenticated, !Task.isCancelled else { return }
            await authManager.safeguards.refresh()
        }
        .onChange(of: replyNotificationOffered, initial: true) { _, offered in
            viewModel.replyNotificationOffer.follow(
                offered.run,
                offerable: offered.offerable,
                offersAlways: offered.offersAlways,
                automatically: offered.automatic ? viewModel.replyNotificationSetUp : nil
            )
        }
        // The user may turn the app's notifications on or off in Settings
        // while it is away.
        .task { await replyNotifications.refreshPermission() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await replyNotifications.refreshPermission() }
        }
        .onChange(of: isCurrentChatReadOnly, initial: true) { _, isReadOnly in
            guard isReadOnly else { return }
            messageText = ""
            isInputExpanded = false
            isKeyboardVisible = false
            keyboardHeight = 0
            viewModel.shouldFocusInput = false
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { notification in
            if let keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
                isKeyboardVisible = true
                keyboardHeight = keyboardFrame.height
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
            keyboardHeight = 0
        }
        .onChange(of: messages.count) { oldCount, newCount in
            let previousFirstId = shownFirstMessageId
            shownFirstMessageId = messages.first?.id
            // Messages loaded before those shown leave the reader in place.
            if oldCount > 0, let previousFirstId, messages.first?.id != previousFirstId,
               messages.contains(where: { $0.id == previousFirstId }) {
                return
            }
            if newCount > oldCount && viewModel.voiceStatus == nil {
                let newMessages = messages.suffix(newCount - oldCount)
                let hasUserMessage = newMessages.contains { $0.role == .user }
                let wasInitialLoad = oldCount == 0

                if hasUserMessage || wasInitialLoad {
                    if hasUserMessage && viewModel.isLoading {
                        scrollToUserTrigger = UUID()
                    } else {
                        // A chat's messages arriving after it opened stay
                        // hidden until the scroll to the end has placed them.
                        if wasInitialLoad { tableOpacity = 0 }
                        scrollTrigger = UUID()
                    }
                }
            }
        }
        // Keyed off the chat id: the open chat is rebuilt with every change
        // to it, which must not read as a chat switch, since this handler
        // force-scrolls to the bottom.
        .onChange(of: viewModel.currentChat?.id) { oldId, _ in
            // Another chat may open with as many messages as the one before,
            // which changes no count; older messages loaded into it are told
            // from new ones by its own first message.
            shownFirstMessageId = messages.first?.id
            // A new chat's first message gives the chat its id: the same
            // conversation stays on screen, positioned by the message count
            // change that came with it.
            if oldId?.isEmpty ?? true, viewModel.isNewChatsFirstTurn { return }

            // A chat still opening has no messages yet, and stays hidden
            // until they have loaded and been placed.
            let isNewEmptyChat = (viewModel.currentChat?.isBlankChat ?? true) && !viewModel.isOpeningChat

            if !isNewEmptyChat {
                tableOpacity = 0
                scrollTrigger = UUID()
                isAtBottom = true
            } else {
                tableOpacity = 1.0
                isAtBottom = true
                suggestedQuestions = SuggestedQuestion.randomSelection()
            }
        }
        // The table is hidden while a chat opens, and shows once it has
        // placed the messages the chat opened with. A chat that opened with
        // none, or failed to open, has nothing to place.
        .onChange(of: viewModel.hydratingChatId) { _, loadingId in
            if loadingId != nil {
                isPlacingOpenedChat = true
                tableOpacity = 0
            } else if messages.isEmpty {
                isPlacingOpenedChat = false
                tableOpacity = 1.0
            } else {
                scrollTrigger = UUID()
            }
        }
        .onChange(of: tableOpacity) { _, opacity in
            if opacity > 0 { isPlacingOpenedChat = false }
        }
        .onChange(of: viewModel.scrollToBottomTrigger) { _, _ in
            scrollTrigger = UUID()
        }
        .onChange(of: viewModel.scrollToUserMessageTrigger) { _, _ in
            scrollToUserTrigger = UUID()
        }
        .overlay {
            if isForkingCurrentChat {
                forkingOverlay
            }
        }
    }

    private var isForkingCurrentChat: Bool {
        viewModel.forkingChatId != nil && viewModel.forkingChatId == viewModel.currentChat?.id
    }

    /// Dims the transcript and blocks interaction while a fork of the
    /// current chat is landing, so the user cannot edit or send into the
    /// source until the fork has been selected.
    private var forkingOverlay: some View {
        ZStack {
            Color.chatBackground(isDarkMode: isDarkMode)
                .opacity(Constants.ChatFork.overlayDimOpacity)
                .ignoresSafeArea()
            HStack(spacing: 12) {
                ProgressView()
                Text(Constants.ChatFork.overlayLabel)
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.chatBackground(isDarkMode: isDarkMode))
                    .shadow(radius: 8, y: 2)
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Constants.ChatFork.overlayLabel)
        .accessibilityAddTraits(.updatesFrequently)
        .transition(.opacity)
        .animation(.easeInOut(duration: Constants.ChatFork.overlayFadeSeconds), value: viewModel.forkingChatId)
    }

    /// Why the open chat could not be loaded, centered in a box with the
    /// button that tries again.
    private func chatLoadErrorBox(_ error: String) -> some View {
        let layout = Constants.UI.ChatLoadError.self
        return VStack(spacing: layout.spacing) {
            BalancedTextLayout {
                Text(error)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .fixedSize(horizontal: false, vertical: true)
            if viewModel.canRetryFailedChatHydration {
                Button("Try Again") {
                    viewModel.retryFailedChatHydration()
                }
                .buttonStyle(.borderedProminent)
                .tint(accent.primary)
                .foregroundStyle(accent.primaryForeground)
            }
        }
        .padding(layout.padding)
        .frame(maxWidth: layout.maxWidth)
        .background(
            RoundedRectangle(cornerRadius: layout.cornerRadius)
                .fill(Color.chatSurface(isDarkMode: isDarkMode))
        )
        .padding(.horizontal)
    }
}

/// Draws the chat table again as the open chat's transcript changes, which
/// the views around it do not show.
private struct TranscriptObserver<Content: View>: View {
    @ObservedObject var transcript: TranscriptChanges
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
    }
}
