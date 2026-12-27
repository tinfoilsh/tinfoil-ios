import Foundation
import ImageIO
import OSLog
import UIKit
import UniformTypeIdentifiers

private let featuresLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Harness")

// MARK: - Projects

/// A project as the harness answers with it, with its documents when opened.
struct ProjectView: Decodable, Equatable, Sendable {
    var id: String
    var name: String
    var description: String
    var systemInstructions: String
    var color: String?
    var createdAt: String?
    var updatedAt: String?
    var documents: [Components.Schemas.ProjectDocument]?
}

private struct ProjectListPage: Decodable {
    var projects: [ListedProject]
    var nextCursor: String
}

private struct ProjectCreateRequest: Encodable {
    var id: String?
    var name: String
    var description: String?
    var systemInstructions: String?
    var color: Nullable<String>?
}

private struct ProjectUpdateRequest: Encodable {
    var id: String
    var name: String?
    var description: String?
    var systemInstructions: String?
    var color: Nullable<String>?
}

/// A document of a project, to download or delete.
private struct ProjectDocumentRequest: Encodable {
    var projectId: String
    var documentId: String
}

/// Multipart `options` payload sent to `/v1/export` for a single project.
private struct ProjectExportOptions: Encodable {
    var format: String
    var projectId: String
    var key: String?
}

private struct Deleted: Decodable {
    var deleted: Int
}

/// The projects the harness keeps for an account, and their documents.
@MainActor
enum HarnessProjects {
    static func list(_ account: HarnessAccount) async throws -> [ListedProject] {
        var projects: [ListedProject] = []
        var cursor: String?
        repeat {
            let page: ProjectListPage = try await account.post(.projectsList, ListRequest(cursor: cursor))
            projects.append(contentsOf: page.projects)
            cursor = page.nextCursor.isEmpty ? nil : page.nextCursor
        } while cursor != nil
        return projects
    }

    static func get(_ account: HarnessAccount, id: String) async throws -> ProjectView {
        try await account.post(.projectsGet, ThreadRequest(id: id))
    }

    static func create(_ account: HarnessAccount, name: String, description: String, systemInstructions: String, color: String?) async throws -> Components.Schemas.Project {
        try await account.post(.projectsCreate, ProjectCreateRequest(name: name, description: description, systemInstructions: systemInstructions, color: color.map(Nullable.value)))
    }

    static func update(_ account: HarnessAccount, id: String, name: String? = nil, description: String? = nil, systemInstructions: String? = nil, color: Nullable<String>? = nil) async throws -> Components.Schemas.Project {
        try await account.post(.projectsUpdate, ProjectUpdateRequest(id: id, name: name, description: description, systemInstructions: systemInstructions, color: color))
    }

    static func delete(_ account: HarnessAccount, id: String) async throws {
        let _: RawJSON = try await account.post(.projectsDelete, ThreadRequest(id: id))
    }

    @discardableResult
    static func deleteAll(_ account: HarnessAccount) async throws -> Int {
        let deleted: Deleted = try await account.post(.projectsDeleteAll)
        return deleted.deleted
    }

    /// Stores a file as a document of a project, or, when it replaces one,
    /// as a new version of that document under the same id.
    static func uploadDocument(_ account: HarnessAccount, projectId: String, replacing documentId: String? = nil, file: Data, fileName: String, mimeType: String) async throws -> Components.Schemas.ProjectDocument {
        let session = try await account.loadedSession()
        let groups = session.composer.projectDocuments
        let prepared = try await HarnessUploads.prepare(file, fileName: fileName, mimeType: mimeType, groups: groups)
        let original = try HarnessUploads.originalPhoto(file, named: fileName, prepared: prepared, groups: groups, enabled: session.features.additionalProperties["imageOriginals"] == true)
        var fields = ["projectId": projectId]
        if let documentId { fields["documentId"] = documentId }
        return try await account.upload(.projectDocumentUpload, file: prepared.data, fileName: prepared.fileName, mimeType: prepared.mimeType, fields: fields, original: original)
    }

    /// The file a document was read from, as it was uploaded. The harness
    /// refuses a document it keeps no file of.
    static func downloadDocument(_ account: HarnessAccount, projectId: String, documentId: String) async throws -> Data {
        try await account.download(.projectDocumentDownload, ProjectDocumentRequest(projectId: projectId, documentId: documentId))
    }

