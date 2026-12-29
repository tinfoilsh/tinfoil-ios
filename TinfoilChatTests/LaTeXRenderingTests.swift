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

    private func size(
        of markdown: String, textSize: DynamicTypeSize = .large, font: ChatFont = .system,
        streaming: Bool = false, citationUrls: Set<String>? = nil
    ) -> CGSize {
        let reply = LaTeXMarkdownView(
            content: markdown, isDarkMode: false, isStreaming: streaming,
            textSelectionEnabled: !streaming, citationUrls: citationUrls
        )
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

    /// SwiftMath draws display equations in a UIKit view, which SwiftUI's ImageRenderer omits.
    private func snapshot(_ markdown: String, streaming: Bool) throws -> CGImage {
        let reply = LaTeXMarkdownView(content: markdown, isDarkMode: false, isStreaming: streaming, textSelectionEnabled: false)
            .markdownStyleHost(isDarkMode: false, chatFont: .system)
            .dynamicTypeSize(.large)
            .frame(width: Self.chatWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(.white)
        let host = UIHostingController(rootView: reply)
        host.safeAreaRegions = []
        let fitted = host.sizeThatFits(in: CGSize(width: Self.chatWidth, height: .greatestFiniteMagnitude))
        let size = CGSize(width: Self.chatWidth, height: fitted.height.rounded(.down))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        return try #require(image.cgImage)
    }

    @Test(arguments: [true, false])
    func dividersAndEquationsLeaveBalancedGapsBetweenParagraphs(streaming: Bool) throws {
        let markdown = "## MMM\n\nMMM\n\n\\[x^2 + c\\]\n\nMMM\n\n---\n\nMMM\n\nMMM"
        let image = try snapshot(markdown, streaming: streaming)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var gaps: [Int] = []
        var lastInkRow: Int?
        let whiteThreshold: UInt8 = 250
        for row in 0..<image.height {
            let start = row * image.width
            guard pixels[start..<(start + image.width)].contains(where: { $0 < whiteThreshold }) else { continue }
            if let lastInkRow, row > lastInkRow + 1 { gaps.append(row - lastInkRow - 1) }
            lastInkRow = row
        }
        try #require(gaps.count == 7, "Visible gaps: \(gaps)")
        // Heading rule, equation, thematic break, then two plain paragraphs.
        let minimumClearance = 10
        let fontBearingTolerance = 5
        for index in [0, 2, 4] {
            #expect(min(gaps[index], gaps[index + 1]) >= minimumClearance)
            #expect(abs(gaps[index] - gaps[index + 1]) <= fontBearingTolerance)
        }
        #expect(abs(gaps[3] - gaps[6]) <= fontBearingTolerance)
    }

    @Test func shortEquationsAndPunctuationShareTheLineWithTheirSentence() {
        let sentence = size(of: #"Any \(n\). Same for \(\hat p\)."#)
        let twoLines = size(of: "Any n.  \nSame for p.")
        #expect(sentence.height < twoLines.height)
        #expect(sentence.width > size(of: "Any . Same for .").width)
        #expect(sentence.width < size(of: #"Any (n). Same for (\hat p)."#).width)
    }

    @Test func aCompletedInlineEquationAlreadyFitsItsFinalLineWhileStreaming() {
        let sentence = #"Start at \(z_0 = 0\) and continue."#
        let streamed = size(of: sentence, streaming: true)
        #expect(streamed == size(of: sentence))
        #expect(streamed.width < size(of: "Start at (z_0 = 0) and continue.").width)
    }

    @Test func nestedDisplayFractionsHaveRoomToDrawDuringAndAfterStreaming() {
        let equation = #"\[\mu = n + 1 - \frac{\log\!\left(\dfrac{\log |z_n|}{\log 2}\right)}{\log 2}\]"#
        let singleLine = size(of: #"\[z_{n+1} = z_n^2 + c\]"#)
        let finished = size(of: equation)
        #expect(finished.height > singleLine.height)
        #expect(size(of: equation, streaming: true) == finished)
    }

    @Test func eachDisplayEquationAppearsWhenItsOwnDelimiterCloses() throws {
        func streamed(_ text: String) -> [ContentSegment] {
            LaTeXMarkdownView.parseContent(text, isStreaming: true)
        }
        let start = "The iteration:\n\n\\[\nz_{n+1} = z_n^2 + c\n\\"
        let complete = start + "]"
        let more = complete + "\n\nStart here:\n\n$$z_0 = 0$"
        let first = streamed(start)
        try #require(first.count == 1)
        guard case .markdown(let writing) = first[0].kind else {
            Issue.record("An incomplete equation should still be text")
            return
        }
        #expect(writing == start)
        let partial = streamed(more)
        try #require(partial.count == 3)
        #expect(partial[0].id == first[0].id)
        #expect(partial[1].id == streamed(complete).last?.id)
        let both = streamed(more + "$\n\nNext")
        #expect(both.prefix(partial.count).map(\.id) == partial.map(\.id))
        let equations = both.compactMap { segment -> String? in
            if case .displayMath(let latex) = segment.kind { return latex }
            return nil
        }
        #expect(equations == ["z_{n+1} = z_n^2 + c", "z_0 = 0"])
    }

    @Test(arguments: [true, false])
    func unmatchedAndEscapedOpenersCannotConsumeTheNextEquation(streaming: Bool) {
        let source = #"A literal \\[x\\], `\[`, then \[unfinished and \[z_0 = 0\]."#
        let segments = LaTeXMarkdownView.parseContent(source, isStreaming: streaming)
        let equations = segments.compactMap { segment -> String? in
            if case .displayMath(let latex) = segment.kind { return latex }
            return nil
        }
        #expect(equations == ["z_0 = 0"])
    }

    @Test(arguments: ["```", "~~~"])
    func aStreamedCodeBlockProtectsEquationsEvenBeforeItsFenceCloses(fence: String) throws {
        let start = "Try `\\[n\\]`:\n\n\(fence)latex\n\\[x\\]\n\n$$z$$\n"
        let initial = LaTeXMarkdownView.parseContent(start, isStreaming: true)
        try #require(initial.count == 1)
        guard case .markdown(let markdown) = initial[0].kind else {
            Issue.record("An open code block should stay in Markdown")
            return
        }
        #expect(markdown == start)
        let closed = start + fence + "\n\n\\[y\\]"
        for streaming in [true, false] {
            let segments = LaTeXMarkdownView.parseContent(closed, isStreaming: streaming)
            try #require(segments.count == 2)
            guard case .displayMath(let equation) = segments[1].kind else {
                Issue.record("Only the equation outside the code example should render")
                return
            }
            #expect(equation == "y")
        }
    }

    @Test func aGrowingReplyKeepsItsFinishedBlocksAndDoesNotBreakUpCodeOrLists() throws {
        let longLine = String(repeating: "a", count: Constants.Rendering.streamingBlockUTF16Length)
        let code = "```swift\n\(longLine)\n\nlet answer = 42\n```"
        let list = "1. \(longLine)\n\n2. Second item\n\n   More about the second item."
        let prefix = "A sample 🧮\n\n\(code)\n\nNext:\n\n\(list)\n\n"
        let initial = LaTeXMarkdownView.parseContent(prefix + "Here", isStreaming: true)
        let updated = LaTeXMarkdownView.parseContent(prefix + "Here is \\(n\\).", isStreaming: true)
        try #require(initial.count > 1)
        #expect(initial.map(\.id) == updated.map(\.id))
        let blocks = updated.compactMap { segment -> String? in
            if case .markdown(let text) = segment.kind { return text }
            return nil
        }
        #expect(blocks.joined() == prefix + "Here is \\(n\\).")
        #expect(blocks.dropLast().contains(where: { $0.contains(code) }))
        #expect(blocks.dropLast().contains(where: { $0.contains(list) }))
        #expect(blocks.last == "Here is \\(n\\).")
    }

    @Test func aReferenceInAnEarlierParagraphResolvesWhenItsDefinitionArrives() throws {
        let padding = String(repeating: "a", count: Constants.Rendering.streamingBlockUTF16Length)
        let start = "See [more][source]. \(padding)\n\nNext paragraph."
        let url = "https://example.test/guide"
        func link(_ source: String) throws -> URL? {
            let first = try #require(LaTeXMarkdownView.parseContent(source, isStreaming: true).first)
            return try parseMarkdown(first).runs.compactMap(\.link).first
        }
        #expect(try link(start) == nil)
        #expect(try link(start + "\n\n[source]: \(url)")?.absoluteString == url)
    }

    @Test func completingACitationKeepsLaterBlocksAtTheirSourceOffsets() throws {
        let paragraph = String(repeating: "a", count: Constants.Rendering.streamingBlockUTF16Length)
        let opening = paragraph + " [1](#cite-1~https://example.test~Title"
        let tail = "\n\nNext paragraph.\n\n\\[z_0 = 0\\]\n\nMore"
        // The closing parenthesis takes the place of a space in a new snapshot.
        let before = LaTeXMarkdownView.segments(of: opening + " " + tail, isStreaming: true)
        let after = LaTeXMarkdownView.segments(of: opening + ")" + tail + " text", isStreaming: true)
        try #require(before.count == 4)
        #expect(before.map(\.id) == after.map(\.id))
        guard case .markdown(let text) = after.first?.kind else {
            Issue.record("Expected the paragraph before the equation")
            return
        }
        #expect(text == paragraph + "\n\n")
    }

    @Test func anUnmatchedBacktickOnlyProtectsAnEquationWhileTheCodeSpanCanStillClose() throws {
        let source = #"A backtick ` then \[z_0 = 0\]"#
        let growing = LaTeXMarkdownView.parseContent(source, isStreaming: true)
        try #require(growing.count == 1)
        let finished = LaTeXMarkdownView.parseContent(source)
        guard case .displayMath(let equation) = finished.last?.kind else {
            Issue.record("A literal backtick must not suppress the following equation")
            return
        }
        #expect(equation == "z_0 = 0")
        #expect(LaTeXMarkdownView.parseContent(source + "`").count == 1)
    }

    @Test func aStreamCanCiteAnEarlierSearchBeforeTheFinalAnnotationsArrive() throws {
        let recording = try #require(try HarnessProtocolFixtures.recordedRuns().first { $0.name == "research.json" })
        var state = ChatState()
        for frame in recording.frames {
            state = try ChatReducer.reduce(state, frame)
            if case .textMessageChunk = frame.event { break }
        }
        try #require(state.status == .streaming)
        let message = ChatViewMapping.message(try #require(state.messages.last), streaming: true)
        try #require(message.annotations == nil)
        let url = "https://lights.test/maine"
        try #require(message.content.contains(url))
        let link = "[1](\(url))"
        let chip = size(of: link, streaming: true, citationUrls: message.citationUrls)
        #expect(chip.width > size(of: link, streaming: true).width)
        #expect(chip == size(of: link, citationUrls: [url]))
        let ordinary = "[1](https://other.test)"
        #expect(size(of: ordinary, streaming: true, citationUrls: message.citationUrls) == size(of: ordinary))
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
