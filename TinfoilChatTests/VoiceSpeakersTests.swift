import Testing
@testable import TinfoilChat

@Suite("Voice speakers")
struct VoiceSpeakersTests {
    private func kept(_ heard: (Int?, String)...) -> [SpokenPart] {
        VoiceSpeakers.kept(heard.map { (speaker: $0.0, text: $0.1) })
    }

    @Test func eachSpeakerGetsOnePartForWhatTheySaidInARow() {
        let parts = kept(
            (2, "Hey. Are you still coming for dinner tonight?"),
            (1, "Yes, I will be there at 8."),
            (1, "Should I bring some wine?")
        )
        #expect(parts == [
            SpokenPart(speaker: 2, text: "Hey. Are you still coming for dinner tonight?"),
            SpokenPart(speaker: 1, text: "Yes, I will be there at 8. Should I bring some wine?"),
        ])
    }

    @Test func aSentenceToldInPartsStaysAsItWasTold() {
        // Which speaker a whole sentence is given to is the voice service's choice.
        #expect(kept((2, "Tinfoil."), (1, "How far is"), (2, "Sydney from Canberra?")) == [
            SpokenPart(speaker: 2, text: "Tinfoil."),
            SpokenPart(speaker: 1, text: "How far is"),
            SpokenPart(speaker: 2, text: "Sydney from Canberra?"),
        ])
    }

    @Test func wordsOfAVoiceNotToldGoOnWithThoseBeforeThem() {
        #expect(kept((1, "Hello."), (nil, "and then")) == [SpokenPart(speaker: 1, text: "Hello. and then")])
        #expect(kept((2, "Good morning to you."), (nil, "How are")) == [
            SpokenPart(speaker: 2, text: "Good morning to you. How are")
        ])
        #expect(kept((nil, "Nobody told"), (0, "whose words"), (-4, "these are.")) == [
            SpokenPart(speaker: 1, text: "Nobody told whose words these are.")
        ])
        #expect(kept((2, " "), (nil, "First words.")) == [SpokenPart(speaker: 1, text: "First words.")])
        #expect(kept((nil, "Shall we go?"), (2, "Not this year."), (nil, "Maybe the next.")) == [
            SpokenPart(speaker: 1, text: "Shall we go?"),
            SpokenPart(speaker: 2, text: "Not this year. Maybe the next."),
        ])
        #expect(kept().isEmpty)
    }

    @Test func whatAChatAlreadyShowsIsTakenFromTheStartOfWhatWasHeard() throws {
        let heard: [VoiceSpeakers.Heard] = [(speaker: 1, text: "Did you see  the game?"), (speaker: 2, text: "Yes, all of it."), (speaker: nil, text: " and then")]
        let rest = try #require(VoiceSpeakers.after("Did you see the game?\n\nYes, all", in: heard))
        #expect(rest.map(\.speaker) == [2, nil])
        #expect(rest.map(\.text) == ["of it.", "and then"])
        #expect(try #require(VoiceSpeakers.after("Did you see the game? Yes, all of it. and then", in: heard)).isEmpty)
        #expect(VoiceSpeakers.after("Did you see the match?", in: heard) == nil)
        #expect(VoiceSpeakers.after("Did you see the game? Yes, all of it. and then some more", in: heard) == nil)
        #expect(VoiceSpeakers.after(" ", in: heard) == nil)
    }

    @Test func onlyTurnsWithAnotherVoiceShowTheirPartsApart() {
        #expect(VoiceSpeakers.apart([(speaker: 1, text: "Hello there."), (speaker: nil, text: "How are you?")]).isEmpty)
        #expect(VoiceSpeakers.apart([(speaker: nil, text: "Hello there.")]).isEmpty)
        #expect(VoiceSpeakers.apart([(speaker: 2, text: "Hello there.")]) == [SpokenPart(speaker: 2, text: "Hello there.")])
        #expect(VoiceSpeakers.apart([(speaker: 1, text: "Hello."), (speaker: 3, text: "Hi.")]) == [
            SpokenPart(speaker: 1, text: "Hello."), SpokenPart(speaker: 3, text: "Hi."),
        ])
    }

    @Test func speakersAfterTheFirstTakeTheShadesInOrderThenStartOver() {
        #expect(VoiceSpeakers.shade(of: 1) == nil)
        #expect(VoiceSpeakers.shade(of: 0) == nil)
        #expect((2...8).map(VoiceSpeakers.shade) == [.blue, .green, .gray, .blue, .green, .gray, .blue])
        #expect(VoiceSpeakers.shade(of: .max) != nil)
    }

    @Test func onlyTheVoiceServicesOwnNamesGiveASpeakerNumber() {
        #expect(VoiceSpeakers.number(ofLabel: "Speaker 1") == 1)
        #expect(VoiceSpeakers.number(ofLabel: "Speaker 12") == 12)
        #expect(VoiceSpeakers.number(ofLabel: "Speaker 999") == 999)
        for label in [nil, "", "Speaker ", "Speaker one", "Speaker 1000", "Speaker -2", "Speaker 2 ", "speaker 2", "Alice", "Speaker ٣",
                      "Speaker " + String(repeating: "9", count: 400)] {
            #expect(VoiceSpeakers.number(ofLabel: label) == nil)
        }
    }
}