    static func deleteDocument(_ account: HarnessAccount, projectId: String, documentId: String) async throws {
        let _: RawJSON = try await account.post(.projectDocumentDelete, ProjectDocumentRequest(projectId: projectId, documentId: documentId))
    }

    /// Exports a project's chats, documents, and artifacts as a ZIP archive
    /// through `/v1/export`.
    static func exportProject(
        _ account: HarnessAccount,
        projectId: String,
        fallbackName: String? = nil
    ) async throws -> (data: Data, fileName: String) {
        let options = ProjectExportOptions(
            format: Constants.Projects.exportFormat,
            projectId: projectId,
            key: try account.key()
        )
        let encoded = try JSONEncoder().encode(options)
        let form = MultipartForm(fields: [
            Constants.Projects.exportOptionsField: String(decoding: encoded, as: UTF8.self),
        ])
        let (data, response) = try await account.download(.export, form: form)
        let fileName = Self.exportFileName(
            from: response.header("content-disposition"),
            fallbackName: fallbackName ?? projectId
        )
        return (data, fileName)
    }

    /// Extracts the download filename from a `Content-Disposition` header, or
    /// builds a safe `<slug>-export.zip` fallback from `fallbackName`.
    nonisolated static func exportFileName(from contentDisposition: String?, fallbackName: String) -> String {
        if let contentDisposition, let parsed = parseContentDispositionFileName(contentDisposition) {
            let component = (parsed as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !component.isEmpty, component != ".", component != "..", component != "/" {
                return component
            }
        }
        return "\(sanitizedExportSlug(from: fallbackName))\(Constants.Projects.exportFileSuffix)"
    }

    private nonisolated static func parseContentDispositionFileName(_ header: String) -> String? {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for character in header {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if inQuotes, character == "\\" {
                current.append(character)
                escaped = true
                continue
            }
            if character == "\"" {
                inQuotes.toggle()
                current.append(character)
                continue
            }
            if character == ";", !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)

        var extended: String?
        var plain: String?
        for rawPart in parts {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let equals = part.firstIndex(of: "=") else { continue }
            let key = part[..<equals].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = part[part.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "filename*" {
                let rawValue = unquoted(value)
                let encoded: String
                if let firstTick = rawValue.firstIndex(of: "'"),
                   let secondTick = rawValue[rawValue.index(after: firstTick)...].firstIndex(of: "'") {
                    encoded = String(rawValue[rawValue.index(after: secondTick)...])
                } else {
                    encoded = rawValue
                }
                if let decoded = encoded.removingPercentEncoding, !decoded.isEmpty {
                    extended = decoded
                }
            } else if key == "filename" {
                let candidate = unquoted(value)
                if !candidate.isEmpty {
                    plain = candidate
                }
            }
        }
        return extended ?? plain
    }

    private nonisolated static func unquoted(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
        let inner = value.dropFirst().dropLast()
        var result = ""
        var escaped = false
        for character in inner {
            if escaped {
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        return result
    }

    private nonisolated static func sanitizedExportSlug(from name: String) -> String {
        var slug = ""
        var lastWasDash = false
        for scalar in name.lowercased().unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !slug.isEmpty && !lastWasDash {
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? Constants.Projects.exportDefaultSlug : slug
    }
}

// MARK: - Artifacts

/// A page of artifacts, the cursor of the page after it, empty on the last,
/// and whether chats stored before their artifacts were kept apart remain
/// to be read, so the first page lists more when read again.
struct ArtifactPage: Decodable, Equatable, Sendable {
    var artifacts: [ListedArtifact]
    var nextCursor: String
    var indexing: Bool
}

/// A version of an artifact with the arguments its reply drew it with, as
/// JSON, which its widget reads as it reads the call's in the chat.
struct OpenedArtifact: Decodable, Equatable, Sendable {
    var artifact: ListedArtifact
    var arguments: String
}

private struct ArtifactListRequest: Encodable {
    var projectId: String?
    var cursor: String?
}

private struct ArtifactRequest: Encodable {
    var artifactId: String
}

/// What names an artifact card in a chat: the reply that drew it, and its
/// call.
struct ArtifactCall: Hashable, Sendable {
    let messageId: String
    let toolCallId: String
}

/// A version a stored chat's reply drew: the artifact it is a version of,
/// and that artifact's latest version when another version is, in this chat
/// or another.
struct ThreadArtifact: Decodable, Equatable, Sendable {
    var messageId: String
    var toolCallId: String
    var artifactId: String
    var latest: ListedArtifact?

    var call: ArtifactCall { ArtifactCall(messageId: messageId, toolCallId: toolCallId) }
}

private struct ThreadArtifacts: Decodable {
    var artifacts: [ThreadArtifact]
}

/// The account's artifacts, which live apart from the chats that drew them:
/// each artifact card a stored chat's reply draws is a version of one. The
/// harness lists none of a chat on this device.
@MainActor
enum HarnessArtifacts {
    /// The widget that draws an artifact's card.
    nonisolated static let widgetName = "render_artifact_preview"
    /// The session feature under which artifacts live apart from the chats
    /// that drew them, so a chat's cards can show their latest versions.
    static let versionsFeature = "artifactVersions"

    /// A page of the account's artifacts, or of those drawn in a project's
    /// chats, each as its latest version, the last changed first.
    static func list(_ account: HarnessAccount, projectId: String? = nil, cursor: String? = nil) async throws -> ArtifactPage {
        try await account.post(.artifactsList, ArtifactListRequest(projectId: projectId, cursor: cursor))
    }

    /// An artifact's latest version.
    static func get(_ account: HarnessAccount, artifactId: String) async throws -> OpenedArtifact {
        try await account.post(.artifactGet, ArtifactRequest(artifactId: artifactId))
    }

    /// The versions a stored chat's replies drew. A card the list does not
    /// name shows as it was drawn.
    static func thread(_ account: HarnessAccount, threadId: String) async throws -> [ThreadArtifact] {
        let drawn: ThreadArtifacts = try await account.post(.artifactsThread, ShareThreadRequest(threadId: threadId))
        return drawn.artifacts
    }
}

// MARK: - Search

/// A page of stored chats found: the chats, how many more match that cannot
/// be opened, and whether the index is still being built, so results may be
/// missing.
struct SearchPage: Decodable, Equatable, Sendable {
    var results: [ThreadSummary]
    var unreadable: Int
    var indexing: Bool
}

@MainActor
enum HarnessSearch {
    static func search(_ account: HarnessAccount, query: String) async throws -> SearchPage {
        try await account.post(.search, SearchRequest(query: query, limit: Constants.Harness.Search.resultLimit))
    }
}

// MARK: - Shares

private struct ShareStatus: Decodable {
    var shared: Bool?
}

private struct ShareThreadRequest: Encodable {
    var threadId: String
}

@MainActor
enum HarnessShares {
    static let tooLargeMessage = "This chat is too large to share. Fork the part you want to share from one of its messages, then share the fork."

    /// A share the harness or the share store refused for its size.
    static func isTooLarge(_ error: Error) -> Bool {
        guard let error = error as? HarnessError else { return false }
        return error.status == 413 || error.detail.status == 413 || error.code == HarnessErrorCode.threadTooLarge
    }

    /// Shares are keyed by the chat they share, so the owner can check and
    /// revoke one without its link, for stored and local chats alike.
    static func status(_ account: HarnessAccount, threadId: String) async throws -> Bool {
        let status: ShareStatus = try await account.post(.shareStatus, ShareThreadRequest(threadId: threadId), keyless: true)
        guard let shared = status.shared else {
            throw HarnessError(code: HarnessErrorCode.upstreamRefused, message: "The share status could not be read.", action: .retry)
        }
        return shared
    }

    static func revoke(_ account: HarnessAccount, threadId: String) async throws {
        let _: RawJSON = try await account.post(.shareRevoke, ShareThreadRequest(threadId: threadId), keyless: true)
    }
}

// MARK: - Transfers

/// A chat this device keeps, with the originals of its attachments.
struct DeviceChatCopy {
    var thread: StoredThread
    var originals: Originals
}

private struct TranscriptReply: Decodable {
    var thread: RawJSON?
    var revision: String?
}

/// Moving a chat between the cloud and this device keeps its id. A chat on
/// the device holds its attachments' content, so a move carries the content
/// with it.
@MainActor
enum HarnessTransfers {
    /// A run of the chat is still streaming, so moving it now would leave
    /// the reply behind.
    static var inFlight: HarnessError {
        HarnessError(code: HarnessErrorCode.runInFlight, message: "Wait for the reply to finish before moving this chat.", action: .retry, status: 409)
    }

    private static var alreadyOnDevice: HarnessError {
        HarnessError(code: HarnessErrorCode.threadExists, message: "This chat is already stored on this device.", action: .stop, status: 409)
    }

    /// A request the harness refused, or that failed before it was sent,
    /// changed nothing. A server error may come after the change committed,
    /// and so may a request whose connection failed.
    private static func isRefusal(_ error: Error) -> Bool {
        guard let error = error as? HarnessError, error.code != HarnessErrorCode.connection else { return false }
        return error.status == nil || error.status! < Constants.Harness.ChatAccess.serverErrorStatus
    }

    /// A stored chat as this device keeps it: the thread with every
    /// attachment's content inline.
    private static func cloudTranscript(_ account: HarnessAccount, threadId: String) async throws -> (thread: StoredThread, revision: String) {
        let reply: TranscriptReply = try await account.post(.transcript, ShareThreadRequest(threadId: threadId))
        guard let revision = reply.revision, !revision.isEmpty, let data = reply.thread?.data, var thread = StoredThread(data: data) else {
            throw HarnessError(code: HarnessErrorCode.upstreamRefused, message: "The chat service returned an invalid chat.", action: .retry)
        }
        thread.id = threadId
        return (thread, revision)
    }

    /// Stores a chat on this device, then deletes its cloud copy. A deletion
    /// that was refused leaves the cloud copy, so the device copy is removed
    /// again and the chat stays where it was. One that failed in any other
    /// way may have committed, so the device copy, perhaps the only one
    /// left, is kept.
    static func placeOnDevice(_ account: HarnessAccount, store: LocalThreadStore, thread: StoredThread, originals: Originals = [:], revision: String? = nil) async throws -> StoredThread {
        guard let saved = try await store.add(thread, originals: originals) else { throw alreadyOnDevice }
        do {
            let _: RawJSON = try await account.post(.delete, DeleteRequest(id: thread.id, revision: revision))
        } catch {
            guard isRefusal(error) else { throw error }
            do { try await store.delete(thread.id) } catch {
                featuresLogger.error("Failed to remove a chat copied to this device: \(error, privacy: .public)")
            }
            throw error
        }
        return saved
    }

    static func moveToDevice(_ account: HarnessAccount, store: LocalThreadStore, threadId: String) async throws -> StoredThread {
        let (thread, revision) = try await cloudTranscript(account, threadId: threadId)
        return try await placeOnDevice(account, store: store, thread: thread, revision: revision)
    }

    private static func deviceCopy(_ store: LocalThreadStore, threadId: String) async throws -> DeviceChatCopy {
        guard let thread = try await store.get(threadId) else {
            throw HarnessError(code: HarnessErrorCode.threadNotFound, message: "This chat is no longer stored on this device.", action: .stop, status: 404)
        }
        return DeviceChatCopy(thread: thread, originals: try await store.originals(threadId, attachmentIds: thread.attachments.map(\.id)))
    }

    /// Stores a chat from one store of this device in another under the same
    /// id, as a temporary chat the user keeps, then deletes it from the
    /// first.
    static func moveOnDevice(from: LocalThreadStore, to: LocalThreadStore, threadId: String) async throws -> StoredThread {
        let copy = try await deviceCopy(from, threadId: threadId)
        guard let saved = try await to.add(copy.thread, originals: copy.originals) else { throw alreadyOnDevice }
        try await from.delete(threadId)
        return saved
    }

    /// Stores a chat from this device in the cloud under the same id, then
    /// deletes it from the device. A failed import leaves the device copy as
    /// it was; when the device copy cannot be deleted, the cloud copy is
    /// deleted again. The device copy is returned, so a caller can put it
    /// back.
    static func moveToCloud(_ account: HarnessAccount, store: LocalThreadStore, threadId: String) async throws -> (summary: ThreadSummary, original: DeviceChatCopy) {
        let copy = try await deviceCopy(store, threadId: threadId)
        let summary: ThreadSummary = try await account.post(.threadImport, TransferRequest(threadId: threadId, thread: copy.thread))
        do {
            try await store.delete(threadId)
        } catch {
            do {
                let _: RawJSON = try await account.post(.delete, DeleteRequest(id: threadId))
            } catch {
                featuresLogger.error("Failed to remove a chat copied to the cloud: \(error, privacy: .public)")
            }
            throw error
        }
        return (summary, copy)
    }
}

// MARK: - Uploads

/// What a file picker offers and an upload is checked against: the file
/// groups the session's composer names.
enum HarnessUploads {
    /// A file of a type no group names uploads as text, which the harness
    /// reads when its contents are text.
    private static let textExtension = ".txt"
    /// An image the harness cannot decode, as a HEIC photo, uploads as JPEG.
    private static let jpegExtension = ".jpg"
    private static let jpegMimeType = "image/jpeg"
    static let imageQuality: CGFloat = 0.85

    struct Prepared {
        let data: Data
        let fileName: String
        let mimeType: String
    }

    private static func fileExtension(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[dot...].lowercased()
    }

    /// A file's MIME type from its name, as an upload names it.
    static func mimeType(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension
        if let type = UTType(filenameExtension: ext), let mimeType = type.preferredMIMEType { return mimeType }
        switch ext.lowercased() {
        case "md": return "text/markdown"
        case "csv": return "text/csv"
        case "json": return "application/json"
        case "xml": return "application/xml"
        default: return "application/octet-stream"
        }
    }

    /// Refuses a picked file before it uploads: one larger than its group
    /// takes, or one of a type no group names when no group takes text.
    static func check(_ data: Data, fileName: String, groups: [Components.Schemas.FileGroup]) throws -> Components.Schemas.FileGroup {
        let ext = fileExtension(of: fileName)
        let group = (ext.isEmpty ? nil : groups.first { $0.accept.contains(ext) }) ?? groups.first { $0.accept.contains(textExtension) }
        guard let group else {
            throw HarnessError(code: "ATTACHMENT_UNSUPPORTED", message: "\(fileName) is not a supported file type.", action: .revise, status: 415)
        }
        guard data.count > group.maxBytes else { return group }
        let text = group.accept.contains(textExtension)
        let limit = ByteCountFormatter.string(fromByteCount: Int64(group.maxBytes), countStyle: .file)
        throw HarnessError(
            code: "ATTACHMENT_TOO_LARGE",
            message: text ? "Text file exceeds the limit of \(limit)." : "File size exceeds the limit of \(limit).",
            action: .revise,
            status: 413
        )
    }

    /// The image type a file's bytes hold, read from its contents rather
    /// than its name, which a picker or another app may have chosen.
    static func imageType(of data: Data) -> UTType? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image), CGImageSourceGetCount(source) > 0 else { return nil }
        return type
    }

    /// The file name with its extension replaced.
    private static func renamed(_ fileName: String, extension ext: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        return (base.isEmpty ? fileName : base) + ext
    }

    /// The file as it uploads. The harness reads an image by the extension
    /// of its name: an image of a type it decodes is named for its type
    /// when its name names none, and one of a type it cannot decode, as a
    /// HEIC photo, uploads as a JPEG. An image's upload copy is scaled
    /// when larger than its group takes; text extraction and image
    /// descriptions belong to the harness.
    static func prepare(_ data: Data, fileName: String, mimeType: String, groups: [Components.Schemas.FileGroup]) async throws -> Prepared {
        var fileName = fileName
        var mimeType = mimeType
        if let images = groups.first(where: { $0.imageMaxSide != nil }), let type = imageType(of: data) {
            let named = [type.preferredFilenameExtension].compactMap { $0 } + (type.tags[.filenameExtension] ?? [])
            guard let decoded = named.map({ "." + $0.lowercased() }).first(where: images.accept.contains) else {
                let converted = renamed(fileName, extension: jpegExtension)
                guard let jpeg = await jpeg(data, fitting: images) else {
                    throw HarnessError(code: "ATTACHMENT_UNSUPPORTED", message: "\(fileName) could not be read as an image.", action: .revise, status: 415)
                }
                _ = try check(jpeg, fileName: converted, groups: groups)
                return Prepared(data: jpeg, fileName: converted, mimeType: jpegMimeType)
            }
            if !images.accept.contains(fileExtension(of: fileName)) { fileName = renamed(fileName, extension: decoded) }
            mimeType = type.preferredMIMEType ?? mimeType
        }
        let group = try check(data, fileName: fileName, groups: groups)
        guard group.imageMaxSide != nil else { return Prepared(data: data, fileName: fileName, mimeType: mimeType) }
        guard let resized = await jpeg(data, fitting: group, onlyWhenLarger: true), resized.count <= group.maxBytes else {
            return Prepared(data: data, fileName: fileName, mimeType: mimeType)
        }
        return Prepared(data: resized, fileName: fileName, mimeType: jpegMimeType)
    }

    /// The size in pixels an image of `width` by `height` uploads at in its
    /// group: scaled down by min(1, imageMaxSide / its longer side), or, when
    /// the group has imageMaxLongSide, by min(1, imageMaxSide / its shorter
    /// side, imageMaxLongSide / its longer side), each side rounded down and
    /// at least 1. The scale is kept as a fraction, so a side it scales to a
    /// bound is that bound exactly.
    private static func uploadSize(width: Int, height: Int, in group: Components.Schemas.FileGroup) -> (width: Int, height: Int) {
        guard let maxSide = group.imageMaxSide else { return (width, height) }
        let longer = max(width, height)
        let shorter = min(width, height)
        let bounds = group.imageMaxLongSide.map { [(maxSide, shorter), ($0, longer)] } ?? [(maxSide, longer)]
        var scale = (numerator: 1, denominator: 1)
        for (bound, side) in bounds where bound * scale.denominator < scale.numerator * side {
            scale = (bound, side)
        }
        return (max(1, width * scale.numerator / scale.denominator), max(1, height * scale.numerator / scale.denominator))
    }

    /// An image as a JPEG of the size it uploads at in `group`, drawn
    /// upright over white. With `onlyWhenLarger`, nil for an image that
    /// already fits.
    private static func jpeg(_ data: Data, fitting group: Components.Schemas.FileGroup, onlyWhenLarger: Bool = false) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data) else { return nil }
            let width = Int((image.size.width * image.scale).rounded())
            let height = Int((image.size.height * image.scale).rounded())
            let fitted = uploadSize(width: width, height: height, in: group)
            if onlyWhenLarger, fitted == (width, height) { return nil }
            let size = CGSize(width: fitted.width, height: fitted.height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let drawn = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            return drawn.jpegData(compressionQuality: imageQuality)
        }.value
    }

    private struct Uploaded: Decodable {
        let attachment: Components.Schemas.Attachment
    }

    /// Whether a file uploads as an image: its bytes hold one, or its name
    /// is one the harness reads an image from.
    static func isImage(_ data: Data, fileName: String, groups: [Components.Schemas.FileGroup]) -> Bool {
        let ext = fileExtension(of: fileName)
        return groups.contains { $0.imageMaxSide != nil && ($0.accept.contains(ext) || imageType(of: data) != nil) }
    }

    /// The source photo travels separately only when the model copy differs.
    static func originalPhoto(_ data: Data, named name: String, prepared: Prepared, groups: [Components.Schemas.FileGroup], enabled: Bool) throws -> MultipartForm.Original? {
        guard enabled, prepared.fileName != name || prepared.data != data else { return nil }
        guard let group = groups.first(where: { $0.imageMaxSide != nil }), data.count <= group.maxBytes else {
            throw HarnessError(code: "ATTACHMENT_TOO_LARGE", message: "The original photo exceeds the upload limit.", action: .revise, status: 413)
        }
        let mimeType = imageType(of: data)?.preferredMIMEType ?? "application/octet-stream"
        return MultipartForm.Original(data: data, fileName: name, mimeType: mimeType)
    }

    @MainActor
    static func upload(_ account: HarnessAccount, data: Data, fileName: String, mimeType: String, forStoredChat: Bool = false) async throws -> Components.Schemas.Attachment {
        let session = try await account.loadedSession()
        let groups = session.composer.attachments
        let prepared = try await prepare(data, fileName: fileName, mimeType: mimeType, groups: groups)
        let keepsPhotos = forStoredChat && session.features.additionalProperties["imageOriginals"] == true
        let keepsFile = forStoredChat && (keepsPhotos || !isImage(prepared.data, fileName: prepared.fileName, groups: groups))
        let original = try originalPhoto(data, named: fileName, prepared: prepared, groups: groups, enabled: keepsPhotos)
        let uploaded: Uploaded = try await account.upload(.attachmentUpload, file: prepared.data, fileName: prepared.fileName, mimeType: prepared.mimeType, keyless: !keepsFile, original: original)
        return uploaded.attachment
    }
}

// MARK: - Speech

private struct Transcription: Decodable {
    var text: String
}

@MainActor
enum HarnessSpeech {
    /// The words of a recording, as the harness transcribes it.
    static func transcribe(_ account: HarnessAccount, recording: Data, fileName: String, mimeType: String) async throws -> String {
        let transcription: Transcription = try await account.upload(.transcriptions, file: recording, fileName: fileName, mimeType: mimeType, keyless: true)
        return transcription.text
    }

