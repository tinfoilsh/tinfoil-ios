import SwiftUI
import Testing
import Textual
import UIKit
@testable import TinfoilChat

@MainActor
struct LaTeXRenderingTests {
    private static let chatWidth: CGFloat = 320
    private static let markdownParser = AttributedStringMarkdownParser.markdown(
        syntaxExtensions: [.colorSwatches, .swiftMathInline]
    )

    private func size(of markdown: String, textSize: DynamicTypeSize = .large, font: ChatFont = .system) -> CGSize {
        let reply = LaTeXMarkdownView(content: markdown, isDarkMode: false)
            .markdownStyleHost(isDarkMode: false, chatFont: font)
            .dynamicTypeSize(textSize)
        return UIHostingController(rootView: reply)
            .sizeThatFits(in: CGSize(width: Self.chatWidth, height: .greatestFiniteMagnitude))
    }

    private func parseMarkdown(_ segment: ContentSegment) throws -> AttributedString {
        guard case .markdown(let markdown) = segment.kind else {
            Issue.record("Expected a Markdown segment")
            return AttributedString()
        }
        return try Self.markdownParser.attributedString(for: markdown)
    }

    private func singleMarkdownSegment(_ source: String) throws -> AttributedString {
        let segments = LaTeXMarkdownView.parseContent(source)
        try #require(segments.count == 1)
        return try parseMarkdown(segments[0])
    }

