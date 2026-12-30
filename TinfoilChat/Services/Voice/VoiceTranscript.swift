import Foundation

/// Playback and the chat's run arrive independently. Only project what has
/// been heard onto the visible rows; the run still owns the stored chat.
struct VoiceTranscript {
    private struct Turn {
        let question: HarnessMessage
        let replyID = UUID().uuidString
        var spoken = ""
        var interrupted: Bool?
    }

    private let before: String?
    private var turns: [Turn] = []
    private var draft = UUID().uuidString
    private var trailing = UUID().uuidString
    private var partial = ""
    private var committed = ""
    private var told: [VoiceSpeakers.Heard] = []
    // The parts of each turn heard since the last reply, none for a turn
    // without words.
    private var parts: [[VoiceSpeakers.Heard]] = []
    private var createdAt = StoredThread.timestamp(Date())

    init(history: [HarnessMessage]) {
        before = history.last?.id
    }

    private var heard: String {
        [committed, partial.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Who said each part of the turn whose words come next.
    mutating func tell(_ parts: [VoiceSpeakers.Heard]) {
        told = parts
    }

    mutating func hear(_ words: String, final: Bool) {
        if final {
            partial = words
            committed = heard
            partial = ""
            if words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append([])
            } else {
                parts.append(told.isEmpty ? [VoiceSpeakers.Heard(speaker: nil, text: words)] : told)
            }
            told = []
        } else {
            partial += words
        }
    }

    /// The voice session took a turn heard since the last reply as not said
    /// to the assistant: the one that `later` turns were heard after.
    mutating func overhear(later: Int) {
        guard later >= 0, later < parts.count else { return }
        let turn = parts.count - 1 - later
        for part in parts[turn].indices { parts[turn][part].overheard = true }
    }

    mutating func beginReply() {
        if let last = turns.indices.last, turns[last].interrupted == nil { turns[last].interrupted = true }
        turns.append(Turn(question: currentQuestion))
        draft = UUID().uuidString
        trailing = UUID().uuidString
        committed = ""
        partial = ""
        told = []
        parts = []
        createdAt = StoredThread.timestamp(Date())
    }

    mutating func speak(_ words: String) {
        guard let last = turns.indices.last, turns[last].interrupted == nil else { return }
        turns[last].spoken = words
    }

    mutating func finish(interrupted: Bool) {
        guard let last = turns.indices.last else { return }
        turns[last].interrupted = interrupted
    }

    private var heardParts: [VoiceSpeakers.Heard] {
        parts.flatMap { $0 } + [VoiceSpeakers.Heard(speaker: nil, text: partial)]
    }

    private func heardMessage(_ id: String, content: String, parts: [VoiceSpeakers.Heard]) -> HarnessMessage {
        let apart = VoiceSpeakers.apart(parts).map {
            Components.Schemas.SpokenPart(speaker: $0.speaker, text: $0.text, overheard: $0.overheard ? true : nil)
        }
        return HarnessMessage(id: id, role: .named(.user), createdAt: createdAt, content: content, spoken: apart.isEmpty ? nil : apart)
    }

    private var currentQuestion: HarnessMessage {
        heardMessage(draft, content: heard, parts: heardParts)
    }

    func display(_ history: [HarnessMessage], onMatch: (_ live: String, _ stored: String) -> Void = { _, _ in }) -> [HarnessMessage] {
        // The two streams have different IDs. Pair the questions in order so a
        // delayed snapshot can only fill the reply to its own question.
        let start = before.flatMap { id in history.lastIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        var shown = Array(history.prefix(start))
        var remaining = history[start...]
        var visible = turns
        let hearing = !heard.isEmpty
        if hearing { visible.append(Turn(question: currentQuestion)) }
        // What is heard and the chat's own copy does not show, which goes last.
        var unshown: HarnessMessage?
        for (index, turn) in visible.enumerated() {
            let text = turn.question.content ?? ""
            let words = text.split(whereSeparator: \.isWhitespace)
            var question = remaining.firstIndex {
                $0.role.value1 == .user && $0.content?.split(whereSeparator: \.isWhitespace) == words
            }
            if question == nil, hearing, index == visible.indices.last {
                // A run shows a turn while more is said: only the rest is
                // still being heard. Other words in the chat's last question
                // leave all of it heard.
                let kept = remaining.lastIndex { $0.role.value1 == .user }
                if let kept, let rest = VoiceSpeakers.after(history[kept].content ?? "", in: heardParts) {
                    question = kept
                    let later = rest.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }.joined(separator: " ")
                    if !later.isEmpty { unshown = heardMessage(trailing, content: later, parts: rest) }
                } else {
                    unshown = turn.question
                }
            } else if question == nil, index == visible.indices.last, turn.interrupted == nil {
                question = remaining.lastIndex { $0.role.value1 == .user }
            }
            if let question {
                onMatch(turn.question.id, history[question].id)
                shown.append(contentsOf: remaining[...question])
                remaining = remaining[(question + 1)...]
            } else if unshown != nil || !remaining.isEmpty {
                continue
            } else if !text.isEmpty {
                shown.append(turn.question)
            }
            if let reply = remaining.first, reply.role.value1 == .assistant {
                onMatch(turn.replyID, reply.id)
                remaining = remaining.dropFirst()
                if reply.isError == true || turn.interrupted == false {
                    shown.append(reply)
                } else if turn.interrupted != true || !turn.spoken.isEmpty {
                    shown.append(Self.reached(reply, words: turn.spoken))
                }
            } else if !turn.spoken.isEmpty && remaining.isEmpty {
                let reply = HarnessMessage(id: turn.replyID, role: .named(.assistant), createdAt: turn.question.createdAt)
                shown.append(Self.reached(reply, words: turn.spoken))
            }
        }
        if let last = remaining.last, last.role.value1 == .assistant, last.isError != true {
            shown.append(contentsOf: remaining.dropLast())
            shown.append(Self.reached(last, words: ""))
        } else {
            shown.append(contentsOf: remaining)
        }
        if let unshown { shown.append(unshown) }
        return shown
    }

    private static func reached(_ message: HarnessMessage, words: String) -> HarnessMessage {
        var copy = message
        var remaining = words[...]
        var blocks: [TimelineBlock] = []
        for var block in message.timeline ?? [] {
            guard block._type.value1 == .content else {
                blocks.append(block)
                continue
            }
            let text = block.content ?? ""
            var end = text.startIndex
            while end < text.endIndex {
                if !text[end].isWhitespace {
                    remaining = remaining.drop(while: \.isWhitespace)
                    if remaining.isEmpty { break }
                    remaining = remaining.dropFirst()
                }
                end = text.index(after: end)
            }
            if end > text.startIndex {
                block.content = String(text[..<end])
                blocks.append(block)
            }
            if end != text.endIndex { break }
        }
        if !remaining.isEmpty {
            if var last = blocks.last, last._type.value1 == .content {
                last.content = (last.content ?? "") + remaining
                blocks[blocks.count - 1] = last
            } else {
                blocks.append(TimelineBlock(id: message.id, _type: .named(.content), content: String(remaining)))
            }
        }
        copy.content = words
        copy.timeline = blocks
        return copy
    }
}
