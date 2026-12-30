//
//  ArtifactPreviewWidget.swift
//  TinfoilChat
//
//  iOS rendering of the webapp's `render_artifact_preview` widget. The
//  webapp version slides a full preview pane over the chat; the iOS
//  version surfaces a tappable summary card, showing the picture of an SVG
//  or Mermaid artifact, that opens a sheet with the artifact contents (URL
//  in the browser, HTML and pictures in a sandboxed web view with their
//  source one tap away, markdown and code rendered like a chat message).

import SwiftUI
import TinfoilIcons

struct ArtifactPreviewWidget: GenUIWidget {
    enum SourceKind: String, Decodable {
        case url, html, markdown, svg, mermaid, code

        /// What an artifact of the kind is called when it has no title.
        var label: String {
            switch self {
            case .url: return "Hosted preview"
            case .html: return "HTML artifact"
            case .markdown: return "Markdown artifact"
            case .svg: return "SVG image"
            case .mermaid: return "Mermaid diagram"
            case .code: return "Code file"
            }
        }

        /// The card in the chat shows the artifact's picture.
        var isPicture: Bool { self == .svg || self == .mermaid }
    }

    /// What an artifact of a kind this version of the app does not know is
    /// called.
    static let unknownKindLabel = "Artifact"

    struct Source: Decodable {
        /// Nil for a kind of source this version of the app does not know,
        /// which shows as an artifact it cannot open.
        let type: SourceKind?
        let url: String?
        let html: String?
        let markdown: String?
        let svg: String?
        let mermaid: String?
        let code: String?
        let language: String?
        let filename: String?

        private enum CodingKeys: String, CodingKey {
            case type
            case url
            case html
            case markdown
            case svg
            case mermaid
            case code
            case language
            case filename
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = SourceKind(rawValue: try container.decode(String.self, forKey: .type))
            url = try type == .url ? container.decode(String.self, forKey: .url) : nil
            html = try type == .html ? container.decode(String.self, forKey: .html) : nil
            markdown = try type == .markdown ? container.decode(String.self, forKey: .markdown) : nil
            svg = try type == .svg ? container.decode(String.self, forKey: .svg) : nil
            mermaid = try type == .mermaid ? container.decode(String.self, forKey: .mermaid) : nil
            code = try type == .code ? container.decode(String.self, forKey: .code) : nil
            language = try type == .code ? container.decode(String.self, forKey: .language) : nil
            filename = try type == .code ? container.decodeIfPresent(String.self, forKey: .filename) : nil
        }

        /// The source of a picture: an SVG, or a diagram's Mermaid source.
        var picture: String? { svg ?? mermaid }
    }

    struct Args: Decodable {
        let title: String?
        let description: String?
        let source: Source
        let footer: String?

        struct DownloadablePayload: Equatable, Sendable {
            let data: Data
            let filename: String
        }

        private static let codeExtensions: [String: String] = [
            "python": ".py", "py": ".py", "javascript": ".js", "js": ".js", "jsx": ".jsx",
            "typescript": ".ts", "ts": ".ts", "tsx": ".tsx", "go": ".go", "golang": ".go",
            "rust": ".rs", "rs": ".rs", "ruby": ".rb", "rb": ".rb", "java": ".java",
            "kotlin": ".kt", "kt": ".kt", "swift": ".swift", "c": ".c", "cpp": ".cpp",
            "c++": ".cpp", "csharp": ".cs", "cs": ".cs", "php": ".php", "sql": ".sql",
            "bash": ".sh", "sh": ".sh", "shell": ".sh", "css": ".css", "scss": ".scss",
            "json": ".json", "yaml": ".yaml", "yml": ".yaml", "toml": ".toml", "xml": ".xml",
            "html": ".html", "markdown": ".md", "md": ".md", "svg": ".svg", "r": ".r",
            "lua": ".lua", "text": ".txt", "plaintext": ".txt",
        ]

