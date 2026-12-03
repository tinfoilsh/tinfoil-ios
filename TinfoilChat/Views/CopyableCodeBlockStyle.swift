//
//  CopyableCodeBlockStyle.swift
//  TinfoilChat
//
//  Copyright © 2026 Tinfoil. All rights reserved.

import SwiftUI
import Textual
import TinfoilIcons
import UIKit

/// The code blocks of message Markdown: the code as Textual's GitHub style
/// shows it, under a header that names its language and copies it.
struct CopyableCodeBlockStyle: StructuredText.CodeBlockStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let layout = Constants.UI.CodeBlock.self
        VStack(alignment: .leading, spacing: 0) {
            CodeBlockHeader(language: Self.languageName(from: configuration.languageHint)) {
                configuration.codeBlock.code
            }
            Overflow {
                configuration.label
                    .textual.lineSpacing(.fontScaled(layout.lineSpacingScale))
                    .textual.fontScale(layout.fontScale)
                    .fixedSize(horizontal: false, vertical: true)
                    .monospaced()
                    .padding(layout.padding)
            }
        }
        .background(Color.codeBlockBackground(for: colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: layout.cornerRadius))
        .textual.blockSpacing(.init(top: 0, bottom: layout.bottomSpacing))
        // In the system's monospaced font whatever font the reply is set in.
        .font(nil)
    }

    /// The language a fence names, which is the first word after it.
    static func languageName(from languageHint: String?) -> String? {
        languageHint?.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }
}

/// The row above a code block's code: the language its fence names, and a
/// button that copies the code and shows for a moment that it did.
private struct CodeBlockHeader: View {
    let language: String?
    /// Reads the code when the button copies it, so a block that is still
    /// streaming copies what has arrived.
    let code: () -> String

    @Environment(\.colorScheme) private var colorScheme
    @State private var isCopied = false

    var body: some View {
        let layout = Constants.UI.CodeBlock.self
        let foreground = colorScheme == .dark ? Color.white : Color.black
        HStack(spacing: layout.headerSpacing) {
            Text(language ?? "")
                .monospaced()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: copy) {
                Image(tinfoil: isCopied ? layout.copiedIcon : layout.copyIcon)
                    .padding(layout.copyIconPadding)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCopied ? layout.copiedLabel : layout.copyLabel)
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
        AccessibilityAnnouncer.announce(Constants.UI.CodeBlock.copiedLabel)
        isCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.Share.copyFeedbackDurationSeconds) {
            isCopied = false
        }
    }
}
