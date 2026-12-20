import Foundation

/// The rows the chat table shows for the open chat. The table measures,
/// animates and scrolls its rows by id, and expects a turn to show its message
/// and the reply under it at once, the reply empty until it streams: the empty
/// row shows the waiting dots and holds the space the message is scrolled up
/// into. The harness answers a turn by storing the message under an id of its
/// own and names the reply only when it starts, so rows keep the ids they were
/// first shown with, and a reply that has not started shows as an empty row
/// the reply then fills.
@MainActor
final class ChatRows {
    /// A turn's message, as first shown, and the row its reply fills.
    private struct Awaited {
        let shownId: String
        let content: String
        let replyRowId: String
        let replyShownAt: Date
    }

    private struct Mapped {
        let wire: HarnessMessage
        let streaming: Bool
        let view: Message
    }

    private var chatId: String?
    /// The ids rows were shown with, by the harness's ids of their messages.
    private var shownIds: [String: String] = [:]
    private var messageIds: [String: String] = [:]
    private var awaited: Awaited?
    /// Messages as last shown, so a frame rebuilds only the messages it changed.
    private var mapped: [String: Mapped] = [:]

    /// The open chat's messages as rows. running says a turn of the chat is
    /// under way; replyModelName names the model on the row a reply waits in.
    func rows(chatId: String?, messages: [HarnessMessage], running: Bool, replyModelName: String?, voice: VoiceTranscript? = nil) -> [Message] {
        if chatId != self.chatId {
            // A chat that keeps its messages under another id is the same
            // conversation on screen; another chat starts its rows afresh.
            let sameConversation = self.chatId == nil || messages.contains { mapped[$0.id] != nil || shownIds[$0.id] != nil }
            self.chatId = chatId
            if !sameConversation {
                shownIds = [:]
                messageIds = [:]
                awaited = nil
                mapped = [:]
            }
        }
        // Either stream can arrive first. Keep the live row only when it
        // was already on screen before the stored message arrived.
        let messages = voice?.display(messages) { live, stored in
            if mapped[live] != nil, mapped[stored] == nil, shownIds[stored] == nil {
                bind(stored, to: live)
            }
        } ?? messages
        bindReplacedIds(messages)
        if running, let last = messages.last, last.role.value1 == .user {
            let shownId = shownIds[last.id] ?? last.id
            if awaited?.shownId != shownId {
                awaited = Awaited(shownId: shownId, content: last.content ?? "", replyRowId: UUID().uuidString.lowercased(), replyShownAt: Date())
            }
        }
        var kept: [String: Mapped] = [:]
        var rows = messages.enumerated().map { index, wire -> Message in
            let streaming = running && index == messages.count - 1
            let shownId = shownIds[wire.id] ?? wire.id
            // The reply streaming changes with nearly every frame, and telling
            // whether it did compares every step it holds, the pages a search
            // read included, so it is built again without asking.
            let streamsReply = streaming && wire.role.value1 == .assistant
            if !streamsReply, let previous = mapped[wire.id], previous.streaming == streaming, previous.view.id == shownId, previous.wire == wire {
                kept[wire.id] = previous
                return previous.view
            }
            let view = ChatViewMapping.message(wire, streaming: streaming, shownAs: shownId)
            kept[wire.id] = Mapped(wire: wire, streaming: streaming, view: view)
            return view
        }
        mapped = kept
        if running, let awaited, awaitsReply(messages) {
            var reply = Message(id: awaited.replyRowId, role: .assistant, content: "", timestamp: awaited.replyShownAt)
            reply.isStreaming = true
            reply.modelDisplayName = replyModelName
            rows.append(reply)
        }
        return rows
    }

    /// The harness's id of the message a row shows, which requests about the
    /// message name.
    func messageId(ofRow rowId: String) -> String {
        messageIds[rowId] ?? rowId
    }

    private func bind(_ messageId: String, to rowId: String) {
        shownIds[messageId] = rowId
        messageIds[rowId] = messageId
    }

    /// The row of a reply that has not started: the row it waits in, which
    /// shows the error when the turn ends without one.
    func awaitedReplyRowId(_ messages: [HarnessMessage]) -> String? {
        awaitsReply(messages) ? awaited?.replyRowId : nil
    }

    /// Gives the messages a turn replaced the ids their rows were shown with:
    /// the message sent, once the harness stores it under its own id, and the
    /// reply, which fills the row it was awaited in.
    private func bindReplacedIds(_ messages: [HarnessMessage]) {
        guard let awaited, let userIndex = messages.lastIndex(where: { $0.role.value1 == .user }) else { return }
        let user = messages[userIndex]
        if user.id != awaited.shownId, shownIds[user.id] == nil, (user.content ?? "") == awaited.content,
           !messages.contains(where: { (shownIds[$0.id] ?? $0.id) == awaited.shownId }) {
            bind(user.id, to: awaited.shownId)
        }
        guard (shownIds[user.id] ?? user.id) == awaited.shownId, messages.indices.contains(userIndex + 1) else { return }
        let reply = messages[userIndex + 1]
        guard reply.role.value1 == .assistant else { return }
        if shownIds[reply.id] == nil { bind(reply.id, to: awaited.replyRowId) }
        self.awaited = nil
    }

    private func awaitsReply(_ messages: [HarnessMessage]) -> Bool {
        guard let awaited, let last = messages.last, last.role.value1 == .user else { return false }
        return (shownIds[last.id] ?? last.id) == awaited.shownId
    }
}
