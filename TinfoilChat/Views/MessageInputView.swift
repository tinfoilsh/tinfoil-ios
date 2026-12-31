import SwiftUI
import UIKit
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers
import VisionKit
import RevenueCat
import RevenueCatUI
import TinfoilIcons

func shouldShowMessageStopAction(
    isStreaming: Bool,
    hasSubmittableContent: Bool,
    isMessageQueueFull: Bool,
    canSteerOnSend: Bool = false
) -> Bool {
    isStreaming && (!hasSubmittableContent || (isMessageQueueFull && !canSteerOnSend))
}

func shouldShowComposerSteerPill(
    canSteerWithDraft: Bool,
    isEditingMessage: Bool,
    hasDraftText: Bool
) -> Bool {
    !isEditingMessage && canSteerWithDraft && hasDraftText
}

func hasNonWhitespaceContent(_ text: String) -> Bool {
    text.contains { !$0.isWhitespace }
}

func shouldShowComposerText(hasDraftText: Bool, showsAudioWaveform: Bool) -> Bool {
    hasDraftText || !showsAudioWaveform
}

func shouldShowAudioInput(
    canUseAudioInput: Bool,
    isRecording: Bool,
    isTranscribing: Bool,
    isStartingRecording: Bool
) -> Bool {
    canUseAudioInput || isRecording || isTranscribing || isStartingRecording
}

func shouldDisableSeparateMicrophone(
    canUseAudioInput: Bool,
    canGenerateInCurrentChat: Bool,
    canSendInCurrentContext: Bool,
    isEditingMessage: Bool,
    isRecording: Bool,
    isTranscribing: Bool
) -> Bool {
    if isTranscribing { return true }
    if isRecording { return false }
    if isEditingMessage {
        return !canUseAudioInput || !canGenerateInCurrentChat
    }
    return !canUseAudioInput || !canSendInCurrentContext
}

enum MessageInputTrailingAction: Equatable {
    case voice
    case send
    case stop

    func showsSeparateMicrophone(
        showAudioButton: Bool,
        hasDraftContent: Bool,
        isEditingMessage: Bool = false
    ) -> Bool {
        showAudioButton && self != .voice && (isEditingMessage || hasDraftContent)
    }

    static func resolve(
        showAudioButton: Bool,
        showsRecordingState: Bool,
        hasDraftContent: Bool,
        showStopAction: Bool,
        isEditingMessage: Bool = false
    ) -> Self {
        if showAudioButton && showsRecordingState { return .voice }
        if isEditingMessage { return .send }
        if showStopAction { return .stop }
        if showAudioButton && !hasDraftContent { return .voice }
        return .send
    }
}

func freeMessagesRemainingText(_ remaining: Int) -> String {
    guard remaining > 0 else { return "No free messages left today" }
    return "\(remaining) free message\(remaining == 1 ? "" : "s") left today"
}

private struct RateLimitNoticeBackground: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        content
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .background(color)
    }
}

/// Input area for typing messages, including attachments and send button
struct MessageInputView: View {
    // MARK: - Constants
    fileprivate enum Layout {
        static let defaultHeight: CGFloat = 72
        static let minimumHeight: CGFloat = 72
        static let maximumHeight: CGFloat = 180
        static let inputCornerRadius: CGFloat = 26
        /// Drafts at or beyond these bounds cannot fit within `maximumHeight`
        /// at any supported text size, so the editor skips the full TextKit
        /// measurement pass that `sizeThatFits` would otherwise run over the
        /// entire draft on the main thread.
        static let overflowCharacterCount = 2_000
        static let overflowNewlineCount = 10
    }
    
