import Combine
import Foundation

extension ChatViewModel {
    func enterBackground() {
        speechPlayer.stop()
        audioRecordingStartId = nil
        stopAudioRecording()
        if voiceStatus == .connecting || voiceSetup != nil { stopVoice() }
    }

    // MARK: - Read aloud

    func toggleReadAloud(messageId: String) throws {
        guard let session, let chat = currentChat else { throw SpeechError.unavailable }
        let owner = SpeechOwner(chatId: chat.id, messageId: messageId)
        if speechPlayer.snapshot.owner == owner,
           speechPlayer.snapshot.status == .playing || speechPlayer.snapshot.status == .loading {
            speechPlayer.stop()
            return
        }
        guard !isRecording, !audioRecorder.isRecording else { throw SpeechError.audioBusy }
        guard canUseReadAloud,
              let message = chat.messages.first(where: { $0.id == messageId }),
              SpeechTextProcessor.canRead(message) else { throw SpeechError.unavailable }
        let harnessMessageId = self.messageId(ofRow: messageId)
        let service = HarnessSpeechStream { @MainActor in
            try await session.speak(harnessMessageId)
        }
        try speechPlayer.read(owner: owner, content: SpeechTextProcessor.source(for: message), service: service)
    }

    // MARK: - Audio recording

    enum AudioRecordingStartDecision: Equatable {
        case start
        case showUpgrade
        case accountChanged
        case chatUnavailable
    }

    static func audioRecordingStartDecision(
        canUseAudioInput: Bool,
        canGenerateInCurrentChat: Bool,
        requestedAccountId: String?,
        currentAccountId: String?
    ) -> AudioRecordingStartDecision {
        guard requestedAccountId == currentAccountId else { return .accountChanged }
        guard canGenerateInCurrentChat else { return .chatUnavailable }
        return canUseAudioInput ? .start : .showUpgrade
    }

    var hasAudioAccess: Bool {
        guard let account, let workspaceOwnerId, account.userId == workspaceOwnerId, !account.disposed else { return false }
        return hasPremiumAccess && !isAccountTeardownInProgress && !isSwitchingWorkspace
    }

    /// A new chat can take local input while the service opens. Existing
    /// chats wait for their content and restrictions to load.
    var preparingAudio: Bool {
        guard let session, session.open.id == nil, canUseCurrentChatActions, hasAudioAccess,
              !isCurrentChatSafeguardFlagged, sendBlock == nil || session.account.loadingInitialProfile,
              safeguardsHaveLoaded || authManager?.safeguards.errorMessage == nil else { return false }
        if session.account.session == nil { return session.account.error == nil && verificationError == nil }
        return sendBlock == .loading || !safeguardsHaveLoaded
    }

    /// Audio input is a premium feature the chat service offers.
    var canUseAudioInput: Bool {
        guard voiceStatus == nil, hasAudioAccess else { return false }
        guard let loaded = account?.session else { return preparingAudio }
        return loaded.features.additionalProperties[Constants.Audio.Dictation.feature] == true
    }

    var canRecordInCurrentChat: Bool { canGenerateInCurrentChat || preparingAudio }

    func audioStartupChanges(session: ChatSession, authManager: AuthManager) -> some Publisher<Void, Never> {
        session.objectWillChange
            .merge(with: objectWillChange, authManager.objectWillChange, authManager.safeguards.objectWillChange)
            .receive(on: RunLoop.main)
    }

    func openDictation(for account: HarnessAccount, store: DictationStore?) {
        dictation.onChange = { [weak self] _ in self?.dictationChanged() }
        dictation.open(store: store) { [weak self, weak account] recording, segment in
            guard let self, let account, let session = self.session, let authManager,
                  session.account === account else { throw CancellationError() }
            // Transcription is keyless. A different chat's storage or lock
            // state has no bearing on this segment.
            @MainActor func waitingForAccount() -> Bool {
                guard self.session === session, self.authManager === authManager else { return false }
                if self.isSwitchingWorkspace { return true }
                guard self.hasAudioAccess else { return false }
                if account.session == nil { return account.error == nil && self.verificationError == nil }
                return (!self.safeguardsHaveLoaded || authManager.safeguards.report == nil) && authManager.safeguards.errorMessage == nil
            }
            @MainActor func checkAccess() async throws {
                if waitingForAccount() {
                    for await _ in self.audioStartupChanges(session: session, authManager: authManager).values {
                        if !waitingForAccount() { break }
                    }
                }
                try Task.checkCancellation()
                guard self.session === session, self.authManager === authManager, self.hasAudioAccess,
                      self.safeguardsHaveLoaded, authManager.safeguards.report != nil,
                      account.session?.features.additionalProperties[Constants.Audio.Dictation.feature] == true else {
                    throw HarnessError(code: HarnessErrorCode.toolUnavailable, message: "Transcription is unavailable.", action: .stop)
                }
                if authManager.safeguards.isFlagged(segment.chatId) ||
                    (self.currentChat?.id == segment.chatId && self.isCurrentChatSafeguardFlagged) {
                    throw HarnessError(code: HarnessErrorCode.chatFlagged, message: "This chat is read-only.", action: .stop)
                }
            }
            try await checkAccess()
            let fileName = "\(segment.id).\(Constants.Audio.recordingFileExtension)"
            let text = try await HarnessSpeech.transcribe(account, recording: recording, fileName: fileName, mimeType: Constants.Audio.recordingMimeType)
            try await checkAccess()
            return text
        }
    }

