//
//  MessageQuoteView.swift
//  TinfoilChat
//
//  The text of a reply a message quotes, as the chat shows it. Mirrors the
//  webapp's quoted reply.

import SwiftUI
import TinfoilIcons

/// What a selection quotes, and how much of a quote shows before it is
/// opened.
enum MessageQuote {
    /// The text a selection quotes: the selection without the whitespace
    /// around it, when enough of it is left to quote.
    static func text(ofSelection selection: String) -> String? {
        let text = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count >= Constants.Quote.minSelectionLength ? text : nil
    }

    static func isLong(_ quote: String) -> Bool {
        quote.count > Constants.Quote.previewMaxLength
    }

    /// A long quote's start, cut at the preview's length; a short quote
    /// whole.
    static func preview(of quote: String) -> String {
        guard isLong(quote) else { return quote }
        let start = quote.prefix(Constants.Quote.previewMaxLength)
        let end = start.lastIndex { !$0.isWhitespace }.map(start.index(after:)) ?? start.startIndex
        return String(start[..<end]) + "…"
    }
}

/// The quote a message was sent with, above its bubble. A long quote shows
/// its start until the row opens it.
struct MessageQuoteView: View {
    let quote: String
    let isDarkMode: Bool
    @ObservedObject var expansion: WorkStepExpansion

    private var isExpanded: Bool {
        expansion.isExpanded(Constants.Quote.expansionRowId)
    }

    private var shownQuote: String {
        isExpanded ? quote : MessageQuote.preview(of: quote)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(tinfoil: Constants.Quote.icon)
                .font(.system(size: 12))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(shownQuote)
                    .font(.subheadline)
                    .italic()
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Quote: \(shownQuote)")

                if MessageQuote.isLong(quote) {
                    Button {
                        expansion.toggle(Constants.Quote.expansionRowId)
                    } label: {
                        Text(isExpanded ? Constants.Quote.showLessLabel : Constants.Quote.showMoreLabel)
                            .font(.caption.weight(.semibold))
                            // Lays out at its text's height; the hit area
                            // alone grows toward the 44pt minimum.
                            .contentShape(Rectangle().inset(by: -12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(isExpanded ? "Shows the start of the quote" : "Shows the full quote")
                }
            }
        }
        .foregroundColor(isDarkMode ? .white.opacity(0.65) : .black.opacity(0.65))
    }
}

/// The quote the next message is sent with, above the composer's text.
struct PendingQuoteView: View {
    let quote: String
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var isDarkMode: Bool { colorScheme == .dark }

    private var preview: String {
        MessageQuote.preview(of: quote)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(tinfoil: Constants.Quote.icon)
                .font(.system(size: 14))
                .padding(.top, 2)
                .accessibilityHidden(true)

            Text(preview)
                .font(.system(size: 14))
                .lineLimit(Constants.Quote.previewLineLimit)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Quote: \(preview)")

            Button(action: onRemove) {
                Image(tinfoil: .xmarkCircle)
                    .font(.system(size: 16))
                    // Lays out at the icon's size; the hit area alone grows
                    // toward the 44pt minimum.
                    .contentShape(Rectangle().inset(by: -12))
            }
            .accessibilityLabel("Remove quote")
        }
        .foregroundColor(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isDarkMode ? Color.white.opacity(0.1) : Color.black.opacity(0.05))
        )
    }
}
