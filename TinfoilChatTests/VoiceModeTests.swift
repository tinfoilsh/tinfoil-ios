import AVFoundation
import Foundation
import Testing
@testable import Tinfoil
@testable import TinfoilChat

@Suite("Voice conversations")
struct VoiceModeTests {
    @Test @MainActor func mutingSilencesPendingMicrophoneAudioWithoutChangingItsDuration() {
        let audio = VoiceAudio()
        let samples = (0..<Constants.Voice.Spectrum.windowSamples).map { frame in
            Int16(Double(Int16.max) * sin(2 * .pi * 220 * Double(frame) / Constants.Voice.inputRate))
        }
        let speech = samples.withUnsafeBytes { Data($0) }
        #expect(audio.microphoneInput(speech) == speech)
        #expect(audio.microphoneLevels.max() > 0)
        audio.microphoneMuted = true
        #expect(audio.microphoneInput(speech) == Data(count: speech.count))
        #expect(audio.microphoneLevels == .zero)
        audio.microphoneMuted = false
        #expect(audio.microphoneInput(speech) == speech)
        #expect(audio.microphoneLevels.max() > 0)
    }

    @Test @MainActor func mutedRepliesStaySilentAfterAnInterruption() throws {
        let engine = AVAudioEngine()
        let frames = Constants.Voice.tapFrames
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Constants.Audio.sampleRate, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: frames)
        try #require(engine.inputNode.setManualRenderingInputPCMFormat(format) { _ in nil })
        let audio = VoiceAudio()
        defer { audio.close() }
        try audio.startEngine(engine, send: { _ in }, interrupted: {})
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        let samples = (0..<Int(frames) * 4).map { frame in
            Int16(Double(Int16.max) * sin(2 * .pi * 220 * Double(frame) / Constants.Voice.outputRate))
        }
        let speech = samples.withUnsafeBytes { Data($0) }
        func renderedPeak() throws -> Float {
            try #require(engine.renderOffline(frames, to: output) == .success)
            let channel = try #require(output.floatChannelData?.pointee)
            return try #require(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)).map(abs).max())
        }
        try audio.play(speech)
        #expect(try renderedPeak() > 0)
        audio.speakerMuted = true
        // Render the player's volume ramp on the current reply before interrupting it.
        _ = try renderedPeak()
        #expect(try renderedPeak() == 0)
        audio.clear()
        #expect(audio.playbackLevels == .zero)
        try audio.play(speech)
        #expect(try renderedPeak() == 0)
        #expect(audio.playbackLevels.max() > 0)
        audio.speakerMuted = false
        #expect(try renderedPeak() > 0)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) @MainActor
    func voiceRestartsCaptureWhenTheAudioRouteSettles(muted: Bool) async throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Constants.Audio.sampleRate, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: Constants.Voice.tapFrames)
        try #require(engine.inputNode.setManualRenderingInputPCMFormat(format) { _ in nil })
        // Offline rendering has no voice-processing unit, so track the mute applied to the input.
        var inputMuted = !muted
        let audio = VoiceAudio { input, value in
            #expect(input === engine.inputNode)
            inputMuted = value
        }
        defer { audio.close() }
        var interrupted = false
        audio.microphoneMuted = muted
        try audio.startEngine(engine, send: { _ in }, interrupted: { interrupted = true })
        #expect(inputMuted == muted)
        engine.stop()
        inputMuted = !muted
        #expect(!engine.isRunning)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        let maximumYields = 1_000
        for _ in 0..<maximumYields {
            if engine.isRunning || interrupted { break }
            await Task.yield()
        }
        #expect(engine.isRunning && !interrupted)
        #expect(inputMuted == muted)
        audio.close()
        #expect(!inputMuted)
        #expect(!audio.microphoneMuted)
    }

    @Test func onlyIdleListeningCountsTowardTheVoiceTimeout() {
        typealias Status = VoiceConversation.Status
        let start = ContinuousClock.now
        #expect(Status.connecting.silenceDeadline(previous: nil, now: start) == nil)
        let first = Status.listening.silenceDeadline(previous: nil, now: start)
        #expect(first == start.advanced(by: Constants.Voice.silence))
        #expect(Status.listening.silenceDeadline(previous: first, now: start.advanced(by: .seconds(7))) == first)
        for active in [Status.hearing, .thinking, .speaking] {
            let quiet = active.silenceDeadline(previous: first, now: start.advanced(by: .seconds(9)))
            #expect(quiet == nil)
            let end = start.advanced(by: .seconds(21))
            #expect(active.silenceDeadline(previous: quiet, now: end) == nil)
            #expect(Status.listening.silenceDeadline(previous: quiet, now: end) == end.advanced(by: Constants.Voice.silence))
        }
    }

    private func facts(_ keys: [VerifiedFacts.CryptoMaterial]) -> VerifiedFacts {
        VerifiedFacts(
            configRepo: Constants.Harness.configRepo, codeDigest: "digest", codeTag: "v1.0.0",
            codeMeasurement: nil, enclaveMeasurement: nil, config: nil, runtime: nil, platform: nil,
            tlsPublicKeyFingerprint: "fingerprint", hpkePublicKey: "", hpkePublicKeyFormat: "", hpkePQPublicKey: "",
            cryptoMaterial: keys, freshnessExpiresAt: .distantFuture
        )
    }

    @Test func onlyTheVoiceKeyWithItsAttestedFormatCanOpenTheSocket() throws {
        let origin = try #require(URL(string: "https://chat.example:8443"))
        let key = VerifiedFacts.CryptoMaterial(id: "voice-session", format: "https://tinfoil.sh/key/spki/v1", data: "voice-key")
        let wrongID = VerifiedFacts.CryptoMaterial(id: "other", format: key.format, data: "other-key")
        let wrongFormat = VerifiedFacts.CryptoMaterial(id: key.id, format: "unknown", data: "invalid")
        #expect(throws: HarnessError.self) {
            try VoiceEndpoint(origin: origin, sessionId: "session", facts: facts([wrongID, wrongFormat]))
        }
        let endpoint = try VoiceEndpoint(origin: origin, sessionId: "id&extra=value", facts: facts([wrongID, key]))
        #expect(endpoint.publicKey == key.data)
        #expect(endpoint.url.absoluteString == "wss://chat.example:8443/v1/voice/realtime?session=id%26extra%3Dvalue")
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func theBundledClientStartsItsNoiseHandshakeInProcessOverThePinnedSocket() async throws {
        final class FakeSocket: VoiceSocket, @unchecked Sendable {
            var bufferedAmount = 0
            private let onSend: (Data) -> Void
            private let onCloseCalled: () -> Void

            init(onSend: @escaping (Data) -> Void, onCloseCalled: @escaping () -> Void) {
                self.onSend = onSend
                self.onCloseCalled = onCloseCalled
            }

            func send(_ data: Data) { onSend(data) }
            func close() { onCloseCalled() }
        }

        let origin = try #require(URL(string: "https://chat.example:8443"))
        let spki = "302a300506032b656e032100" + String(repeating: "ab", count: 32)
        let key = VerifiedFacts.CryptoMaterial(id: Constants.Voice.keyID, format: Constants.Voice.keyFormat, data: spki)
        let endpoint = try VoiceEndpoint(origin: origin, sessionId: "bg-call", facts: facts([key]))
        let (events, deliver) = AsyncStream<(url: URL, subprotocol: String, handshakeLength: Int)>.makeStream()
        let (closedStream, markClosed) = AsyncStream<Void>.makeStream()

        let channel = VoiceChannel { url, subprotocol, queue, callbacks in
            let socket = FakeSocket(
                onSend: { data in
                    deliver.yield((url, subprotocol, data.count))
                    deliver.finish()
                },
                onCloseCalled: {
                    markClosed.yield(())
                    markClosed.finish()
                }
            )
            queue.async { callbacks.onOpen() }
            return socket
        }

        let choice = try JSONDecoder().decode(VoiceChoice.self, from: Data(#"{"model":"gpt-oss-120b","voice":"lake","speed":1.0}"#.utf8))
        var signals: [VoiceChannel.Signal] = []
        try channel.open(endpoint, ticket: "test-ticket", choice: choice, speakers: false) { kind, _ in
            signals.append(kind)
        }

        var first: (url: URL, subprotocol: String, handshakeLength: Int)?
        for await event in events {
            first = event
            break
        }
        let opened = try #require(first)
        #expect(opened.url == endpoint.url)
        #expect(opened.subprotocol == "tinfoil-noise-v1")
        #expect(opened.handshakeLength == 48)

        channel.close()
        for await _ in closedStream { break }
        #expect(signals.isEmpty)
    }

    @Test @MainActor func readingPlaybackAfterEngineDetachesDoesNotCrash() throws {
        let audio = VoiceAudio()
        #expect(audio.playbackLevels == .zero)
        audio.clear()
        #expect(throws: SpeechError.unavailable) {
            try audio.play(Data(repeating: 1, count: 64))
        }
    }

    @Test func deviceSelectionTracksTheSessionCatalog() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var catalog = try JSONDecoder().decode(VoiceCatalog.self, from: Data("""
        {"model":"gpt-oss-120b","defaultVoice":"lake","defaultSpeed":1.2,"minSpeed":0.8,"maxSpeed":1.8,"speedStep":0.05,
         "voices":[{"id":"lake","name":"Lake","language":"English"},{"id":"sun","name":"Soleil","language":"French"}]}
        """.utf8))
        var choice = try #require(VoiceChoice.selected(in: catalog, defaults: defaults))
        #expect(choice.voice == "lake")
        #expect(choice.speed == 1.2)
        choice.voice = "sun"
        choice.speed = 1.7
        choice.save(to: defaults)
        #expect(VoiceChoice.selected(in: catalog, defaults: defaults) == choice)
        catalog.maxSpeed = 1.5
        let clamped = try #require(VoiceChoice.selected(in: catalog, defaults: defaults))
        #expect(clamped.voice == "sun")
        #expect(clamped.speed == 1.2)
        catalog.voices.removeLast()
        #expect(VoiceChoice.selected(in: catalog, defaults: defaults)?.voice == "lake")
        catalog.voices.removeAll()
        #expect(VoiceChoice.selected(in: catalog, defaults: defaults) == nil)
    }

    private func answer(_ id: String, _ text: String) -> HarnessMessage {
        HarnessMessage(id: id, role: .named(.assistant), createdAt: "t", timeline: [
            TimelineBlock(id: id + "-text", _type: .named(.content), content: text)
        ])
    }

    @Test func earlyChatTextWaitsForPlaybackAndIsCutOffOnInterruption() {
        let old = answer("previous", "Welcome.")
        var transcript = VoiceTranscript(history: [old])
        transcript.hear("Which", final: false)
        #expect(transcript.display([old]).last?.content == "Which")
        transcript.hear("Which door?", final: true)
        let caller = HarnessMessage(id: "u", role: .named(.user), createdAt: "t", content: "Which door?")
        let reply = answer("a", "The second\n\ndoor on the left.")
        let messages = [old, caller, reply]
        #expect(transcript.display(messages).last?.timeline?.isEmpty == true)
        transcript.beginReply()
        transcript.speak("The second door")
        let shown = transcript.display(messages)
        #expect(shown.map(\.id) == ["previous", "u", "a"])
        #expect(shown.first == old)
        #expect(shown.last?.timeline?.first?.content?.trimmingCharacters(in: .whitespacesAndNewlines) == "The second\n\ndoor")
        transcript.hear("Wait", final: false)
        transcript.finish(interrupted: true)
        #expect(transcript.display(messages).map(\.content) == [nil, "Which door?", "The second door", "Wait"])
        #expect(reply.timeline?.first?.content == "The second\n\ndoor on the left.")
    }

    @Test func theSpokenReplyShowsWhileTheChatCatchesUpOnlyOnce() {
        var transcript = VoiceTranscript(history: [])
        transcript.hear("Tell me", final: true)
        transcript.beginReply()
        transcript.speak("Once upon")
        #expect(transcript.display([]).map(\.content) == ["Tell me", "Once upon"])
        let caller = HarnessMessage(id: "u", role: .named(.user), createdAt: "t", content: "Tell me")
        let messages = [caller, answer("a", "Once up")]
        #expect(transcript.display(messages).last?.timeline?.first?.content == "Once upon")
        let final = [caller, answer("a", "Once upon a time.")]
        transcript.finish(interrupted: false)
        #expect(transcript.display(final) == final)
    }

    @Test func lateRepliesStayWithTheirQuestionAndUnheardRepliesDisappear() {
        var transcript = VoiceTranscript(history: [])
        transcript.hear("First", final: true)
        transcript.beginReply()
        transcript.finish(interrupted: true)
        transcript.hear("Second", final: true)
        transcript.beginReply()
        transcript.speak("Hello")
        let first = HarnessMessage(id: "u1", role: .named(.user), createdAt: "t", content: "First")
        let late = [first, answer("a1", "Nobody heard this.")]
        let shown = transcript.display(late)
        #expect(shown.map(\.content) == ["First", "Second", "Hello"])
        #expect(!shown.contains { $0.id == "a1" })
        let second = HarnessMessage(id: "u2", role: .named(.user), createdAt: "t", content: "Second")
        let updated = transcript.display(late + [second, answer("a2", "Hello there.")])
        #expect(updated.map(\.id) == ["u1", "u2", "a2"])
        #expect(updated.last?.timeline?.first?.content?.trimmingCharacters(in: .whitespaces) == "Hello")
    }

    @Test func aRepeatedQuestionDoesNotOverwriteThePreviousAnswerOrRevealLaterTools() {
        var transcript = VoiceTranscript(history: [])
        for _ in 0..<2 {
            transcript.hear("Again", final: true)
            transcript.beginReply()
            transcript.speak("One")
            transcript.finish(interrupted: false)
        }
        let caller = HarnessMessage(id: "u", role: .named(.user), createdAt: "t", content: "Again")
        let history = [caller, answer("a", "One.")]
        #expect(transcript.display(history).map(\.content) == ["Again", nil, "Again", "One"])

        var next = answer("later", "Still talking.")
        next.timeline?.append(TimelineBlock(id: "search", _type: .named(.toolCall), name: "search"))
        transcript.hear("More", final: true)
        transcript.beginReply()
        transcript.speak("Still")
        let question = HarnessMessage(id: "next", role: .named(.user), createdAt: "t", content: "More")
        let updated = history + [question, next]
        #expect(transcript.display(updated).last?.timeline?.map(\.id) == ["later-text"])
        transcript.speak("Still talking.")
        #expect(transcript.display(updated).last?.timeline?.map(\.id) == ["later-text", "search"])
    }

    @Test func aTurnOfSeveralPeopleShowsOnceBesideTheChatsCopyInParagraphs() {
        var transcript = VoiceTranscript(history: [])
        transcript.tell([.init(speaker: 1, text: "Did you see the game?")])
        transcript.hear("Did you see the game?", final: true)
        transcript.tell([.init(speaker: 2, text: "Yes, all of it."), .init(speaker: 1, text: "Tin, who won?")])
        transcript.hear("Yes, all of it. Tin, who won?", final: true)
        let heard = transcript.display([])
        #expect(heard.map(\.content) == ["Did you see the game? Yes, all of it. Tin, who won?"])
        #expect(heard.first?.spoken == [
            Components.Schemas.SpokenPart(speaker: 1, text: "Did you see the game?"),
            Components.Schemas.SpokenPart(speaker: 2, text: "Yes, all of it."),
            Components.Schemas.SpokenPart(speaker: 1, text: "Tin, who won?"),
        ])
        // The reply's run starts before the reply is announced, and shows the turn.
        let kept = HarnessMessage(id: "u", role: .named(.user), createdAt: "t", content: "Did you see the game?\n\nYes, all of it.\n\nTin, who won?")
        #expect(transcript.display([kept]) == [kept])
        transcript.beginReply()
        transcript.speak("The home side.")
        transcript.finish(interrupted: false)
        let reply = answer("a", "The home side.")
        #expect(transcript.display([kept, reply]) == [kept, reply])
        transcript.hear("Thanks", final: false)
        let next = transcript.display([kept, reply])
        #expect(next.map(\.content) == [kept.content, nil, "Thanks"])
        #expect(next.last?.spoken == nil)
    }

    @Test func wordsHeardAfterAChatRunShowsATurnShowAtOnceAsBeingHeard() {
        var transcript = VoiceTranscript(history: [])
        transcript.tell([.init(speaker: 1, text: "Did you see the game?")])
        transcript.hear("Did you see the game?", final: true)
        let first = HarnessMessage(id: "u", role: .named(.user), createdAt: "t", content: "Did you see the game?")
        #expect(transcript.display([first]) == [first])
        transcript.hear("Yes, all", final: false)
        var shown = transcript.display([first])
        #expect(shown.first == first)
        #expect(shown.map(\.content) == ["Did you see the game?", "Yes, all"])
        transcript.tell([.init(speaker: 2, text: "Yes, all of it.")])
        transcript.hear("Yes, all of it.", final: true)
        shown = transcript.display([first])
        #expect(shown.map(\.content) == ["Did you see the game?", "Yes, all of it."])
        #expect(shown.last?.spoken == [Components.Schemas.SpokenPart(speaker: 2, text: "Yes, all of it.")])
        #expect(shown.last?.id != shown.first?.id)
        #expect(shown.last?.id == transcript.display([first]).last?.id)
        // A reply the run began for the first words stays above what is heard.
        let begun = answer("a", "Hm.")
        #expect(transcript.display([first, begun]).map(\.id) == ["u", "a", shown.last?.id])
        // The next run's copy shows all of it, and nothing is left as heard.
        let both = HarnessMessage(id: "u2", role: .named(.user), createdAt: "t", content: "Did you see the game?\n\nYes, all of it.")
        #expect(transcript.display([both]) == [both])
        // A question of other words leaves everything heard to show.
        let other = HarnessMessage(id: "o", role: .named(.user), createdAt: "t", content: "Did you see the match?")
        #expect(transcript.display([other]).map(\.content) == ["Did you see the match?", "Did you see the game? Yes, all of it."])
    }

    @Test func aTurnTheVoiceSessionOverheardIsMarkedByHowManyTurnsWereHeardAfterIt() {
        var transcript = VoiceTranscript(history: [])
        transcript.tell([.init(speaker: 1, text: "Shall we go to Canberra?")])
        transcript.hear("Shall we go to Canberra?", final: true)
        #expect(transcript.display([]).first?.spoken == nil)
        // One voice alone shows its parts apart once some of it was overheard.
        transcript.overhear(later: 0)
        #expect(transcript.display([]).first?.spoken == [
            Components.Schemas.SpokenPart(speaker: 1, text: "Shall we go to Canberra?", overheard: true),
        ])
        transcript.tell([.init(speaker: 2, text: "Not this year."), .init(speaker: 1, text: "It is far.")])
        transcript.hear("Not this year. It is far.", final: true)
        // A turn without words is one of the turns counted.
        transcript.hear(" ", final: true)
        transcript.tell([.init(speaker: 1, text: "Tin, how far is it?")])
        transcript.hear("Tin, how far is it?", final: true)
        transcript.overhear(later: 2)
        transcript.overhear(later: 4)
        transcript.overhear(later: -1)
        transcript.hear("By car", final: false)
        let asked = transcript.display([]).first
        #expect(asked?.content == "Shall we go to Canberra? Not this year. It is far. Tin, how far is it? By car")
        let parts = [
            Components.Schemas.SpokenPart(speaker: 1, text: "Shall we go to Canberra?", overheard: true),
            Components.Schemas.SpokenPart(speaker: 2, text: "Not this year.", overheard: true),
            Components.Schemas.SpokenPart(speaker: 1, text: "It is far.", overheard: true),
            Components.Schemas.SpokenPart(speaker: 1, text: "Tin, how far is it? By car"),
        ]
        #expect(asked?.spoken == parts)
        // A chat's copy of the first words leaves the rest as it was marked.
        let first = HarnessMessage(id: "u", role: .named(.user), createdAt: "t", content: "Shall we go to Canberra?\n\nNot this")
        #expect(transcript.display([first]).last?.spoken == [
            Components.Schemas.SpokenPart(speaker: 2, text: "year.", overheard: true),
        ] + parts.dropFirst(2))
        // The question a reply answers keeps its marks, and the turns after
        // the reply are counted anew.
        transcript.beginReply()
        transcript.hear("Thanks.", final: true)
        transcript.overhear(later: 1)
        #expect(transcript.display([]).map(\.spoken) == [parts, nil])
        transcript.overhear(later: 0)
        transcript.hear("Bye", final: false)
        #expect(transcript.display([]).last?.spoken == [
            Components.Schemas.SpokenPart(speaker: 1, text: "Thanks.", overheard: true),
            Components.Schemas.SpokenPart(speaker: 1, text: "Bye"),
        ])
    }

    @Test func theSameWordsAgainAfterAnAnnouncedReplyAreANewTurn() {
        var transcript = VoiceTranscript(history: [])
        transcript.hear("Again", final: true)
        let asked = HarnessMessage(id: "u", role: .named(.user), createdAt: "t", content: "Again")
        #expect(transcript.display([asked]) == [asked])
        transcript.beginReply()
        transcript.speak("One")
        transcript.finish(interrupted: false)
        let reply = answer("a", "One")
        transcript.hear("Again", final: true)
        let shown = transcript.display([asked, reply])
        #expect(shown.map(\.content) == ["Again", nil, "Again"])
        #expect(shown.map(\.id).prefix(2) == ["u", "a"])
        #expect(shown.last?.id != "u")
    }

    @Test func aPartOfNoKnownSpeakerBeingHeardGoesOnWithThePartBeforeIt() {
        var transcript = VoiceTranscript(history: [])
        transcript.tell([.init(speaker: nil, text: "Shall we go?"), .init(speaker: 2, text: "Not this year."), .init(speaker: nil, text: "Maybe the next.")])
        transcript.hear("Shall we go? Not this year. Maybe the next.", final: true)
        // Only with nothing before it is such a part the first speaker's.
        #expect(transcript.display([]).first?.spoken == [
            Components.Schemas.SpokenPart(speaker: 1, text: "Shall we go?"),
            Components.Schemas.SpokenPart(speaker: 2, text: "Not this year. Maybe the next."),
        ])
        // So does a turn none of whose speakers were told.
        transcript.hear("Or never.", final: true)
        #expect(transcript.display([]).first?.spoken?.last == Components.Schemas.SpokenPart(speaker: 2, text: "Not this year. Maybe the next. Or never."))
    }

    @Test func wordsBeingHeardGoOnWithTheSpeakerBeforeThemAndOneSpeakerShowsAsToday() {
        var transcript = VoiceTranscript(history: [])
        transcript.tell([.init(speaker: 1, text: "Shall we go?")])
        transcript.hear("Shall we go?", final: true)
        transcript.hear("Not this", final: false)
        #expect(transcript.display([]).first?.spoken == nil)
        transcript.tell([.init(speaker: 2, text: "Not this year.")])
        transcript.hear("Not this year.", final: true)
        transcript.hear(" Maybe next", final: false)
        #expect(transcript.display([]).first?.spoken == [
            Components.Schemas.SpokenPart(speaker: 1, text: "Shall we go?"),
            Components.Schemas.SpokenPart(speaker: 2, text: "Not this year. Maybe next"),
        ])
        transcript.beginReply()
        transcript.hear("Thank you both.", final: true)
        let shown = transcript.display([])
        #expect(shown.map(\.content) == ["Shall we go? Not this year. Maybe next", "Thank you both."])
        #expect(shown.first?.spoken?.count == 2)
        #expect(shown.last?.spoken == nil)
    }
}
