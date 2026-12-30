import Combine
import UIKit

@MainActor
final class VoiceConversation {
    enum Status: String {
        case connecting = "Connecting…"
        case listening = "Listening…"
        case hearing = "Hearing you…"
        case thinking = "Thinking…"
        case speaking = "Speaking…"

        func silenceDeadline(previous: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
            switch self {
            case .connecting, .hearing, .thinking, .speaking: return nil
            case .listening: return previous ?? now.advanced(by: Constants.Voice.silence)
            }
        }
    }

    private weak var chat: ChatSession?
    private let onFailure: (Error) -> Void
    private let channel = VoiceChannel()
    private let audio = VoiceAudio()
    private var task: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private var keyWatch: AnyCancellable?
    private var ready = false
    private var hearing = false
    private var playing = false
    private var turnPending = false
    private var thinking = false
    /// The network took the session's connection and the client is opening it again.
    private var returning = false
    private var pendingChoice: VoiceChoice?
    private(set) var choice: VoiceChoice?
    private(set) var transcript: VoiceTranscript

    var status: Status {
        if !ready || returning { return .connecting }
        if hearing { return .hearing }
        if playing { return .speaking }
        return turnPending || thinking ? .thinking : .listening
    }

    var levels: VoiceSpectrum.Levels {
        switch status {
        case .speaking: return audio.playbackLevels
        case .listening, .hearing: return audio.microphoneLevels
        case .connecting, .thinking: return .zero
        }
    }

    var microphoneMuted: Bool {
        get { audio.microphoneMuted }
        set {
            audio.microphoneMuted = newValue
            chat?.objectWillChange.send()
        }
    }

    var speakerMuted: Bool {
        get { audio.speakerMuted }
        set {
            audio.speakerMuted = newValue
            chat?.objectWillChange.send()
        }
    }

    init(chat: ChatSession, onFailure: @escaping (Error) -> Void) {
        self.chat = chat
        self.onFailure = onFailure
        transcript = VoiceTranscript(history: chat.state.messages)
    }

    func choose(_ choice: VoiceChoice) {
        self.choice = choice
        if ready { channel.choose(choice) }
        else { pendingChoice = choice }
    }

    func start(choice: VoiceChoice, options: TurnOptions, recorder: AudioRecordingService) {
        self.choice = choice
        if let chat, !chat.open.onDevice {
            keyWatch = chat.account.$keyReady.sink { [weak chat, weak self] available in
                guard !available, let self, let chat, chat.voice === self else { return }
                chat.stopVoice()
            }
        }
        task = Task { [weak self] in
            guard let self, !Task.isCancelled, chat?.voice === self else { return }
            if !recorder.hasPermission {
                let granted = await recorder.requestPermission()
                guard !Task.isCancelled, chat?.voice === self else { return }
                guard granted else {
                    chat?.stopVoice()
                    onFailure(AudioRecordingError.permissionDenied)
                    return
                }
            }
            guard let chat, chat.voice === self, !Task.isCancelled else { return }
            do {
                let opened = try await chat.openVoiceSession(options: options)
                let endpoint = try await chat.account.client.voiceEndpoint(for: opened)
                try Task.checkCancellation()
                guard chat.voice === self else { return }
                guard chat.offersVoice else { return chat.stopVoice() }
                try channel.open(endpoint, ticket: opened.ticket, choice: choice, speakers: chat.tellsVoiceSpeakers) { [weak self] kind, value in
                    self?.receive(kind, value)
                }
                try await chat.followVoice(opened)
                if chat.voice === self { chat.stopVoice() }
            } catch {
                guard chat.voice === self else { return }
                chat.stopVoice()
                if !(error is CancellationError) {
                    onFailure(error as? HarnessError ?? HarnessError(HarnessErrorBody.unreachable))
                }
            }
        }
    }

    func receive(_ kind: VoiceChannel.Signal, _ value: Any?) {
        guard let chat, chat.voice === self else { return }
        guard chat.offersVoice else { return chat.stopVoice() }
        do {
            switch kind {
            case .ready:
                guard UIApplication.shared.applicationState != .background else { return chat.stopVoice() }
                if let pendingChoice { channel.choose(pendingChoice) }
                pendingChoice = nil
                audio.report = { [weak self] action, milliseconds in
                    guard let self else { return }
                    channel.playback(action, milliseconds: milliseconds)
                    if action == "progress" { return }
                    playing = action == "started"
                    speechChanged()
                }
                try audio.start(send: { [weak self, weak chat] bytes in
                    guard let self, ready, let chat, chat.voice === self else { return }
                    guard chat.offersVoice else { return chat.stopVoice() }
                    channel.input(bytes)
                }, interrupted: { [weak self, weak chat] in
                    guard let self, let chat, chat.voice === self else { return }
                    chat.stopVoice()
                })
                ready = true
                speechChanged()
            case .choice:
                guard pendingChoice == nil, let fields = value as? [String: Any],
                      let data = try? JSONSerialization.data(withJSONObject: fields),
                      let next = try? JSONDecoder().decode(VoiceChoice.self, from: data),
                      let catalog = chat.account.session?.voiceCatalog,
                      VoiceChoice(catalog: catalog, saved: next) == next else { return }
                choice = next
            case .hearing:
                hearing = value as? Bool == true
                speechChanged()
            case .turnPending:
                turnPending = value as? Bool == true
                speechChanged()
            case .parts:
                guard let told = value as? [[String: Any]] else { return }
                transcript.tell(told.compactMap { part -> VoiceSpeakers.Heard? in
                    guard let text = part["text"] as? String else { return nil }
                    return VoiceSpeakers.Heard(speaker: VoiceSpeakers.number(ofLabel: part["speaker"] as? String), text: text)
                })
                return
            case .partial, .heard:
                if let words = value as? String { transcript.hear(words, final: kind == .heard) }
            case .overheard:
                if let later = value as? Int { transcript.overhear(later: later) }
            case .reply:
                audio.reset()
                playing = false
                thinking = true
                transcript.beginReply()
                speechChanged()
            case .audio:
                guard let encoded = value as? String, let bytes = Data(base64Encoded: encoded) else { throw SpeechError.invalidAudio }
                try audio.play(bytes)
                return
            case .drain:
                try audio.drain()
                return
            case .clear:
                audio.clear()
            case .spoken:
                if let text = value as? String { transcript.speak(text) }
            case .finished:
                thinking = false
                transcript.finish(interrupted: value as? Bool == true)
                speechChanged()
            case .returning:
                returning = value as? Bool == true
                speechChanged()
            case .closed:
                chat.stopVoice()
                return
            case .failure:
                throw SpeechError.requestFailed
            }
            chat.objectWillChange.send()
        } catch {
            chat.stopVoice()
            onFailure(kind == .ready ? AudioRecordingError.recordingFailed : HarnessError(HarnessErrorBody.unreachable))
        }
    }

    private func speechChanged() {
        chat?.objectWillChange.send()
        let next = status.silenceDeadline(previous: deadline, now: .now)
        guard next != deadline else { return }
        deadline = next
        timeout?.cancel()
        timeout = nil
        guard let next else { return }
        timeout = Task { [weak self] in
            do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            guard !Task.isCancelled, let self, deadline == next, let chat, chat.voice === self else { return }
            chat.stopVoice()
        }
    }

    func close() {
        ready = false
        keyWatch = nil
        task?.cancel()
        task = nil
        deadline = nil
        timeout?.cancel()
        timeout = nil
        audio.close()
        channel.close()
    }
}
