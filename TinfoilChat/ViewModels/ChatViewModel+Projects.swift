import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class ProjectFileSaves {
    struct Key: Hashable {
        let projectId: String
        let source: ProjectDocumentPromoteSource
    }

    private(set) var saved: Set<Key> = []
    fileprivate var saving: Set<Key> = []

    func update(_ documents: [ProjectDocument]) {
        saved = Set(documents.compactMap { document in
            document.promotedFrom.map { Key(projectId: document.projectId, source: $0) }
        })
    }
}

@MainActor
struct ProjectFileSave {
    let viewModel: ChatViewModel
    let account: HarnessAccount
    let projectId: String
    let chatId: String?
    let source: ProjectDocumentPromoteSource

    private var key: ProjectFileSaves.Key { .init(projectId: projectId, source: source) }
    var isSaving: Bool { viewModel.projectFileSaves.saving.contains(key) }
    var isSaved: Bool { viewModel.projectFileSaves.saved.contains(key) }

    private var isCurrent: Bool {
        viewModel.account === account && !account.disposed && viewModel.activeProject?.id == projectId
            && (chatId == nil || (viewModel.currentChat?.id == chatId && viewModel.canPromoteCurrentChatToActiveProject))
    }

    func forDrawing(_ drawing: ProjectDocumentPromoteSource) -> Self {
        Self(viewModel: viewModel, account: account, projectId: projectId, chatId: chatId, source: drawing)
    }

    func callAsFunction() async throws {
        guard isCurrent else { throw CancellationError() }
        do {
            try await viewModel.promoteToProjectDocuments(projectId: projectId, source: source)
        } catch {
            guard isCurrent else { throw CancellationError() }
            throw error
        }
    }
}

extension ChatViewModel {
    // MARK: - Projects

    /// Projects belong to the account's stored chats: they need a
    /// subscription and cloud sync.
    private var canUseProjects: Bool {
        hasPremiumAccess && session?.account.cloud == true && session?.account.keyReady == true
    }

    func clearProjectState() {
        projectListLoadGeneration += 1
        projects = []
        leaveProjectContext()
    }

    func leaveProjectContext() {
        activeProject = nil
        projectDocuments = []
        projectError = nil
        isViewingProjectChat = false
    }

    /// Projects need a subscription. Once it ends, the open project chat's
    /// reply stops, and the project is left for a new chat.
    private func revokeProjectAccess() {
        guard let session, activeProject != nil || currentChat?.projectId != nil else { return }
        if session.running { cancelGeneration() }
        shouldExpandProjectsInSidebar = false
        leaveProjectContext()
        createNewChat(focusInput: false)
    }

    /// Lists the account's projects. The projects this device listed last
    /// show until the chat service lists them, while the key is checked.
    func loadProjects() async {
        guard let session else { return }
        projectListLoadGeneration += 1
        let generation = projectListLoadGeneration
        guard hasPremiumAccess, session.account.cloud, !session.account.keyLocked else {
            projects = []
            projectError = nil
            isLoadingProjects = false
            if !hasPremiumAccess || !session.account.cloud { revokeProjectAccess() }
            return
        }
        if projects.isEmpty, let cached = await session.list.cache.readProjects(),
           generation == projectListLoadGeneration, self.session === session, projects.isEmpty {
            projects = cached
        }
        guard canUseProjects else {
            isLoadingProjects = false
            return
        }
        isLoadingProjects = true
        projectError = nil
        defer { if generation == projectListLoadGeneration { isLoadingProjects = false } }
        do {
            let listed = try await HarnessProjects.list(session.account)
            guard generation == projectListLoadGeneration, self.session === session else { return }
            projects = listed.map(Project.init)
            keepProjectList()
            if let active = activeProject, let current = projects.first(where: { $0.id == active.id }) {
                activeProject = current
            } else if activeProject != nil {
                leaveProjectContext()
            }
        } catch {
            guard generation == projectListLoadGeneration, !(error is CancellationError) else { return }
            projectError = error.localizedDescription
        }
    }

    /// Keeps the projects listed on this device, to show on the next launch
    /// before the chat service lists them.
    private func keepProjectList() {
        guard let session else { return }
        let listed = projects
        Task { await session.list.cache.writeProjects(listed) }
    }

