import SwiftUI
import Testing
import Textual
import UIKit
@testable import TinfoilChat

@MainActor
@Suite("Code Block Copy Tests")
struct CodeBlockCopyTests {
    /// Code several times longer than one segment may be, with what a copy
    /// has to keep as written: indentation, tabs, blank lines and a CRLF
    /// line ending.
    private static func longCode(named name: String) -> String {
        let functionCount = Constants.Rendering.maxMarkdownSegmentCharacters / 16
        return (0..<functionCount).map { index in
            "func \(name)\(index)() {\n    let indented = \(index)\r\n\treturn indented\n}"
        }.joined(separator: "\n\n")
    }

    private static func pieces(of reply: String) -> [ContentSegment] {
        LaTeXMarkdownView.parseContent(reply).filter { $0.codeBlockPiece != nil }
    }

    /// What the pieces of a split code block show between their fences,
    /// together.
    private static func shownCode(of pieces: [ContentSegment], fence: String) -> String {
        pieces.map { piece -> Substring in
            guard case .markdown(let markdown) = piece.kind,
                  markdown.hasPrefix(fence + "\n"), markdown.hasSuffix("\n```") else {
                Issue.record("Each piece must be the code between the block's own fences")
                return ""
            }
            return markdown.dropFirst(fence.count + 1).dropLast(3)
        }.joined()
    }

    /// Markers of numbered list items, whose content is indented three
    /// spaces and four.
    private static let listMarkers = ["1. ", "10. "]

    /// The text with each line indented as the content of a list item with
    /// this marker is.
    private static func indented(_ text: String, under marker: String) -> String {
        let indentation = String(repeating: " ", count: marker.count)
        var indented = indentation
        for character in text {
            indented.append(character)
            if character.isNewline { indented += indentation }
        }
        return indented
    }

    /// The code that each code block of the Markdown gives its style, which
    /// is what the header of a block that is not split copies.
    private static func renderedCode(of markdown: String) -> [String] {
        let recorder = CodeRecorder()
        _ = ImageRenderer(content: StructuredText(markdown: markdown)
            .textual.codeBlockStyle(RecordingCodeBlockStyle(recorder: recorder))).cgImage
        return recorder.codes
    }

    private static let narrowWidth: CGFloat = 320

    /// The size a code block takes in a narrow chat.
    private func fittingSize(
        of markdown: String,
        style: CopyableCodeBlockStyle = CopyableCodeBlockStyle(),
        textSize: DynamicTypeSize = .large
    ) -> CGSize {
        UIHostingController(rootView: StructuredText(markdown: markdown)
            .textual.codeBlockStyle(style)
            .environment(\.dynamicTypeSize, textSize))
            .sizeThatFits(in: CGSize(width: Self.narrowWidth, height: .greatestFiniteMagnitude))
    }

    @Test("A code block split across segments is copied whole from its first piece")
    func splitCodeBlockIsCopiedWholeFromItsFirstPiece() {
        let fence = "```swift title=\"Sloth.swift\""
        let code = Self.longCode(named: "nap")
        let pieces = Self.pieces(of: "Here it is:\n\n\(fence)\n\(code)\n```\n\nThat is all.")

        #expect(pieces.count > 2)
        #expect(pieces.first?.codeBlockPiece == .first(code: code))
        #expect(pieces.dropFirst().allSatisfy { $0.codeBlockPiece == .continuation })

        // What the pieces show between their fences is, together, the code
        // the first one copies.
        #expect(Self.shownCode(of: pieces, fence: fence) == code + "\n")
    }

