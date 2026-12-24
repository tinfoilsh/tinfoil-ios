import AVFoundation

/// The tap runs on the audio thread. Only the converted samples cross to the voice client.
private final class VoiceCapture: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat

    init(input: AVAudioFormat) throws {
        guard input.channelCount > 0, input.sampleRate > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Constants.Voice.inputRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: format) else { throw SpeechError.unavailable }
        self.format = format
        self.converter = converter
    }

    func install(on node: AVAudioInputNode, send: @escaping @MainActor @Sendable (Data) -> Void) {
        node.installTap(onBus: 0, bufferSize: Constants.Voice.tapFrames, format: nil) { [self] buffer, _ in
            let capacity = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)
            guard capacity > 0, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)) else { return }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if supplied {
                    state.pointee = .noDataNow
                    return nil
                }
                supplied = true
                state.pointee = .haveData
                return buffer
            }
            guard status != .error, output.frameLength > 0, let samples = output.int16ChannelData?.pointee else { return }
            let bytes = Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.stride)
            Task { @MainActor in send(bytes) }
        }
    }
}

@MainActor
final class VoiceAudio {
    private var engine: AVAudioEngine?
    private lazy var player = AVAudioPlayerNode()
    private var lease: UUID?
    private var observers: [NSObjectProtocol] = []
    private var tapping = false
    private var decoder = PCMStreamDecoder()
    private var microphone = VoiceSpectrum(sampleRate: Constants.Voice.inputRate)
    private var playback = VoicePlaybackSpectrum()
    private var generation = 0
    private var scheduled: AVAudioFramePosition = 0
    private var played: AVAudioFramePosition = 0
    private var complete = false
    private var progress: Task<Void, Never>?
    var report: ((String, Int) -> Void)?
    private let setInputMuted: (AVAudioInputNode, Bool) -> Void

    init(setInputMuted: @escaping (AVAudioInputNode, Bool) -> Void = { input, muted in
        if input.isVoiceProcessingEnabled { input.isVoiceProcessingInputMuted = muted }
    }) {
        self.setInputMuted = setInputMuted
    }

    var microphoneMuted = false {
        didSet {
            microphone = VoiceSpectrum(sampleRate: Constants.Voice.inputRate)
            if let input = engine?.inputNode { setInputMuted(input, microphoneMuted) }
        }
    }

    var speakerMuted = false {
        didSet { player.volume = speakerMuted ? 0 : 1 }
    }

    func start(send: @escaping @MainActor @Sendable (Data) -> Void, interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        lease = try AudioSessionCoordinator.shared.acquire(.conversation, onInterruption: interrupted)
        do {
            let engine = AVAudioEngine()
            try engine.inputNode.setVoiceProcessingEnabled(true)
            try startEngine(engine, send: send, interrupted: interrupted)
        } catch {
            close()
            throw error
        }
    }

    func startEngine(_ engine: AVAudioEngine, send: @escaping @MainActor @Sendable (Data) -> Void, interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        self.engine = engine
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Constants.Voice.outputRate, channels: 1) else {
            throw SpeechError.unavailable
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let center = NotificationCenter.default
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification, AVAudioSession.routeChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
                if name == AVAudioSession.interruptionNotification,
                   notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt != AVAudioSession.InterruptionType.began.rawValue { return }
                if name == AVAudioSession.routeChangeNotification,
                   notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt != AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { return }
                Task { @MainActor in
                    guard self?.engine != nil else { return }
                    interrupted()
                }
            })
        }
        // Switching to voice processing can stop the engine as the input
        // route settles. The converter must match the new hardware format.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Task { @MainActor in
                guard let self, let engine = self.engine, !engine.isRunning else { return }
                guard self.scheduled == 0 else { return interrupted() }
                do { try self.startCapture(engine, send: send) }
                catch { interrupted() }
            }
        })
        try startCapture(engine, send: send)
    }

    private func startCapture(_ engine: AVAudioEngine, send: @escaping @MainActor @Sendable (Data) -> Void) throws {
        let input = engine.inputNode
        if tapping {
            input.removeTap(onBus: 0)
            tapping = false
        }
        let capture = try VoiceCapture(input: input.outputFormat(forBus: 0))
        setInputMuted(input, microphoneMuted)
        player.volume = speakerMuted ? 0 : 1
        capture.install(on: input) { [weak self] bytes in
            guard let self, tapping else { return }
            send(microphoneInput(bytes))
        }
        tapping = true
        engine.prepare()
        try engine.start()
    }

    func microphoneInput(_ bytes: Data) -> Data {
        // Cover buffers already in flight when mute was tapped. The
        // service needs silence to recognize the end of a spoken turn.
        guard !microphoneMuted else { return Data(count: bytes.count) }
        microphone.capture(bytes)
        return bytes
    }

    var microphoneLevels: VoiceSpectrum.Levels { microphone.levels }

    func play(_ data: Data) throws {
        guard engine != nil, player.engine != nil else { throw SpeechError.unavailable }
        let samples = try decoder.decode(data).flatMap { $0 } + decoder.takeSamples()
        guard !samples.isEmpty else { return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Constants.Voice.outputRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = buffer.floatChannelData?.pointee else { throw SpeechError.invalidAudio }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            if let address = source.baseAddress { output.update(from: address, count: source.count) }
        }
        scheduled += AVAudioFramePosition(samples.count)
        let end = scheduled
        let current = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.played = max(self.played, end)
                self.finishIfDrained()
            }
        }
        if !player.isPlaying {
            player.play()
            report?("started", 0)
            progress = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: Constants.Voice.playheadInterval) } catch { return }
                    guard let self else { return }
                    report?("progress", milliseconds)
                }
            }
        }
        playback.schedule(samples)
    }

    private var position: AVAudioFramePosition {
        var position = played
        if engine != nil, player.engine != nil, let clock = player.lastRenderTime, let time = player.playerTime(forNodeTime: clock) {
            position = max(position, min(scheduled, time.sampleTime))
        }
        return position
    }

    var playbackLevels: VoiceSpectrum.Levels {
        playback.levels(at: position)
    }

    private var milliseconds: Int {
        return Int((Double(position) * 1000 / Constants.Voice.outputRate).rounded())
    }

    func drain() throws {
        _ = try decoder.finish()
        complete = true
        finishIfDrained()
    }

    private func finishIfDrained() {
        guard complete, scheduled > 0, played == scheduled else { return }
        report?("stopped", milliseconds)
        reset()
    }

    func clear() {
        report?("cleared", milliseconds)
        reset()
    }

    func reset() {
        generation += 1
        decoder = PCMStreamDecoder()
        playback = VoicePlaybackSpectrum()
        progress?.cancel()
        progress = nil
        if engine != nil, player.engine != nil { player.stop() }
        scheduled = 0
        played = 0
        complete = false
    }

    func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        reset()
        if tapping { engine?.inputNode.removeTap(onBus: 0) }
        tapping = false
        // Clear the voice-processing mute after disconnecting capture and before releasing the input.
        microphoneMuted = false
        engine?.stop()
        engine = nil
        if let lease { AudioSessionCoordinator.shared.release(lease) }
        lease = nil
    }
}