    /// Reads a text aloud, as one stream of audio.
    static func speak(_ account: HarnessAccount, text: String) async throws -> HarnessResponse {
        try await account.stream(.speech, SpeechRequest(text: text, speed: ReadAloudSpeed.requested(account)), keyless: true)
    }
}

// MARK: - Metadata

/// A page's details as a preview shows them.
struct LinkPreview: Equatable, Sendable {
    var title: String?
    var description: String?
    var image: String?
    var siteName: String?

    /// A page's details as its widget stored them or they were read later.
    init(_ value: [String: Any]) {
        func trimmed(_ member: String) -> String? {
            let text = (value[member] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        title = trimmed("title")
        description = trimmed("description")
        siteName = trimmed("siteName")
        // An image shows only from a web address.
        if let image = trimmed("image"), let url = URL(string: image), ["http", "https"].contains(url.scheme ?? "") { self.image = image }
    }
}

private struct PageRequest: Encodable {
    var url: String
}

private struct FaviconReply: Decodable {
    var status: String
    var faviconBytes: String?
    var faviconContentType: String?

    private enum CodingKeys: String, CodingKey {
        case status
        case faviconBytes = "favicon_bytes"
        case faviconContentType = "favicon_content_type"
    }
}

@MainActor
enum HarnessMetadata {
    static func image(_ account: HarnessAccount, url: String) async throws -> Data {
        let reply: RemoteImageReply = try await account.post(.remoteImage, Components.Schemas.RemoteImageRequest(url: url, animated: true), keyless: true)
        let encodedLimit = ((Constants.Metadata.imageMaxBytes + 2) / 3) * 4
        guard let type = reply.imageContentType.value1, type == .imagePng || type == .imageGif,
              reply.imageBytes.utf8.count <= encodedLimit,
              let data = Data(base64Encoded: reply.imageBytes), !data.isEmpty,
              data.starts(with: Constants.Metadata.gifHeader) == (type == .imageGif),
              data.count <= Constants.Metadata.imageMaxBytes else {
            throw LinkMetadataError.unavailable
        }
        return data
    }

    /// A page's title, description, image and site name, which the harness
    /// reads inside the enclave.
    static func link(_ account: HarnessAccount, url: String) async throws -> LinkPreview {
        let reply: RawJSON = try await account.post(.linkMetadata, PageRequest(url: url), keyless: true)
        return LinkPreview((try? JSONSerialization.jsonObject(with: reply.data)) as? [String: Any] ?? [:])
    }

    /// A site's favicon, which the harness fetches inside the enclave; nil
    /// when the site has none, or its icon is not an image.
    static func favicon(_ account: HarnessAccount, url: String) async throws -> (data: Data, mimeType: String)? {
        let reply: FaviconReply = try await account.post(.favicon, PageRequest(url: url), keyless: true)
        guard reply.status == "found", let type = reply.faviconContentType, type.lowercased().hasPrefix("image/"),
              let bytes = reply.faviconBytes, let data = Data(base64Encoded: bytes) else { return nil }
        return (data, type)
    }
}
