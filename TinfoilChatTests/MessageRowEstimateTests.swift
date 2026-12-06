//
//  MessageRowEstimateTests.swift
//  TinfoilChatTests
//

import Foundation
import Testing
@testable import TinfoilChat

@Suite("Message row estimates")
@MainActor
struct MessageRowEstimateTests {
    /// An iPhone's width, at which the preview of a long quote wraps to six
    /// lines.
    private let width: CGFloat = 402
    private let quoteLine = Constants.HeightEstimation.quoteLineHeight

    /// The estimate of a three-line message's row, with the text it quotes.
    private func estimate(quoting quote: String?) -> CGFloat {
        var message = Message(id: "u", role: .user, content: "one\ntwo\nthree")
        message.quote = quote
        return MessageTableView.Coordinator.rowHeightEstimate(for: message, width: width, textScale: ChatFont.system.bodyTextScale(at: .system))
    }

    @Test func aMessageThatQuotesNothingIsEstimatedFromItsTextAlone() {
        let textAlone = 3 * Constants.HeightEstimation.lineHeight + Constants.HeightEstimation.verticalChrome

        #expect(estimate(quoting: nil) == textAlone)
        #expect(estimate(quoting: "") == textAlone)
    }

    @Test func aQuoteAddsTheLinesItShowsBeforeItIsOpened() {
        let unquoted = estimate(quoting: nil)
        let short = estimate(quoting: "Paris is the capital.")
        let long = estimate(quoting: String(repeating: "a", count: 2 * Constants.Quote.previewMaxLength))

        // A quote that fits on a line adds that line and the space under it.
        #expect(short == unquoted + quoteLine + Constants.HeightEstimation.quoteVerticalChrome)
        // Line breaks make lines of their own.
        #expect(estimate(quoting: "one\ntwo\nthree") == short + 2 * quoteLine)
        // A line of a quote holds 44 characters at this width, so the 241 of
        // a long quote's preview, its ellipsis counted, wrap to six lines,
        // and the control that opens the quote takes a seventh.
        let previewLines: CGFloat = 6
        let openingLines: CGFloat = 1
        #expect(long == unquoted + (previewLines + openingLines) * quoteLine + Constants.HeightEstimation.quoteVerticalChrome)
        // What a quote holds past its preview adds nothing until it is opened.
        #expect(estimate(quoting: String(repeating: "a", count: 10 * Constants.Quote.previewMaxLength)) == long)
    }
}
