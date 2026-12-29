//
//  ProjectPage.swift
//  TinfoilChat
//
//  Full-screen project landing page shown when a project is active and no
//  project chat is currently selected.
//

import SwiftUI
import TinfoilIcons

struct ProjectPage: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var authManager: AuthManager
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel

    @State private var deletingChatId: String?
    @State private var showDeleteChatAlert = false
    @State private var chatRename: ChatRename?
    @State private var showChatRenameAlert = false
    @State private var editingName: String = ""
    @FocusState private var isNameFieldFocused: Bool

    private var project: Project? {
        viewModel.activeProject
    }

    var body: some View {
        Form {
                if let project {
                    Section {
                        HStack(spacing: 12) {
                            ProjectFolderIcon(color: project.color, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                TextField("Project name", text: $editingName)
                                    .font(.headline)
                                    .textFieldStyle(.plain)
                                    .submitLabel(.done)
                                    .focused($isNameFieldFocused)
                                    .onSubmit { commitName() }
                                    .onChange(of: isNameFieldFocused) { _, focused in
                                        if !focused { commitName() }
                                    }
                                    .disabled(!viewModel.hasPremiumAccess)
                                if !project.description.isEmpty {
                                    Text(project.description)
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                        .lineLimit(3)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Color.cardSurface(for: colorScheme))
                }

                Section {
                    NavigationLink {
                        ProjectDetailsView(viewModel: viewModel)
                    } label: {
                        Label("Details", tinfoil: .adjustmentToggle)
                    }

                    NavigationLink {
                        ProjectDocumentsView(viewModel: viewModel)
                    } label: {
                        HStack {
                            Label("Documents", tinfoil: .document)
                            Spacer()
                            if !viewModel.projectDocuments.isEmpty {
                                Text("\(viewModel.projectDocuments.count)")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }

                    if viewModel.listsArtifacts, let project {
                        NavigationLink {
                            ArtifactsListView(viewModel: viewModel, projectId: project.id)
                                .id(viewModel.account.map(ObjectIdentifier.init))
                        } label: {
                            Label("Artifacts", tinfoil: .applicationWindow)
                        }
                    }

                    NavigationLink {
                        ProjectSettingsView(viewModel: viewModel)
                    } label: {
                        Label("Settings", tinfoil: .setting)
                    }
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))

                if !viewModel.activeProjectFavoriteChats.isEmpty {
                    Section("Favorites") {
                        ForEach(viewModel.activeProjectFavoriteChats) { chat in
                            chatRow(chat)
                        }
                    }
                    .listRowBackground(Color.cardSurface(for: colorScheme))
                }

                Section {
                    Button {
                        viewModel.startNewProjectChat()
                    } label: {
                        Label("New project chat", tinfoil: .writing)
                    }
                    .disabled(project == nil || !viewModel.hasPremiumAccess)

                    // A project whose listed chats are all left out still
                    // offers the chats after them.
                    if viewModel.activeProjectChats.isEmpty && (viewModel.isLoadingProjectChats || !viewModel.hasMoreProjectChats) {
                        if viewModel.isLoadingProjectChats {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                        } else {
                            Text("No project chats yet")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    } else {
                        ForEach(viewModel.activeProjectChats) { chat in
                            chatRow(chat)
                        }
                        if viewModel.hasMoreProjectChats {
                            if viewModel.isLoadingMoreProjectChats {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Button("Load More") {
                                    Task { await viewModel.loadMoreProjectChats() }
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Project chats")
                        Spacer()
                        if viewModel.canChooseChatListOrder {
                            ChatListOrderMenu(order: Binding(get: { viewModel.chatListOrder }, set: viewModel.setChatListOrder))
                        }
                    }
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        // The app-level adaptive tint does not survive a UIKit-backed
        // navigation round-trip inside this Form, so it is restated here to
        // keep row icons monochrome instead of falling back to system blue.
        .tint(colorScheme == .dark ? .white : .black)
        .onAppear { syncEditingName() }
        .onChange(of: project?.id) { _, _ in syncEditingName() }
        .onChange(of: project?.name) { _, _ in
            if !isNameFieldFocused { syncEditingName() }
        }
        .alert("Delete Chat", isPresented: $showDeleteChatAlert) {
            Button("Cancel", role: .cancel) {
                deletingChatId = nil
            }
            Button("Delete", role: .destructive) {
                if let deletingChatId {
                    viewModel.deleteChat(deletingChatId)
                }
                deletingChatId = nil
            }
        }
        .alert(Constants.ChatTitle.renamePromptTitle, isPresented: $showChatRenameAlert) {
            TextField(Constants.ChatTitle.renameFieldPlaceholder, text: Binding(
                get: { chatRename?.title ?? "" },
                set: { chatRename?.title = $0 }
            ))
            Button("Cancel", role: .cancel) {
                chatRename = nil
            }
            Button(Constants.ChatTitle.renameSaveLabel) {
                saveChatRename()
            }
        }
    }

    private func syncEditingName() {
        editingName = project?.name ?? ""
    }

    private func commitName() {
        guard let project else { return }
        let trimmed = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != project.name else {
            editingName = project.name
            return
        }
        Task {
            await viewModel.updateActiveProject(name: trimmed)
        }
    }

    private func chatRow(_ chat: ChatListSummary) -> some View {
        Button {
            viewModel.openProjectChat(chat)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.title)
                        .font(.subheadline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if !chat.isBlankChat {
                        timestampText(for: chat)
                            .font(.caption)
                    }
                }
                Spacer()
                if viewModel.isChatPinned(chat.id) {
                    Image(tinfoil: .thumbtack)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .accessibilityLabel("Pinned")
                }
                Image(tinfoil: .chevronRight)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
        }
        .accessibilityHint("Opens chat")
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if viewModel.canPinChat(chat) || viewModel.isChatPinned(chat.id) {
                Button {
                    viewModel.toggleChatPin(chat)
                } label: {
                    Label(
                        viewModel.isChatPinned(chat.id) ? "Unpin" : "Pin",
                        tinfoil: viewModel.isChatPinned(chat.id) ? .thumbtackSlash : .thumbtack
                    )
                }
                .tint(.blue)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                deletingChatId = chat.id
                showDeleteChatAlert = true
            } label: {
                Label("Delete", tinfoil: .trash)
            }
            .tint(.red)
            Button {
                Task {
                    await viewModel.removeChatFromProject(chatId: chat.id)
                }
            } label: {
                Label("Remove", tinfoil: .detach)
            }
            .tint(.orange)
            if let rename = offeredRename(of: chat) {
                Button {
                    startChatRename(rename)
                } label: {
                    Label(Constants.ChatTitle.renameActionLabel, tinfoil: .writing)
                }
                .tint(.gray)
            }
        }
        .contextMenu {
            if viewModel.canPinChat(chat) || viewModel.isChatPinned(chat.id) {
                Button {
                    viewModel.toggleChatPin(chat)
                } label: {
                    Label(
                        viewModel.isChatPinned(chat.id) ? "Unpin" : "Pin",
                        tinfoil: viewModel.isChatPinned(chat.id) ? .thumbtackSlash : .thumbtack
                    )
                }
            }

            Button {
                Task {
                    await viewModel.removeChatFromProject(chatId: chat.id)
                }
            } label: {
                Label("Remove from Project", tinfoil: .detach)
            }

            MoveToProjectMenu(
                title: "Move to Project",
                projects: viewModel.projects.filter { $0.id != project?.id }
            ) { destination in
                Task {
                    await viewModel.moveChatToProject(chatId: chat.id, projectId: destination.id)
                }
            }

            if canManageChat(chat) {
                Divider()
                if let rename = offeredRename(of: chat) {
                    Button {
                        startChatRename(rename)
                    } label: {
                        Label(Constants.ChatTitle.renameActionLabel, tinfoil: .writing)
                    }
                }
                Button(role: .destructive) {
                    deletingChatId = chat.id
                    showDeleteChatAlert = true
                } label: {
                    Label("Delete", tinfoil: .trash)
                }
            }
        }
    }

    private func canManageChat(_ chat: ChatListSummary) -> Bool {
        ChatManagementPolicy.canManage(isAuthenticated: authManager.isAuthenticated, isBlankChat: chat.isBlankChat)
    }

    private func offeredRename(of chat: ChatListSummary) -> ChatRename? {
        ChatManagementPolicy.rename(of: chat, isAuthenticated: authManager.isAuthenticated)
    }

    private func startChatRename(_ rename: ChatRename) {
        chatRename = rename
        showChatRenameAlert = true
    }

    /// Renames the chat the prompt was opened for. A title left empty or as
    /// it was changes nothing.
    private func saveChatRename() {
        guard let rename = chatRename else { return }
        chatRename = nil
        guard let title = rename.newTitle else { return }
        Task {
            await viewModel.updateChatTitle(rename.chatId, newTitle: title)
        }
    }

    private func relativeTimeString(from date: Date) -> String {
        let difference = Date().timeIntervalSince(date)
        if difference < 60 {
            return "Just now"
        } else if difference < 3600 {
            return "\(Int(difference / 60))m ago"
        } else if difference < 86400 {
            return "\(Int(difference / 3600))h ago"
        } else if difference < 604800 {
            return "\(Int(difference / 86400))d ago"
        } else {
            return "\(Int(difference / 604800))w ago"
        }
    }

    private func timestampText(for chat: ChatListSummary) -> Text {
        let created = relativeTimeString(from: chat.createdAt)
        let updated = relativeTimeString(from: chat.activityAt)
        let createdText = Text(created)
            .foregroundColor(Color(UIColor.secondaryLabel))
        guard updated != created else { return createdText }
        return createdText
            + Text(" · Updated \(updated.lowercased())")
            .foregroundColor(Color(UIColor.tertiaryLabel))
    }
}

// MARK: - Project Details Page

struct ProjectDetailsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel

    @State private var editingDescription = ""
    @State private var editingInstructions = ""
    @State private var hasPendingChanges = false
    @State private var isSaving = false

    private var project: Project? {
        viewModel.activeProject
    }

    var body: some View {
        Form {
            Section("Description") {
                TextField("What is this project about?", text: $editingDescription, axis: .vertical)
                    .lineLimit(3...8)
                    .onChange(of: editingDescription) { _, _ in hasPendingChanges = true }
                    .disabled(!viewModel.hasPremiumAccess)
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            Section("Instructions") {
                TextField("How should Al behave in this project?", text: $editingInstructions, axis: .vertical)
                    .lineLimit(5...15)
                    .onChange(of: editingInstructions) { _, _ in hasPendingChanges = true }
                    .disabled(!viewModel.hasPremiumAccess)
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    saveChanges()
                } label: {
                    if isSaving {
                        ProgressView()
                    } else {
                        Text("Save")
                            .fontWeight(.semibold)
                    }
                }
                .disabled(!hasPendingChanges || project == nil || isSaving || !viewModel.hasPremiumAccess)
                .accessibilityLabel("Save")
            }
        }
        .onAppear(perform: syncEditingState)
        .onChange(of: project?.id) { _, _ in syncEditingState() }
    }

    private func saveChanges() {
        Task {
            isSaving = true
            viewModel.projectError = nil
            await viewModel.updateActiveProject(
                description: editingDescription,
                systemInstructions: editingInstructions
            )
            if viewModel.projectError == nil {
                hasPendingChanges = false
            }
            isSaving = false
        }
    }

    private func syncEditingState() {
        guard let project else { return }
        editingDescription = project.description
        editingInstructions = project.systemInstructions
        hasPendingChanges = false
    }
}

// MARK: - Project Documents Page

struct ProjectDocumentsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    @State private var showDocumentPicker = false
    @State private var replacingDocument: ProjectDocument?
    @State private var downloadingDocumentId: String?
    @State private var sharedFile: ExportedFile?

    var body: some View {
        Form {
            if viewModel.projectDocuments.isEmpty && !viewModel.isUploadingProjectDocument {
                Section {
                    Text("No documents yet. Add files to use as context for this project.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            } else {
                Section {
                    ForEach(viewModel.projectDocuments) { document in
                        documentRow(document)
                    }

                    if viewModel.isUploadingProjectDocument {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.8)
                            Text("Uploading…")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Documents")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.projectError = nil
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showDocumentPicker = true
                } label: {
                    Image(tinfoil: .plus)
                }
                .disabled(viewModel.isUploadingProjectDocument || !viewModel.hasPremiumAccess)
                .accessibilityLabel("Add document")
            }
        }
        .sheet(isPresented: $showDocumentPicker) {
            DocumentPickerView(
                allowedKinds: [.documents, .images],
                allowsMultipleSelection: true,
                onDocumentsPicked: { batch in
                    Task {
                        await viewModel.uploadProjectDocuments(
                            handles: batch.files,
                            pickerFailures: batch.failures
                        )
                    }
                }
            )
        }
        .sheet(item: $replacingDocument) { document in
            DocumentPickerView(
                allowedKinds: [.documents, .images],
                allowsMultipleSelection: false,
                onDocumentsPicked: { batch in
                    Task {
                        await viewModel.replaceProjectDocument(
                            document.id,
                            handles: batch.files,
                            pickerFailures: batch.failures
                        )
                    }
                }
            )
        }
        .shareSheet(for: $sharedFile)
        .alert("Document Error", isPresented: Binding(
            get: { viewModel.projectError != nil },
            set: { if !$0 { viewModel.projectError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.projectError ?? "An error occurred")
        }
    }

    private func documentRow(_ document: ProjectDocument) -> some View {
        HStack(spacing: 10) {
            FilePreviewView(
                filename: document.filename,
                thumbnailBase64: document.thumbnailBase64,
                textContent: document.content,
                cacheKey: "project-document-\(document.id)-\(document.updatedAt ?? "")"
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(document.filename.isEmpty ? "Encrypted" : document.filename)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(formatFileSize(document.sizeBytes))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            if downloadingDocumentId == document.id {
                ProgressView()
                    .scaleEffect(0.8)
                    .frame(
                        width: Constants.MessageActions.buttonSize,
                        height: Constants.MessageActions.buttonSize
                    )
            } else {
                Menu {
                    documentActions(for: document)
                } label: {
                    Image(tinfoil: Constants.MessageActions.moreIcon)
                        .font(.system(size: Constants.MessageActions.iconSize))
                        .foregroundColor(.secondary)
                        .frame(
                            width: Constants.MessageActions.buttonSize,
                            height: Constants.MessageActions.buttonSize
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Document actions")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if viewModel.hasPremiumAccess {
                Button(role: .destructive) {
                    Task {
                        await viewModel.deleteProjectDocument(document.id)
                    }
                } label: {
                    Label("Delete", tinfoil: .trash)
                }
                .tint(.red)
            }
        }
        .contextMenu {
            documentActions(for: document)
        }
    }

    @ViewBuilder
    private func documentActions(for document: ProjectDocument) -> some View {
        Button {
            download(document)
        } label: {
            Label("Download", tinfoil: .download)
        }
        .disabled(downloadingDocumentId != nil)

        if viewModel.canReplaceProjectDocuments {
            Button {
                replacingDocument = document
            } label: {
                Label("Replace…", tinfoil: .refreshTwoArrows)
            }
            .disabled(viewModel.isUploadingProjectDocument)
        }

        if viewModel.hasPremiumAccess {
            Divider()
            Button(role: .destructive) {
                Task {
                    await viewModel.deleteProjectDocument(document.id)
                }
            } label: {
                Label("Delete", tinfoil: .trash)
            }
        }
    }

    private func download(_ document: ProjectDocument) {
        guard downloadingDocumentId == nil else { return }
        downloadingDocumentId = document.id
        Task {
            sharedFile = await viewModel.exportProjectDocument(document)
            downloadingDocumentId = nil
        }
    }

    private func formatFileSize(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}

// MARK: - Project Settings Page

struct ProjectSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    @State private var showDeleteAlert = false
    @State private var isExporting = false
    @State private var exportedArchive: ExportedFile?

    private var project: Project? {
        viewModel.activeProject
    }

    var body: some View {
        Form {
            if let project {
                Section("Project info") {
                    if let created = relativeDate(project.createdAt) { LabeledContent("Created", value: created) }
                    if let updated = viewModel.activeProjectLastActive { LabeledContent("Updated", value: relativeDate(updated)) }
                    LabeledContent("Documents", value: "\(viewModel.projectDocuments.count)")
                    LabeledContent("Chats", value: "\(viewModel.activeProjectChats.count)")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }

            if viewModel.canExportProject {
                Section {
                    Button {
                        exportProject()
                    } label: {
                        HStack {
                            Label(isExporting ? "Exporting project…" : "Export project", tinfoil: .download)
                            if isExporting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(project == nil || isExporting)
                } footer: {
                    Text("Exports chats, documents, and artifacts in an open ZIP archive.")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }

            Section {
                Button(role: .destructive) {
                    showDeleteAlert = true
                } label: {
                    Label("Delete project", tinfoil: .trash)
                }
                .disabled(project == nil || !viewModel.hasPremiumAccess)
            } footer: {
                Text("Deletes the project, its context documents, and removes this project from all associated chats.")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.projectError = nil
        }
        .shareSheet(for: $exportedArchive)
        .alert("Delete Project", isPresented: $showDeleteAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task {
                    await viewModel.deleteActiveProject()
                }
            }
        } message: {
            Text("This deletes the project and its project context documents.")
        }
        .alert("Project Error", isPresented: Binding(
            get: { viewModel.projectError != nil },
            set: { if !$0 { viewModel.projectError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.projectError ?? "An error occurred")
        }
    }

    private func exportProject() {
        guard !isExporting else { return }
        isExporting = true
        Task {
            exportedArchive = await viewModel.exportActiveProject()
            isExporting = false
        }
    }

    /// A date relative to now, or nil for one the harness did not give.
    private func relativeDate(_ iso: String?) -> String? {
        guard let iso, let date = ChatAccessCache.date(of: iso) else { return nil }
        return relativeDate(date)
    }

    private func relativeDate(_ date: Date) -> String {
        let style = RelativeDateTimeFormatter()
        style.unitsStyle = .abbreviated
        return style.localizedString(for: date, relativeTo: Date())
    }
}
