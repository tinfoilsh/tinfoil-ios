import Foundation

/// Playback and the chat's run arrive independently. Only project what has
/// been heard onto the visible rows; the run still owns the stored chat.
struct VoiceTranscript {
    private var previous: Set<String>
    private var cuts: [String: String] = [:]
    private var draft = UUID().uuidString
    private var partial = ""
    private var committed = ""
    private var question: (id: String, text: String)?
    private var answer: (id: String, text: String)?
    private var createdAt = StoredThread.timestamp(Date())

    init(history: [HarnessMessage]) {
        previous = Set(history.map(\.id))
    }

    private var heard: String {
        [committed, partial.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    mutating func hear(_ words: String, final: Bool) {
        if final {
            partial = words
            committed = heard
            partial = ""
        } else {
            partial += words
        }
    }

    mutating func beginReply() {
        question = (draft, heard)
        draft = UUID().uuidString
        committed = ""
        partial = ""
        answer = (UUID().uuidString, "")
    }

    mutating func speak(_ words: String) {
        answer?.text = words
    }

    mutating func finish(history: [HarnessMessage], interrupted: Bool) {
        if interrupted, let answer, let reply = history.last(where: { $0.role.value1 == .assistant && !previous.contains($0.id) }) {
            cuts[reply.id] = answer.text
        }
        previous = Set(history.map(\.id))
        question = nil
        answer = nil
        createdAt = StoredThread.timestamp(Date())
    }

    func display(_ history: [HarnessMessage]) -> [HarnessMessage] {
        var shown = history
        for (id, text) in cuts {
            if let index = shown.firstIndex(where: { $0.id == id }) {
                shown[index] = Self.reached(shown[index], words: text)
            }
        }
        let newQuestion = history.contains { $0.role.value1 == .user && !previous.contains($0.id) }
        if !newQuestion, let question, !question.text.isEmpty {
            shown.append(HarnessMessage(id: question.id, role: .named(.user), createdAt: createdAt, content: question.text))
        }
        if let last = history.last, last.role.value1 == .assistant, !previous.contains(last.id), last.isError != true,
           answer != nil || !heard.isEmpty {
            shown[history.count - 1] = Self.reached(last, words: answer?.text ?? "")
        } else if let answer, !answer.text.isEmpty {
            let reply = HarnessMessage(id: answer.id, role: .named(.assistant), createdAt: createdAt)
            shown.append(Self.reached(reply, words: answer.text))
        }
        if !heard.isEmpty, question != nil || !newQuestion {
            shown.append(HarnessMessage(id: draft, role: .named(.user), createdAt: createdAt, content: heard))
        }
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
