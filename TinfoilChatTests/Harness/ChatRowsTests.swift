import Foundation
import Testing
@testable import TinfoilChat

/// The chat table lays out a turn as main did: the message sent and an empty
/// reply row under it at once, each row keeping its id while the harness
/// replaces the messages it shows.
@Suite("Chat rows")
@MainActor
struct ChatRowsTests {
    private static func user(_ id: String, _ content: String) throws -> HarnessMessage {
        try HarnessMessage(jsonObject: ["id": id, "role": "user", "createdAt": "2026-01-01T00:00:00Z", "content": content])
    }

    private static func reply(_ id: String, _ text: String) throws -> HarnessMessage {
        try HarnessMessage(jsonObject: [
            "id": id, "role": "assistant", "createdAt": "2026-01-01T00:00:01Z",
            "timeline": [["id": "\(id)-c", "type": "content", "content": text]],
        ])
    }

    @Test func aTurnShowsItsMessageAndAnEmptyReplyThatTheReplyFillsUnderTheSameIds() throws {
        let rows = ChatRows()
        let earlier = [try Self.user("u0", "Hi"), try Self.reply("r0", "Hello")]
        // The message as sent, under the id the turn named it with.
        let sent = earlier + [try Self.user("client-1", "How are you?")]
        let waiting = rows.rows(chatId: "c", messages: sent, running: true, replyModelName: "Model")
        #expect(waiting.map(\.role) == [.user, .assistant, .user, .assistant])
        let placeholder = try #require(waiting.last)
        #expect(placeholder.content.isEmpty && placeholder.segments == nil && placeholder.isStreaming)
        #expect(placeholder.modelDisplayName == "Model")

        // The harness stores the message under its own id, then the reply
        // starts under one it chose.
        let stored = earlier + [try Self.user("u1", "How are you?")]
        let replaced = rows.rows(chatId: "c", messages: stored, running: true, replyModelName: "Model")
        #expect(replaced.map(\.id) == waiting.map(\.id))
        let streaming = rows.rows(chatId: "c", messages: stored + [try Self.reply("r1", "Fine")], running: true, replyModelName: "Model")
        #expect(streaming.map(\.id) == waiting.map(\.id))
        #expect(streaming.last?.content == "Fine")
        // Requests about a message name it by the harness's id.
        #expect(rows.messageId(ofRow: try #require(streaming.last?.id)) == "r1")
        #expect(rows.messageId(ofRow: streaming[2].id) == "u1")
        #expect(rows.messageId(ofRow: "u0") == "u0")

        // The rows keep those ids after the reply ends.
        let done = rows.rows(chatId: "c", messages: stored + [try Self.reply("r1", "Fine, thanks")], running: false, replyModelName: "Model")
        #expect(done.map(\.id) == waiting.map(\.id))
    }

    @Test func spokenRowsKeepTheirIdentityAsTheChatStoresRepeatedTurns() throws {
        let rows = ChatRows()
        var history = [try Self.user("old", "Again"), try Self.reply("previous", "Earlier")]
        var voice = VoiceTranscript(history: history)
        func display() -> [Message] {
            rows.rows(chatId: "call", messages: history, running: false, replyModelName: nil, voice: voice)
        }
        var expected = history.map(\.id)
        for turn in 1...3 {
            voice.hear("Aga", final: false)
            let question = try #require(display().last)
            expected.append(question.id)
            voice.hear("Again", final: true)
            voice.beginReply()
            voice.speak("Answer")
            let reply = try #require(display().last)
            expected.append(reply.id)
            history.append(try Self.user("user-\(turn)", "Again"))
            history.append(try Self.reply("answer-\(turn)", "Answer \(turn)"))
            let stored = display()
            #expect(stored.map(\.id) == expected)
            #expect(Set(expected).count == expected.count)
            #expect(stored.dropLast().last?.content == "Again")
            #expect(stored.last?.content.trimmingCharacters(in: .whitespaces) == "Answer")
            #expect(rows.messageId(ofRow: question.id) == "user-\(turn)")
            #expect(rows.messageId(ofRow: reply.id) == "answer-\(turn)")
            voice.finish(interrupted: false)
            #expect(display().last?.content == "Answer \(turn)")
        }
        let ended = rows.rows(chatId: "call", messages: history, running: false, replyModelName: nil)
        #expect(ended.map(\.id) == expected)
        #expect(ended.map { rows.messageId(ofRow: $0.id) } == history.map(\.id))
    }