    /// Creates a project and opens it.
    @discardableResult
    func createProject(name: String? = nil, color: String? = nil) async -> Project? {
        guard let session, canUseProjects else { return nil }
        projectError = nil
        do {
            let created = Project(try await HarnessProjects.create(
                session.account,
                name: name ?? "My Project #\(projects.count + 1)",
                description: "",
                systemInstructions: "",
                color: color
            ))
            guard self.session === session else { return nil }
            projects.insert(created, at: 0)
            keepProjectList()
            await enterProject(projectId: created.id)
            return created
        } catch {
            // The menu creates projects, where the project page's error
            // would not show.
            reportActionFailure("Couldn't Create Project", error)
            return nil
        }
    }

    func enterProject(projectId: String) async {
        guard canUseProjects, await loadActiveProject(projectId: projectId) else { return }
        createNewChat(isLocalOnly: false, projectId: projectId, focusInput: false)
    }

    /// Loads a project and its documents, and makes it the active context,
    /// which shows the project's page. A newer load supersedes one in
    /// flight, which neither changes the context nor reports success.
    @discardableResult
    func loadActiveProject(projectId: String) async -> Bool {
        guard let session, canUseProjects else { return false }
        projectLoadGeneration += 1
        let generation = projectLoadGeneration
        isLoadingProject = true
        projectError = nil
        defer { if generation == projectLoadGeneration { isLoadingProject = false } }
        do {
            let loaded = try await HarnessProjects.get(session.account, id: projectId)
            guard generation == projectLoadGeneration, self.session === session, canUseProjects else { return false }
            var project = Project(loaded)
            project.activityAt = projects.first { $0.id == project.id }?.activityAt
            projects = projects.map { $0.id == project.id ? project : $0 }
            if !projects.contains(where: { $0.id == project.id }) { projects.insert(project, at: 0) }
            isViewingProjectChat = false
            activeProject = project
            projectDocuments = (loaded.documents ?? []).map(ProjectDocument.init)
            return true
        } catch {
            guard generation == projectLoadGeneration, !(error is CancellationError) else { return false }
            projectError = error.localizedDescription
            return false
        }
    }

    func exitProject() {
        leaveProjectContext()
        shouldExpandProjectsInSidebar = true
        createNewChat(isLocalOnly: false, focusInput: false)
    }

    func returnToProjectLanding() {
        guard canUseProjects, let projectId = activeProject?.id else { return }
        isViewingProjectChat = false
        createNewChat(isLocalOnly: false, projectId: projectId, focusInput: false)
    }

    func openProjectChat(_ chat: ChatListSummary) {
        guard canUseProjects, chat.projectId != nil else { return }
        _ = selectChat(id: chat.id, isLocalOnly: false)
        isViewingProjectChat = true
    }

    func startNewProjectChat() {
        guard canUseProjects, let projectId = activeProject?.id else { return }
        createNewChat(isLocalOnly: false, projectId: projectId)
        isViewingProjectChat = true
    }

    /// The projects the sidebar lists, the most recently active first, as
    /// recent as the chats listed of each.
    var projectsByActivity: [Project] {
        Project.newestFirst(projects, chats: chats + projectListChats)
    }

    /// When the active project or one of the chats listed of it was last
    /// active.
    var activeProjectLastActive: Date? {
        guard let activeProject else { return nil }
        return Project.newestFirst([activeProject], chats: chats + projectListChats).first?.lastActive
    }

    /// The chats the active project's own list loaded, the latest active
    /// first, which may hold some the list of every chat has not loaded.
    private var projectListChats: [Chat] {
        guard let session, let listed = session.list.project else { return [] }
        return newestFirst(listed.cloudListed.map { ChatViewMapping.chat($0, local: false) }, in: session, by: listed.order)
    }

    /// The stored chats of the active project, the latest active first, as
    /// the project's own list loads them.
    var activeProjectChats: [ChatListSummary] {
        guard let projectId = activeProject?.id else { return [] }
        return projectListChats
            .filter { $0.projectId == projectId && !$0.isTemporary && !$0.isBlankChat }
            .map(ChatListSummary.init)
    }

    /// The favorited chats belonging to the active project, most recently pinned first.
    var activeProjectFavoriteChats: [ChatListSummary] {
        guard let projectId = activeProject?.id else { return [] }
        return favoriteChats
            .filter { $0.projectId == projectId && !$0.isTemporary && !$0.isBlankChat }
            .map(ChatListSummary.init)
    }

