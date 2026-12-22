import Combine
import Foundation

/// A message the user sent while some of its files were still uploading.
/// This device holds it, with its files in the order they were attached,
/// until all of them have uploaded, and sends it only to the chat it was
/// written in.
struct HeldMessage {
    let id = UUID().uuidString.lowercased()
    let content: String
    let quote: String?
    var attachments: [Attachment]
    let options: TurnOptions
    weak var session: ChatSession?
    /// Whether the chat it was written in is still the one open.
    let isInItsChat: () -> Bool
}

/// The composer's draft once a message that was not sent comes back to it:
/// that message first, as it was written first, then what was typed since.
func composerDraft(returning returned: String, before draft: String) -> String {
    guard hasNonWhitespaceContent(draft) else { return returned }
    guard hasNonWhitespaceContent(returned) else { return draft }
    return returned + Constants.MessageQueue.returnedDraftSeparator + draft
}

extension ChatViewModel {
    // MARK: - Messages waiting for their files

    /// Holds the composer's message while some of its files are still
    /// uploading. The composer clears for the next message; this one goes
    /// once every file has uploaded.
    func holdMessage(_ content: String, options: TurnOptions, in session: ChatSession) {
        let attachments = pendingAttachments
        pendingAttachments = []
        attachmentError = nil
        heldMessage = HeldMessage(
            content: content,
            quote: session.takeQuote(),
            attachments: attachments,
            options: options,
            session: session,
            isInItsChat: session.controller.track()
        )
        // The chat may be left, or become able to take the message, at any
        // change of the session; each is looked at once it has applied.
        heldMessageWatch = session.objectWillChange.sink { [weak self] _ in self?.checkHeldMessage() }
        AccessibilityAnnouncer.announce(Constants.Accessibility.messageWaitsForUploads)
    }

    /// Looks at the held message again once the change under way has
    /// applied.
    func checkHeldMessage() {
        guard heldMessage != nil, heldMessageCheck == nil else { return }
        heldMessageCheck = Task { [weak self] in
            self?.heldMessageCheck = nil
            await self?.advanceHeldMessage()
        }
    }

    /// Sends the held message once all its files have uploaded and its chat
    /// takes a turn, in the same step that finds that chat still open, so it
    /// cannot reach another. It goes back to the composer instead when one of
    /// its files fails, or once its chat is no longer the one open.
    private func advanceHeldMessage() async {
        guard let held = heldMessage else { return }
        guard let session, session === held.session, held.isInItsChat(), attachmentsCanBeSent(held.attachments) else {
            returnHeldMessage()
            return
        }
        guard attachmentsAreReadyToSend(held.attachments) else { return }
        // It waits while the chat cannot take it yet, as while another turn
        // is being sent, or the queue behind a running reply is full.
        let queueFull = session.state.snapshot.queue.count >= Constants.MessageQueue.maxQueuedMessages
        guard canGenerateInCurrentChat, session.acceptsTurn, !(session.running && queueFull) else { return }
        if refitAttachments(held.attachments, for: session) {
            if let updated = heldMessage, !attachmentsCanBeSent(updated.attachments) {
                returnHeldMessage()
            }
            return
        }
        guard let sent = readyUploadedAttachments(for: held.attachments, storedChat: session.isOpenChatStored) else {
            returnHeldMessage()
            return
        }
        clearHeldMessage()
        forget(held.attachments)
        acknowledgeSharedImports(in: held.attachments)
        let fields = TurnFields(kind: .send, content: held.content, quote: held.quote, attachments: sent.isEmpty ? nil : sent, options: held.options)
        await session.send(fields)
    }

    /// Puts the held message back in the composer, unsent, ahead of what the
    /// composer holds: its files in their order, its text, and its quote
    /// while its chat is open and nothing else is quoted.
    func returnHeldMessage() {
        guard let held = heldMessage else { return }
        clearHeldMessage()
        pendingAttachments = held.attachments + pendingAttachments
        returnToDraft(held.content)
        if let quote = held.quote, let session, session === held.session, held.isInItsChat(), session.open.quote == nil {
            session.setQuote(quote)
        }
        AccessibilityAnnouncer.announce(Constants.Accessibility.heldMessageReturned)
    }