    func startAudioRecording() async {
        guard canRecordInCurrentChat, !isAccountTeardownInProgress, !Task.isCancelled else { return }
        guard canUseAudioInput else {
            if !hasPremiumAccess { showRateLimitPaywall = true }
            return
        }
        let requestedAccountId = authManager?.localUserId
        let requestedChatId = currentChat?.id
        let requestId = UUID()
        audioRecordingStartId = requestId
        defer { if audioRecordingStartId == requestId { audioRecordingStartId = nil } }
        audioError = nil
        var hasMicrophonePermission = true
        if !audioRecorder.hasPermission {
            hasMicrophonePermission = await audioRecorder.requestPermission()
        }
        guard !isAccountTeardownInProgress, !Task.isCancelled, audioRecordingStartId == requestId,
              currentChat?.id == requestedChatId else { return }
        switch Self.audioRecordingStartDecision(
            canUseAudioInput: canUseAudioInput,
            canGenerateInCurrentChat: canRecordInCurrentChat,
            requestedAccountId: requestedAccountId,
            currentAccountId: authManager?.localUserId
        ) {
        case .start:
            break
        case .showUpgrade:
            if !hasPremiumAccess { showRateLimitPaywall = true }
            return
        case .accountChanged, .chatUnavailable:
            return
        }
        guard hasMicrophonePermission else {
            showMicrophonePermissionAlert = true
            return
        }
        guard let chatId = currentChat?.id else { return }
        let segmentSeconds = account?.session?.composer.dictationSegmentSeconds ?? Constants.Audio.Dictation.initialSegmentSeconds
        let dictationId = UUID().uuidString
        let startedAt = Date()
        let persist = !isTemporaryMode
        do {
            try audioRecorder.startRecording(segmentSeconds: TimeInterval(segmentSeconds)) { [weak self] recording, index in
                self?.dictation.recorded(recording, chatId: chatId, dictationId: dictationId, index: index, startedAt: startedAt, persist: persist)
            }
            recordingDictationId = dictationId
            isRecording = true
            dictationChanged()
        } catch {
            audioError = error.localizedDescription
        }
    }

    /// Stops recording. What was recorded is still transcribed, and its text
    /// joins the composer as it arrives.
    func stopAudioRecording() {
        guard isRecording else { return }
        guard canRecordInCurrentChat || (hasAudioAccess && session?.open.id == nil && !isCurrentChatSafeguardFlagged) else {
            cancelAudioRecording()
            return
        }
        recordingDictationId = nil
        isRecording = false
        audioRecorder.stopRecording()
        dictationChanged()
    }

    /// Stops recording and forgets what it recorded.
    func cancelAudioRecording() {
        audioRecordingStartId = nil
        isRecording = false
        audioRecorder.cancelRecording()
        if let recordingDictationId {
            dictation.discard(dictationId: recordingDictationId)
        }
        recordingDictationId = nil
        dictationChanged()
    }

    /// The open chat's dictated text that waited for its composer, which
    /// now takes it. Text dictated in another chat waits for that chat.
    func takeDictatedText() -> [String] {
        guard let chatId = currentChat?.id else { return [] }
        return dictation.take(chatId: chatId)
    }

    func retryDictation() {
        dictation.retry()
    }

    func discardFailedDictation() {
        dictation.discardFailed()
    }

    /// The composer waits for a stopped recording's first attempt, not for
    /// the recordings transcribed while recording goes on.
    func dictationChanged() {
        let state = dictation.state
        let transcribing = state.transcribing && !isRecording
        if isTranscribing != transcribing { isTranscribing = transcribing }
        if dictationRetrying != state.retrying { dictationRetrying = state.retrying }
        if dictationFailed != state.failed { dictationFailed = state.failed }
        if dictationReadyChatIds != state.readyChatIds { dictationReadyChatIds = state.readyChatIds }
    }
}