        private static func safeFilename(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = trimmed.replacingOccurrences(of: #"[^\w.-]+"#, with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
            return cleaned.isEmpty ? "artifact" : cleaned
        }

        private static func withExtension(_ base: String, _ ext: String) -> String {
            if base.lowercased().hasSuffix(ext.lowercased()) { return base }
            return base + ext
        }

        func downloadablePayload() -> DownloadablePayload? {
            guard let kind = source.type else { return nil }
            let base = Self.safeFilename(title ?? "artifact")
            switch kind {
            case .url:
                guard let url = source.url else { return nil }
                return DownloadablePayload(data: Data(url.utf8), filename: Self.withExtension(base, ".url.txt"))
            case .html:
                guard let html = source.html else { return nil }
                return DownloadablePayload(data: Data(html.utf8), filename: Self.withExtension(base, ".html"))
            case .markdown:
                guard let markdown = source.markdown else { return nil }
                return DownloadablePayload(data: Data(markdown.utf8), filename: Self.withExtension(base, ".md"))
            case .svg:
                guard let svg = source.svg else { return nil }
                return DownloadablePayload(data: Data(svg.utf8), filename: Self.withExtension(base, ".svg"))
            case .mermaid:
                guard let mermaid = source.mermaid else { return nil }
                return DownloadablePayload(data: Data(mermaid.utf8), filename: Self.withExtension(base, ".mmd"))
            case .code:
                guard let code = source.code else { return nil }
                if let name = source.filename?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    let last = URL(fileURLWithPath: name).lastPathComponent
                    return DownloadablePayload(data: Data(code.utf8), filename: Self.safeFilename(last))
                }
                let lang = (source.language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let ext = Self.codeExtensions[lang] ?? ".txt"
                return DownloadablePayload(data: Data(code.utf8), filename: Self.withExtension(base, ext))
            }
        }
    }

    struct Loaded: Identifiable {
        let id: ProjectDocumentPromoteSource
        let artifact: ListedArtifact
        let args: Args

        init(_ opened: OpenedArtifact) throws {
            id = opened.artifact.drawing
            artifact = opened.artifact
            args = try JSONDecoder().decode(Args.self, from: Data(opened.arguments.utf8))
        }
    }

    let name = HarnessArtifacts.widgetName

    @MainActor
    func renderInline(args: Args, context: GenUIRenderContext) -> AnyView? {
        AnyView(ArtifactPreviewView(
            args: args,
            isDarkMode: context.isDarkMode,
            later: context.laterArtifact,
            onPromoteToProject: context.promoteArtifact
        ))
    }
}

private struct ArtifactPreviewView: View {
    static let unreadableLatestNotice = "Couldn't load the latest version."

    let args: ArtifactPreviewWidget.Args
    let isDarkMode: Bool
    /// The latest version of the artifact, when another version followed
    /// the one this card drew.
    let later: GenUILaterArtifact?
    let onPromoteToProject: ProjectFileSave?

    @State private var showSheet: Bool = false
    /// The latest version of a page is read before the browser opens it.
    @State private var isOpeningLatest = false
    /// Failure case to prevent:
    /// The latest version could not be read, so the card opens its own.
    /// This flag presents a retry alert without opening a page.
    @State private var latestUnreadable = false
    @State private var isDownloading = false
    private var isPromoting: Bool { onPromoteToProject?.isSaving == true }
    private var isPromoted: Bool { onPromoteToProject?.isSaved == true }
    private var isBusy: Bool { isOpeningLatest || isDownloading || isPromoting }
    private var canDownload: Bool {
        if let later { return later.latest.kind != nil }
        return args.downloadablePayload() != nil
    }
    @State private var exportedFile: ExportedFile?
    @State private var downloadError: String?
    @State private var promoteError: String?

    private var sourceLabel: String { args.source.type?.label ?? ArtifactPreviewWidget.unknownKindLabel }

    private var title: String {
        guard let latest = later?.latest else { return args.title ?? sourceLabel }
        return latest.title.isEmpty ? (latest.kind?.label ?? sourceLabel) : latest.title
    }

    private var subtitle: String {
        guard let later else { return args.description ?? sourceLabel }
        if later.inThisChat { return "Updated later in this chat" }
        let chat = later.latest.threadTitle.isEmpty ? Chat.defaultTitle : later.latest.threadTitle
        return "Edited in “\(chat)”"
    }

