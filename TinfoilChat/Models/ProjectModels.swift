//
//  ProjectModels.swift
//  TinfoilChat
//
//  Projects as the views show them, from what the chat service stores.
//

import Foundation

struct Project: Identifiable, Equatable, Codable {
    let id: String
    var name: String
    var color: String?
    var description: String
    var systemInstructions: String
    /// When the harness dated the project, if it did.
    var createdAt: String?
    var updatedAt: String?
    /// When the list said the project or one of its chats was last active.
    /// Opening, creating or changing a project does not say.
    var activityAt: String?

    /// When the project or one of its chats was last active, as far as this
    /// device knows: the later of its listed activity and its last update.
    var lastActive: Date? {
        [activityAt, updatedAt].compactMap { $0.flatMap(ChatAccessCache.date(of:)) }.max()
    }

    init(_ project: ListedProject) {
        id = project.id
        name = project.name
        color = project.color
        description = project.description
        systemInstructions = project.systemInstructions
        createdAt = project.createdAt
        updatedAt = project.updatedAt
        activityAt = project.activityAt
    }

    init(_ project: Components.Schemas.Project) {
        id = project.id
        name = project.name
        color = project.color
        description = project.description
        systemInstructions = project.systemInstructions
        createdAt = project.createdAt
        updatedAt = project.updatedAt
    }

    init(_ project: ProjectView) {
        id = project.id
        name = project.name
        color = project.color
        description = project.description
        systemInstructions = project.systemInstructions
        createdAt = project.createdAt
        updatedAt = project.updatedAt
    }

    /// The projects with the most recently active first. The chat service
    /// says when each was last active as it lists them; a chat of one listed
    /// since, and active after that, makes the project as recent. Projects as
    /// recent keep their order.
    static func newestFirst(_ projects: [Project], chats: [Chat]) -> [Project] {
        var chatActivity: [String: Date] = [:]
        for chat in chats where !chat.isBlankChat && !chat.isTemporary {
            guard let projectId = chat.projectId else { continue }
            chatActivity[projectId] = max(chatActivity[projectId] ?? .distantPast, chat.lastActivity)
        }
        let shown = projects.map { project in
            var project = project
            if let latest = chatActivity[project.id], latest > project.lastActive ?? .distantPast {
                project.activityAt = StoredThread.timestamp(latest)
            }
            return project
        }
        let times = shown.map { $0.lastActive ?? .distantPast }
        return shown.indices
            .sorted { times[$0] > times[$1] || (times[$0] == times[$1] && $0 < $1) }
            .map { shown[$0] }
    }
}

struct ProjectDocument: Identifiable, Equatable {
    let id: String
    let projectId: String
    var filename: String
    var contentType: String
    var sizeBytes: Int
    var createdAt: String?
    var updatedAt: String?
    var content: String?
    let hasText: Bool
    var thumbnailBase64: String?
    /// Whether the chat service keeps the file the document was read from.
    /// One stored before files were kept has only its text.
    var hasFile: Bool
    let promotedFrom: ProjectDocumentPromoteSource?

    /// The extensions of the names a document's text is saved under as it
    /// is.
    private static let textFileExtensions = [".md", ".txt"]
    private static let markdownExtension = ".md"

    init(_ document: Components.Schemas.ProjectDocument) {
        id = document.id
        projectId = document.projectId
        filename = document.filename
        contentType = document.contentType
        sizeBytes = document.sizeBytes
        createdAt = document.createdAt
        updatedAt = document.updatedAt
        content = document.content
        hasText = document.hasText == true
        thumbnailBase64 = document.thumbnailBase64
        hasFile = document.hasFile == true
        promotedFrom = document.promotedFrom
    }

    /// The name a document's text is saved under when no file of it is
    /// kept: its own when that names a text file already, and its own as
    /// Markdown otherwise.
    var textFileName: String {
        let name = ExportedFile.fileName(filename)
        let lowercased = name.lowercased()
        if Self.textFileExtensions.contains(where: { lowercased.hasSuffix($0) }) { return name }
        return name + Self.markdownExtension
    }
}
