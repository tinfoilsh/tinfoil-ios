import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import VisionKit

struct PendingFilePreview: Identifiable {
    enum Content {
        case images([Attachment], index: Int)
        case document(name: String, text: String, truncated: Bool, pages: [Components.Schemas.DocumentPage])
    }

    let id: String
    let content: Content
}

struct PendingAttachmentSource: Sendable {
    enum Payload: Sendable {
        case stagedFile(ManagedStagedFile)
        case data(Data)
    }

    let fileName: String
    let mimeType: String
    let payload: Payload

    func loadData() async throws -> Data {
        switch payload {
        case .stagedFile(let file):
            return try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: file.url)
            }.value
        case .data(let data):
            return data
        }
    }

    func discard() {
        if case .stagedFile(let file) = payload {
            file.discard()
        }
    }
}

extension ChatViewModel {
    // MARK: - Attachments

    /// An upload the change of account stopped before the chat service
    /// converted the file.
    static let uploadInterrupted = HarnessError(
        code: HarnessErrorCode.connection,
        message: "The upload stopped before it finished. Remove the file and attach it again.",
        action: .retry
    )

    static let uploadAttachAgain = HarnessError(
        code: HarnessErrorCode.attachAgain,
        message: "The file was uploaded for a chat kept elsewhere. Remove it and attach it again to send it from this chat.",
        action: .revise
    )

    /// Marks the share-inbox requests behind these attachments as handled.
    /// Single funnel for every path that consumes or discards attachments,
    /// so acknowledgment behavior can't drift between them.
    func acknowledgeSharedImports(in attachments: [Attachment]) {
        for requestID in attachments.compactMap(\.sharedImportRequestID) {
            SharedImportCoordinator.shared.acknowledge(requestID: requestID)
        }
    }

