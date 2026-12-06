//
//  ArtifactPreviewWidget.swift
//  TinfoilChat
//
//  iOS rendering of the webapp's `render_artifact_preview` widget. The
//  webapp version slides a full preview pane over the chat; the iOS
//  version surfaces a tappable summary card that opens a sheet with the
//  artifact contents (URL in the browser, HTML in a sandboxed web view
//  with its source one tap away, markdown rendered like a chat message).

import SwiftUI
import TinfoilIcons

struct ArtifactPreviewWidget: GenUIWidget {
    enum SourceKind: String, Decodable {
        case url, html, markdown

        /// What an artifact of the kind is called when it has no title.
        var label: String {
            switch self {
            case .url: return "Hosted preview"
            case .html: return "HTML artifact"
            case .markdown: return "Markdown artifact"
            }
        }
    }

    struct Source: Decodable {
        let type: SourceKind
        let url: String?
        let html: String?
        let markdown: String?

        private enum CodingKeys: String, CodingKey {
            case type
            case url
            case html
            case markdown
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(SourceKind.self, forKey: .type)
            switch type {
            case .url:
                url = try container.decode(String.self, forKey: .url)
                html = nil
                markdown = nil
            case .html:
                url = nil
                html = try container.decode(String.self, forKey: .html)
                markdown = nil
            case .markdown:
                url = nil
                html = nil
                markdown = try container.decode(String.self, forKey: .markdown)
            }
        }
    }

    struct Args: Decodable {
        let title: String?
        let description: String?
        let source: Source
        let footer: String?
    }

    let name = HarnessArtifacts.widgetName

    @MainActor
    func renderInline(args: Args, context: GenUIRenderContext) -> AnyView? {
        AnyView(ArtifactPreviewView(args: args, isDarkMode: context.isDarkMode, later: context.laterArtifact))
    }
}

private struct ArtifactPreviewView: View {
    static let unreadableLatestNotice = "Couldn't load the latest version."

    let args: ArtifactPreviewWidget.Args
    let isDarkMode: Bool
    /// The latest version of the artifact, when another version followed
    /// the one this card drew.
    let later: GenUILaterArtifact?

    @State private var showSheet: Bool = false
    /// The latest version of a page is read before the browser opens it.
    @State private var isOpeningLatest = false
    /// The latest version could not be read, so the card opens its own.
    @State private var latestUnreadable = false

    private var sourceLabel: String { args.source.type.label }

    private var title: String {
        guard let latest = later?.latest else { return args.title ?? sourceLabel }
        return latest.title.isEmpty ? (latest.kind?.label ?? sourceLabel) : latest.title
    }

    private var subtitle: String {
        guard let later else { return args.description ?? sourceLabel }
        if later.inThisChat { return "Updated later in this chat" }
        let chat = later.latest.threadTitle.isEmpty ? Chat.placeholderTitle : later.latest.threadTitle
        return "Edited in “\(chat)”"
    }

    var body: some View {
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

                if isOpeningLatest {
                    ProgressView()
                        .scaleEffect(0.8)
                } else {
                    Image(tinfoil: .chevronRight)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                }
            }
            .genUICard(isDarkMode: isDarkMode, padding: 14)
        }
        .buttonStyle(.plain)
        .disabled(isOpeningLatest)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityHint("Opens preview")
        .sheet(isPresented: $showSheet) {
            if let later, !latestUnreadable {
                LatestArtifactSheet(drawn: args, title: title, isDarkMode: isDarkMode, load: later.load)
            } else {
                ArtifactDetailSheet(args: args, isDarkMode: isDarkMode, notice: latestUnreadable ? Self.unreadableLatestNotice : nil)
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
            if let url = try? await later.load().source.url {
                GenUIURLOpener.open(url)
            } else {
                // The sheet shows the drawn page with the notice, rather
                // than opening an older page without saying so.
                latestUnreadable = true
                showSheet = true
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
}

/// The latest version of an artifact a card drew, read as the sheet opens.
/// The drawn version shows, with a notice, when the latest cannot be read.
private struct LatestArtifactSheet: View {
    let drawn: ArtifactPreviewWidget.Args
    let title: String
    let isDarkMode: Bool
    let load: @MainActor () async throws -> ArtifactPreviewWidget.Args

    @Environment(\.dismiss) private var dismiss
    @State private var latest: ArtifactPreviewWidget.Args?
    @State private var unreadable = false

    var body: some View {
        if let latest {
            ArtifactDetailSheet(args: latest, isDarkMode: isDarkMode)
        } else if unreadable {
            ArtifactDetailSheet(args: drawn, isDarkMode: isDarkMode, notice: ArtifactPreviewView.unreadableLatestNotice)
        } else {
            NavigationStack {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { dismiss() }
                        }
                    }
            }
            .task {
                do {
                    latest = try await load()
                } catch is CancellationError {
                } catch {
                    unreadable = true
                }
            }
        }
    }
}

struct ArtifactDetailSheet: View {
    let args: ArtifactPreviewWidget.Args
    let isDarkMode: Bool
    /// Says why the sheet shows this version, when it is not the one asked
    /// for.
    var notice: String? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var showsSource = false
    @State private var isPreviewUnavailable = false

    private var canPreviewHTML: Bool {
        args.source.type == .html && !isPreviewUnavailable
    }

    var body: some View {
        NavigationStack {
            Group {
                if canPreviewHTML, !showsSource, let html = args.source.html {
                    htmlPreview(html)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            noticeText
                            descriptionText
                            Divider()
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
            .navigationTitle(args.title ?? "Artifact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if canPreviewHTML {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(showsSource ? "Preview" : "Source") { showsSource.toggle() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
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
    private var noticeText: some View {
        if let notice {
            Text(notice)
                .font(.caption)
                .foregroundColor(GenUIStyle.mutedText(isDarkMode))
        }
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
    private func htmlPreview(_ html: String) -> some View {
        VStack(spacing: 0) {
            if notice != nil {
                noticeText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                Divider()
            }
            if hasDescription {
                descriptionText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                Divider()
            }
            ArtifactHTMLView(html: html) {
                isPreviewUnavailable = true
            }
            if hasFooter {
                Divider()
                footerText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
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
        case .html:
            if isPreviewUnavailable {
                Text("Preview unavailable")
                    .font(.caption)
                    .foregroundColor(GenUIStyle.mutedText(isDarkMode))
            }
            if let html = args.source.html {
                Text(html)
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
        }
    }
}