    @Binding var messageText: String
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accent) private var accent
    @Environment(\.chatTextSize) private var chatTextSize
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var authManager: AuthManager
    @ObservedObject private var profileManager = ProfileManager.shared
    @State private var textHeight: CGFloat = Layout.defaultHeight
    @State private var messageTextHasNonWhitespace = false
    @State private var isCheckingRateLimit = false
    @State private var isUnlockingChats = false
    /// Reflects whether the editor has grown beyond a single line, so callers
    /// can hide content that would otherwise be pushed off-screen.
    var isInputExpanded: Binding<Bool>? = nil
    var isKeyboardVisible: Bool = false

    private var isDarkMode: Bool { colorScheme == .dark }

    // Check if audio input should be shown
    private var showAudioButton: Bool {
        shouldShowAudioInput(
            canUseAudioInput: viewModel.canUseAudioInput,
            isRecording: viewModel.isRecording,
            isTranscribing: isTranscribingAudio,
            isStartingRecording: isHoldToRecordActive
        )
    }

    // Tracks a press-and-hold recording so a release is what stops it and
    // other action paths don't re-toggle the microphone.
    @State private var isHoldToRecordActive = false
    @State private var isFloatingRecordingBubbleVisible = false

    private var isTranscribingAudio: Bool {
        viewModel.isTranscribing
    }

    // The in-flight recorder startup for a hold, awaited on release so a
    // fast release can't try to stop a recording that hasn't started yet
    // and leave it running.
    @State private var holdToRecordStartTask: Task<Void, Never>?

    /// The recording look (red stop button) keys off the hold itself as well
    /// as the recorder, so feedback is instant instead of waiting for the
    /// audio session to spin up.
    private var showsRecordingState: Bool {
        viewModel.isRecording || isHoldToRecordActive
    }

    // Clears the editor's UITextView imperatively at send time, so the draft
    // disappears even while the editor keeps focus (queued sends don't
    // dismiss the keyboard) without depending on render timing.
    @State private var editorHandle = CustomTextEditorHandle()
    @State private var preservedMessageDraft: String?
    @State private var activeMessageEditSessionID: UUID?
    @State private var activeMessageEditChatID: String?

    private var isEditingMessage: Bool {
        viewModel.messageEditSession != nil
    }

    private var canSaveMessageEdit: Bool {
        messageTextHasNonWhitespace
            && !viewModel.isLoading
            && viewModel.canUseCurrentChatActions
            && viewModel.pendingAttachments.isEmpty
    }

    /// A draft that can actually be sent or queued right now: no attachment
    /// failed and no earlier message waits for its files, plus either
    /// non-whitespace text or at least one attachment. Matches
    /// `sendMessage`'s own guards so the button never offers a send that
    /// would be rejected.
    private var hasSubmittableContent: Bool {
        guard attachmentsCanBeSent(viewModel.pendingAttachments), viewModel.heldMessage == nil else { return false }
        return messageTextHasNonWhitespace
            // A quote alone is enough to send, as in the webapp.
            || viewModel.pendingQuote != nil
            || !viewModel.pendingAttachments.isEmpty
    }

    private var canSteerDraft: Bool {
        !isEditingMessage && viewModel.canSteerResearchWithDraft
    }

    private var canSteerBunkerOnSend: Bool {
        !isEditingMessage && viewModel.canSteerBunkerWithDraft && messageTextHasNonWhitespace
    }

    private var showsSteerPill: Bool {
        shouldShowComposerSteerPill(
            canSteerWithDraft: viewModel.canSteerResearchWithDraft,
            isEditingMessage: isEditingMessage,
            hasDraftText: messageTextHasNonWhitespace
        )
    }

    /// While a response is streaming, the button stays a send button only
    /// while a sendable draft can actually be queued, or plain text can steer
    /// an active Bunker run directly; with nothing submittable, or the queue
    /// already full otherwise, it reverts to a stop button so the stream can
    /// always be cancelled. Mirrors the webapp.
    private var showStopAction: Bool {
        shouldShowMessageStopAction(
            isStreaming: viewModel.isLoading && !viewModel.isStopping,
            hasSubmittableContent: hasSubmittableContent,
            isMessageQueueFull: viewModel.isMessageQueueFull,
            canSteerOnSend: canSteerBunkerOnSend
        )
    }

    private var hasDraftContent: Bool {
        messageTextHasNonWhitespace || viewModel.pendingQuote != nil || !viewModel.pendingAttachments.isEmpty
    }

    private var offersConversation: Bool {
        !isEditingMessage && viewModel.offersVoice
    }

    private var voiceIsPrimary: Bool {
        offersConversation && !hasDraftContent && viewModel.messages.isEmpty && !showStopAction
    }

    /// The trailing button doubles as voice input while the draft is empty
    /// and becomes the send button once the user enters text or attaches
    /// files; while a stream with nothing submittable is in flight it turns
    /// into a stop button. An active recording pins the voice role so it
    /// can always be stopped, even if the draft changes.
    private var trailingAction: MessageInputTrailingAction {
        MessageInputTrailingAction.resolve(
            showAudioButton: showAudioButton && !offersConversation,
            showsRecordingState: showsRecordingState,
            hasDraftContent: hasDraftContent,
            showStopAction: showStopAction,
            isEditingMessage: isEditingMessage
        )
    }

    private var voiceSymbol: TinfoilIcon {
        showsRecordingState ? .stop : .microphone
    }

    private var voiceAccessibilityLabel: String {
        showsRecordingState ? "Stop recording" : "Voice input"
    }

    private var trailingActionSymbol: TinfoilIcon {
        switch trailingAction {
        case .voice: return voiceSymbol
        case .send: return .arrowUp
        case .stop: return .stop
        }
    }

    private var trailingActionAccessibilityLabel: String {
        switch trailingAction {
        case .voice: return voiceAccessibilityLabel
        case .send:
            if isEditingMessage { return "Save edit" }
            if canSteerBunkerOnSend { return Constants.Bunker.steerAccessibilityLabel }
            return "Send message"
        case .stop: return "Stop generating"
        }
    }

    /// The send action greys out while a draft can't be dispatched because
    /// an attachment failed or an earlier message still waits for its files,
    /// or while a recording is still capturing or transcribing text that
    /// belongs in the draft; voice greys out while a recording is being
    /// transcribed.
    private var isTrailingActionDisabled: Bool {
        if trailingAction == .voice && showsRecordingState {
            return isTranscribingAudio
        }
        guard viewModel.canUseCurrentChatActions else { return true }
        if isEditingMessage && trailingAction == .send {
            return !canSaveMessageEdit || isTranscribingAudio
        }
        switch trailingAction {
        case .voice: return isTranscribingAudio || !viewModel.canRecordInCurrentChat
        case .send:
            let canDispatch = canSteerBunkerOnSend || viewModel.canSendInCurrentContext
            return !canDispatch || !hasSubmittableContent || showsRecordingState || isTranscribingAudio || viewModel.isSendingBunkerSteer
        case .stop: return false
        }
    }

    private var isTrailingVoiceRecording: Bool {
        trailingAction == .voice && showsRecordingState
    }

    private var trailingActionForegroundColor: Color {
        if isTrailingVoiceRecording { return .white }
        return accent.primaryForeground
    }

    private var trailingActionBackgroundColor: Color {
        if isTrailingVoiceRecording { return .red }
        return accent.primary
    }

    /// Icon content shared by both input layouts' trailing action button.
    @ViewBuilder
    private var trailingActionIcon: some View {
        if trailingAction == .voice && isTranscribingAudio {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: trailingActionForegroundColor))
                .scaleEffect(0.8)
        } else {
            Image(tinfoil: trailingActionSymbol)
                .font(.system(size: 16, weight: .semibold))
        }
    }

    // Attachment picker state


    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var pendingPickerAction: PickerAction?
    @State private var showCameraPermissionAlert = false
    @State private var pendingDocumentScan: Result<VNDocumentCameraScan, Error>?
    @State private var documentScanContext: (chatId: String?, accountId: String?)?

    private enum PickerAction {
        case camera, scan, photos, files
    }

    // Binding to show audio error alert
    private var showAudioError: Binding<Bool> {
        Binding(
            get: { viewModel.audioError != nil },
            set: { if !$0 { viewModel.audioError = nil } }
        )
    }

    private var showAttachmentError: Binding<Bool> {
        Binding(
            get: { viewModel.attachmentError != nil },
            set: { if !$0 { viewModel.attachmentError = nil } }
        )
    }

    @ViewBuilder
    var body: some View {
        inputContent
            .onAppear {
                messageTextHasNonWhitespace = hasNonWhitespaceContent(messageText)
                handleMessageEditSessionChange(viewModel.messageEditSession)
                insertDictatedText()
                insertReturnedDraft()
            }
            .onChange(of: messageText) { _, newValue in
                messageTextHasNonWhitespace = hasNonWhitespaceContent(newValue)
            }
            .onChange(of: viewModel.returnedDraft) { _, _ in
                insertReturnedDraft()
            }
            .onChange(of: viewModel.navigationRequest) { _, _ in
                insertReturnedDraft()
            }
            .onChange(of: viewModel.dictationReadyChatIds) { _, _ in
                insertDictatedText()
            }
            .onChange(of: viewModel.canGenerateInCurrentChat) { _, _ in
                insertDictatedText()
            }
            .onReceive(viewModel.audioRecorder.$isRecording) { isRecording in
                guard !isRecording, viewModel.isRecording else { return }
                finishRecording()
            }
            .animation(
                reduceMotion ? nil : .easeInOut(duration: Constants.Audio.Waveform.completionTransitionDuration),
                value: viewModel.isTranscribing
            )
            .onChange(of: viewModel.messageEditSession) { _, newSession in
                handleMessageEditSessionChange(newSession)
                insertReturnedDraft()
            }
            .onChange(of: viewModel.currentChat?.id) { _, newChatId in
                handleChatChange(newChatId)
                insertReturnedDraft()
                insertDictatedText()
            }
            .disabled(viewModel.voiceStatus == nil && !viewModel.canUseCurrentChatActions)
            .onChange(of: textHeight) { _, newHeight in
                guard let isInputExpanded else { return }
                let expanded = newHeight > Layout.minimumHeight + 1
                if isInputExpanded.wrappedValue != expanded {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isInputExpanded.wrappedValue = expanded
                    }
                }
            }
            .alert("Microphone Access Required", isPresented: $viewModel.showMicrophonePermissionAlert) {
                Button("Open Settings") {
                    openSettings()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("To use voice input, please enable microphone access in Settings.")
            }
            .alert("Camera Access Required", isPresented: $showCameraPermissionAlert) {
                Button("Open Settings") {
                    openSettings()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("To take photos or scan documents, please enable camera access in Settings.")
            }
            .alert("Transcription Error", isPresented: showAudioError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.audioError ?? "An error occurred")
            }
            .alert("Attachment Error", isPresented: showAttachmentError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.attachmentError ?? "An error occurred")
            }
            .sheet(isPresented: $viewModel.showDocumentPicker) {
                DocumentPickerView(
                    allowedKinds: viewModel.currentModel.isMultimodal
                        ? [.documents, .images]
                        : [.documents],
                    allowsMultipleSelection: true,
                    onDocumentsPicked: { batch in
                        viewModel.addDocumentAttachments(batch)
                    }
                )
            }
            .sheet(isPresented: $viewModel.showPhotoPicker, onDismiss: processSelectedPhotos) {
                NavigationStack {
                    PhotosPicker(selection: $selectedPhotoItems, matching: .images, preferredItemEncoding: .current) {
                        Text("Select Photos")
                    }
                    .photosPickerStyle(.inline)
                    .navigationTitle("Select Photos")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") {
                                viewModel.showPhotoPicker = false
                            }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .fullScreenCover(isPresented: $viewModel.showCamera) {
                CameraPickerView { image in
                    if let data = image.jpegData(compressionQuality: CGFloat(Constants.Attachments.imageCompressionQuality)) {
                        viewModel.addImageAttachment(data: data, fileName: "Camera Photo.jpg")
                    }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $viewModel.showDocumentScanner, onDismiss: processDocumentScan) {
                DocumentScannerView { result in
                    pendingDocumentScan = result
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $viewModel.showAddSheet, onDismiss: {
                guard let action = pendingPickerAction else { return }
                pendingPickerAction = nil
                switch action {
                case .camera: requestCameraAccess(for: .camera)
                case .scan: requestCameraAccess(for: .scan)
                case .photos: viewModel.showPhotoPicker = true
                case .files: viewModel.showDocumentPicker = true
                }
            }) {
                AddToSheetView(
                    viewModel: viewModel,
                    isDarkMode: isDarkMode,
                    contextUsage: showContextIndicator ? contextUsage : nil,
                    onNewChat: showsNewChatAction ? {
                        viewModel.showAddSheet = false
                        startNewChatFromComposer()
                    } : nil,
                    onCamera: {
                        pendingPickerAction = .camera
                        viewModel.showAddSheet = false
                    },
                    onScan: {
                        pendingPickerAction = .scan
                        viewModel.showAddSheet = false
                    },
                    onPhotos: {
                        pendingPickerAction = .photos
                        viewModel.showAddSheet = false
                    },
                    onFiles: {
                        pendingPickerAction = .files
                        viewModel.showAddSheet = false
                    }
                )
                .environmentObject(authManager)
                .presentationDetents([
                    .height(
                        (showContextIndicator
                            ? Constants.AddToChatSheet.heightWithContext
                            : Constants.AddToChatSheet.height)
                            + (showsNewChatAction ? Constants.AddToChatSheet.newChatRowHeight : 0)
                            + (viewModel.researchOffered ? Constants.AddToChatSheet.researchRowHeight : 0)
                            + (viewModel.connectorsOffered ? Constants.AddToChatSheet.connectorsRowHeight : 0)
                    )
                ])
                .presentationBackground(Color.sheetBackground(isDarkMode: isDarkMode))
            }
            .sheet(isPresented: $viewModel.showRateLimitPaywall) {
                GatedPaywallView {
                    viewModel.showRateLimitPaywall = false
                }
                    .onDisappear {
                        Task {
                            await authManager.fetchSubscriptionStatus()
                        }
                    }
            }
            .sheet(isPresented: $viewModel.showModelSelectorSheet) {
                ModelSelectorSheetView(viewModel: viewModel, isDarkMode: isDarkMode)
                    .presentationDetents([.medium, .large])
                    .presentationBackground(Color.sheetBackground(isDarkMode: isDarkMode))
            }
    }

    private func creditPrompt(until: Date) -> some View {
        VStack(alignment: .leading) {
            Text(Constants.RateLimit.Credits.consentTitle)
                .font(.subheadline.weight(.semibold))
            Text(viewModel.creditsConsentMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let failure = viewModel.creditsFailure {
                Text(failure).font(.caption).foregroundStyle(accent.highlight)
            }
            HStack {
                Spacer()
                Button(Constants.RateLimit.Credits.declineLabel) {
                    viewModel.dismissedCreditLimit = until
                    viewModel.creditsFailure = nil
                }
                .foregroundStyle(.secondary)
                .buttonStyle(.bordered)
                Button(Constants.RateLimit.Credits.continueLabel) {
                    Task { await viewModel.useCredits(until: until) }
                }
                .buttonStyle(.borderedProminent)
                .tint(accent.primary)
                .foregroundStyle(accent.primaryForeground)
            }
            .disabled(viewModel.acceptingCredits)
        }
        .padding()
        .background(accent.highlight.opacity(Constants.Research.queueSteerBackgroundOpacity))
    }

    /// Small label shown with the input when remaining free requests are low
    @ViewBuilder
    private var rateLimitLabel: some View {
        if let reset = viewModel.credits?.until, reset > Date() {
            TimelineView(.explicit([Date(), reset])) { _ in
                usageNotice
            }
        } else {
            usageNotice
        }
    }

    @ViewBuilder
    private var usageNotice: some View {
        if viewModel.offersCredits, let offer = viewModel.credits, offer.until != viewModel.dismissedCreditLimit {
            creditPrompt(until: offer.until)
        } else if let creditsInUse = viewModel.creditsInUseNotice {
            Text(creditsInUse)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .modifier(RateLimitNoticeBackground(color: Color.secondary.opacity(0.06)))
                .transition(.opacity)
        } else if let rl = viewModel.rateLimit, rl.kind == .hourly, rl.exhausted {
            VStack(spacing: 2) {
                HStack {
                    Text("\(rl.usageWindow ?? "Usage") limit reached")
                    if viewModel.offersCredits {
                        Button(Constants.RateLimit.Credits.useLabel) { viewModel.dismissedCreditLimit = nil }
                            .buttonStyle(.plain)
                            .underline()
                    }
                    Button(isCheckingRateLimit ? Constants.RateLimit.checkingLabel : Constants.RateLimit.checkAgainLabel) {
                        isCheckingRateLimit = true
                        Task { @MainActor in
                            defer { isCheckingRateLimit = false }
                            await viewModel.checkRateLimit()
                        }
                    }
                    .buttonStyle(.plain)
                    .underline()
                    .disabled(isCheckingRateLimit)
                }
                if let unavailable = viewModel.creditsUnavailableNotice {
                    Text(unavailable)
                }
            }
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(accent.highlight)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .modifier(RateLimitNoticeBackground(color: accent.highlight.opacity(0.08)))
                .transition(.opacity)
        } else if let rl = viewModel.rateLimit, let remaining = rl.remaining, remaining <= Constants.RateLimit.warningThreshold {
            let isOutOfRequests = remaining <= 0
            Text(freeMessagesRemainingText(remaining))
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(isOutOfRequests ? accent.highlight : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .modifier(
                    RateLimitNoticeBackground(
                        color: isOutOfRequests ? accent.highlight.opacity(0.08) : Color.secondary.opacity(0.06)
                    )
                )
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: remaining)
                .onTapGesture {
                    if isOutOfRequests {
                        viewModel.showRateLimitPaywall = true
                    }
                }
                .accessibilityAddTraits(isOutOfRequests ? .isButton : [])
                .accessibilityHint(isOutOfRequests ? "Opens upgrade options" : "")
                .accessibilityAction {
                    if isOutOfRequests {
                        viewModel.showRateLimitPaywall = true
                    }
                }
        }
    }

    /// What the composer says about the account: why it cannot send, and a
    /// settings change that was not saved.
    @ViewBuilder
    private var accountNotices: some View {
        sendBlockNotice
        settingsSaveNotice
    }

    /// A settings change, made in the composer or elsewhere, that was not
    /// saved and was taken back.
    @ViewBuilder
    private var settingsSaveNotice: some View {
        if profileManager.saveError != nil {
            HStack(spacing: 6) {
                Text("Your settings change was not saved")
                Button("OK") { profileManager.saveError = nil }
                    .buttonStyle(.plain)
                    .underline()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(accent.highlight)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .modifier(RateLimitNoticeBackground(color: accent.highlight.opacity(0.08)))
            .transition(.opacity)
        }
    }

    /// Dictation still on its way to the composer: recordings transcribed
    /// again, or ones that could not be, which wait for the user.
    @ViewBuilder
    private var dictationNotice: some View {
        if viewModel.dictationFailed > 0 {
            HStack(spacing: 6) {
                Text("Couldn't transcribe part of your dictation")
                Button("Try again") { viewModel.retryDictation() }
                    .buttonStyle(.plain)
                    .underline()
                Button("Discard") { viewModel.discardFailedDictation() }
                    .buttonStyle(.plain)
                    .underline()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(accent.highlight)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .modifier(RateLimitNoticeBackground(color: accent.highlight.opacity(0.08)))
            .transition(.opacity)
        } else if viewModel.dictationRetrying > 0 {
            Text("Part of your dictation is taking longer to transcribe")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .modifier(RateLimitNoticeBackground(color: Color.secondary.opacity(0.06)))
                .transition(.opacity)
        }
    }

    /// Says why the open chat cannot send: its chats are locked until the
    /// key is unlocked, the account could not load, or, once there is a
    /// draft, the chat service is still connecting.
    @ViewBuilder
    private var sendBlockNotice: some View {
        if viewModel.canUseCurrentChatActions, let block = viewModel.sendBlock, block != .loading || hasDraftContent {
            HStack(spacing: 6) {
                switch block {
                case .locked:
                    Text("Unlock your chats to send messages")
                    Button(isUnlockingChats ? "Unlocking…" : "Unlock") {
                        isUnlockingChats = true
                        Task { @MainActor in
                            defer { isUnlockingChats = false }
                            await viewModel.reattemptPasskeyRecovery()
                        }
                    }
                    .buttonStyle(.plain)
                    .underline()
                    .disabled(isUnlockingChats)
                case .failed:
                    Text("Couldn't connect to the chat service")
                    Button("Retry") { viewModel.retryClientSetup() }
                        .buttonStyle(.plain)
                        .underline()
                case .loading:
                    Text("Connecting…")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(block == .loading ? .secondary : accent.highlight)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .modifier(RateLimitNoticeBackground(color: block == .loading ? Color.secondary.opacity(0.06) : accent.highlight.opacity(0.08)))
            .transition(.opacity)
        }
    }

    /// The indicator is hidden on a blank chat, matching the webapp's
    /// welcome screen behavior.
    private var showContextIndicator: Bool {
        viewModel.currentChat?.contextUsage != nil
    }

    /// The conversation's context usage, as the chat service reports it
    /// against the model's budget.
    private var contextUsage: ContextUsage {
        viewModel.currentChat?.contextUsage ?? ContextUsage(percentage: 0, usedTokens: 0, limitTokens: 0)
    }

    @ViewBuilder
    private var messageComposerContent: some View {
        let showsAudioWaveform = viewModel.isRecording || isTranscribingAudio
        VStack(spacing: 0) {
            if shouldShowComposerText(hasDraftText: messageTextHasNonWhitespace, showsAudioWaveform: showsAudioWaveform) {
                messageTextEditor
                    .transition(.opacity)
            }
            if showsAudioWaveform {
                AudioRecordingWaveformView(recordingService: viewModel.audioRecorder)
                    .frame(height: Layout.minimumHeight)
                    .padding(.horizontal)
                    .transition(.opacity)
            }
        }
    }

    private var composerPlaceholderText: String {
        if (viewModel.currentChat?.messages.isEmpty ?? true) && !viewModel.isOpeningChat {
            return "How can I help you?"
        }
        if canSteerDraft {
            return Constants.Research.steerPlaceholder
        }
        return "Reply to Al..."
    }

    /// Shared between the iOS 26 and pre-26 input layouts so the editor's
    /// growing list of paste/send hooks stays defined in one place.
    private var messageTextEditor: some View {
        CustomTextEditor(text: $messageText,
                         placeholderText: composerPlaceholderText,
                         shouldFocusInput: viewModel.shouldFocusInput,
                         handle: editorHandle,
                         allowsImagePaste: !isEditingMessage && viewModel.currentModel.isMultimodal,
                         rejectsAttachmentPaste: isEditingMessage,
                         onFocusHandled: { viewModel.shouldFocusInput = false },
                         onSendMessage: submitEditorText,
                         onPasteImage: isEditingMessage ? nil : { data, fileName in viewModel.addImageAttachment(data: data, fileName: fileName) },
                         onPasteFile: isEditingMessage ? nil : { handle in viewModel.addDocumentAttachment(handle: handle) },
                         onPasteFileError: { message in viewModel.attachmentError = message })
            .chatTextSize(chatTextSize)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                textHeight = height
            }
            .padding(.horizontal)
    }

    private var inputContent: some View {
        ZStack(alignment: .bottom) {
            if let status = viewModel.voiceStatus {
                VoiceCallControls(status: status, viewModel: viewModel)
                    .zIndex(1)
                    .transition(VoiceTransition.rise(reduceMotion: reduceMotion))
            } else {
                standardInputContent
                    .transition(reduceMotion ? .opacity : .scale(scale: Constants.Voice.Transition.scale, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(VoiceTransition.animation(reduceMotion: reduceMotion), value: viewModel.voiceStatus != nil)
    }

    @ViewBuilder
    private var standardInputContent: some View {
        if #available(iOS 26, *) {
            // iOS 26+ with liquid glass effect
            VStack(spacing: 4) {
                // Host both interactive glass effects (the input container and
                // the send button) in one container so their gravity-well anchor
                // views attach here instead of directly under the hosting
                // controller's view, which UIKit warns against for hosted cells.
                GlassEffectContainer {
                VStack(spacing: 0) {
                rateLimitLabel

                accountNotices

                dictationNotice

                steeringStatusNotice

                pendingQuotePreview

                // Attachment preview bar
                if !viewModel.pendingAttachments.isEmpty {
                    AttachmentPreviewBar(
                        attachments: viewModel.pendingAttachments,
                        thumbnails: viewModel.pendingImageThumbnails,
                        preview: viewModel.pendingFilePreview,
                        onRemove: { id in viewModel.removePendingAttachment(id: id) }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }

                if isEditingMessage {
                    messageEditHeader
                }

                // Text input area
                messageComposerContent

                // Bottom row with action buttons
                composerActionRow
            }
            .clipShape(RoundedRectangle(cornerRadius: Layout.inputCornerRadius))
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: Layout.inputCornerRadius))
            }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, inputBottomPadding)
        } else {
            // Older iOS with material effect
            VStack(spacing: 4) {
                VStack(spacing: 0) {
                rateLimitLabel

                accountNotices

                dictationNotice

                steeringStatusNotice

                pendingQuotePreview

                // Attachment preview bar
                if !viewModel.pendingAttachments.isEmpty {
                    AttachmentPreviewBar(
                        attachments: viewModel.pendingAttachments,
                        thumbnails: viewModel.pendingImageThumbnails,
                        preview: viewModel.pendingFilePreview,
                        onRemove: { id in viewModel.removePendingAttachment(id: id) }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }

                if isEditingMessage {
                    messageEditHeader
                }

                // Text input area
                messageComposerContent

                // Bottom row with action buttons
                composerActionRow
            }
            .background {
                RoundedRectangle(cornerRadius: Layout.inputCornerRadius)
                    .fill(.thickMaterial)
            }
            .clipShape(RoundedRectangle(cornerRadius: Layout.inputCornerRadius))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, inputBottomPadding)
        }
    }

    /// Subtle status line while a live Bunker steering note is in flight.
    @ViewBuilder
    private var steeringStatusNotice: some View {
        if viewModel.isSendingBunkerSteer {
            Text(Constants.Bunker.steerSendingStatus)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
        }
    }

    /// The quote the next message is sent with, above what else it holds.
    @ViewBuilder
    private var pendingQuotePreview: some View {
        if let quote = viewModel.pendingQuote {
            PendingQuoteView(quote: quote, onRemove: viewModel.removePendingQuote)
                .padding(.horizontal, 12)
                .padding(.top, 8)
        }
    }

    private var inputBottomPadding: CGFloat {
        if isKeyboardVisible {
            return 12
        }
        if horizontalSizeClass == .regular {
            return Constants.UI.regularWidthInputBottomPadding
        }
        return 0
    }

    private var messageEditHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("Editing this message will restart the conversation from this point.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Button(action: cancelMessageEdit) {
                    Image(tinfoil: .xmark)
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .accessibleHitTarget()
                .accessibilityLabel("Cancel edit")
                .accessibilityHint("Restores your previous draft")
            }

            if !viewModel.pendingAttachments.isEmpty {
                Text("Remove pending attachments before saving this edit.")
                    .font(.caption)
                    .foregroundColor(accent.highlight)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.secondary.opacity(0.1))
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    private var composerActionRow: some View {
        HStack(spacing: Constants.UI.composerActionSpacing) {
            if !isEditingMessage {
                attachButton
            }
            modelSelectorButton
            modelControlsSelector
            researchChip
            Spacer(minLength: 0)
            steerPill
            if offersConversation {
                if showAudioButton { conversationMicrophone }
                if !showStopAction && !showsSteerPill { voiceButton }
                if hasSubmittableContent || showStopAction { trailingActionButton }
            } else {
                microphoneButton
                trailingActionButton
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var steerPill: some View {
        if showsSteerPill {
            let isBunker = viewModel.activeSteerKind == .bunker
            Button(action: submitSteerDraft) {
                HStack(spacing: Constants.Research.queueSteerLabelSpacing) {
                    Image(tinfoil: isBunker ? Constants.Bunker.icon : Constants.Research.icon)
                        .font(.system(size: Constants.Research.composerSteerIconSize, weight: .semibold))
                    Text(Constants.Research.steerActionLabel)
                        .font(.system(size: Constants.Research.queueSteerFontSize, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(accent.highlight)
                .padding(.horizontal, Constants.Research.composerSteerHorizontalPadding)
                .padding(.vertical, Constants.Research.composerSteerVerticalPadding)
                .background(
                    Capsule()
                        .fill(accent.primary.opacity(Constants.Research.queueSteerBackgroundOpacity))
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    accent.highlight.opacity(Constants.Research.composerSteerBorderOpacity),
                                    lineWidth: Constants.Research.composerSteerBorderWidth
                                )
                        )
                )
                .accessibleHitTarget(minSize: Constants.Research.queueSteerHitTargetSize)
            }
            .buttonStyle(.plain)
            .disabled(showsRecordingState || isTranscribingAudio)
            .opacity(showsRecordingState || isTranscribingAudio ? Constants.Research.queueSteerDisabledOpacity : 1)
            .accessibilityLabel(isBunker ? Constants.Bunker.steerAccessibilityLabel : Constants.Research.steerAccessibilityLabel)
        }
    }

    private func submitSteerDraft() {
        guard !showsRecordingState, !isTranscribingAudio else { return }
        guard viewModel.steerResearch(text: messageText) else { return }
        HapticFeedback.trigger(.messageSent)
        messageText = ""
        editorHandle.clearDraft()
        textHeight = Layout.defaultHeight
    }

    private var voiceButton: some View {
        Button(action: viewModel.requestVoice) {
            Image(tinfoil: .soundWave)
                .font(.body.weight(.medium))
                .foregroundStyle(voiceIsPrimary ? accent.primaryForeground : Color.secondary)
                .frame(width: Constants.Audio.recordingButtonDiameter, height: Constants.Audio.recordingButtonDiameter)
                .background(voiceIsPrimary ? accent.primary : Color.clear, in: Circle())
                .frame(width: Constants.Audio.recordingButtonHitTargetSize, height: Constants.Audio.recordingButtonHitTargetSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.canRequestVoice || showsRecordingState || isTranscribingAudio)
        .accessibilityLabel("Start voice conversation")
        .padding(.trailing, voiceIsPrimary ? 8 : 0)
    }

    private var conversationMicrophone: some View {
        ZStack {
            Group {
                if isTranscribingAudio {
                    ProgressView().controlSize(.small)
                } else {
                    Image(tinfoil: voiceSymbol)
                        .font(.system(size: Constants.Audio.recordingButtonIconPointSize))
                        .foregroundStyle(showsRecordingState ? Color.red : Color.secondary)
                }
            }
            .opacity(isFloatingRecordingBubbleVisible ? 0 : 1)
            .accessibilityHidden(true)
            HoldToRecordControl(
                isEnabled: !isTranscribingAudio && (showsRecordingState || viewModel.canRecordInCurrentChat),
                allowsHoldToRecord: allowsHoldToRecord,
                reduceMotion: reduceMotion,
                accessibilityLabel: showsRecordingState ? "Stop recording" : "Dictate message",
                accessibilityValue: isTranscribingAudio ? "Transcribing" : "",
                onTap: handleAudioButtonTap,
                onHoldBegan: beginHoldToRecord,
                onHoldEnded: endHoldToRecord,
                onBubbleVisibilityChanged: { isFloatingRecordingBubbleVisible = $0 }
            )
        }
        .frame(width: Constants.Audio.recordingButtonHitTargetSize, height: Constants.Audio.recordingButtonHitTargetSize)
    }

    private var showsNewChatAction: Bool {
        authManager.isAuthenticated
            && viewModel.activeProject == nil
            && !(viewModel.currentChat?.isBlankChat ?? true)
            && !viewModel.messages.isEmpty
            && viewModel.canUseCurrentChatActions
    }

    private func startNewChatFromComposer() {
        guard showsNewChatAction else { return }
        HapticFeedback.trigger(.impact(.medium))
        viewModel.createNewChat()
        messageText = ""
        editorHandle.clearDraft()
        textHeight = Layout.defaultHeight
    }

    @ViewBuilder
    private var attachButton: some View {
        Image(tinfoil: .plus)
            .font(.system(size: 20))
            .foregroundColor(.secondary)
            .frame(width: 24, height: 24)
            .accessibleHitTarget()
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.showAddSheet = true
            }
            .onLongPressGesture(minimumDuration: Constants.AddToChatSheet.newChatLongPressDuration) {
                if showsNewChatAction {
                    startNewChatFromComposer()
                } else {
                    viewModel.showAddSheet = true
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Add to chat")
            .accessibilityHint(showsNewChatAction ? Constants.AddToChatSheet.newChatLongPressHint : "")
            .accessibilityActions {
                if showsNewChatAction {
                    Button(Constants.AddToChatSheet.newChatLabel, action: startNewChatFromComposer)
                }
            }
            .padding(.leading, 8)
    }

    /// Per-model controls beside the picker: the intelligence slider for Auto,
    /// the reasoning controls for models that expose them, nothing otherwise.
    @ViewBuilder
    private var modelControlsSelector: some View {
        if viewModel.currentModel.isAuto {
            AutoIntelligenceSelector(intelligence: $viewModel.autoIntelligence)
                .padding(.leading, 4)
        } else if viewModel.currentModel.isReasoningModel {
            ReasoningEffortSelector(
                supportsEffort: viewModel.currentModel.supportsReasoningEffort,
                supportsToggle: viewModel.currentModel.supportsThinkingToggle,
                reasoningEffort: Binding(
                    get: { viewModel.effectiveReasoningEffort },
                    set: { viewModel.setReasoningEffort($0) }
                ),
                thinkingEnabled: Binding(
                    get: { viewModel.effectiveThinkingEnabled },
                    set: { viewModel.setThinkingEnabled($0) }
                )
            )
            .padding(.leading, 4)
        }
    }

    /// Says deep research is on for the open chat; tapping it turns it off.
    /// The label gives way to the icon alone where the row has no room for it.
    @ViewBuilder
    private var researchChip: some View {
        if viewModel.isResearchEnabled {
            Button {
                viewModel.setResearchEnabled(false)
            } label: {
                ViewThatFits(in: .horizontal) {
                    researchChipLabel(showsText: true)
                    researchChipLabel(showsText: false)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Constants.Research.label)
            .accessibilityValue("On")
            .accessibilityHint("Turns deep research off")
            .padding(.leading, 4)
        }
    }

    private func researchChipLabel(showsText: Bool) -> some View {
        HStack(spacing: 4) {
            Image(tinfoil: Constants.Research.icon)
                .font(.system(size: 12, weight: .semibold))
            if showsText {
                Text(Constants.Research.label)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundColor(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.12))
        .clipShape(Capsule())
    }

    /// Collapsed picker label: "Auto · <level>" for Auto, else the model name.
    private var currentModelLabel: String {
        viewModel.currentModel.collapsedPickerLabel(autoIntelligence: viewModel.autoIntelligence)
    }

    /// The picker label. For Auto, every level label is laid out invisibly
    /// behind the visible one so the capsule keeps the widest label's width
    /// and the input bar does not shift as the slider moves.
    @ViewBuilder
    private var modelSelectorLabel: some View {
        let font = Font.system(size: 12, weight: .semibold)
        if viewModel.currentModel.isAuto {
            ZStack {
                ForEach(AutoIntelligence.allCases, id: \.self) { level in
                    Text(level.displayName)
                        .font(font)
                        .hidden()
                }
                Text(currentModelLabel)
                    .font(font)
            }
        } else {
            Text(currentModelLabel)
                .font(font)
        }
    }

    @ViewBuilder
    private var modelSelectorButton: some View {
        Button {
            viewModel.showModelSelectorSheet = true
        } label: {
            HStack(spacing: 4) {
                modelSelectorLabel
                Image(tinfoil: .chevronUpDown)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundColor(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.12))
            .clipShape(Capsule())
        }
        .disabled(viewModel.isLoading)
        .accessibilityLabel("Model")
        .accessibilityValue(currentModelLabel)
        .accessibilityHint("Changes the AI model")
        .padding(.leading, 4)
        .layoutPriority(Constants.UI.modelSelectorLayoutPriority)
    }

    @ViewBuilder
    private var microphoneButton: some View {
        if trailingAction.showsSeparateMicrophone(
            showAudioButton: showAudioButton,
            hasDraftContent: hasDraftContent,
            isEditingMessage: isEditingMessage
        ) {
            Button(action: handleAudioButtonTap) {
                Group {
                    if isTranscribingAudio {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(tinfoil: showsRecordingState ? .stop : Constants.Audio.microphoneIcon)
                            .font(.system(size: Constants.Audio.recordingButtonIconPointSize))
                    }
                }
                .frame(
                    width: Constants.Audio.recordingButtonHitTargetSize,
                    height: Constants.Audio.recordingButtonHitTargetSize
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(showsRecordingState ? Color.red : Color.secondary)
            .disabled(shouldDisableSeparateMicrophone(
                canUseAudioInput: viewModel.canUseAudioInput,
                canGenerateInCurrentChat: viewModel.canGenerateInCurrentChat,
                canSendInCurrentContext: viewModel.canRecordInCurrentChat,
                isEditingMessage: isEditingMessage,
                isRecording: viewModel.isRecording,
                isTranscribing: isTranscribingAudio
            ))
            .accessibilityLabel(showsRecordingState ? "Stop recording" : "Voice input")
            .accessibilityValue(isTranscribingAudio ? "Transcribing" : "")
            .accessibilityHint(
                showsRecordingState ? "Stops recording and adds the transcription" : "Adds a recording to your message"
            )
        }
    }

    /// UIKit owns the complete touch lifecycle here. Its long-press
    /// recognizer and floating window-level bubble avoid SwiftUI's input
    /// layout, clipping, and coordinate-space changes during the gesture.
    @ViewBuilder
    private var trailingActionButton: some View {
        ZStack {
            styledTrailingActionContent
                .opacity(isFloatingRecordingBubbleVisible ? 0 : 1)
                .accessibilityHidden(true)

            HoldToRecordControl(
                isEnabled: !isTrailingActionDisabled,
                allowsHoldToRecord: allowsTrailingHoldToRecord,
                reduceMotion: reduceMotion,
                accessibilityLabel: trailingActionAccessibilityLabel,
                accessibilityValue: isTranscribingAudio ? "Transcribing" : "",
                onTap: handleTrailingActionTap,
                onHoldBegan: beginHoldToRecord,
                onHoldEnded: endHoldToRecord,
                onBubbleVisibilityChanged: { isFloatingRecordingBubbleVisible = $0 }
            )
            .frame(
                width: Constants.Audio.recordingButtonHitTargetSize,
                height: Constants.Audio.recordingButtonHitTargetSize
            )
        }
        .frame(
            width: Constants.Audio.recordingButtonHitTargetSize,
            height: Constants.Audio.recordingButtonHitTargetSize
        )
        .opacity(isTrailingActionDisabled ? 0.6 : 1.0)
        .allowsHitTesting(!isTrailingActionDisabled)
        .padding(.trailing, 8)
    }

    private var allowsHoldToRecord: Bool {
        viewModel.canUseAudioInput
            && viewModel.canRecordInCurrentChat
            && !viewModel.isRecording
            && !isTranscribingAudio
    }

    /// Holding to record is offered only while the trailing button has the
    /// voice role. Holding send or stop keeps meaning send or stop.
    private var allowsTrailingHoldToRecord: Bool {
        allowsHoldToRecord && trailingAction == .voice
    }

    @ViewBuilder
    private var styledTrailingActionContent: some View {
        if #available(iOS 26, *) {
            trailingActionIcon
                .frame(width: 24, height: 24)
                .foregroundColor(trailingActionForegroundColor)
                .padding(4)
                .glassEffect(.regular.tint(trailingActionBackgroundColor).interactive(), in: .circle)
        } else {
            ZStack {
                Circle()
                    .fill(trailingActionBackgroundColor)
                    .frame(width: 32, height: 32)

                trailingActionIcon
                    .foregroundColor(trailingActionForegroundColor)
            }
        }
    }

    private func endHoldToRecord() {
        guard isHoldToRecordActive else { return }
        isHoldToRecordActive = false
        let startTask = holdToRecordStartTask
        holdToRecordStartTask = nil
        Task {
            // The recorder starts asynchronously (permission prompt,
            // session setup), so wait for the startup to finish before
            // stopping; otherwise a fast release finds nothing to stop
            // and the recording outlives the hold.
            await startTask?.value
            finishRecording()
        }
    }

    /// A transcription captured by holding appends to whatever the draft
    /// already holds, so a drafted message can still be extended by voice.
    private func beginHoldToRecord() -> Bool {
        guard allowsHoldToRecord else { return false }
        HapticFeedback.trigger(.recordingStarted)
        isHoldToRecordActive = true
        holdToRecordStartTask = Task {
            await viewModel.startAudioRecording()
        }
        return true
    }

    private func handleTrailingActionTap() {
        if isHoldToRecordActive { return }
        if trailingAction == .voice {
            handleAudioButtonTap()
        } else if isEditingMessage {
            saveMessageEdit()
        } else {
            sendOrCancelMessage()
        }
    }

    private func handleMessageEditSessionChange(_ session: MessageEditSession?) {
        guard let session else {
            guard activeMessageEditSessionID != nil else { return }
            let restoredDraft = activeMessageEditChatID == viewModel.currentChat?.id
                ? preservedMessageDraft ?? ""
                : ""
            activeMessageEditSessionID = nil
            activeMessageEditChatID = nil
            preservedMessageDraft = nil
            editorHandle.replaceDraft(restoredDraft)
            messageText = restoredDraft
            return
        }
        guard activeMessageEditSessionID != session.id else { return }
        if activeMessageEditSessionID == nil {
            preservedMessageDraft = messageText
        }
        activeMessageEditSessionID = session.id
        activeMessageEditChatID = session.chatId
        editorHandle.replaceDraft(session.originalContent)
        messageText = session.originalContent
        viewModel.shouldFocusInput = true
    }

    private func handleChatChange(_ chatId: String?) {
        guard activeMessageEditSessionID != nil,
              activeMessageEditChatID != chatId else { return }
        activeMessageEditSessionID = nil
        activeMessageEditChatID = nil
        preservedMessageDraft = nil
        editorHandle.replaceDraft("")
        messageText = ""
        textHeight = Layout.defaultHeight
        viewModel.cancelMessageEdit()
    }

    private func cancelMessageEdit() {
        let restoredDraft = activeMessageEditChatID == viewModel.currentChat?.id
            ? preservedMessageDraft ?? ""
            : ""
        activeMessageEditSessionID = nil
        activeMessageEditChatID = nil
        preservedMessageDraft = nil
        editorHandle.replaceDraft(restoredDraft)
        messageText = restoredDraft
        viewModel.cancelMessageEdit()
    }

    private func saveMessageEdit() {
        guard submitEditorText(messageText) else { return }
        editorHandle.clearDraft()
        textHeight = Layout.defaultHeight
    }

    private func submitEditorText(_ text: String) -> Bool {
        guard !showsRecordingState, !isTranscribingAudio else { return false }
        guard isEditingMessage else {
            return send(text)
        }
        guard viewModel.saveMessageEdit(newContent: text) else { return false }
        HapticFeedback.trigger(.messageSent)
        activeMessageEditSessionID = nil
        activeMessageEditChatID = nil
        preservedMessageDraft = nil
        messageText = ""
        return true
    }

    private func sendOrCancelMessage() {
        if showStopAction {
            viewModel.cancelGeneration()
        } else if hasSubmittableContent {
            // Only clear the input when the message was actually sent or
            // queued; a rejected draft (full queue, rate limit) stays put.
            if send(messageText) {
                messageText = ""
                editorHandle.clearDraft()
                textHeight = Layout.defaultHeight
            }
        }
    }

    /// Sends a message, with a tap the user feels once the chat takes it.
    private func send(_ text: String) -> Bool {
        guard viewModel.sendMessage(text: text) else { return false }
        HapticFeedback.trigger(.messageSent)
        return true
    }

    private func processSelectedPhotos() {
        let items = selectedPhotoItems
        selectedPhotoItems = []
        for (index, item) in items.enumerated() {
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let ext = HarnessUploads.imageType(of: data)?.preferredFilenameExtension ?? "jpg"
                    let fileName = items.count > 1 ? "Photo \(index + 1).\(ext)" : "Photo.\(ext)"
                    viewModel.addImageAttachment(data: data, fileName: fileName)
                }
            }
        }
    }

    private func handleAudioButtonTap() {
        if viewModel.isRecording {
            finishRecording()
        } else {
            Task {
                await viewModel.startAudioRecording()
            }
        }
    }

    private func finishRecording() {
        guard viewModel.isRecording else { return }
        viewModel.stopAudioRecording()
    }

    /// The open chat's dictated text joins whatever the draft already holds,
    /// as each recording is transcribed, while the chat can take a message.
    private func insertDictatedText() {
        guard viewModel.canGenerateInCurrentChat else { return }
        for transcription in viewModel.takeDictatedText() {
            if !hasNonWhitespaceContent(messageText) {
                messageText = transcription
            } else {
                messageText += " " + transcription
            }
        }
        messageTextHasNonWhitespace = hasNonWhitespaceContent(messageText)
    }

    /// A message that was not sent comes back to the composer, ahead of what
    /// was typed since, once the composer no longer edits a message.
    private func insertReturnedDraft() {
        guard activeMessageEditSessionID == nil, let returned = viewModel.takeReturnedDraft() else { return }
        let draft = composerDraft(returning: returned, before: messageText)
        editorHandle.replaceDraft(draft)
        messageText = draft
    }

    private func processDocumentScan() {
        defer {
            pendingDocumentScan = nil
            documentScanContext = nil
        }
        guard let result = pendingDocumentScan,
              let context = documentScanContext,
              context.chatId == viewModel.currentChat?.id,
              context.accountId == authManager.localUserId else { return }
        switch result {
        case .success(let scan):
            viewModel.addScannedDocument(scan)
        case .failure(let error):
            viewModel.attachmentError = "Could not scan the document: \(error.localizedDescription)"
        }
    }

    private func requestCameraAccess(for action: PickerAction) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            presentCamera(for: action)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        presentCamera(for: action)
                    } else {
                        showCameraPermissionAlert = true
                    }
                }
            }
        case .denied, .restricted:
            showCameraPermissionAlert = true
        @unknown default:
            showCameraPermissionAlert = true
        }
    }

    private func presentCamera(for action: PickerAction) {
        guard viewModel.canUseCurrentChatActions, viewModel.currentModel.isMultimodal else { return }
        switch action {
        case .camera:
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
            viewModel.showCamera = true
        case .scan:
            guard VNDocumentCameraViewController.isSupported else { return }
            pendingDocumentScan = nil
            documentScanContext = (viewModel.currentChat?.id, authManager.localUserId)
            viewModel.showDocumentScanner = true
        case .photos, .files:
            break
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

private struct HoldToRecordControl: UIViewRepresentable {
    let isEnabled: Bool
    let allowsHoldToRecord: Bool
    let reduceMotion: Bool
    let accessibilityLabel: String
    let accessibilityValue: String
    let onTap: () -> Void
    let onHoldBegan: () -> Bool
    let onHoldEnded: () -> Void
    let onBubbleVisibilityChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> HoldToRecordTouchView {
        let view = HoldToRecordTouchView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: HoldToRecordTouchView, context: Context) {
        context.coordinator.configure(
            isEnabled: isEnabled,
            allowsHoldToRecord: allowsHoldToRecord,
            reduceMotion: reduceMotion,
            accessibilityLabel: accessibilityLabel,
            accessibilityValue: accessibilityValue,
            onTap: onTap,
            onHoldBegan: onHoldBegan,
            onHoldEnded: onHoldEnded,
            onBubbleVisibilityChanged: onBubbleVisibilityChanged
        )
    }

    static func dismantleUIView(_ uiView: HoldToRecordTouchView, coordinator: Coordinator) {
        coordinator.cancelActiveInteraction()
    }

    final class Coordinator: NSObject {
        private weak var sourceView: HoldToRecordTouchView?
        private weak var sourceWindow: UIWindow?
        private var bubbleView: FloatingRecordingBubbleView?
        private var tapRecognizer: UITapGestureRecognizer?
        private var longPressRecognizer: UILongPressGestureRecognizer?
        private var isEnabled = true
        private var allowsHoldToRecord = false
        private var reduceMotion = false
        private var isHoldActive = false
        private var isReturningBubble = false
        private var sourceCenterInWindow = CGPoint.zero
        private var holdStartLocationInWindow = CGPoint.zero
        private var onTap: () -> Void = {}
        private var onHoldBegan: () -> Bool = { false }
        private var onHoldEnded: () -> Void = {}
        private var onBubbleVisibilityChanged: (Bool) -> Void = { _ in }

        func attach(to view: HoldToRecordTouchView) {
            sourceView = view
            view.backgroundColor = .clear
            view.isOpaque = false
            view.isAccessibilityElement = true
            view.onAccessibilityActivate = { [weak self] in
                self?.activateTap() ?? false
            }

            let longPress = UILongPressGestureRecognizer(
                target: self,
                action: #selector(handleLongPress(_:))
            )
            longPress.minimumPressDuration = Constants.Audio.holdToRecordMinimumPressSeconds
            longPress.allowableMovement = .greatestFiniteMagnitude
            view.addGestureRecognizer(longPress)
            longPressRecognizer = longPress

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            tap.require(toFail: longPress)
            view.addGestureRecognizer(tap)
            tapRecognizer = tap
        }

        func configure(
            isEnabled: Bool,
            allowsHoldToRecord: Bool,
            reduceMotion: Bool,
            accessibilityLabel: String,
            accessibilityValue: String,
            onTap: @escaping () -> Void,
            onHoldBegan: @escaping () -> Bool,
            onHoldEnded: @escaping () -> Void,
            onBubbleVisibilityChanged: @escaping (Bool) -> Void
        ) {
            self.isEnabled = isEnabled
            self.allowsHoldToRecord = allowsHoldToRecord
            self.reduceMotion = reduceMotion
            self.onTap = onTap
            self.onHoldBegan = onHoldBegan
            self.onHoldEnded = onHoldEnded
            self.onBubbleVisibilityChanged = onBubbleVisibilityChanged

            sourceView?.accessibilityLabel = accessibilityLabel
            sourceView?.accessibilityValue = accessibilityValue
            updateAccessibilityTraits()
            updateInteractionState()
        }

        @objc private func handleTap() {
            _ = activateTap()
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                beginHold(using: recognizer)
            case .changed:
                moveBubble(using: recognizer)
            case .ended, .cancelled, .failed:
                finishHold()
            default:
                break
            }
        }

        private func activateTap() -> Bool {
            guard isEnabled, !isReturningBubble, !isHoldActive else { return false }
            onTap()
            return true
        }

        private func beginHold(using recognizer: UILongPressGestureRecognizer) {
            guard isEnabled,
                  allowsHoldToRecord,
                  !isHoldActive,
                  !isReturningBubble,
                  let sourceView,
                  let window = sourceView.window,
                  onHoldBegan() else { return }

            isHoldActive = true
            sourceWindow = window
            sourceCenterInWindow = sourceView.convert(
                CGPoint(x: sourceView.bounds.midX, y: sourceView.bounds.midY),
                to: window
            )
            holdStartLocationInWindow = recognizer.location(in: window)

            let bubble = FloatingRecordingBubbleView(reduceMotion: reduceMotion)
            bubble.center = sourceCenterInWindow
            bubble.transform = CGAffineTransform(
                scaleX: Constants.Audio.recordingButtonScale,
                y: Constants.Audio.recordingButtonScale
            )
            window.addSubview(bubble)
            bubbleView = bubble
            onBubbleVisibilityChanged(true)
            bubble.startPulsing()
            updateInteractionState()
        }

        private func moveBubble(using recognizer: UILongPressGestureRecognizer) {
            guard isHoldActive, let sourceWindow, let bubbleView else { return }
            let location = recognizer.location(in: sourceWindow)
            bubbleView.center = CGPoint(
                x: sourceCenterInWindow.x + location.x - holdStartLocationInWindow.x,
                y: sourceCenterInWindow.y + location.y - holdStartLocationInWindow.y
            )
        }

        private func finishHold() {
            guard isHoldActive else { return }
            isHoldActive = false
            isReturningBubble = true
            onHoldEnded()
            updateInteractionState()

            guard let bubbleView else {
                completeBubbleReturn()
                return
            }

            bubbleView.stopPulsing()
            let animations = {
                bubbleView.center = self.sourceCenterInWindow
                bubbleView.transform = .identity
            }
            let completion: (Bool) -> Void = { [weak self] _ in
                self?.completeBubbleReturn()
            }

            if reduceMotion {
                animations()
                completion(true)
            } else {
                UIView.animate(
                    withDuration: Constants.Audio.recordingButtonReturnDuration,
                    delay: 0,
                    usingSpringWithDamping: Constants.Audio.recordingButtonReturnDamping,
                    initialSpringVelocity: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction],
                    animations: animations,
                    completion: completion
                )
            }
        }

        private func completeBubbleReturn() {
            guard isReturningBubble else { return }
            bubbleView?.removeFromSuperview()
            bubbleView = nil
            sourceWindow = nil
            isReturningBubble = false
            onBubbleVisibilityChanged(false)
            updateInteractionState()
        }

        func cancelActiveInteraction() {
            guard isHoldActive || isReturningBubble else { return }
            let endsHold = isHoldActive
            isHoldActive = false
            bubbleView?.removeFromSuperview()
            bubbleView = nil
            sourceWindow = nil
            isReturningBubble = false
            // SwiftUI owns the view's state exclusively during dismantling.
            Task { @MainActor [onHoldEnded, onBubbleVisibilityChanged] in
                if endsHold { onHoldEnded() }
                onBubbleVisibilityChanged(false)
            }
        }

        private func updateInteractionState() {
            let acceptsInput = isEnabled && !isReturningBubble
            sourceView?.isUserInteractionEnabled = acceptsInput
            tapRecognizer?.isEnabled = acceptsInput
            longPressRecognizer?.isEnabled = acceptsInput && (allowsHoldToRecord || isHoldActive)
        }

        private func updateAccessibilityTraits() {
            var traits: UIAccessibilityTraits = [.button]
            if !isEnabled {
                traits.insert(.notEnabled)
            }
            sourceView?.accessibilityTraits = traits
        }
    }
}

private final class HoldToRecordTouchView: UIView {
    var onAccessibilityActivate: (() -> Bool)?

    override func accessibilityActivate() -> Bool {
        onAccessibilityActivate?() ?? false
    }
}

private final class FloatingRecordingBubbleView: UIView {
    private static let pulseAnimationKey = "recordingPulse"

    private let circleView = UIView()
    private let iconView = UIImageView()
    private let reduceMotion: Bool

    init(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        super.init(
            frame: CGRect(
                origin: .zero,
                size: CGSize(
                    width: Constants.Audio.recordingButtonDiameter,
                    height: Constants.Audio.recordingButtonDiameter
                )
            )
        )
        isUserInteractionEnabled = false
        isAccessibilityElement = false

        circleView.frame = bounds
        circleView.backgroundColor = .systemRed
        circleView.layer.cornerRadius = Constants.Audio.recordingButtonDiameter / 2
        addSubview(circleView)

        let configuration = UIImage.SymbolConfiguration(
            pointSize: Constants.Audio.recordingButtonIconPointSize,
            weight: .semibold
        )
        iconView.image = UIImage(tinfoil: .stop, with: configuration)
        iconView.tintColor = .white
        iconView.contentMode = .center
        iconView.frame = circleView.bounds
        circleView.addSubview(iconView)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func startPulsing() {
        guard !reduceMotion else { return }
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 1
        pulse.toValue = Constants.Audio.recordingButtonPulseScale
        pulse.duration = Constants.Audio.recordingButtonPulseDuration
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        circleView.layer.add(pulse, forKey: Self.pulseAnimationKey)
    }

    func stopPulsing() {
        circleView.layer.removeAnimation(forKey: Self.pulseAnimationKey)
    }
}

/// Bottom sheet presented from the "+" button with attachment options and chat features
struct AddToSheetView: View {
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    @Environment(\.accent) private var accent
    @EnvironmentObject private var authManager: AuthManager
    @ObservedObject private var profileManager = ProfileManager.shared
    let isDarkMode: Bool
    let contextUsage: ContextUsage?
    var onNewChat: (() -> Void)? = nil
    let onCamera: () -> Void
    let onScan: () -> Void
    let onPhotos: () -> Void
    let onFiles: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showContextPopover = false

    private var selectedPrompt: PromptPreset? {
        profileManager.promptPreset(for: viewModel.currentChat?.promptPresetId)
    }

    private var promptDisplay: (name: String, icon: TinfoilIcon) {
        if let selectedPrompt {
            return (selectedPrompt.name, selectedPrompt.icon)
        }
        if viewModel.currentChat?.promptPresetId != nil {
            return ("Unavailable", .warning)
        }
        return ("Default", .quote)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let onNewChat {
                    Button(action: onNewChat) {
                        HStack(spacing: 10) {
                            Image(tinfoil: .chatPlus)
                                .font(.system(size: Constants.AddToChatSheet.newChatIconSize, weight: .medium))
                            Text(Constants.AddToChatSheet.newChatLabel)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                        }
                        .foregroundColor(.primary)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .frame(height: Constants.AddToChatSheet.newChatButtonHeight)
                        .background(
                            RoundedRectangle(cornerRadius: Constants.AddToChatSheet.newChatButtonCornerRadius)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canUseCurrentChatActions)
                    .padding(.horizontal, 20)
                }

                // Attachment buttons
                HStack(spacing: 12) {
                    if viewModel.currentModel.isMultimodal {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            attachmentButton(icon: .camera, label: "Camera") {
                                onCamera()
                            }
                        }
                        if VNDocumentCameraViewController.isSupported {
                            attachmentButton(icon: .documentProcessing, label: "Scan") {
                                onScan()
                            }
                            .accessibilityLabel("Scan documents")
                        }
                        attachmentButton(icon: .image, label: "Photos") {
                            onPhotos()
                        }
                    }
                    attachmentButton(icon: .documentPlus, label: "Files") {
                        onFiles()
                    }
                }
                .padding(.horizontal, 20)

                Divider()
                    .padding(.horizontal, 20)

                Text("Chat Features")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)

                if profileManager.webSearchAvailable {
                    Toggle(isOn: Binding(
                        get: { viewModel.showsWebSearchEnabled },
                        set: { viewModel.setWebSearchEnabled($0) }
                    )) {
                        Label("Web Search", tinfoil: .globe)
                    }
                    .tint(accent.controlTrack)
                    .padding(.horizontal, 20)
                }

                if viewModel.researchOffered {
                    Toggle(isOn: Binding(
                        get: { viewModel.canResearch && viewModel.isResearchEnabled },
                        set: { viewModel.setResearchEnabled(viewModel.canResearch && $0) }
                    )) {
                        Label(Constants.Research.label, tinfoil: Constants.Research.icon)
                    }
                    .tint(accent.controlTrack)
                    .disabled(!viewModel.canResearch)
                    .accessibilityHint(viewModel.canResearch ? "" : Constants.Research.unavailableOnDeviceAccessibilityHint)
                    .padding(.horizontal, 20)
                }

                if viewModel.connectorsOffered {
                    NavigationLink {
                        ConnectorTogglesView(
                            store: viewModel.connectors,
                            available: viewModel.chatUsesConnectors,
                            isDarkMode: isDarkMode
                        )
                    } label: {
                        HStack {
                            Label(Constants.Connectors.label, tinfoil: Constants.Connectors.icon)
                            Spacer()
                            ConnectorsRowValue(store: viewModel.connectors, available: viewModel.chatUsesConnectors)
                            Image(tinfoil: .chevronRight)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundColor(.primary)
                    .padding(.horizontal, 20)
                }

                NavigationLink {
                    PromptLibraryView(
                        activePresetId: viewModel.currentChat?.promptPresetId,
                        onSelectPreset: { viewModel.setPromptPreset($0) }
                    )
                } label: {
                    HStack {
                        Label(Constants.PromptLibrary.title, tinfoil: promptDisplay.icon)
                            .layoutPriority(1)
                        Spacer()
                        Text(promptDisplay.name)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Image(tinfoil: .chevronRight)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                }
                .foregroundColor(.primary)
                .padding(.horizontal, 20)
                .accessibilityValue(promptDisplay.name)

                if let contextUsage {
                    if viewModel.compactsChatsOnRequest {
                        Button {
                            showContextPopover = true
                        } label: {
                            contextRow(contextUsage)
                        }
                        .foregroundColor(.primary)
                        .padding(.horizontal, 20)
                        .accessibilityHint("Shows how much of the context window the chat uses, and compacts it")
                        .popover(isPresented: $showContextPopover, arrowEdge: .bottom) {
                            ContextCompactionPopover(
                                usage: contextUsage,
                                compacts: viewModel.compactsChats,
                                compactsLatest: viewModel.compactsLatestExchange,
                                canCompact: viewModel.canCompactChat,
                                compacting: viewModel.isCompacting,
                                onCompact: {
                                    showContextPopover = false
                                    viewModel.compactChat()
                                    dismiss()
                                }
                            )
                            .presentationCompactAdaptation(.popover)
                        }
                    } else {
                        contextRow(contextUsage)
                            .padding(.horizontal, 20)
                    }
                }
            }
            .padding(.top, 8)
            .scrollsWhenShort(alignment: .top)
            .background(Color.sheetBackground(isDarkMode: isDarkMode).ignoresSafeArea())
            .navigationTitle("Add to Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(tinfoil: .xmark)
                            .font(.system(size: 18, weight: .medium))
                    }
                    .accessibilityLabel("Close")
                }
            }
            .keepsBarHorizontal()
        }
    }

    private func contextRow(_ usage: ContextUsage) -> some View {
        HStack {
            Label("Context Used", tinfoil: .gauge)
            Spacer()
            ContextUsageIndicator(usage: usage, compacts: viewModel.compactsChats)
        }
    }

    @ViewBuilder
    private func attachmentButton(icon: TinfoilIcon, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(tinfoil: icon)
                    .font(.system(size: 22))
                Text(label)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
        }
    }
}

/// Bottom sheet for selecting a model from the input bar
struct ModelSelectorSheetView: View {
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    @Environment(\.accent) private var accent
    let isDarkMode: Bool
    @Environment(\.dismiss) private var dismiss

    private var availableModels: [ModelType] {
        viewModel.selectableModels
    }

    /// Auto entries have no asset icon; show a routing glyph instead.
    @ViewBuilder
    private func modelIcon(for model: ModelType) -> some View {
        if model.isAuto {
            Image(tinfoil: .shuffle)
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
        } else {
            Image(model.iconName)
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
        }
    }

    var body: some View {
        NavigationStack {
            List(availableModels) { model in
                let isSelected = viewModel.currentModel.id == model.id
                Button {
                    if !isSelected {
                        HapticFeedback.trigger(.modelPicked)
                    }
                    viewModel.changeModel(to: model)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        modelIcon(for: model)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.displayName)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.primary)
                            Text(model.pickerDescription)
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }

                        Spacer()

                        if isSelected {
                            Image(tinfoil: .checkmark)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(accent.highlight)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Color.clear)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .navigationTitle("Select Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(tinfoil: .xmark)
                            .font(.system(size: 18, weight: .medium))
                    }
                    .accessibilityLabel("Close")
                }
            }
        }
    }
}

/// Lets the owning view reach into the editor imperatively. Clearing the
/// draft through the coordinator keeps the UITextView, the binding, and the
/// keyboard focus consistent in one synchronous step, instead of relying on
/// a render pass to propagate an emptied binding back into UIKit.
final class CustomTextEditorHandle {
    fileprivate weak var coordinator: CustomTextEditor.Coordinator?
    private var pendingDraftReplacement: String?

    fileprivate func attach(_ coordinator: CustomTextEditor.Coordinator) {
        self.coordinator = coordinator
        if let pendingDraftReplacement {
            self.pendingDraftReplacement = nil
            coordinator.replaceDraft(with: pendingDraftReplacement)
        }
    }

    func clearDraft() {
        coordinator?.clearDraft()
    }

    func replaceDraft(_ text: String) {
        guard let coordinator else {
            pendingDraftReplacement = text
            return
        }
        coordinator.replaceDraft(with: text)
    }
}

/// Custom UIViewRepresentable for a properly managed text editor
struct CustomTextEditor: UIViewRepresentable {
    @Binding var text: String
    var placeholderText: String
    var shouldFocusInput: Bool
    var handle: CustomTextEditorHandle? = nil
    var allowsImagePaste: Bool = false
    var rejectsAttachmentPaste: Bool = false
    var onFocusHandled: () -> Void
    /// Returns whether the message was accepted, so the editor only clears
    /// itself when the draft was actually sent or queued.
    var onSendMessage: (String) -> Bool
    var onPasteImage: ((Data, String) -> Void)? = nil
    var onPasteFile: ((ManagedStagedFile) -> Void)? = nil
    var onPasteFileError: ((String) -> Void)? = nil
    @Environment(\.chatFont) private var chatFont
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accent) private var accent

    func makeUIView(context: Context) -> UITextView {
        let textView = PastingTextView()
        textView.allowsImagePaste = allowsImagePaste
        textView.rejectsAttachmentPaste = rejectsAttachmentPaste
        textView.onPasteImage = onPasteImage
        textView.onPasteFile = onPasteFile
        textView.onPasteFileError = onPasteFileError
        textView.delegate = context.coordinator
        textView.font = chatFont.uiFont(forTextStyle: .body, at: textSize)
        textView.backgroundColor = .clear
        textView.isScrollEnabled = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.alwaysBounceVertical = false
        textView.scrollsToTop = false
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 2, bottom: 8, right: 5)
        textView.textContainer.lineFragmentPadding = 0
        textView.tintColor = UIColor(accent.highlight)
        textView.adjustsFontForContentSizeCategory = true
        textView.accessibilityLabel = "Message"
        // On macOS the inline prediction panel re-enters itself through nested
        // run loops while the text checker is still producing candidates,
        // blocking the main thread for seconds at a time.
        if ProcessInfo.processInfo.isiOSAppOnMac {
            textView.inlinePredictionType = .no
        }

        context.coordinator.textView = textView
        context.coordinator.currentTextSnapshot = text
        context.coordinator.chatFont = chatFont
        context.coordinator.accent = accent

        textView.placeholder = placeholderText
        textView.text = text
        textView.textColor = UIColor { traitCollection in
            return traitCollection.userInterfaceStyle == .dark ? .white : .black
        }

        handle?.attach(context.coordinator)
        context.coordinator.refreshAccessibility(textView)
        return textView
    }
    
    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        handle?.attach(context.coordinator)
        if let pastingView = uiView as? PastingTextView {
            pastingView.allowsImagePaste = allowsImagePaste
            pastingView.rejectsAttachmentPaste = rejectsAttachmentPaste
            pastingView.onPasteImage = onPasteImage
            pastingView.onPasteFile = onPasteFile
            pastingView.onPasteFileError = onPasteFileError
            pastingView.placeholder = placeholderText
        }
        // Set only as the font changes: the field follows the system text
        // size on its own.
        if context.coordinator.chatFont != chatFont {
            context.coordinator.chatFont = chatFont
            uiView.font = chatFont.uiFont(forTextStyle: .body, at: textSize)
            uiView.invalidateIntrinsicContentSize()
        }
        if context.coordinator.accent != accent {
            context.coordinator.accent = accent
            uiView.tintColor = UIColor(accent.highlight)
        }
        let isCurrentlyEditing = context.coordinator.isEditing

        if shouldFocusInput && !context.coordinator.hasFocusedFromFlag {
            context.coordinator.hasFocusedFromFlag = true
            DispatchQueue.main.async {
                if !uiView.isFirstResponder {
                    uiView.becomeFirstResponder()
                }
                self.onFocusHandled()
            }
        } else if !shouldFocusInput {
            context.coordinator.hasFocusedFromFlag = false
        }

        // A clear can race a render whose state snapshot predates it: the
        // view model publishes on every streaming token, so such a pass can
        // still read the old draft from the binding after `clearDraft` ran
        // and would write it straight back into the emptied editor. Treat
        // exactly that value as empty until a fresher one arrives.
        var text = self.text
        if let clearedDraft = context.coordinator.clearedDraft {
            if text == clearedDraft {
                text = ""
            } else {
                context.coordinator.clearedDraft = nil
            }
        }
        if let replacement = context.coordinator.draftReplacement {
            if text == replacement.replaced {
                text = replacement.replacement
                self.text = replacement.replacement
            } else if text != replacement.replacement {
                context.coordinator.draftReplacement = nil
            }
        }

        if text.isEmpty && !isCurrentlyEditing {
            if uiView.hasText {
                uiView.text = ""
                context.coordinator.currentTextSnapshot = ""
            }
        } else if text.isEmpty && isCurrentlyEditing {
            if uiView.hasText {
                let snapshot = context.coordinator.immutableTextSnapshot(from: uiView)
                context.coordinator.currentTextSnapshot = snapshot
                self.text = snapshot
            }
        } else if !uiView.hasText || context.coordinator.currentTextSnapshot != text {
            uiView.text = text
            context.coordinator.currentTextSnapshot = text
        }

        uiView.isEditable = true
        context.coordinator.refreshAccessibility(uiView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > .zero else { return nil }
        // A short window, as an iPhone's in landscape, keeps the editor at
        // its smallest so the conversation stays in view; a longer draft
        // scrolls inside it.
        if context.environment.verticalSizeClass == .compact {
            return CGSize(width: width, height: MessageInputView.Layout.minimumHeight)
        }
        return CGSize(
            width: width,
            height: context.coordinator.measuredHeight(for: uiView, width: width)
        )
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, UITextViewDelegate {
        var parent: CustomTextEditor
        var isEditing = false
        var hasFocusedFromFlag = false
        weak var textView: UITextView?
        var currentTextSnapshot = ""
        /// The draft text at the moment `clearDraft` ran. While streaming, the
        /// view model publishes on every token, so a render transaction whose
        /// state snapshot predates the send can reach `updateUIView` after the
        /// clear, still carrying the old draft in the binding. That value must
        /// be recognized and ignored or it gets written back into the emptied
        /// editor and then resynced into the binding, undoing the clear.
        var clearedDraft: String?
        var draftReplacement: (replaced: String, replacement: String)?
        var chatFont = ProfileDefaults.chatFont
        var accent = ProfileDefaults.accent
        private var lastMeasurement: (text: String, width: CGFloat, font: UIFont?, showsPlaceholder: Bool, height: CGFloat)?

        init(_ parent: CustomTextEditor) {
            self.parent = parent
        }

        /// Empties the draft in one synchronous step: the UITextView, the
        /// text binding, and the reported height all reset together, keeping
        /// focus (and the keyboard) exactly as they were. Without this, an
        /// emptied binding reaching `updateUIView` while the editor is still
        /// focused is indistinguishable from a stale binding and the draft
        /// text gets resynced right back into it.
        func clearDraft() {
            guard let textView else { return }
            draftReplacement = nil
            clearedDraft = immutableTextSnapshot(from: textView)
            textView.text = ""
            parent.text = ""
            currentTextSnapshot = ""
            refreshAccessibility(textView)
        }

        func replaceDraft(with text: String) {
            guard let textView else { return }
            let replacedDraft = parent.text
            clearedDraft = nil
            draftReplacement = (replacedDraft, text)
            textView.text = text
            parent.text = text
            currentTextSnapshot = text
            textView.selectedRange = NSRange(location: text.utf16.count, length: 0)
            refreshAccessibility(textView)
        }

        /// Returns the editor height for the current draft, avoiding repeated
        /// full-document TextKit layout: results are cached per text/width/font
        /// so keyboard-driven SwiftUI updates don't re-measure an unchanged
        /// draft, and drafts that trivially exceed the height cap skip
        /// measurement entirely.
        func measuredHeight(for textView: UITextView, width: CGFloat) -> CGFloat {
            let text = currentTextSnapshot
            let font = textView.font
            // An empty editor is as tall as the placeholder it shows.
            let showsPlaceholder = (textView as? PastingTextView)?.showsPlaceholder ?? false

            if let last = lastMeasurement,
               last.text == text, last.width == width, last.font == font, last.showsPlaceholder == showsPlaceholder {
                return last.height
            }

            let height: CGFloat
            if Self.exceedsMaximumHeight(text) {
                height = MessageInputView.Layout.maximumHeight
            } else {
                let size = textView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
                height = min(MessageInputView.Layout.maximumHeight, max(MessageInputView.Layout.minimumHeight, size.height))
            }

            lastMeasurement = (text, width, font, showsPlaceholder, height)
            return height
        }

        private static func exceedsMaximumHeight(_ text: String) -> Bool {
            if text.count >= MessageInputView.Layout.overflowCharacterCount { return true }
            var newlines = 0
            for character in text where character == "\n" {
                newlines += 1
                if newlines >= MessageInputView.Layout.overflowNewlineCount { return true }
            }
            return false
        }

        /// The field always reports a stable "Message" label and only
        /// exposes a value once real text has been typed.
        func refreshAccessibility(_ textView: UITextView) {
            textView.accessibilityLabel = "Message"
            if !textView.hasText {
                textView.accessibilityValue = ""
            } else if UIAccessibility.isVoiceOverRunning {
                textView.accessibilityValue = immutableTextSnapshot(from: textView)
            } else {
                textView.accessibilityValue = nil
            }
        }

        func immutableTextSnapshot(from textView: UITextView) -> String {
            NSString(string: textView.text ?? "") as String
        }

        func textView(_ textView: UITextView, shouldChangeTextIn _: NSRange, replacementText text: String) -> Bool {
            // Check if Enter key was pressed (without Shift)
            if text == "\n" {
                // Check if this is running on Mac (iOS app on Mac)
                let isMac = ProcessInfo.processInfo.isiOSAppOnMac
                
                if isMac {
                    let currentText = textView.text ?? ""
                    let trimmedText = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

                    // Sending while a response is streaming queues the message
                    // and keeps focus so the next draft can be typed; a direct
                    // send dismisses the keyboard itself, after which the
                    // clear falls back to showing the placeholder.
                    if !trimmedText.isEmpty && parent.onSendMessage(trimmedText) {
                        clearDraft()
                    }

                    return false
                }
            }
            
            return true
        }
        
        func textViewDidChange(_ textView: UITextView) {
            let snapshot = immutableTextSnapshot(from: textView)
            currentTextSnapshot = snapshot
            parent.text = snapshot
            (textView as? PastingTextView)?.updatePlaceholderVisibility()
            refreshAccessibility(textView)
        }
        
        func textViewDidBeginEditing(_ textView: UITextView) {
            isEditing = true
            refreshAccessibility(textView)
        }
        
        func textViewDidEndEditing(_ textView: UITextView) {
            isEditing = false
            refreshAccessibility(textView)
        }
    }
}

/// UITextView that accepts images and file URLs from the pasteboard in
/// addition to plain text, turning them into attachments.
final class PastingTextView: UITextView {
    var allowsImagePaste = false
    var rejectsAttachmentPaste = false
    var onPasteImage: ((Data, String) -> Void)?
    var onPasteFile: ((ManagedStagedFile) -> Void)?
    var onPasteFileError: ((String) -> Void)?

    /// What the editor shows while it is empty and not being edited. It is a
    /// label over the editor rather than text in it: putting text in and
    /// taking it out as editing begins and ends edits the document while the
    /// keyboard attaches, which UIKit can wait on for seconds.
    var placeholder: String? {
        get { placeholderLabel.text }
        set {
            guard placeholderLabel.text != newValue else { return }
            placeholderLabel.text = newValue
            setNeedsLayout()
        }
    }

    var showsPlaceholder: Bool { !placeholderLabel.isHidden }

    private lazy var placeholderLabel: UILabel = {
        let label = UILabel()
        label.textColor = .lightGray
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        addSubview(label)
        return label
    }()

    override var text: String! {
        didSet { updatePlaceholderVisibility() }
    }

    /// Typing changes the text without setting it, so the editor's delegate
    /// calls this as the text changes.
    func updatePlaceholderVisibility() {
        let hidesPlaceholder = hasText || isFirstResponder
        guard placeholderLabel.isHidden != hidesPlaceholder else { return }
        placeholderLabel.isHidden = hidesPlaceholder
        if !hidesPlaceholder { setNeedsLayout() }
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        updatePlaceholderVisibility()
        return became
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        updatePlaceholderVisibility()
        return resigned
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !placeholderLabel.isHidden else { return }
        placeholderLabel.frame = CGRect(
            x: textContainerInset.left + textContainer.lineFragmentPadding,
            y: textContainerInset.top,
            width: placeholderWidth(in: bounds.width),
            height: placeholderHeight(in: bounds.width)
        )
    }

    /// An empty editor is as tall as its placeholder, which wraps at large
    /// text sizes.
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fitting = super.sizeThatFits(size)
        guard showsPlaceholder else { return fitting }
        let height = textContainerInset.top + placeholderHeight(in: size.width) + textContainerInset.bottom
        return CGSize(width: fitting.width, height: max(fitting.height, height))
    }

    private func placeholderWidth(in width: CGFloat) -> CGFloat {
        max(.zero, width - textContainerInset.left - textContainerInset.right - 2 * textContainer.lineFragmentPadding)
    }

    private func placeholderHeight(in width: CGFloat) -> CGFloat {
        if placeholderLabel.font != font { placeholderLabel.font = font }
        let fitting = CGSize(width: placeholderWidth(in: width), height: .greatestFiniteMagnitude)
        return placeholderLabel.sizeThatFits(fitting).height
    }

    /// File URLs win over any string representation on the pasteboard:
    /// copying a file (e.g. from the Files app) often includes its name as
    /// plain text, and pasting that name instead of the file would be wrong.
    /// Reading the URLs waits for whichever app copied them to hand them
    /// over, which can take seconds, so they are read only once the
    /// pasteboard says it holds a file: pasting text or a link reads none.
    private var pasteboardFileURLs: [URL] {
        let pasteboard = UIPasteboard.general
        let holdsFile = pasteboard.itemProviders.contains { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard holdsFile else { return [] }
        return pasteboard.urls?.filter { $0.isFileURL } ?? []
    }

    private var acceptsImagePaste: Bool {
        allowsImagePaste && onPasteImage != nil
    }

    /// UIKit probes `canPerformAction` repeatedly while assembling the edit
    /// menu, on the main thread. Reading `hasImages`/`urls` there is a
    /// synchronous XPC round trip to the pasteboard service that can stall
    /// for seconds, so the pasteboard is never inspected here. Paste is
    /// offered whenever attachments are accepted and the content is only
    /// examined once the user actually pastes.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), acceptsImagePaste || onPasteFile != nil {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let pasteboard = UIPasteboard.general

        if rejectsAttachmentPaste, pasteboard.hasImages || !pasteboardFileURLs.isEmpty {
            return
        }

        if pasteImages(from: pasteboard) { return }

        if let onPasteFile {
            let fileURLs = pasteboardFileURLs
            if !fileURLs.isEmpty {
                for url in fileURLs {
                    importPastedFile(url: url, onPasteFile: onPasteFile)
                }
                return
            }
        }

        super.paste(sender)
    }

    func pasteImages(from pasteboard: UIPasteboard) -> Bool {
        guard acceptsImagePaste, pasteboard.hasImages, let onPasteImage,
              let images = pasteboard.images, !images.isEmpty else { return false }
        // UIKit's images collection skips non-image items and loses GIF animation.
        let items = pasteboard.itemProviders.enumerated().filter {
            $0.element.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
        for (index, image) in images.enumerated() {
            let name = images.count > 1 ? "Pasted Image \(index + 1)" : "Pasted Image"
            if items.count == images.count,
               items[index].element.hasItemConformingToTypeIdentifier(UTType.gif.identifier),
               let data = pasteboard.data(forPasteboardType: UTType.gif.identifier, inItemSet: IndexSet(integer: items[index].offset))?.first,
               data.starts(with: Constants.Metadata.gifHeader) {
                onPasteImage(data, name + Constants.Metadata.gifExtension)
            } else if let data = image.jpegData(compressionQuality: CGFloat(Constants.Attachments.imageCompressionQuality)) {
                onPasteImage(data, "\(name).jpg")
            }
        }
        return true
    }

    /// Copies a pasted file into the app's managed staging directory so the attachment
    /// pipeline can read it after the pasteboard's access window closes.
    /// Oversized files are rejected up front: the pipeline would refuse them
    /// anyway, and copying or reading them first would waste disk and memory.
    private func importPastedFile(url: URL, onPasteFile: (ManagedStagedFile) -> Void) {
        let fileName = url.lastPathComponent
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        do {
            let handle = try ManagedFileStore.shared.stage(sourceURL: url, fileName: fileName)
            onPasteFile(handle)
        } catch {
            onPasteFileError?(error.localizedDescription)
        }
    }
} 