    @Test func shortEquationsAndPunctuationShareTheLineWithTheirSentence() {
        let sentence = size(of: #"Any \(n\). Same for \(\hat p\)."#)
        let twoLines = size(of: "Any n.  \nSame for p.")
        #expect(sentence.height < twoLines.height)
        #expect(sentence.width > size(of: "Any . Same for .").width)
        #expect(sentence.width < size(of: #"Any (n). Same for (\hat p)."#).width)
    }

    @Test func anEquationDrawsInItsReservedSpaceAndFollowsTheTextSize() throws {
        let equation = #"\(E[\hat p] = p\)"#
        let view = LaTeXMarkdownView(content: equation, isDarkMode: false, textSelectionEnabled: false)
            .markdownStyleHost(isDarkMode: false, chatFont: .system)
            .fixedSize()
        let image = try #require(ImageRenderer(content: view).cgImage)
        let pixels = try #require(image.dataProvider?.data as Data?)
        #expect(pixels.contains { $0 != 0 })
        for font in [ChatFont.system, .serif] {
            #expect(size(of: equation, textSize: .xxxLarge, font: font).width > size(of: equation, font: font).width)
        }
    }

    @Test func parsesMultilineDollarDisplayMath() {
        let segments = LaTeXMarkdownView.parseContent("$$\nA = b h\n$$")
        #expect(segments.count == 1)
        guard case .displayMath(let latex) = segments.first?.kind else {
            Issue.record("Expected dollar-delimited display math")
            return
        }
        #expect(latex == "A = b h")
    }

    @Test func sampleVarianceKeepsItsEmphasisAcrossMath() throws {
        let source = #"**2. Sample variance with denominator \(n\) — biased.** Let \(S_n^2 = \frac{1}{n} \sum (X_i - \bar X)^2\) and $E[\hat p] = p$ ($10 to $50). Then"#
        let text = try singleMarkdownSegment(source)
        #expect(String(text.characters) == "2. Sample variance with denominator \u{FFFC} — biased. Let \u{FFFC} and \u{FFFC} ($10 to $50). Then")
        let bold = text.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(bold.map { String(text[$0.range].characters) }.joined() == "2. Sample variance with denominator \u{FFFC} — biased.")
        #expect(text.runs.compactMap { $0.textual.attachment?.description } == [
            #"\(n\)"#,
            #"\(S_n^2 = \frac{1}{n} \sum (X_i - \bar X)^2\)"#,
            "$E[\\hat p] = p$",
        ])
    }

    @Test func adjacentAndRepeatedEquationsKeepTheirPlacesInAList() throws {
        let item = #"- *Product \(x_i*x_j\)*: \(n\)\(n\)."#
        let items = [item, item]
        let text = try singleMarkdownSegment(items.joined(separator: "\n"))
        let occurrences = text.runs.flatMap { run -> [AnyAttachment] in
            guard let attachment = run.textual.attachment else { return [] }
            return Array(repeating: attachment, count: text[run.range].unicodeScalars.count)
        }
        #expect(occurrences.map(\.description) == items.flatMap { _ in [#"\(x_i*x_j\)"#, #"\(n\)"#, #"\(n\)"#] })
        #expect(occurrences.allSatisfy { $0.reservesPlaceholderWidth })
        let products = text.runs.filter { $0.textual.attachment?.description == #"\(x_i*x_j\)"# }
        #expect(products.allSatisfy { $0.inlinePresentationIntent?.contains(.emphasized) == true })
        #expect(Set(products.compactMap { $0.presentationIntent }).count == items.count)
        #expect(size(of: #"\(n\)\(n\)"#).width > size(of: #"\(n\)"#).width)
    }

    @Test func parsesScreenshotEquationsBeforeMarkdownUnescapesThem() throws {
        let segments = LaTeXMarkdownView.parseContent(#"Then \[ A = s^2 \sin\theta. \] At \(\theta = 90^\circ\) we have a square."#)
        try #require(segments.count == 3)
        guard case .displayMath(let latex) = segments[1].kind else {
            Issue.record("Expected display math after the opening prose")
            return
        }
        #expect(latex == #"A = s^2 \sin\theta."#)
        let tail = try parseMarkdown(segments[2])
        #expect(String(tail.characters) == "At \u{FFFC} we have a square.")
        #expect(tail.runs.compactMap { $0.textual.attachment?.description } == [#"\(\theta = 90^\circ\)"#])
    }

    @Test func leavesCodeExamplesUnchanged() {
        let source = "`\\[x\\]` and `\\(n\\)`\n\n```latex\n\\[y\\] and \\(p\\)\n```"
        let segments = LaTeXMarkdownView.parseContent(source)
        #expect(segments.count == 1)
        guard case .markdown(let markdown) = segments.first?.kind else {
            Issue.record("Code must remain Markdown")
            return
        }
        #expect(markdown == source)
    }

    @Test func distinguishesLinkLabelsFromURLsAndLeavesEscapedDelimitersAlone() throws {
        let source = #"See [\(n\)](https://example.com/proof\(1\)), `\(x\)` and \\(literal\\). Then \(y\)."#
        let text = try singleMarkdownSegment(source)
        #expect(String(text.characters) == "See \u{FFFC}, \\(x\\) and \\(literal\\). Then \u{FFFC}.")
        #expect(text.runs.compactMap { $0.textual.attachment?.description } == [#"\(n\)"#, #"\(y\)"#])
        #expect(text.runs.first { $0.textual.attachment != nil }?.link?.absoluteString == "https://example.com/proof(1)")
    }

    @Test func unreadableMathStaysVisibleAndDoesNotConsumeTheNextFormula() throws {
        let source = #"**Keep \(\unknowncommand{a*b}\) here.** An open \( then \(x\)."#
        let text = try singleMarkdownSegment(source)
        #expect(String(text.characters) == "Keep \\(\\unknowncommand{a*b}\\) here. An open ( then \u{FFFC}.")
        #expect(text.runs.compactMap { $0.textual.attachment?.description } == [#"\(x\)"#])
    }

    @Test func preservesExistingTextAndSwatchesAlongsideEquations() throws {
        let source = "\u{F0000} #3366CC and \\(x\\)."
        let text = try singleMarkdownSegment(source)
        #expect(String(text.characters) == "\u{F0000} \u{FFFC}#3366CC and \u{FFFC}.")
        #expect(text.runs.compactMap { $0.textual.attachment?.description } == ["", #"\(x\)"#])
    }

    @Test func aSplitReplyKeepsEachFormulaWithItsOwnParagraph() throws {
        let padding = String(repeating: "a", count: Constants.Rendering.maxMarkdownSegmentCharacters)
        let source = "First \\(x\\).\n\n\(padding)\n\nLast \\(y\\)."
        let segments = LaTeXMarkdownView.parseContent(source)
        try #require(segments.count == 3)
        let equations = try segments.map { try parseMarkdown($0).runs.compactMap { $0.textual.attachment?.description } }
        #expect(equations == [[#"\(x\)"#], [], [#"\(y\)"#]])
    }
}