    var body: some View {
        VStack(spacing: 12) {
            // A card that follows its artifact to a later version shows
            // no picture, which would be of the version it drew.
            if later == nil, let kind = args.source.type, kind.isPicture, let picture = args.source.picture {
                Button(action: openArtifact) {
                    ArtifactPictureThumbnail(kind: kind, source: picture, isDarkMode: isDarkMode)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel(title)
                .accessibilityHint("Opens preview")
            }
            HStack(spacing: 12) {
                Button(action: openArtifact) {
                    HStack(spacing: 12) {
                        Image(tinfoil: .document)
                            .font(.system(size: 22, weight: .regular))
                            .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                            .frame(width: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                                .lineLimit(1)
                            Text(subtitle)
                                .font(.caption)
                                .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(title)
                .accessibilityHint("Opens preview")

                if canDownload {
                    Button(action: downloadArtifact) {
                        if isDownloading {
                            ProgressView()
                                .scaleEffect(0.8)
                        } else {
                            Image(tinfoil: .download)
                                .font(.subheadline)
                                .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .accessibilityLabel("Download artifact")
                    .accessibleHitTarget()
                }

                if isOpeningLatest || isPromoting {
                    ProgressView()
                        .scaleEffect(0.8)
                } else {
                    Button(action: openArtifact) {
                        Image(tinfoil: .chevronRight)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .accessibilityHidden(true)
                }
            }
        }
        .genUICard(isDarkMode: isDarkMode, padding: 14)
        .contextMenu {
            if canDownload {
                Button {
                    downloadArtifact()
                } label: {
                    Label("Download", tinfoil: .download)
                }
                .disabled(isBusy)
            }
            let effectiveKind = later != nil ? later?.latest.kind : args.source.type
            if onPromoteToProject != nil, let effectiveKind, effectiveKind != .url {
                Button {
                    promoteArtifact()
                } label: {
                    Label(isPromoted ? "Added to Project Files" : "Add to Project Files", tinfoil: isPromoted ? .checkmark : .documentPlus)
                }
                .disabled(isPromoting || isPromoted)
            }
        }
        .downloadSheet(for: $exportedFile)
        .alert("Couldn't Download Artifact", isPresented: Binding(
            get: { downloadError != nil },
            set: { if !$0 { downloadError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(downloadError ?? "An error occurred")
        }
        .alert("Couldn't Add to Project Files", isPresented: Binding(
            get: { promoteError != nil },
            set: { if !$0 { promoteError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(promoteError ?? "An error occurred")
        }
        .alert(Self.unreadableLatestNotice, isPresented: $latestUnreadable) {
            Button("Retry") { openArtifact() }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showSheet) {
            if let later {
                LatestArtifactSheet(
                    title: title,
                    isDarkMode: isDarkMode,
                    load: later.load,
                    onPromoteToProject: onPromoteToProject,
                    onOpenChat: later.openChat.map { open in
                        {
                            showSheet = false
                            open()
                        }
                    }
                )
                .id(later.latest.drawing)
            } else {
                ArtifactDetailSheet(
                    args: args,
                    isDarkMode: isDarkMode,
                    onPromoteToProject: onPromoteToProject
                )
            }
        }
    }

    private func openArtifact() {
        guard let later else { return openDrawn() }
        latestUnreadable = false
        guard later.latest.kind == .url else {
            showSheet = true
            return
        }
        isOpeningLatest = true
        Task {
            defer { isOpeningLatest = false }
            do {
                let loaded = try await later.load()
                guard let url = loaded.args.source.url else {
                    latestUnreadable = true
                    return
                }
                try Task.checkCancellation()
                GenUIURLOpener.open(url)
            } catch is CancellationError {
            } catch {
                // A failed URL lookup must never produce this result:
                // The sheet shows the drawn page with the notice, rather
                // than opening an older page without saying so.
                latestUnreadable = true
            }
        }
    }

    /// Opens the version the card drew: a page in the browser, and anything
    /// else in the sheet.
    private func openDrawn() {
        if args.source.type == .url, let url = args.source.url {
            GenUIURLOpener.open(url)
        } else {
            showSheet = true
        }
    }

    private func downloadArtifact() {
        guard !isDownloading else { return }
        isDownloading = true
        Task {
            defer { isDownloading = false }
            do {
                let target: ArtifactPreviewWidget.Args
                if let later {
                    target = try await later.load().args
                } else {
                    target = args
                }
                guard let payload = target.downloadablePayload() else {
                    downloadError = "This artifact can't be downloaded."
                    return
                }
                let file = try await Task.detached(priority: .userInitiated) {
                    try ExportedFile.write(payload.data, named: payload.filename)
                }.value
                exportedFile = file
            } catch is CancellationError {
            } catch {
                downloadError = error.localizedDescription
            }
        }
    }

    private func promoteArtifact() {
        guard !isPromoting, !isPromoted, let onPromoteToProject else { return }
        Task {
            do {
                try await onPromoteToProject()
            } catch is CancellationError {
            } catch {
                promoteError = error.localizedDescription
            }
        }
    }
}

/// The latest version of an artifact a card drew, read as the sheet opens.
/// Failure case to prevent:
/// The drawn version shows, with a notice, when the latest cannot be read.
/// Only a successful read presents content; failures offer Retry.
private struct LatestArtifactSheet: View {
    let title: String
    let isDarkMode: Bool
    let load: @MainActor () async throws -> ArtifactPreviewWidget.Loaded
    let onPromoteToProject: ProjectFileSave?
    var onOpenChat: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var latest: ArtifactPreviewWidget.Loaded?
    @State private var unreadable = false

    var body: some View {
        if let latest {
            ArtifactDetailSheet(
                args: latest.args,
                isDarkMode: isDarkMode,
                onPromoteToProject: onPromoteToProject?.forDrawing(latest.id),
                onOpenChat: onOpenChat
            )
        } else {
            NavigationStack {
                Group {
                    if unreadable {
                        ContentUnavailableView {
                            Label(ArtifactPreviewView.unreadableLatestNotice, systemImage: "exclamationmark.triangle")
                        } actions: {
                            Button("Retry") { unreadable = false }
                        }
                    } else {
                        ProgressView()
                            .task {
                                do {
                                    let loaded = try await load()
                                    try Task.checkCancellation()
                                    latest = loaded
                                } catch is CancellationError {
                                    if !Task.isCancelled { dismiss() }
                                } catch {
                                    if !Task.isCancelled { unreadable = true }
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: {
                            Label("Close", tinfoil: .xmark)
                        }
                    }
                    if let onOpenChat {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: onOpenChat) {
                                Label("Open Chat", tinfoil: .chat)
                            }
                        }
                        .staysVisibleLonger()
                    }
                }
            }
        }
    }
}

struct ArtifactDetailSheet: View {
    let args: ArtifactPreviewWidget.Args
    let isDarkMode: Bool
    /// A notice alone would be insufficient:
    /// Says why the sheet shows this version, when it is not the one asked
    /// for.
    /// Saving is tied to the drawing returned by the successful read.
    var onPromoteToProject: ProjectFileSave? = nil
    var onOpenChat: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var showsSource = false
    @State private var isPreviewUnavailable = false
    @State private var isExporting = false
    @State private var exportedFile: ExportedFile?
    @State private var exportError: String?
    @State private var promoteError: String?

    private var isPromoting: Bool { onPromoteToProject?.isSaving == true }
    private var isPromoted: Bool { onPromoteToProject?.isSaved == true }

    private static let unknownKindNotice = "This artifact can't be shown in this version of the app. Update the app to see it."

    /// HTML and pictures show in a web view, with their source one tap away.
    private var canPreview: Bool {
        (args.source.type == .html || args.source.type?.isPicture == true) && !isPreviewUnavailable
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if canPreview {
                    Picker("Artifact view", selection: $showsSource) {
                        Text("Preview").tag(false)
                        Text("Source").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                    Divider()
                    preview
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if hasDescription {
                                descriptionText
                                Divider()
                            }
                            contentBody
                            if hasFooter {
                                Divider()
                                footerText
                            }
                        }
                        .padding()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle(args.title ?? args.source.filename ?? "Artifact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Label("Close", tinfoil: .xmark)
                    }
                }
                if let onOpenChat {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: onOpenChat) {
                            Label("Open Chat", tinfoil: .chat)
                        }
                    }
                    .staysVisibleLonger()
                }
                if onPromoteToProject != nil, let kind = args.source.type, kind != .url {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            promoteArtifact()
                        } label: {
                            if isPromoting {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Label(
                                    isPromoted ? "Added to project files" : "Add to project files",
                                    tinfoil: isPromoted ? .checkmark : .documentPlus
                                )
                            }
                        }
                        .disabled(isPromoting || isPromoted)
                    }
                }
                if args.downloadablePayload() != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            exportArtifact()
                        } label: {
                            if isExporting {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Label("Download artifact", tinfoil: .download)
                            }
                        }
                        .disabled(isExporting)
                    }
                    .staysVisibleLonger()
                }
            }
        }
        .downloadSheet(for: $exportedFile)
        .alert("Couldn't Download Artifact", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "An error occurred")
        }
        .alert("Couldn't Add to Project Files", isPresented: Binding(
            get: { promoteError != nil },
            set: { if !$0 { promoteError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(promoteError ?? "An error occurred")
        }
    }

    private func promoteArtifact() {
        guard !isPromoting, !isPromoted, let onPromoteToProject else { return }
        Task {
            do {
                try await onPromoteToProject()
            } catch is CancellationError {
            } catch {
                promoteError = error.localizedDescription
            }
        }
    }

    private func exportArtifact() {
        guard !isExporting, let payload = args.downloadablePayload() else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    try ExportedFile.write(payload.data, named: payload.filename)
                }.value
                exportedFile = file
            } catch is CancellationError {
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    private var hasDescription: Bool {
        !(args.description ?? "").isEmpty
    }

    private var hasFooter: Bool {
        !(args.footer ?? "").isEmpty
    }

    @ViewBuilder
    private var descriptionText: some View {
        if let description = args.description, !description.isEmpty {
            Text(description)
                .font(.subheadline)
                .foregroundColor(GenUIStyle.mutedText(isDarkMode))
        }
    }

    @ViewBuilder
    private var footerText: some View {
        if let footer = args.footer, !footer.isEmpty {
            Text(footer)
                .font(.caption)
                .foregroundColor(GenUIStyle.mutedText(isDarkMode))
        }
    }

    /// The web view scrolls the artifact itself, so the description and
    /// footer sit outside it rather than in a surrounding scroll view.
    private var preview: some View {
        VStack(spacing: 0) {
            if hasDescription {
                descriptionText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                Divider()
            }
            ZStack {
                previewContent
                    .opacity(showsSource ? 0 : 1)
                    .allowsHitTesting(!showsSource)
                    .accessibilityHidden(showsSource)
                if showsSource {
                    ScrollView {
                        contentBody
                            .padding()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if hasFooter {
                Divider()
                footerText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
    }

    @ViewBuilder
    private var previewContent: some View {
        if let html = args.source.html {
            ArtifactHTMLView(html: html) {
                isPreviewUnavailable = true
            }
        } else if let kind = args.source.type, let picture = args.source.picture {
            ArtifactPicturePreview(kind: kind, source: picture, isDarkMode: isDarkMode) {
                isPreviewUnavailable = true
            }
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch args.source.type {
        case .markdown:
            if let markdown = args.source.markdown {
                LaTeXMarkdownView(content: markdown, isDarkMode: isDarkMode)
                    .markdownStyleHost(isDarkMode: isDarkMode)
            }
        case .html, .svg, .mermaid:
            if isPreviewUnavailable {
                Text("Preview unavailable")
                    .font(.caption)
                    .foregroundColor(GenUIStyle.mutedText(isDarkMode))
            }
            if let source = args.source.html ?? args.source.picture {
                Text(source)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .url:
            if let url = args.source.url {
                Button(action: { GenUIURLOpener.open(url) }) {
                    Text(url)
                        .font(.subheadline)
                        .underline()
                        .foregroundColor(GenUIStyle.accent)
                }
                .buttonStyle(.plain)
            }
        case .code:
            if let code = args.source.code {
                LaTeXMarkdownView(content: Self.fencedCode(code, language: args.source.language ?? ""), isDarkMode: isDarkMode)
                    .markdownStyleHost(isDarkMode: isDarkMode)
            }
        case nil:
            Text(Self.unknownKindNotice)
                .font(.subheadline)
                .foregroundColor(GenUIStyle.mutedText(isDarkMode))
        }
    }

    /// A code file as a fenced code block in its language, fenced with more
    /// backticks than any run of them in its code. A language a fence cannot
    /// name is left out.
    static func fencedCode(_ code: String, language: String) -> String {
        var longestRun = 0
        var run = 0
        for character in code {
            run = character == "`" ? run + 1 : 0
            longestRun = max(longestRun, run)
        }
        let fence = String(repeating: "`", count: max(3, longestRun + 1))
        let named = language.range(of: #"^[\w+#.-]+$"#, options: .regularExpression) != nil ? language : ""
        return "\(fence)\(named)\n\(code)\n\(fence)"
    }
}
