import SwiftUI
import TinfoilIcons

/// Expanded details for one Bunker step inside a work box.
struct BunkerStepDetailsView: View {
    let step: BunkerStepState
    let isDarkMode: Bool
    var savedFileAttachments: [String: Attachment] = [:]
    var downloadingAttachmentId: String? = nil
    var onDownloadAttachment: ((Attachment) -> Void)? = nil
    var onPreviewAttachment: ((Attachment) -> Void)? = nil
    var onPromoteAttachment: (@MainActor (Attachment) -> ProjectFileSave?)? = nil

    @State private var promoteError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Constants.Bunker.sectionSpacing) {
            if step.tool == .remoteBash, let script = step.script, !script.isEmpty {
                codeBox(title: nil, text: script)
            }
            if let output = step.output {
                commandOutputView(output)
            }
            if let saved = step.saved {
                savedFileRow(saved)
            }
            if let viewed = step.viewed {
                outcomeRow(
                    icon: .document,
                    title: "Inspected \(viewed.fileName)",
                    subtitle: viewedSubtitle(viewed)
                )
            }
            if let published = step.published {
                outcomeRow(
                    icon: .applicationWindow,
                    title: "Published \(published.title)",
                    subtitle: publishedSubtitle(published)
                )
            }
            if step.status == .failed {
                HStack(alignment: .top, spacing: Constants.Bunker.outcomeSpacing) {
                    Image(tinfoil: .warning)
                        .font(.caption)
                        .foregroundColor(.red.opacity(0.8))
                        .accessibilityHidden(true)
                    Text(step.failureMessage)
                        .font(.caption)
                        .foregroundColor(.red.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if step.status == .stopped {
                Text("Stopped")
                    .font(.caption)
                    .foregroundColor(mutedColor)
            }
        }
    }

    @ViewBuilder
    private func commandOutputView(_ output: BunkerStepState.CommandOutput) -> some View {
        let stdout = output.stdout.trimmingCharacters(in: .newlines)
        let stderr = output.stderr.trimmingCharacters(in: .newlines)
        let notes = outputNotes(output)
        if !stdout.isEmpty || !stderr.isEmpty || !notes.isEmpty {
            VStack(alignment: .leading, spacing: Constants.Bunker.outcomeTextSpacing) {
                if !stdout.isEmpty {
                    codeBox(title: nil, text: stdout)
                }
                if !stderr.isEmpty {
                    codeBox(title: "stderr", text: stderr)
                }
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundColor(mutedColor)
                }
            }
        }
    }

    private func codeBox(title: String?, text: String) -> some View {
        VStack(alignment: .leading, spacing: Constants.Bunker.outcomeTextSpacing) {
            if let title {
                Text(title.uppercased())
                    .font(.caption2.weight(.medium))
                    .foregroundColor(mutedColor)
            }
            let content = Text(verbatim: text)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(primaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
            .frame(maxHeight: Constants.Bunker.outputMaxHeight)
            .padding(Constants.Bunker.outputPadding)
            .background(surfaceColor)
            .clipShape(RoundedRectangle(cornerRadius: Constants.Bunker.outputCornerRadius))
        }
    }

    @ViewBuilder
    private func savedFileRow(_ saved: BunkerStepState.SavedFile) -> some View {
        let attachment = savedFileAttachments[saved.attachmentId]
        let canDownload = attachment?.hasOriginalFile == true && onDownloadAttachment != nil
        let isDownloading = downloadingAttachmentId == saved.attachmentId
        HStack(spacing: Constants.Bunker.outcomeSpacing) {
            if let attachment, attachment.opensInApp, let onPreviewAttachment {
                Button {
                    onPreviewAttachment(attachment)
                } label: {
                    savedFileLabel(saved)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(downloadingAttachmentId != nil)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Opens preview")
            } else {
                savedFileLabel(saved)
            }
            if let attachment, let save = onPromoteAttachment?(attachment) {
                Button {
                    promote(save)
                } label: {
                    if save.isSaving {
                        ProgressView()
                            .scaleEffect(0.7)
                    } else {
                        Image(tinfoil: save.isSaved ? .checkmark : .documentPlus)
                            .font(.subheadline)
                            .foregroundColor(primaryColor)
                    }
                }
                .buttonStyle(.plain)
                .disabled(save.isSaving || save.isSaved)
                .accessibilityLabel(save.isSaved ? "Added \(saved.fileName) to project files" : "Add \(saved.fileName) to project files")
            }
            if canDownload, let attachment, let onDownloadAttachment {
                Button {
                    onDownloadAttachment(attachment)
                } label: {
                    if isDownloading {
                        ProgressView()
                            .scaleEffect(0.7)
                    } else {
                        Image(tinfoil: .download)
                            .font(.subheadline)
                            .foregroundColor(primaryColor)
                    }
                }
                .buttonStyle(.plain)
                .disabled(downloadingAttachmentId != nil)
                .accessibilityLabel("Download \(saved.fileName)")
            }
        }
        .padding(.horizontal, Constants.Bunker.outcomeHorizontalPadding)
        .padding(.vertical, Constants.Bunker.outcomeVerticalPadding)
        .background(surfaceColor)
        .clipShape(RoundedRectangle(cornerRadius: Constants.Bunker.outputCornerRadius))
        .alert("Couldn't Add to Project Files", isPresented: Binding(
            get: { promoteError != nil },
            set: { if !$0 { promoteError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(promoteError ?? "An error occurred")
        }
    }

    private func savedFileLabel(_ saved: BunkerStepState.SavedFile) -> some View {
        HStack(spacing: Constants.Bunker.outcomeSpacing) {
            Image(tinfoil: .document)
                .font(.subheadline)
                .foregroundColor(mutedColor)
                .frame(width: Constants.Bunker.outcomeIconSize, height: Constants.Bunker.outcomeIconSize)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Constants.Bunker.outcomeTextSpacing) {
                Text("Saved \(saved.fileName)")
                    .font(.caption.weight(.medium))
                    .foregroundColor(primaryColor)
                    .lineLimit(2)
                if let subtitle = saved.size.map(BunkerStepState.formattedSize), !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(mutedColor)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func promote(_ save: ProjectFileSave) {
        Task {
            do {
                try await save()
            } catch is CancellationError {
            } catch {
                promoteError = error.localizedDescription
            }
        }
    }

    private func outcomeRow(icon: TinfoilIcon, title: String, subtitle: String?) -> some View {
        HStack(spacing: Constants.Bunker.outcomeSpacing) {
            Image(tinfoil: icon)
                .font(.subheadline)
                .foregroundColor(mutedColor)
                .frame(width: Constants.Bunker.outcomeIconSize, height: Constants.Bunker.outcomeIconSize)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Constants.Bunker.outcomeTextSpacing) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundColor(primaryColor)
                    .lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(mutedColor)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Constants.Bunker.outcomeHorizontalPadding)
        .padding(.vertical, Constants.Bunker.outcomeVerticalPadding)
        .background(surfaceColor)
        .clipShape(RoundedRectangle(cornerRadius: Constants.Bunker.outputCornerRadius))
    }

    private func outputNotes(_ output: BunkerStepState.CommandOutput) -> [String] {
        var notes: [String] = []
        if output.exitCode != 0 {
            notes.append("Exit \(output.exitCode)")
        }
        if output.truncated {
            notes.append("Output truncated")
        }
        return notes
    }

    private func viewedSubtitle(_ viewed: BunkerStepState.ViewedImage) -> String? {
        var parts: [String] = []
        if let width = viewed.width, let height = viewed.height {
            parts.append("\(width)×\(height)")
        } else if let tiles = viewed.tiles, tiles > 1 {
            parts.append("\(tiles) tiles")
        }
        if let size = viewed.size {
            parts.append(BunkerStepState.formattedSize(size))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func publishedSubtitle(_ published: BunkerStepState.PublishedArtifact) -> String {
        var parts = [published.kind]
        if let size = published.size {
            parts.append(BunkerStepState.formattedSize(size))
        }
        return parts.joined(separator: " · ")
    }

    private var primaryColor: Color {
        isDarkMode ? .white.opacity(0.85) : .black.opacity(0.8)
    }

    private var mutedColor: Color {
        isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5)
    }

    private var surfaceColor: Color {
        isDarkMode ? .white.opacity(0.05) : .black.opacity(0.04)
    }
}
