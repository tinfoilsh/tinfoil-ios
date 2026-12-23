import Testing
@testable import TinfoilChat

@Suite("Voice speakers")
struct VoiceSpeakersTests {
    private func settled(_ heard: (Int?, String)...) -> [SpokenPart] {
        VoiceSpeakers.settled(heard.map { (speaker: $0.0, text: $0.1) })
    }

    private func hasSecondVoice(_ heard: (Int?, String)...) -> Bool {
        VoiceSpeakers.hasSecondVoice(heard.map { (speaker: $0.0, text: $0.1) })
    }

    @Test func eachSpeakerGetsOnePartForWhatTheySaidInARow() {
        let parts = settled(
            (2, "Hey. Are you still coming for dinner tonight?"),
            (1, "Yes, I will be there at 8."),
            (1, "Should I bring some wine?")
        )
        #expect(parts == [
            SpokenPart(speaker: 2, text: "Hey. Are you still coming for dinner tonight?"),
            SpokenPart(speaker: 1, text: "Yes, I will be there at 8. Should I bring some wine?"),
        ])
    }

    @Test func aSentenceSplitBetweenVoicesGoesToTheOneWhoSaidMostOfItsWords() {
        #expect(settled((2, "Tinfoil."), (1, "How far is"), (2, "Sydney from Canberra?")) == [
            SpokenPart(speaker: 2, text: "Tinfoil. How far is Sydney from Canberra?")
        ])
        // Four short words outweigh two long ones.
        #expect(settled((1, "Is it far to"), (2, "Johannesburg international?")) == [
            SpokenPart(speaker: 1, text: "Is it far to Johannesburg international?")
        ])
        #expect(settled((1, "Hello there. I think"), (2, "we should really go now."), (2, "Come on.")) == [
            SpokenPart(speaker: 1, text: "Hello there."),
            SpokenPart(speaker: 2, text: "I think we should really go now. Come on."),
        ])
    }

    @Test func anEvenlySplitSentenceGoesToTheSpeakerBeforeIt() {
        #expect(settled((1, "Okay."), (2, "one"), (1, "two")) == [SpokenPart(speaker: 1, text: "Okay. one two")])
        #expect(settled((2, "Okay."), (1, "one"), (2, "two")) == [SpokenPart(speaker: 2, text: "Okay. one two")])
        #expect(settled((3, "one"), (2, "two")) == [SpokenPart(speaker: 3, text: "one two")])
    }

    @Test func aPointInsideANumberEndsNoSentence() {
        #expect(settled((1, "It costs 1.5 dollars. Is that"), (2, "fine with you now?")) == [
            SpokenPart(speaker: 1, text: "It costs 1.5 dollars."),
            SpokenPart(speaker: 2, text: "Is that fine with you now?"),
        ])
        #expect(settled((1, "She said \"go.\" Then"), (2, "we all left together.")) == [
            SpokenPart(speaker: 1, text: "She said \"go.\""),
            SpokenPart(speaker: 2, text: "Then we all left together."),
        ])
    }

    @Test(.timeLimit(.minutes(1))) func aLongRunOfMarksIsReadOnce() {
        let marks = String(repeating: "!", count: 200_000)
        let unclosed = settled((1, marks + "a"))
        #expect(unclosed.count == 1)
        #expect(unclosed.first?.text.count == marks.count + 1)
        let closed = settled((2, String(repeating: "! ", count: 100_000)), (3, "Yes."))
        #expect(closed.map(\.speaker) == [2, 3])
        #expect(closed.first?.text.count == 199_999)
    }

    @Test func wordsOfAVoiceNotToldGoOnWithThoseBeforeThem() {
        #expect(settled((1, "Hello."), (nil, "and then")) == [SpokenPart(speaker: 1, text: "Hello. and then")])
        #expect(settled((2, "Good morning to you."), (nil, "How are")) == [
            SpokenPart(speaker: 2, text: "Good morning to you. How are")
        ])
        #expect(settled((nil, "Nobody told"), (0, "whose words"), (-4, "these are.")) == [
            SpokenPart(speaker: 1, text: "Nobody told whose words these are.")
        ])
        #expect(settled((2, " "), (nil, "First words.")) == [SpokenPart(speaker: 1, text: "First words.")])
        #expect(settled((nil, "Shall we go?"), (2, "Not this year."), (nil, "Maybe the next.")) == [
            SpokenPart(speaker: 1, text: "Shall we go?"),
            SpokenPart(speaker: 2, text: "Not this year. Maybe the next."),
        ])
        #expect(settled().isEmpty)
    }

    @Test func aSecondVoiceCountsFromItsFourthWordInARow() {
        #expect(!hasSecondVoice((1, "I will go."), (2, "Okay.")))
        #expect(!hasSecondVoice((1, "I will go."), (2, "See you tomorrow.")))
        #expect(hasSecondVoice((1, "I will go."), (2, "See you there tomorrow.")))
        #expect(hasSecondVoice((1, "What is the capital of Australia?"), (2, "Hey. Are you still coming for dinner tonight?")))
        #expect(hasSecondVoice((1, "I will go."), (2, "See you"), (nil, "there tomorrow.")))
        // A few words inside another speaker's sentence are that speaker's.
        #expect(!hasSecondVoice((1, "Could you"), (2, "tell me what time"), (1, "it is in Paris right now?")))
        #expect(!hasSecondVoice((1, "Tell me about the weather in Paris today.")))
        #expect(!hasSecondVoice((nil, "Tell me about the weather in Paris today.")))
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