    var isLoadingProjectChats: Bool { session?.list.project?.loading == true }
    var hasMoreProjectChats: Bool { session?.list.project?.nextCursor != nil }
    var isLoadingMoreProjectChats: Bool { session?.list.project?.loadingMore == true }

    func loadMoreProjectChats() async {
        await session?.list.project?.loadMore()?.value
    }

    func updateActiveProject(name: String? = nil, color: String? = nil, description: String? = nil, systemInstructions: String? = nil) async {
        guard let session, canUseProjects, let project = activeProject else { return }
        projectError = nil
        do {
            var updated = Project(try await HarnessProjects.update(
                session.account,
                id: project.id,
                name: name,
                description: description,
                systemInstructions: systemInstructions,
                color: color.map(Nullable.value)
            ))
            guard self.session === session else { return }
            updated.activityAt = (projects.first { $0.id == updated.id } ?? project).activityAt
            projects = projects.map { $0.id == updated.id ? updated : $0 }
            keepProjectList()
            if activeProject?.id == updated.id { activeProject = updated }
        } catch {
            projectError = error.localizedDescription
        }
    }

    func deleteActiveProject() async {
        guard let session, canUseProjects, let project = activeProject else { return }
        projectError = nil
        do {
            try await HarnessProjects.delete(session.account, id: project.id)
            guard self.session === session else { return }
            projects.removeAll { $0.id == project.id }
            keepProjectList()
            if activeProject?.id == project.id { exitProject() }
            session.list.reload()
        } catch {
            projectError = error.localizedDescription
        }
    }

    /// Deletes every project the account stores. It needs no subscription:
    /// an account whose subscription ended still deletes its projects.
    func deleteAllProjects() async throws {
        guard let session else { throw CancellationError() }
        try await HarnessProjects.deleteAll(session.account)
        guard self.session === session else { return }
        projects = []
        keepProjectList()
        if activeProject != nil { exitProject() }
        session.list.reload()
    }

    /// Converts and stores each picked file as a document of the active
    /// project. The chat service reads documents' text and describes
    /// images; a document says whether the file itself is kept.
    func uploadProjectDocuments(handles: [ManagedStagedFile], pickerFailures: [ManagedFileError] = []) async {
        await storeProjectDocuments(handles: handles, pickerFailures: pickerFailures)
    }

    /// Whether a document of the open project can be replaced by a new
    /// version of it: the chat service takes one, and projects need a
    /// subscription.
    var canReplaceProjectDocuments: Bool {
        hasPremiumAccess && account?.session?.features.additionalProperties["documentVersions"] == true
    }

    /// Whether chat attachments and artifacts can be promoted into project
    /// documents server-side.
    var canPromoteToProjectDocuments: Bool {
        hasPremiumAccess
            && account?.cloud == true
            && account?.keyReady == true
            && account?.session?.features.additionalProperties[Constants.Projects.documentPromoteFeature] == true
    }

    /// Whether the currently open chat can promote attachments or artifacts
    /// into the active project's documents.
    var canPromoteCurrentChatToActiveProject: Bool {
        canPromoteToProjectDocuments
            && activeProject != nil
            && currentChat?.id.isEmpty == false
            && currentChat?.isLocalOnly != true
            && currentChat?.isTemporary != true
            && safeguardsHaveLoaded
            && !isCurrentChatSafeguardFlagged
    }

    func projectFileSave(_ source: ProjectDocumentPromoteSource, projectId: String, chatId: String? = nil) -> ProjectFileSave? {
        guard canPromoteToProjectDocuments, let account, activeProject?.id == projectId else { return nil }
        return ProjectFileSave(viewModel: self, account: account, projectId: projectId, chatId: chatId, source: source)
    }

