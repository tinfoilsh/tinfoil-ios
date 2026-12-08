//
//  CopyableCodeBlockStyle.swift
//  TinfoilChat
//
//  Copyright © 2026 Tinfoil. All rights reserved.

import SwiftUI
import Textual
import TinfoilIcons
import UIKit

/// A piece of a code block that was too long to lay out as one segment.
enum CodeBlockPiece: Sendable, Equatable {
    /// The first piece, whose header copies the whole block's code.
    case first(code: String)
    /// A later piece, which the first piece's header covers.
    case continuation
}

/// The code blocks of message Markdown: the code as Textual's GitHub style
/// shows it, under a header that names its language and copies it.
struct CopyableCodeBlockStyle: StructuredText.CodeBlockStyle {
    /// The block's place in a code block that was split, of which only the
    /// first piece has the header.
    var piece: CodeBlockPiece? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.codeBlockPreview) private var preview

    func makeBody(configuration: Configuration) -> some View {
        let layout = Constants.UI.CodeBlock.self
        VStack(alignment: .leading, spacing: 0) {
            if piece != .continuation {
                CodeBlockHeader(language: Self.languageName(from: configuration.languageHint), preview: preview) {
                    if case .first(let code) = piece { code } else { configuration.codeBlock.code }
                }
            }
            if let preview, preview.showsPreview {
                SVGPreviewImage(block: preview.block)
                    .padding(layout.padding)
            } else {
                Overflow {
                    configuration.label
                        .textual.lineSpacing(.fontScaled(layout.lineSpacingScale))
                        .textual.fontScale(layout.fontScale)
                        .fixedSize(horizontal: false, vertical: true)
                        .monospaced()
                        .padding(layout.padding)
                }
            }
        }
        .background(Color.codeBlockBackground(for: colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: layout.cornerRadius))
        .textual.blockSpacing(.init(top: 0, bottom: layout.bottomSpacing))
        // In the system's monospaced font whatever font the reply is set in.
        .font(nil)
    }

    /// The language a fence names, which is the first word after it.
    nonisolated static func languageName(from languageHint: String?) -> String? {
        languageHint?.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }
}

/// The mark a copy button shows once it has copied. Each copy shows it for
/// the full feedback time, so only the latest copy's time clears it.
struct CopyFeedback {
    private(set) var isShown = false
    private var latestCopy = 0

    /// Shows the mark for a new copy. Returns the copy's number, to pass to
    /// `expire(_:)` when its time is up.
    mutating func show() -> Int {
        latestCopy += 1
        isShown = true
        return latestCopy
    }

    /// Clears the mark at the end of a copy's time, unless a later copy has
    /// shown it again since.
    mutating func expire(_ copy: Int) {
        guard copy == latestCopy else { return }
        isShown = false
    }
}

/// The row above a code block's code: the language its fence names, and a
/// button that copies the code and shows for a moment that it did. A block
/// that can show its code as a picture has a button that switches to it.
private struct CodeBlockHeader: View {
    let language: String?
    let preview: CodeBlockPreview?
    /// Reads the code when the button copies it, so a block that is still
    /// streaming copies what has arrived.
    let code: () -> String

    @Environment(\.colorScheme) private var colorScheme
    @State private var feedback = CopyFeedback()

    var body: some View {
        let layout = Constants.UI.CodeBlock.self
        let foreground = colorScheme == .dark ? Color.white : Color.black
        HStack(spacing: layout.headerSpacing) {
            Text(language ?? "")
                .monospaced()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let preview {
                let previewLayout = Constants.UI.SVGPreview.self
                Button(action: preview.toggle) {
                    Image(tinfoil: preview.showsPreview ? previewLayout.showCodeIcon : previewLayout.showPreviewIcon)
                        .padding(layout.copyIconPadding)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preview.showsPreview ? previewLayout.showCodeLabel : previewLayout.showPreviewLabel)
                .accessibleHitTarget()
                .textual.interactiveRegion()
            }
            Button(action: copy) {
                Image(tinfoil: feedback.isShown ? layout.copiedIcon : layout.copyIcon)
                    .padding(layout.copyIconPadding)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(feedback.isShown ? layout.copiedLabel : layout.copyLabel)
            .accessibleHitTarget()
            // Text selection covers the reply's text and would take the tap.
            .textual.interactiveRegion()
        }
        .textual.fontScale(layout.fontScale)
        .foregroundStyle(foreground.opacity(layout.headerForegroundOpacity))
        .padding(.leading, layout.padding)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(foreground.opacity(layout.headerDividerOpacity))
                .frame(height: layout.headerDividerThickness)
        }
    }

    private func copy() {
        UIPasteboard.general.string = code()
        HapticFeedback.trigger(.copied)
        AccessibilityAnnouncer.announce(Constants.UI.CodeBlock.copiedLabel)
        let shown = feedback.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.Share.copyFeedbackDurationSeconds) {
            feedback.expire(shown)
        }
    }
}

extension View {
    /// Draws the code block of a piece of a split code block for its place
    /// in the block.
    @ViewBuilder
    func codeBlockPiece(_ piece: CodeBlockPiece?) -> some View {
        if let piece {
            textual.codeBlockStyle(CopyableCodeBlockStyle(piece: piece))
        } else {
            self
        }
    }
}
