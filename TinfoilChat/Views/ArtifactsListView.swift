//
//  ArtifactsListView.swift
//  TinfoilChat
//
//  The artifacts the replies in a project's chats drew, or in every stored
//  chat, each opening in the sheet its card in the chat opens.
//

import SwiftUI
import TinfoilIcons

struct ArtifactsListView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    /// The project whose chats' artifacts are listed, or nil for those of
    /// every stored chat.
    let projectId: String?

    @StateObject private var list = ArtifactListController()
    @State private var openingArtifact: String?
    @State private var shownArtifact: ArtifactPreviewWidget.Loaded?
    @State private var exportedFile: ExportedFile?
    @State private var previewedFile: ExportedFile?
    @State private var openFailure: String?

    private static let unknownKindTitle = ArtifactPreviewWidget.unknownKindLabel
    private static let unreadableMessage = "This artifact could not be read."
    private static let fileKindName = "File"

    /// The artifacts of the chats the account can open: a project's chats
    /// need a subscription, as they do in the chat list.
    private var shownArtifacts: [ListedArtifact] {
        list.artifacts.filter {
            PremiumProjectPolicy.includesChat(projectId: $0.projectId, hasPremiumAccess: viewModel.hasPremiumAccess)
        }
    }

    var body: some View {
        Form {
            if list.artifacts.isEmpty, list.isLoading {
                Section {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            } else if shownArtifacts.isEmpty, let error = list.error {
                Section {
                    failureRow(error)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            } else if shownArtifacts.isEmpty, !list.hasMore, !list.isIndexing {
                Section {
                    Text(projectId == nil
                         ? "No artifacts yet. Artifacts created in your cloud chats are listed here."
                         : "No artifacts yet. Artifacts created in this project's chats are listed here.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            } else {
                Section {
                    ForEach(shownArtifacts, id: \.artifactId) { artifact in
                        artifactRow(artifact)
                    }

                    if let error = list.error {
                        failureRow(error)
                    } else if list.isIndexing {
                        indexingRow
                    } else if list.hasMore {
                        // The row loads the next page as it shows, and again
                        // while it still shows after a page was listed.
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .task(id: list.artifacts.count) {
                                guard let loading = list.loadMore() else { return }
                                await loading.value
                            }
                    }
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Artifacts")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: viewModel.account.map(ObjectIdentifier.init)) {
            await list.load(account: viewModel.account, projectId: projectId).value
        }
        .onDisappear {
            list.reset()
        }
        .refreshable {
            await list.load(account: viewModel.account, projectId: projectId).value
        }
        .sheet(item: $shownArtifact) { shown in
            ArtifactDetailSheet(
                args: shown.args,
                isDarkMode: colorScheme == .dark,
                onPromoteToProject: projectId.flatMap { viewModel.projectFileSave(shown.id, projectId: $0) },
                onOpenChat: { openChat(of: shown.artifact) }
            )
            .environmentObject(viewModel)
        }
        .downloadSheet(for: $exportedFile)
        .quickLook(for: $previewedFile)
        .alert("Artifact Error", isPresented: Binding(
            get: { openFailure != nil },
            set: { if !$0 { openFailure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(openFailure ?? "An error occurred")
        }
    }

    private func artifactRow(_ artifact: ListedArtifact) -> some View {
        HStack(spacing: 10) {
            Button {
                open(artifact)
            } label: {
                HStack(spacing: 10) {
                    Image(tinfoil: artifact.fileAttachmentId == nil ? Self.icon(of: artifact.kind) : FilePreviewClassifier.icon(for: artifact.title))
                        .foregroundColor(.secondary)
                        .frame(width: Constants.FilePreview.projectRowSize)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.title(of: artifact))
                            .font(.subheadline)
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text("\(artifact.fileAttachmentId == nil ? Self.kindName(of: artifact.kind) : Self.fileKindName) · \(artifact.threadTitle.isEmpty ? Chat.defaultTitle : artifact.threadTitle)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        if let date = ChatAccessCache.date(of: artifact.createdAt) {
                            Text(date, format: .dateTime.month(.abbreviated).day().year())
                                .font(.caption)
                                .foregroundColor(Color(UIColor.tertiaryLabel))
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(openingArtifact != nil)
            .accessibilityHint("Opens the artifact")

            Button {
                openChat(of: artifact)
            } label: {
                Image(tinfoil: .chat)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(openingArtifact != nil)
            .accessibilityLabel("Open chat")
            .accessibleHitTarget()

            if openingArtifact == artifact.artifactId {
                ProgressView()
                    .scaleEffect(0.8)
            } else {
                Button {
                    open(artifact)
                } label: {
                    Image(tinfoil: .chevronRight)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(openingArtifact != nil)
                .accessibilityHidden(true)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                openChat(of: artifact)
            } label: {
                Label("Open Chat", tinfoil: .chat)
            }
            .tint(.blue)
        }
        .contextMenu {
            if artifact.kind != nil || artifact.fileAttachmentId != nil {
                Button {
                    download(artifact)
                } label: {
                    Label("Download", tinfoil: .download)
                }
            }
            if let projectId, artifact.fileAttachmentId != nil || (artifact.kind != nil && artifact.kind != .url),
               let save = viewModel.projectFileSave(artifact.drawing, projectId: projectId) {
                Button {
                    Task {
                        do { try await save() }
                        catch is CancellationError {}
                        catch { openFailure = error.localizedDescription }
                    }
                } label: {
                    Label(save.isSaved ? "Added to Project Files" : "Add to Project Files", tinfoil: save.isSaved ? .checkmark : .documentPlus)
                }
                .disabled(save.isSaving || save.isSaved)
            }
            Button {
                openChat(of: artifact)
            } label: {
                Label("Open Chat", tinfoil: .chat)
            }
        }
    }

    private var indexingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .scaleEffect(0.8)
            Text("Finding artifacts in older chats…")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func failureRow(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Could not load artifacts.")
                .font(.subheadline)
                .fontWeight(.medium)
            Text(error)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again") {
                list.retry()
            }
            .font(.subheadline)
        }
    }

    /// What an artifact is called: its title, or what its kind is called
    /// when its call gave none.
    private static func title(of artifact: ListedArtifact) -> String {
        artifact.title.isEmpty ? (artifact.kind?.label ?? unknownKindTitle) : artifact.title
    }

    private static func kindName(of kind: ArtifactPreviewWidget.SourceKind?) -> String {
        switch kind {
        case .url: return "Link"
        case .html: return "HTML"
        case .markdown: return "Markdown"
        case .svg: return "Image"
        case .mermaid: return "Diagram"
        case .code: return "Code"
        case nil: return unknownKindTitle
        }
    }

    private static func icon(of kind: ArtifactPreviewWidget.SourceKind?) -> TinfoilIcon {
        switch kind {
        case .url: return .globe
        case .html: return .code
        case .svg: return .image
        case .mermaid: return .chart
        case .code: return .curlyBraces
        case .markdown, nil: return .document
        }
    }

    /// Reads an artifact's source and shows it as its card in the chat
    /// does.
    private func open(_ artifact: ListedArtifact) {
        guard openingArtifact == nil, let account = viewModel.account else { return }
        if let attachmentId = artifact.fileAttachmentId {
            openFile(artifact, attachmentId: attachmentId, preview: FilePreviewClassifier.opensInApp(artifact.title))
            return
        }
        guard artifact.kind != nil else { openChat(of: artifact); return }
        openingArtifact = artifact.artifactId
        Task {
            defer { openingArtifact = nil }
            do {
                let opened = try await HarnessArtifacts.get(account, artifactId: artifact.artifactId)
                guard viewModel.account === account, !account.disposed else { return }
                shownArtifact = try ArtifactPreviewWidget.Loaded(opened)
            } catch is CancellationError {
            } catch is DecodingError {
                if viewModel.account === account { openFailure = Self.unreadableMessage }
            } catch {
                if viewModel.account === account { openFailure = error.localizedDescription }
            }
        }
    }

    /// Downloads the file an artifact is, and shows it inside the app or
    /// offers it to the save sheet.
    private func openFile(_ artifact: ListedArtifact, attachmentId: String, preview: Bool) {
        guard openingArtifact == nil, let account = viewModel.account else { return }
        openingArtifact = artifact.artifactId
        Task {
            defer { openingArtifact = nil }
            do {
                let data = try await HarnessArtifacts.file(account, threadId: artifact.threadId, attachmentId: attachmentId)
                let file = try await Task.detached(priority: .userInitiated) {
                    try ExportedFile.write(data, named: artifact.title)
                }.value
                guard viewModel.account === account, !account.disposed else {
                    file.remove()
                    return
                }
                if preview { previewedFile = file } else { exportedFile = file }
            } catch is CancellationError {
            } catch {
                if viewModel.account === account { openFailure = error.localizedDescription }
            }
        }
    }

    private func download(_ artifact: ListedArtifact) {
        if let attachmentId = artifact.fileAttachmentId {
            openFile(artifact, attachmentId: attachmentId, preview: false)
            return
        }
        guard openingArtifact == nil, let account = viewModel.account, artifact.kind != nil else { return }
        openingArtifact = artifact.artifactId
        Task {
            defer { openingArtifact = nil }
            do {
                let opened = try await HarnessArtifacts.get(account, artifactId: artifact.artifactId)
                guard viewModel.account === account, !account.disposed else { return }
                let args = try ArtifactPreviewWidget.Loaded(opened).args
                guard let payload = args.downloadablePayload() else {
                    openFailure = Self.unreadableMessage
                    return
                }
                let file = try await Task.detached(priority: .userInitiated) {
                    try ExportedFile.write(payload.data, named: payload.filename)
                }.value
                guard viewModel.account === account, !account.disposed else {
                    file.remove()
                    return
                }
                exportedFile = file
            } catch is CancellationError {
            } catch is DecodingError {
                if viewModel.account === account { openFailure = Self.unreadableMessage }
            } catch {
                if viewModel.account === account { openFailure = error.localizedDescription }
            }
        }
    }

    private func openChat(of artifact: ListedArtifact) {
        viewModel.openSummaryChat(id: artifact.threadId, projectId: artifact.projectId, isLocalOnly: false)
        viewModel.requestNavigation(to: .chat)
        shownArtifact = nil
        dismiss()
    }
}