    @discardableResult
    func promoteToProjectDocuments(
        projectId: String? = nil,
        source: ProjectDocumentPromoteSource,
        replacing documentId: String? = nil,
        filename: String? = nil
    ) async throws -> ProjectDocument {
        guard !isAccountTeardownInProgress,
              !isSwitchingWorkspace,
              let session,
              !session.account.disposed,
              canPromoteToProjectDocuments,
              let targetProjectId = projectId ?? activeProject?.id else {
            throw HarnessError(code: HarnessErrorCode.badRequest, message: "Select a project first.", action: .stop)
        }
        let account = session.account
        let key = ProjectFileSaves.Key(projectId: targetProjectId, source: source)
        if documentId == nil && filename == nil {
            if let saved = projectDocuments.first(where: { $0.projectId == targetProjectId && $0.promotedFrom == source }) {
                return saved
            }
            guard projectFileSaves.saving.insert(key).inserted else { throw CancellationError() }
        }
        defer {
            if documentId == nil && filename == nil { projectFileSaves.saving.remove(key) }
        }
        let operationTask = Task {
            try await HarnessProjects.promoteDocument(
                account,
                projectId: targetProjectId,
                source: source,
                replacing: documentId,
                filename: filename
            )
        }
        guard let operationToken = accountOperationTracker.begin(task: operationTask) else {
            operationTask.cancel()
            throw CancellationError()
        }
        defer { accountOperationTracker.end(operationToken) }
        let stored = try await operationTask.value
        let document = ProjectDocument(stored)
        guard !isAccountTeardownInProgress,
              !isSwitchingWorkspace,
              self.session === session,
              self.account === account,
              !account.disposed else {
            throw CancellationError()
        }
        if activeProject?.id == targetProjectId {
            projectDocumentChanges += 1
            if let index = projectDocuments.firstIndex(where: { $0.id == document.id }) {
                projectDocuments[index] = document
            } else {
                projectDocuments.append(document)
            }
            await refreshProjectDocuments()
        }
        return document
    }

    /// Stores the picked file as a new version of a document of the active
    /// project, which keeps its id and its place in the list.
    func replaceProjectDocument(_ documentId: String, handles: [ManagedStagedFile], pickerFailures: [ManagedFileError] = []) async {
        guard canReplaceProjectDocuments else {
            handles.forEach { $0.discard() }
            return
        }
        handles.dropFirst().forEach { $0.discard() }
        await storeProjectDocuments(handles: Array(handles.prefix(1)), pickerFailures: pickerFailures, replacing: documentId)
    }

    private func storeProjectDocuments(handles: [ManagedStagedFile], pickerFailures: [ManagedFileError], replacing documentId: String? = nil) async {
        guard let session, canUseProjects, let project = activeProject else {
            handles.forEach { $0.discard() }
            return
        }
        isUploadingProjectDocument = true
        projectError = nil
        defer { if self.session === session { isUploadingProjectDocument = false } }
        let result = await ManagedFileBatchProcessor.process(files: handles) { handle in
            let data = try Data(contentsOf: handle.url)
            let mimeType = handle.contentTypeIdentifier.flatMap { UTType($0)?.preferredMIMEType } ?? HarnessUploads.mimeType(for: handle.fileName)
            let document = try await HarnessProjects.uploadDocument(session.account, projectId: project.id, replacing: documentId, file: data, fileName: handle.fileName, mimeType: mimeType)
            return ProjectDocument(document)
        }
        guard self.session === session, activeProject?.id == project.id else { return }
        if !result.successes.isEmpty { projectDocumentChanges += 1 }
        for document in result.successes {
            if let index = projectDocuments.firstIndex(where: { $0.id == document.id }) {
                projectDocuments[index] = document
            } else {
                projectDocuments.append(document)
            }
        }
        projectError = ManagedFileBatchErrorMessage.projectUpload(successCount: result.successes.count, failures: pickerFailures + result.failures)
        if !result.successes.isEmpty { await refreshProjectDocuments() }
    }

    /// A document of the open project as a file to share: the file it was
    /// uploaded as when the chat service keeps it, and its text otherwise.
    func exportProjectDocument(_ document: ProjectDocument) async -> ExportedFile? {
        guard let session else { return nil }
        projectError = nil
        do {
            let data: Data
            let name: String
            if document.hasFile {
                data = try await HarnessProjects.downloadDocument(session.account, projectId: document.projectId, documentId: document.id)
                name = document.filename
            } else {
                guard let content = try await HarnessProjects.documentText(session.account, document: document) else {
                    projectError = Self.documentWithoutFileMessage
                    return nil
                }
                data = Data(content.utf8)
                name = document.textFileName
            }
            let file = try await Task.detached(priority: .userInitiated) { try ExportedFile.write(data, named: name) }.value
            guard self.session === session, activeProject?.id == document.projectId else {
                file.remove()
                return nil
            }
            return file
        } catch {
            if self.session === session, activeProject?.id == document.projectId, !(error is CancellationError) { projectError = error.localizedDescription }
            return nil
        }
    }

