import Foundation
import Testing
@testable import TinfoilChat

@Suite("Voice conversations")
struct VoiceModeTests {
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
        transcript.finish(history: messages, interrupted: true)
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
        transcript.finish(history: final, interrupted: false)
        #expect(transcript.display(final) == final)
    }
}