    /// Reserves a pending attachment, then has the chat service convert the
    /// file into the attachment the next turn sends. A file the service
    /// refuses leaves the row failed, or is reported to the batch it came
    /// in: `onProcessingFailure` removes its row, and `onFailedRow` leaves
    /// the row failed.
    private func addAttachment(
        type: AttachmentType,
        fileName: String,
        sharedImportRequestID: UUID? = nil,
        managedFile: ManagedStagedFile? = nil,
        onFailedRow: (@MainActor (ManagedFileError) -> Void)? = nil,
        errorPublicationGeneration: Int? = nil,
        onProcessingFailure: (@MainActor (ManagedFileError) -> Void)? = nil,
        load: @escaping () async throws -> (data: Data, mimeType: String)
    ) {
        let startsNewErrorPublication = errorPublicationGeneration == nil
        let errorPublicationGeneration = errorPublicationGeneration ?? attachmentErrorPublicationFence.begin()
        if startsNewErrorPublication { attachmentError = nil }
        let attachmentId = UUID().uuidString.lowercased()
        var attachment = Attachment(id: attachmentId, type: type, fileName: fileName, sharedImportRequestID: sharedImportRequestID, processingState: .processing)
        pendingAttachments.append(attachment)
        if let managedFile {
            pendingAttachmentSources[attachmentId] = PendingAttachmentSource(
                fileName: fileName,
                mimeType: Self.mimeType(of: managedFile),
                payload: .stagedFile(managedFile)
            )
        }
        let process: @MainActor (AttachmentProcessingStore.Publication) async -> Void = { [weak self] publication in
            // Keep the staged file alive while this task reads it, even if
            // the row is removed and canceled concurrently.
            defer {
                if !publication.isCurrent, self?.pendingAttachmentSources[attachmentId] == nil {
                    managedFile?.discard()
                }
            }
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let file = try await load()
                try Task.checkCancellation()
                guard publication.isCurrent else { return }
                if managedFile == nil {
                    pendingAttachmentSources[attachmentId] = PendingAttachmentSource(
                        fileName: fileName,
                        mimeType: file.mimeType,
                        payload: .data(file.data)
                    )
                }
                if type == .image, let thumbnail = await Self.previewThumbnail(of: file.data), publication.isCurrent {
                    pendingImageThumbnails[attachmentId] = thumbnail
                }
                try Task.checkCancellation()
                guard let session else { throw Self.uploadInterrupted }
                let uploaded = try await session.uploadForChat(file.data, fileName: fileName, mimeType: file.mimeType)
                try Task.checkCancellation()
                guard publication.isCurrent else { return }
                guard self.session === session else { throw Self.uploadInterrupted }
                applyUploadedAttachment(uploaded, data: file.data, to: attachment, in: session)
            } catch {
                // A row the user removed is gone; one whose upload the
                // account's change stopped shows as failed.
                guard publication.isCurrent else { return }
                pendingAttachmentSources.removeValue(forKey: attachmentId)?.discard()
                managedFile?.discard()
                let error = error is CancellationError ? Self.uploadInterrupted : error
                let failure = ManagedFileError(fileName: fileName, error: error)
                if let onProcessingFailure {
                    dropFailedAttachment(id: attachmentId)
                    pendingImageThumbnails.removeValue(forKey: attachmentId)
                    guard attachmentErrorPublicationFence.accepts(errorPublicationGeneration) else { return }
                    onProcessingFailure(failure)
                    return
                }
                attachment.processingState = .failed
                updateProcessedAttachment(attachment)
                guard attachmentErrorPublicationFence.accepts(errorPublicationGeneration) else { return }
                if let onFailedRow {
                    onFailedRow(failure)
                } else {
                    attachmentError = failure.message
                }
            }
        }
        attachmentProcessingStore.start(id: attachmentId, operation: process)
    }

    private func applyUploadedAttachment(
        _ uploaded: UploadedAttachment,
        data: Data,
        to attachment: Attachment,
        in session: ChatSession
    ) {
        var attachment = attachment
        let item = uploaded.attachment
        uploadedAttachments[attachment.id] = uploaded
        attachment.mimeType = item.mimeType
        let gif = data.starts(with: Constants.Metadata.gifHeader) ? session.attachments.originals[item.id] : nil
        attachment.thumbnailBase64 = gif?.base64 ?? item.thumbnail
        attachment.textContent = item.textContent
        attachment.description = item.description
        attachment.fileSize = Int64(item.size ?? data.count)
        attachment.processingState = .completed
        if let thumbnail = attachment.thumbnailBase64 { pendingImageThumbnails[attachment.id] = thumbnail }
        updateProcessedAttachment(attachment)
    }

    /// Re-uploads any completed attachment in `attachments` whose upload was
    /// made for the other chat store. Returns true if any attachment was
    /// restarted or marked failed and sending must wait or stop.
    func refitAttachments(
        _ attachments: [Attachment],
        for session: ChatSession
    ) -> Bool {
        let targetStored = session.isOpenChatStored
        let mismatched = attachments.filter { attachment in
            guard attachment.processingState == .completed,
                  let uploaded = uploadedAttachments[attachment.id] else {
                return false
            }
            return uploaded.forStoredChat != targetStored
        }
        guard !mismatched.isEmpty else { return false }

        let errorPublicationGeneration = attachmentErrorPublicationFence.begin()
        attachmentError = nil
        for var attachment in mismatched {
            let attachmentId = attachment.id
            forgetUploadedAttachment(id: attachmentId)
            guard let source = pendingAttachmentSources[attachmentId] else {
                attachment.processingState = .failed
                updateProcessedAttachment(attachment)
                attachmentError = ManagedFileError(
                    fileName: attachment.fileName,
                    error: Self.uploadAttachAgain
                ).message
                continue
            }
            attachment.processingState = .processing
            updateProcessedAttachment(attachment)
            startReupload(
                attachment: attachment,
                source: source,
                forStoredChat: targetStored,
                in: session,
                errorPublicationGeneration: errorPublicationGeneration
            )
        }
        return true
    }

    private func startReupload(
        attachment: Attachment,
        source: PendingAttachmentSource,
        forStoredChat: Bool,
        in targetSession: ChatSession,
        errorPublicationGeneration: Int
    ) {
        let attachmentId = attachment.id
        var attachment = attachment
        attachmentProcessingStore.start(id: attachmentId) { [weak self] publication in
            defer {
                if !publication.isCurrent, self?.pendingAttachmentSources[attachmentId] == nil {
                    source.discard()
                }
            }
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let data = try await source.loadData()
                try Task.checkCancellation()
                guard let session = self.session, session === targetSession else { throw Self.uploadInterrupted }
                let uploaded = try await session.uploadForChat(
                    data,
                    fileName: source.fileName,
                    mimeType: source.mimeType,
                    forStoredChat: forStoredChat
                )
                try Task.checkCancellation()
                guard publication.isCurrent else { return }
                guard self.session === targetSession else { throw Self.uploadInterrupted }
                applyUploadedAttachment(uploaded, data: data, to: attachment, in: session)
            } catch {
                guard publication.isCurrent else { return }
                pendingAttachmentSources.removeValue(forKey: attachmentId)?.discard()
                source.discard()
                let error = error is CancellationError ? Self.uploadInterrupted : error
                let failure = ManagedFileError(fileName: source.fileName, error: error)
                attachment.processingState = .failed
                updateProcessedAttachment(attachment)
                guard attachmentErrorPublicationFence.accepts(errorPublicationGeneration) else { return }
                attachmentError = failure.message
            }
        }
    }

    func readyUploadedAttachments(
        for attachments: [Attachment],
        storedChat: Bool
    ) -> [SentAttachment]? {
        var sent: [SentAttachment] = []
        sent.reserveCapacity(attachments.count)
        for attachment in attachments {
            guard let uploaded = uploadedAttachments[attachment.id],
                  uploaded.forStoredChat == storedChat else {
                return nil
            }
            sent.append(.uploaded(uploaded.attachment))
        }
        return sent
    }

    func forgetUploadedAttachment(id: String) {
        if let uploaded = uploadedAttachments.removeValue(forKey: id) {
            session?.attachments.forgetOriginal(uploaded.attachment.id)
        }
    }

    /// A picked image's preview, made on the device so it shows while the
    /// image uploads: a PNG no longer on either side than the preview
    /// thumbnail takes, drawn upright.
    nonisolated static func previewThumbnail(of data: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Constants.Attachments.thumbnailMaxDimension,
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: thumbnail).pngData()?.base64EncodedString()
        }.value
    }

    private static func mimeType(of handle: ManagedStagedFile) -> String {
        handle.contentTypeIdentifier.flatMap { UTType($0)?.preferredMIMEType } ?? HarnessUploads.mimeType(for: handle.fileName)
    }

    func addDocumentAttachment(
        url: URL,
        fileName: String,
        sharedImportRequestID: UUID? = nil,
        managedFile: ManagedStagedFile? = nil,
        onFailedRow: (@MainActor (ManagedFileError) -> Void)? = nil,
        errorPublicationGeneration: Int? = nil,
        onProcessingFailure: (@MainActor (ManagedFileError) -> Void)? = nil
    ) {
        let mimeType = managedFile.map(Self.mimeType(of:)) ?? HarnessUploads.mimeType(for: fileName)
        addAttachment(
            type: .document,
            fileName: fileName,
            sharedImportRequestID: sharedImportRequestID,
            managedFile: managedFile,
            onFailedRow: onFailedRow,
            errorPublicationGeneration: errorPublicationGeneration,
            onProcessingFailure: onProcessingFailure
        ) {
            (try Data(contentsOf: url), mimeType)
        }
    }

    func addDocumentAttachment(
        handle: ManagedStagedFile,
        onFailedRow: (@MainActor (ManagedFileError) -> Void)? = nil,
        errorPublicationGeneration: Int? = nil,
        onProcessingFailure: (@MainActor (ManagedFileError) -> Void)? = nil
    ) {
        addDocumentAttachment(
            url: handle.url,
            fileName: handle.fileName,
            managedFile: handle,
            onFailedRow: onFailedRow,
            errorPublicationGeneration: errorPublicationGeneration,
            onProcessingFailure: onProcessingFailure
        )
    }

    func addDocumentAttachments(_ batch: DocumentPickerBatch) {
        let errorPublicationGeneration = attachmentErrorPublicationFence.begin()
        let admission = DocumentPickerBatchAdmission.admit(batch.files, modelSupportsImages: currentModel.isMultimodal)
        var failures = batch.failures + admission.failures
        var successCount = admission.files.count
        // A document or image that fails adds its line to those of every
        // other file picked with it.
        let reportFailure = { [weak self] (failure: ManagedFileError) in
            guard let self else { return }
            successCount -= 1
            failures.append(failure)
            attachmentError = ManagedFileBatchErrorMessage.attachments(successCount: successCount, failures: failures)
        }
        for (handle, kind) in admission.files {
            switch kind {
            case .document:
                addDocumentAttachment(handle: handle, onFailedRow: reportFailure, errorPublicationGeneration: errorPublicationGeneration)
            case .image:
                addImageAttachment(handle: handle, errorPublicationGeneration: errorPublicationGeneration, onAdmissionFailure: reportFailure)
            }
        }
        attachmentError = ManagedFileBatchErrorMessage.attachments(successCount: successCount, failures: failures)
    }

    func addScannedDocument(_ scan: VNDocumentCameraScan) {
        guard canUseCurrentChatActions, scan.pageCount > 0 else { return }
        guard currentModel.isMultimodal else {
            attachmentError = DocumentPickerBatchAdmission.Error.imageModelUnsupported.localizedDescription
            return
        }
        let source = DocumentScanImageSource(scan: scan)
        let generation = attachmentErrorPublicationFence.beginBatch(count: scan.pageCount)
        attachmentError = nil
        // Reserve every attachment in page order before starting asynchronous work.
        for index in 0..<scan.pageCount {
            addAttachment(
                type: .image,
                fileName: "Scan Page \(index + 1).jpg",
                errorPublicationGeneration: generation,
                onProcessingFailure: { [weak self] failure in
                    guard let self, let failures = attachmentErrorPublicationFence.recordBatchFailure(failure, at: index, generation: generation) else { return }
                    attachmentError = ManagedFileBatchErrorMessage.attachments(failures)
                }
            ) {
                (try await source.imageData(at: index), Constants.Attachments.defaultImageMimeType)
            }
        }
    }

    func addImageAttachment(
        data: Data,
        fileName: String,
        sharedImportRequestID: UUID? = nil,
        errorPublicationGeneration: Int? = nil,
        onProcessingFailure: (@MainActor (ManagedFileError) -> Void)? = nil
    ) {
        addAttachment(
            type: .image,
            fileName: fileName,
            sharedImportRequestID: sharedImportRequestID,
            errorPublicationGeneration: errorPublicationGeneration,
            onProcessingFailure: onProcessingFailure
        ) {
            (data, HarnessUploads.mimeType(for: fileName))
        }
    }

    func addImageAttachment(
        handle: ManagedStagedFile,
        errorPublicationGeneration: Int? = nil,
        onAdmissionFailure: @escaping (ManagedFileError) -> Void = { _ in }
    ) {
        attachmentError = nil
        let mimeType = Self.mimeType(of: handle)
        addAttachment(
            type: .image,
            fileName: handle.fileName,
            managedFile: handle,
            errorPublicationGeneration: errorPublicationGeneration,
            onProcessingFailure: onAdmissionFailure
        ) {
            (try Data(contentsOf: handle.url), mimeType)
        }
    }

    func addSharedImportAttachments(_ batch: SharedImportAttachmentBatch) {
        let generation = attachmentErrorPublicationFence.beginBatch(count: batch.admissions.count)
        attachmentError = nil
        for (index, admission) in batch.admissions.enumerated() {
            let publishFailure: @MainActor (ManagedFileError) -> Void = { [weak self] failure in
                guard let self, let failures = attachmentErrorPublicationFence.recordBatchFailure(failure, at: index, generation: generation) else { return }
                attachmentError = ManagedFileBatchErrorMessage.attachments(failures)
            }
            switch admission {
            case let .image(data, fileName, requestID):
                addImageAttachment(data: data, fileName: fileName, sharedImportRequestID: requestID, errorPublicationGeneration: generation, onProcessingFailure: publishFailure)
            case let .document(file, requestID):
                addDocumentAttachment(url: file.url, fileName: file.fileName, sharedImportRequestID: requestID, managedFile: file, errorPublicationGeneration: generation, onProcessingFailure: publishFailure)
            case let .failure(failure):
                publishFailure(failure)
            }
        }
    }

    /// Downloads the file an attachment of the open stored chat was
    /// uploaded as, and offers it to the share sheet under its name.
    func downloadOriginalFile(of attachment: Attachment) {
        saveOriginalFile(of: attachment, failureTitle: "Couldn't Download File") { [weak self] in self?.sharedAttachmentFile = $0 }
    }

    /// Downloads the file an attachment of the open stored chat was
    /// uploaded as, and shows it inside the app.
    func previewOriginalFile(of attachment: Attachment) {
        guard attachment.opensInApp else { return }
        saveOriginalFile(of: attachment, failureTitle: "Couldn't Open File") { [weak self] in self?.previewedAttachmentFile = $0 }
    }

    private func saveOriginalFile(of attachment: Attachment, failureTitle: String, present: @escaping @MainActor (ExportedFile) -> Void) {
        guard let session, let chatId = session.open.id, attachment.hasOriginalFile, downloadingAttachmentId == nil else { return }
        downloadingAttachmentId = attachment.id
        attachmentDownloadTask = Task {
            defer {
                if !Task.isCancelled {
                    downloadingAttachmentId = nil
                    attachmentDownloadTask = nil
                }
            }
            do {
                try Task.checkCancellation()
                let data = try await session.originalFile(attachment)
                try Task.checkCancellation()
                let fileName = attachment.originalFileName ?? attachment.fileName
                let file = try await Task.detached(priority: .userInitiated) { try ExportedFile.write(data, named: fileName) }.value
                // A file that arrives after its chat was left is not shown.
                guard !Task.isCancelled, self.session === session, session.open.id == chatId else {
                    file.remove()
                    return
                }
                present(file)
            } catch {
                if !Task.isCancelled, self.session === session, session.open.id == chatId {
                    reportActionFailure(failureTitle, error)
                }
            }
        }
    }

    func cancelFileDownload() {
        attachmentDownloadTask?.cancel()
        attachmentDownloadTask = nil
        downloadingAttachmentId = nil
        sharedAttachmentFile?.remove()
        sharedAttachmentFile = nil
        previewedAttachmentFile?.remove()
        previewedAttachmentFile = nil
    }

    func pendingFilePreview(id: String) -> PendingFilePreview? {
        guard let selected = pendingAttachments.first(where: { $0.id == id }),
              selected.processingState == .completed, let uploaded = uploadedAttachments[id]?.attachment else { return nil }
        if uploaded.kind.value1 == .image {
            let images = pendingAttachments.compactMap { row -> Attachment? in
                guard row.processingState == .completed, let file = uploadedAttachments[row.id]?.attachment,
                      file.kind.value1 == .image else { return nil }
                var image = row
                image.base64 = session?.attachments.originals[file.id]?.base64 ?? file.base64
                return image
            }
            guard let index = images.firstIndex(where: { $0.id == id }) else { return nil }
            return PendingFilePreview(id: id, content: .images(images, index: index))
        }
        let pages = uploaded.pages ?? []
        let text = uploaded.textContent ?? ""
        let fullText = text.isEmpty ? pages.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n") : text
        let shownText = fullText.prefix(Constants.Attachments.previewTextMaxCharacters)
        let content = PendingFilePreview.Content.document(
            name: selected.fileName,
            text: String(shownText),
            truncated: shownText.endIndex < fullText.endIndex,
            pages: pages.filter { !$0.image.isEmpty }
        )
        return PendingFilePreview(id: id, content: content)
    }

    func removePendingAttachment(id: String) {
        let canceled = attachmentProcessingStore.cancel(id: id)
        let removed = pendingAttachments.filter { $0.id == id }
        pendingAttachments.removeAll { $0.id == id }
        pendingImageThumbnails.removeValue(forKey: id)
        let source = pendingAttachmentSources.removeValue(forKey: id)
        if canceled == nil { source?.discard() }
        forgetUploadedAttachment(id: id)
        acknowledgeSharedImports(in: removed)
        if pendingAttachments.isEmpty { attachmentError = nil }
    }

    func clearPendingAttachments(acknowledgeSharedImports: Bool = true) {
        discardHeldMessage()
        let removed = pendingAttachments
        var canceledIds: Set<String> = []
        for attachment in removed {
            if attachmentProcessingStore.cancel(id: attachment.id) != nil {
                canceledIds.insert(attachment.id)
            }
        }
        _ = attachmentProcessingStore.cancelAll()
        pendingAttachments.removeAll()
        forget(removed, discardOriginals: true, discardingSourcesExcept: canceledIds)
        for uploaded in uploadedAttachments.values {
            session?.attachments.forgetOriginal(uploaded.attachment.id)
        }
        pendingImageThumbnails.removeAll()
        uploadedAttachments.removeAll()
        pendingAttachmentSources.removeAll()
        attachmentError = nil
        if acknowledgeSharedImports { self.acknowledgeSharedImports(in: removed) }
    }
}