    private static let documentWithoutFileMessage = "This document has no file or text to download."

    /// Whether the active project can be exported as a ZIP archive.
    var canExportProject: Bool {
        hasPremiumAccess
            && account?.cloud == true
            && account?.keyReady == true
            && account?.session?.features.additionalProperties[Constants.Projects.exportFeature] == true
    }

    /// Exports the active project's chats, documents, and artifacts into a
    /// temporary ZIP archive for the share sheet.
    func exportActiveProject() async -> ExportedFile? {
        guard !isAccountTeardownInProgress,
              !isSwitchingWorkspace,
              let session,
              canExportProject,
              let project = activeProject else { return nil }
        projectError = nil
        do {
            let file = try await HarnessProjects.exportProject(
                session.account,
                projectId: project.id,
                projectName: project.name
            )
            guard !isAccountTeardownInProgress,
                  !isSwitchingWorkspace,
                  self.session === session,
                  canExportProject,
                  activeProject?.id == project.id else {
                file.remove()
                return nil
            }
            return file
        } catch {
            if !isAccountTeardownInProgress,
               !isSwitchingWorkspace,
               self.session === session,
               activeProject?.id == project.id,
               !(error is CancellationError) {
                projectError = error.localizedDescription
            }
            return nil
        }
    }

    /// Reads the open project's documents again, as when another device
    /// added, replaced or deleted one. Only the latest read can publish.
    func refreshProjectDocuments() async {
        guard let session, canUseProjects, let projectId = activeProject?.id else { return }
        let generation = projectLoadGeneration
        projectDocumentChanges += 1
        let changes = projectDocumentChanges
        do {
            let loaded = try await HarnessProjects.get(session.account, id: projectId)
            guard self.session === session, activeProject?.id == projectId, generation == projectLoadGeneration,
                  changes == projectDocumentChanges else { return }
            projectDocuments = (loaded.documents ?? []).map(ProjectDocument.init)
        } catch {
            Self.logger.error("Failed to refresh a project's documents: \(error, privacy: .public)")
        }
    }

    func deleteProjectDocument(_ documentId: String) async {
        guard let session, canUseProjects, let project = activeProject else { return }
        projectError = nil
        do {
            try await HarnessProjects.deleteDocument(session.account, projectId: project.id, documentId: documentId)
            guard self.session === session, activeProject?.id == project.id else { return }
            projectDocumentChanges += 1
            projectDocuments.removeAll { $0.id == documentId }
            await refreshProjectDocuments()
        } catch {
            projectError = error.localizedDescription
        }
    }

    func moveChatToProject(chatId: String, projectId: String) async {
        await updateChatProject(chatId: chatId, projectId: projectId)
    }

    func removeChatFromProject(chatId: String) async {
        await updateChatProject(chatId: chatId, projectId: nil)
    }

    /// A chat on this device moves to the cloud first, as a project's chats
    /// are stored; when the move into the project fails, it returns to the
    /// device as it was. The open chat moved out of the open context leaves
    /// a new chat open in its place.
    private func updateChatProject(chatId: String, projectId: String?) async {
        guard let session, canUseProjects else { return }
        var original: DeviceChatCopy?
        do {
            if session.list.isOnDevice(chatId) {
                guard projectId != nil else { return }
                original = try await session.moveToCloud(chatId)
            }
            _ = try await session.update(chatId, ThreadPatch(projectId: Nullable(projectId)))
            if session.open.id == chatId {
                session.setProject(projectId)
                if activeProject?.id != projectId { createNewChat(focusInput: false) }
            }
            session.list.reload()
        } catch {
            // A session signed out of, whose chats this device wiped, gets
            // none of them back.
            if let original, self.session === session {
                do {
                    try await session.moveToDevice(chatId, original: original)
                } catch {
                    Self.logger.error("Failed to return a chat to this device after it failed to join a project: \(error, privacy: .public)")
                    // The lists show every copy the failed return left, on
                    // this device and in the cloud.
                    session.list.reloadDevice()
                    session.list.reload()
                }
            }
            reportActionFailure("Couldn't Move Chat", error)
        }
    }
}
