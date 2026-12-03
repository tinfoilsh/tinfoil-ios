//
//  MessageQuoteView.swift
//  TinfoilChat
//
//  The text of a reply a message quotes, as the chat shows it. Mirrors the
//  webapp's quoted reply.

import SwiftUI
import TinfoilIcons

/// How much of a quote shows before it is opened.
enum MessageQuote {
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