    /// Leaves the open stored chat, whose data the key no longer opens, for a
    /// new one. Messages the harness never accepted, as those it refused the
    /// key for, exist only here: they go back to the composer, ahead of what
    /// it holds, with their files as converted.
    func closeStoredChat(in session: ChatSession) {
        let unaccepted = session.takeUnacceptedMessages()
        let files = unaccepted.flatMap(\.attachments)
        let originals = pendingOriginals.merging(session.attachments.originalsOf(files)) { $1 }
        // The composer holds one quote: the one chosen since, or else the
        // last message's. An earlier one is the text of a reply, nothing the
        // user wrote.
        let quote = session.open.quote ?? unaccepted.last?.quote
        session.newChat(local: false)
        keepPendingOriginals(originals)
        session.setQuote(quote)
        guard !unaccepted.isEmpty else { return }
        pendingAttachments = files.map { file in
            var file = file
            // A turn sends the file's converted copy whole, under an id the
            // harness only derives the stored one from. The file as it was
            // uploaded is the one thing a turn names by where it is stored,
            // which was under the key that no longer opens the account's data.
            file.original = nil
            uploadedAttachments[file.id] = UploadedAttachment(attachment: file, forStoredChat: true)
            if let thumbnail = file.thumbnail { pendingImageThumbnails[file.id] = thumbnail }
            return ChatViewMapping.attachment(file)
        } + pendingAttachments
        for message in unaccepted { returnToDraft(message.content) }
        AccessibilityAnnouncer.announce(Constants.Accessibility.heldMessageReturned)
    }

    /// Adds the text of a message that was not sent to what the composer
    /// takes back.
    private func returnToDraft(_ content: String) {
        guard !content.isEmpty else { return }
        returnedDraft = returnedDraft.map { composerDraft(returning: $0, before: content) } ?? content
    }

    /// Drops the held message: its uploads stop, and nothing is sent.
    func discardHeldMessage() {
        guard let held = heldMessage else { return }
        clearHeldMessage()
        var canceledIds: Set<String> = []
        for attachment in held.attachments {
            if attachmentProcessingStore.cancel(id: attachment.id) != nil {
                canceledIds.insert(attachment.id)
            }
        }
        forget(held.attachments, discardOriginals: true, discardingSourcesExcept: canceledIds)
        acknowledgeSharedImports(in: held.attachments)
    }

    private func clearHeldMessage() {
        heldMessage = nil
        heldMessageWatch = nil
    }

    func forget(
        _ attachments: [Attachment],
        discardOriginals: Bool = false,
        discardingSourcesExcept activeIds: Set<String> = []
    ) {
        for attachment in attachments {
            if let uploaded = uploadedAttachments.removeValue(forKey: attachment.id), discardOriginals {
                session?.attachments.forgetOriginal(uploaded.attachment.id)
            }
            pendingImageThumbnails.removeValue(forKey: attachment.id)
            let source = pendingAttachmentSources.removeValue(forKey: attachment.id)
            if !activeIds.contains(attachment.id) { source?.discard() }
        }
    }

    /// The text of a held message that came back to the composer, which
    /// the composer takes once no navigation is under way: navigating to
    /// another chat clears what the composer holds, which this then joins.
    func takeReturnedDraft() -> String? {
        guard navigationRequest == nil, let returned = returnedDraft else { return nil }
        returnedDraft = nil
        return returned
    }

    /// The held message as the queue above the composer shows it, while its
    /// chat is open.
    var heldQueuedMessages: [QueuedMessage] {
        guard let held = heldMessage, session === held.session, held.isInItsChat() else { return [] }
        let attachments = held.attachments.map { attachment in
            var shown = attachment
            if shown.thumbnailBase64 == nil { shown.thumbnailBase64 = pendingImageThumbnails[attachment.id] }
            return shown
        }
        return [QueuedMessage(id: held.id, text: held.content, quote: held.quote, attachments: attachments, waitsForUploads: true)]
    }

    // MARK: - Attachments wherever they wait

    /// Shows an attachment as its processing left it, where it is now: in
    /// the composer, or in the held message, which it may send or return to
    /// the composer.
    func updateProcessedAttachment(_ attachment: Attachment) {
        if let index = pendingAttachments.firstIndex(where: { $0.id == attachment.id }) {
            pendingAttachments[index] = attachment
        } else if let index = heldMessage?.attachments.firstIndex(where: { $0.id == attachment.id }) {
            heldMessage?.attachments[index] = attachment
            checkHeldMessage()
        }
    }

    /// Takes away an attachment whose file failed in a batch, which reports
    /// the failure. The message held for it goes back to the composer rather
    /// than without it.
    func dropFailedAttachment(id: String) {
        pendingAttachments.removeAll { $0.id == id }
        pendingAttachmentSources.removeValue(forKey: id)
        forgetUploadedAttachment(id: id)
        guard heldMessage?.attachments.contains(where: { $0.id == id }) == true else { return }
        heldMessage?.attachments.removeAll { $0.id == id }
        returnHeldMessage()
    }

    /// The share-inbox requests whose files the composer, or the message
    /// held for its files, holds.
    var sharedImportRequestIDs: Set<UUID> {
        Set((pendingAttachments + (heldMessage?.attachments ?? [])).compactMap(\.sharedImportRequestID))
    }
}