    @Test func aStoredVoiceReplyKeepsItsRowWhenSpeechStartsLater() throws {
        let rows = ChatRows()
        var voice = VoiceTranscript(history: [])
        voice.hear("Where?", final: true)
        voice.beginReply()
        let history = [try Self.user("u", "Where?"), try Self.reply("a", "Over there")]
        let first = rows.rows(chatId: "call", messages: history, running: false, replyModelName: nil, voice: voice)
        voice.speak("Over")
        let spoken = rows.rows(chatId: "call", messages: history, running: false, replyModelName: nil, voice: voice)
        #expect(first.map(\.id) == ["u", "a"])
        #expect(first.last?.content == "")
        #expect(spoken.map(\.id) == first.map(\.id))
        #expect(spoken.last?.content.trimmingCharacters(in: .whitespaces) == "Over")
    }

    @Test func aCompactionMarkerIsNoRowOfItsOwn() throws {
        let rows = ChatRows()
        let marker = try HarnessMessage(jsonObject: [
            "id": "marker", "role": "compaction", "createdAt": "2026-01-01T00:00:02Z", "content": "## Goals and context\nA greeting.",
            "compaction": ["messages": 2, "startedAt": 1767225600000, "endedAt": 1767225601000, "model": "gpt-oss-120b", "version": 1],
        ])
        let earlier = [try Self.user("u0", "Hi"), try Self.reply("r0", "Hello"), marker]
        let sent = earlier + [try Self.user("client-1", "How are you?")]
        let waiting = rows.rows(chatId: "c", messages: sent.shown, running: true, replyModelName: nil)
        #expect(waiting.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(sent.markers().mapValues(\.id) == ["client-1": "marker"])

        // The reply fills the row under the message the marker sits above.
        let stored = earlier + [try Self.user("u1", "How are you?"), try Self.reply("r1", "Fine")]
        let streaming = rows.rows(chatId: "c", messages: stored.shown, running: true, replyModelName: nil)
        #expect(streaming.map(\.id) == waiting.map(\.id))
        #expect(stored.markers().mapValues(\.id) == ["u1": "marker"])
    }

    @Test func aRegeneratedReplyWaitsInARowUnderItsMessage() throws {
        let rows = ChatRows()
        let message = try Self.user("u1", "Again")
        _ = rows.rows(chatId: "c", messages: [message, try Self.reply("r1", "Old")], running: false, replyModelName: nil)
        let waiting = rows.rows(chatId: "c", messages: [message], running: true, replyModelName: nil)
        #expect(waiting.map(\.id).first == "u1")
        #expect(waiting.count == 2 && waiting.last?.role == .assistant)
        let regenerated = rows.rows(chatId: "c", messages: [message, try Self.reply("r2", "New")], running: true, replyModelName: nil)
        #expect(regenerated.map(\.id) == waiting.map(\.id))
    }

    @Test func aTurnThatEndsWithoutAReplyKeepsItsRowForTheError() throws {
        let rows = ChatRows()
        let sent = [try Self.user("client-1", "Hello")]
        let waiting = rows.rows(chatId: "c", messages: sent, running: true, replyModelName: nil)
        let ended = rows.rows(chatId: "c", messages: sent, running: false, replyModelName: nil)
        #expect(ended.count == 1)
        #expect(rows.awaitedReplyRowId(sent) == waiting.last?.id)
        // A retry fills the same row.
        let retried = rows.rows(chatId: "c", messages: sent, running: true, replyModelName: nil)
        #expect(retried.last?.id == waiting.last?.id)
    }

    @Test func aContinuedReplyStreamsIntoItsOwnRow() throws {
        let rows = ChatRows()
        let messages = [try Self.user("u1", "Go on"), try Self.reply("r1", "Part one")]
        let continued = rows.rows(chatId: "c", messages: messages, running: true, replyModelName: nil)
        #expect(continued.map(\.id) == ["u1", "r1"])
    }

    @Test func anotherChatDoesNotTakeOverTheTurnOfTheChatBefore() throws {
        let rows = ChatRows()
        let waiting = rows.rows(chatId: "a", messages: [try Self.user("client-1", "One")], running: true, replyModelName: nil)
        // Chat b's last message reads the same as the one chat a sent.
        let other = rows.rows(chatId: "b", messages: [try Self.user("u9", "One")], running: true, replyModelName: nil)
        #expect(other.first?.id == "u9")
        #expect(other.count == 2 && other.last?.id != waiting.last?.id)
    }

    @Test func aMessageKeptFromTheLastFrameStillTakesItsEnd() throws {
        let rows = ChatRows()
        let reply = try HarnessMessage(jsonObject: [
            "id": "r1", "role": "assistant", "createdAt": "2026-01-01T00:00:01Z",
            "timeline": [["id": "t1", "type": "thinking", "content": "Hmm"]],
        ])
        let thinking = rows.rows(chatId: "c", messages: [reply], running: true, replyModelName: nil)
        #expect(thinking.last?.isThinking == true)
        let ended = rows.rows(chatId: "c", messages: [reply], running: false, replyModelName: nil)
        #expect(ended.last?.isThinking == false)
    }
}