    @Test(
        "A split code block in a list is shown and copied without the list's indentation",
        arguments: listMarkers
    )
    func splitCodeBlockInAListLeavesOutItsIndentation(marker: String) {
        let code = Self.longCode(named: "step")
        let opening = Self.indented("```swift", under: marker)
        let pieces = Self.pieces(of: "\(marker)Run it:\n\n\(opening)\n\(Self.indented(code, under: marker))\n\(Self.indented("```", under: marker))\n\nThat is all.")

        #expect(pieces.count > 2)
        #expect(pieces.first?.codeBlockPiece == .first(code: code))
        #expect(Self.shownCode(of: pieces, fence: "```swift") == code + "\n")
    }

    @Test("Each split code block of a reply copies its own code")
    func eachSplitCodeBlockCopiesItsOwnCode() {
        let first = Self.longCode(named: "wake")
        let second = Self.longCode(named: "sleep")
        let pieces = Self.pieces(of: "First:\n\n```swift\n\(first)\n```\n\nSecond:\n\n```swift\n\(second)\n```\n")

        let copied = pieces.compactMap { piece -> String? in
            guard case .first(let code) = piece.codeBlockPiece else { return nil }
            return code
        }
        #expect(copied == [first, second])
    }

    @Test(
        "A code block in a list of a long reply copies its code without the list's indentation",
        arguments: listMarkers
    )
    func codeBlockInAListOfALongReplyCopiesItsCode(marker: String) {
        let prose = String(repeating: "A paragraph of the reply.\n\n", count: Constants.Rendering.maxMarkdownSegmentCharacters / 20)
        let listed = "\(marker)Run it:\n\n\(Self.indented("```python\nprint(\"hi\")\n```", under: marker))\n\n"
        let segments = LaTeXMarkdownView.parseContent(prose + listed + prose)

        #expect(segments.count > 1)
        // The block fits a segment, so its header copies the code its own
        // segment gives the renderer.
        #expect(segments.allSatisfy { $0.codeBlockPiece == nil })
        let code = segments.flatMap { segment -> [String] in
            guard case .markdown(let markdown) = segment.kind else { return [] }
            return Self.renderedCode(of: markdown)
        }
        #expect(code == ["print(\"hi\")"])
    }

    @Test("A second copy keeps its mark when the first copy's time is up")
    func secondCopyKeepsItsMarkPastTheFirstCopysTime() {
        var feedback = CopyFeedback()
        let first = feedback.show()
        let second = feedback.show()

        feedback.expire(first)
        #expect(feedback.isShown)

        feedback.expire(second)
        #expect(!feedback.isShown)
    }

    @Test("Names a code block's language by the first word after its fence")
    func namesLanguageByFirstWordAfterFence() {
        #expect(CopyableCodeBlockStyle.languageName(from: "python title=\"main.py\"") == "python")
        #expect(CopyableCodeBlockStyle.languageName(from: "swift") == "swift")
        #expect(CopyableCodeBlockStyle.languageName(from: " ") == nil)
        #expect(CopyableCodeBlockStyle.languageName(from: nil) == nil)
    }

    @Test("Only the first piece of a split code block has the header")
    func onlyTheFirstPieceHasTheHeader() {
        let markdown = "```swift\nlet nap = true\n```"

        let whole = fittingSize(of: markdown)
        let first = fittingSize(of: markdown, style: CopyableCodeBlockStyle(piece: .first(code: "let nap = true")))
        let continuation = fittingSize(of: markdown, style: CopyableCodeBlockStyle(piece: .continuation))

        #expect(first.height == whole.height)
        #expect(continuation.height < whole.height)
    }

    @Test(
        "A long language name is cut short instead of widening the code block",
        arguments: [DynamicTypeSize.large, .accessibility5]
    )
    func longLanguageNameKeepsTheBlockWithinItsWidth(textSize: DynamicTypeSize) {
        let short = fittingSize(of: "```swift\nlet nap = true\n```", textSize: textSize)
        let long = fittingSize(
            of: "```\(String(repeating: "objective", count: 20))\nlet nap = true\n```",
            textSize: textSize
        )

        #expect(long.width <= Self.narrowWidth)
        #expect(long.height == short.height)
    }
}

@MainActor
private final class CodeRecorder {
    private(set) var codes: [String] = []

    func record(_ code: String) {
        codes.append(code)
    }
}

/// A code block style that records the code each block gives it. It draws
/// that code as plain text, so no syntax highlighting starts.
private struct RecordingCodeBlockStyle: StructuredText.CodeBlockStyle {
    let recorder: CodeRecorder

    func makeBody(configuration: Configuration) -> some View {
        let code = configuration.codeBlock.code
        let _ = recorder.record(code)
        Text(verbatim: code)
    }
}
