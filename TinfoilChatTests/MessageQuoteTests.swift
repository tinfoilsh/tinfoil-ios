//
//  MessageQuoteTests.swift
//  TinfoilChatTests
//

import Foundation
import Testing
@testable import TinfoilChat

struct MessageQuoteTests {
    @Test func aQuoteWithinThePreviewLengthShowsWhole() {
        let quote = String(repeating: "a", count: Constants.Quote.previewMaxLength)

        #expect(!MessageQuote.isLong(quote))
        #expect(MessageQuote.preview(of: quote) == quote)
    }

    @Test func aLongQuoteShowsItsStartCutAtThePreviewLength() {
        let start = String(repeating: "a", count: Constants.Quote.previewMaxLength)
        let quote = start + "b"

        #expect(MessageQuote.isLong(quote))
        #expect(MessageQuote.preview(of: quote) == start + "…")
    }

    @Test func aPreviewCutAfterWhitespaceEndsOnItsLastWord() {
        let words = String(repeating: "a", count: Constants.Quote.previewMaxLength - 2)
        let quote = words + " \nand the rest"

        #expect(MessageQuote.preview(of: quote) == words + "…")
    }
}
