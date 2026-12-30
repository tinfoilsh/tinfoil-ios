import Foundation

/// A stretch of a spoken turn that one person said.
struct SpokenPart: Equatable {
    /// The speaker's number, from 1 in the order the voices were first heard.
    var speaker: Int
    var text: String
    /// Whether the voice session took the words as not said to the assistant.
    var overheard = false
}

/// The fills that set speakers after the first apart, in the order given.
enum SpeakerShade: CaseIterable {
    case blue, green, gray
}

enum VoiceSpeakers {
    /// Words as they were heard or as a chat keeps them, of a speaker who
    /// may not be known.
    struct Heard: Equatable {
        var speaker: Int?
        var text: String
        /// Whether the voice session took the words as not said to the assistant.
        var overheard = false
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

    /// What was heard as the parts that one speaker said each: what one
    /// speaker said in a row is one part, unless only some of it was
    /// overheard. Words of no known speaker go on with those before them,
    /// and are the first speaker's when nothing is before them.
    static func kept(_ heard: [Heard]) -> [SpokenPart] {
        var parts: [SpokenPart] = []
        for part in heard {
            let text = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let told = part.speaker.flatMap { $0 >= Constants.Voice.Speakers.first ? $0 : nil }
            let speaker = told ?? parts.last?.speaker ?? Constants.Voice.Speakers.first
            if let last = parts.indices.last, parts[last].speaker == speaker, parts[last].overheard == part.overheard {
                parts[last].text += " " + text
            } else {
                parts.append(SpokenPart(speaker: speaker, text: text, overheard: part.overheard))
            }
        }
        return parts
    }

    /// The parts left of what was heard once the words a chat already shows
    /// are taken from their start, word by word, or nil when the chat shows
    /// other words.
    static func after(_ shown: String, in heard: [Heard]) -> [Heard]? {
        let said = shown.split(whereSeparator: \.isWhitespace)
        guard !said.isEmpty else { return nil }
        var rest: [Heard] = []
        var taken = 0
        for part in heard {
            let words = part.text.split(whereSeparator: \.isWhitespace)
            let count = min(words.count, said.count - taken)
            guard words.prefix(count).elementsEqual(said[taken..<(taken + count)]) else { return nil }
            taken += count
            if count < words.count {
                rest.append(Heard(speaker: part.speaker, text: words.dropFirst(count).joined(separator: " "), overheard: part.overheard))
            }
        }
        return taken < said.count ? nil : rest
    }

    /// The parts of a turn that show in a bubble each: none when only the
    /// conversation's first speaker was heard and nothing was overheard,
    /// whose words show as typed.
    static func apart(_ heard: [Heard]) -> [SpokenPart] {
        let parts = kept(heard)
        return parts.contains { $0.speaker > Constants.Voice.Speakers.first || $0.overheard } ? parts : []
    }
}
