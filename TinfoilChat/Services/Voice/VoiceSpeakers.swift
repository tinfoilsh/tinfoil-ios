import Foundation

/// A stretch of a spoken turn that one person said.
struct SpokenPart: Equatable {
    /// The speaker's number, from 1 in the order the voices were first heard.
    var speaker: Int
    var text: String
}

/// The fills that set speakers after the first apart, in the order given.
enum SpeakerShade: CaseIterable {
    case blue, green, gray
}

enum VoiceSpeakers {
    /// Words as they were heard or as a chat keeps them, of a speaker who
    /// may not be known.
    typealias Heard = (speaker: Int?, text: String)

    private struct Sentence {
        let text: String
        let closed: Bool
    }

    private struct Piece {
        let speaker: Int
        let sentence: Sentence
    }

    /// The number in the voice service's name for a voice, "Speaker 2". A
    /// name of any other form is no speaker's.
    static func number(ofLabel label: String?) -> Int? {
        let prefix = Constants.Voice.Speakers.labelPrefix
        guard let label, label.hasPrefix(prefix) else { return nil }
        let digits = label.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.count <= Constants.Voice.Speakers.maximumLabelDigits,
              digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// The shade of a speaker's words, or nil for the conversation's first
    /// speaker, whose words look as typed ones do.
    static func shade(of speaker: Int) -> SpeakerShade? {
        let first = Constants.Voice.Speakers.first
        guard speaker > first else { return nil }
        let shades = SpeakerShade.allCases
        return shades[(speaker - first - 1) % shades.count]
    }

    /// Gives each sentence to one speaker. A short turn can come split in the
    /// middle of a sentence: such a sentence goes whole to the speaker who
    /// said most of its words, and the sentences around it stay whose they
    /// were. Words of no known speaker go on with those before them, and are
    /// the first speaker's when nothing is before them.
    static func settled(_ heard: [Heard]) -> [SpokenPart] {
        var pieces: [Piece] = []
        var last: Int?
        for part in heard {
            let cut = sentences(of: part.text)
            guard !cut.isEmpty else { continue }
            let told = part.speaker.flatMap { $0 >= Constants.Voice.Speakers.first ? $0 : nil }
            let speaker = told ?? last ?? Constants.Voice.Speakers.first
            last = speaker
            pieces += cut.map { Piece(speaker: speaker, sentence: $0) }
        }
        var whole: [SpokenPart] = []
        var start = 0
        while start < pieces.count {
            var end = start
            while end < pieces.count - 1, !pieces[end].sentence.closed { end += 1 }
            let sentence = pieces[start...end]
            let speaker = mostSaid(sentence, before: whole.last?.speaker)
            let text = sentence.map(\.sentence.text).joined(separator: " ")
            if let last = whole.indices.last, whole[last].speaker == speaker {
                whole[last].text += " " + text
            } else {
                whole.append(SpokenPart(speaker: speaker, text: text))
            }
            start = end + 1
        }
        return whole
    }

    /// The parts of a turn that show in a bubble each: none when only the
    /// conversation's first speaker was heard, whose words show as typed.
    static func apart(_ heard: [Heard]) -> [SpokenPart] {
        let parts = settled(heard)
        return parts.contains { $0.speaker > Constants.Voice.Speakers.first } ? parts : []
    }

    /// Whether a voice other than the conversation's first said enough in a
    /// row to count as another person in the room.
    static func hasSecondVoice(_ heard: [Heard]) -> Bool {
        settled(heard).contains {
            $0.speaker > Constants.Voice.Speakers.first && words(in: $0.text) >= Constants.Voice.Speakers.secondVoiceWords
        }
    }

    private static func words(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// A text cut into its sentences in one pass. A point or the like closes
    /// a sentence only before a space or the end of the text: one inside a
    /// number, as in 1.5, closes nothing.
    private static func sentences(of text: String) -> [Sentence] {
        let characters = Array(text)
        var found: [Sentence] = []
        var start = 0
        var index = 0
        while index < characters.count {
            guard Constants.Voice.Speakers.sentenceClosers.contains(characters[index]) else {
                index += 1
                continue
            }
            var end = index + 1
            while end < characters.count, Constants.Voice.Speakers.afterACloser.contains(characters[end]) { end += 1 }
            if end == characters.count || characters[end].isWhitespace {
                found.append(Sentence(text: trimmed(characters[start..<end]), closed: true))
                start = end
            }
            index = end
        }
        let rest = trimmed(characters[start...])
        if !rest.isEmpty { found.append(Sentence(text: rest, closed: false)) }
        return found
    }

    private static func trimmed(_ characters: ArraySlice<Character>) -> String {
        String(characters).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Who said most words of a sentence, or the speaker before it on a tie.
    private static func mostSaid(_ pieces: ArraySlice<Piece>, before: Int?) -> Int {
        var said: [Int: Int] = [:]
        var speakers: [Int] = []
        for piece in pieces {
            if said[piece.speaker] == nil { speakers.append(piece.speaker) }
            said[piece.speaker, default: 0] += words(in: piece.sentence.text)
        }
        let most = said.values.max()
        let leading = speakers.filter { said[$0] == most }
        if let before, leading.contains(before) { return before }
        return leading.first ?? Constants.Voice.Speakers.first
    }
}
