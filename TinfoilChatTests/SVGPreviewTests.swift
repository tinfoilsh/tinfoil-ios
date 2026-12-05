import SwiftUI
import Testing
import Textual
import UIKit
@testable import TinfoilChat

@MainActor
@Suite("SVG Preview Tests")
struct SVGPreviewTests {
    private nonisolated static func svg(width: Int, height: Int, fill: String = "#ff0000") -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" viewBox=\"0 0 \(width) \(height)\"><rect width=\"\(width)\" height=\"\(height)\" fill=\"\(fill)\"/></svg>"
    }

    /// SVG code several times longer than one segment may be.
    private static let longSVG: String = {
        let circleCount = 3 * Constants.Rendering.maxMarkdownSegmentCharacters / 40
        let circles = (0..<circleCount).map { index in
            "<circle cx=\"\(index % 100)\" cy=\"\(index % 50)\" r=\"3\" fill=\"#00f\"/>"
        }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 100 50\">\n\(circles.joined(separator: "\n"))\n</svg>"
    }()

    private static func svgCodeBlocks(in reply: String) -> [SVGCodeBlock] {
        LaTeXMarkdownView.parseContent(reply).compactMap { segment in
            guard case .svgCodeBlock(let block) = segment.kind else { return nil }
            return block
        }
    }

    @Test("A reply's SVG code block shows as a picture between the reply's text")
    func svgCodeBlockBecomesAPicture() throws {
        let code = Self.svg(width: 120, height: 60)
        let segments = LaTeXMarkdownView.parseContent("Here it is:\n\n```svg\n\(code)\n```\n\nThat is all.")

        try #require(segments.count == 3)
        guard case .markdown(let before) = segments[0].kind,
              case .svgCodeBlock(let block) = segments[1].kind,
              case .markdown(let after) = segments[2].kind else {
            Issue.record("The picture must sit between the text before and after it")
            return
        }
        #expect(before.contains("Here it is:"))
        #expect(after.contains("That is all."))
        #expect(block.size == CGSize(width: 120, height: 60))
        // Asked for its code, the block shows the code it was written with.
        let piece = try #require(block.pieces.first)
        #expect(block.pieces.count == 1)
        guard case .markdown(let shownCode) = piece.kind else {
            Issue.record("The block's code must show as Markdown")
            return
        }
        #expect(shownCode == "```svg\n\(code)\n```")
    }

    @Test(
        "Code that is not SVG, or SVG that cannot be drawn, stays code",
        arguments: [
            "```xml\n\(svg(width: 10, height: 10))\n```",
            "```svg\nnot a picture\n```",
            "```svg\n<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\"><rect\n```",
        ]
    )
    func undrawableCodeStaysCode(block: String) {
        #expect(Self.svgCodeBlocks(in: "Look:\n\n\(block)\n").isEmpty)
    }

    @Test("SVG code longer than the limit stays code")
    func overlongSVGStaysCode() {
        let comment = String(repeating: "x", count: Constants.UI.SVGPreview.maxSourceBytes)
        let code = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><!--\(comment)--></svg>"
        #expect(Self.svgCodeBlocks(in: "```svg\n\(code)\n```").isEmpty)
        // The same picture without the padding is drawn.
        #expect(Self.svgCodeBlocks(in: "```svg\n<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"></svg>\n```").count == 1)
    }

    @Test("A long SVG code block shows its code in pieces, the first copying all of it")
    func longSVGCodeBlockKeepsItsPieces() throws {
        let block = try #require(Self.svgCodeBlocks(in: "```svg\n\(Self.longSVG)\n```").first)

        #expect(block.size == CGSize(width: 100, height: 50))
        #expect(block.pieces.count > 2)
        #expect(block.pieces.first?.codeBlockPiece == .first(code: Self.longSVG))
        #expect(block.pieces.dropFirst().allSatisfy { $0.codeBlockPiece == .continuation })
    }

    @Test("An SVG code block in a reply too long to parse fully still shows as a picture")
    func longReplyStillPreviewsSVG() {
        let prose = String(repeating: "A paragraph of the reply.\n\n", count: Constants.Rendering.maxFullParsingCharacters / 20)
        let blocks = Self.svgCodeBlocks(in: prose + "```svg\n\(Self.svg(width: 30, height: 20))\n```\n\n" + prose)

        #expect(blocks.map(\.size) == [CGSize(width: 30, height: 20)])
    }

    @Test("A long SVG with repeated attributes previews once and copies its original source")
    func repeatedAttributesInPortrait() async throws {
        let padding = String(repeating: "x", count: Constants.Rendering.maxMarkdownSegmentCharacters)
        let code = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 72">
          <defs><linearGradient id="visor"><stop stop-color="red"/><stop offset="1" stop-color="red"/></linearGradient></defs>
          <!--\(padding)-->
          <rect width="64" height="72" fill="url(#visor)" fill="blue"/>
          <text x="32" y="60" text-anchor="middle" font-size="8" text-anchor="middle">AL</text>
        </svg>
        """
        let segments = LaTeXMarkdownView.parseContent("```svg\n\(code)\n```")
        try #require(segments.count == 1)
        guard case .svgCodeBlock(let block) = segments[0].kind else {
            Issue.record("Expected a preview for the entire portrait")
            return
        }
        #expect(block.pieces.first?.codeBlockPiece == .first(code: code))
        #expect(block.size == CGSize(width: 64, height: 72))
        let image = await SVGPreviewRenderer.shared.image(of: block, size: block.size, scale: 1)
        let visor = try #require(Self.pixel(of: image, x: 32, y: 30))
        #expect(visor.red > 200 && visor.blue < 50 && visor.alpha > 200)
    }

    @Test("Replies with a picture at the same place keep their pictures apart")
    func picturesAtTheSameOffsetHaveTheirOwnIds() throws {
        let red = try #require(Self.svgCodeBlocks(in: "```svg\n\(Self.svg(width: 10, height: 10))\n```").first)
        let blue = try #require(Self.svgCodeBlocks(in: "```svg\n\(Self.svg(width: 10, height: 10, fill: "#0000ff"))\n```").first)

        #expect(red.id != blue.id)
    }

    @Test("A picture fills the width it is given, keeping its shape, up to the height limit")
    func fittedSizeKeepsShapeWithinLimits() {
        let maxHeight = Constants.UI.SVGPreview.maxHeight
        // Wide: as wide as allowed.
        #expect(SVGCodeBlock.fittedSize(of: CGSize(width: 200, height: 100), width: 300, maxHeight: maxHeight) == CGSize(width: 300, height: 150))
        // Small: drawn larger, as the web app draws it.
        #expect(SVGCodeBlock.fittedSize(of: CGSize(width: 24, height: 24), width: 300, maxHeight: maxHeight) == CGSize(width: 300, height: 300))
        // Tall: as tall as allowed, and narrower.
        #expect(SVGCodeBlock.fittedSize(of: CGSize(width: 100, height: 800), width: 300, maxHeight: maxHeight) == CGSize(width: 50, height: maxHeight))
        #expect(SVGCodeBlock.fittedSize(of: CGSize(width: 100, height: 100), width: 0, maxHeight: maxHeight) == .zero)
    }

    @Test("A code block showing its picture is as tall as its header and picture before it is drawn")
    func previewedCodeBlockHasThePicturesHeight() throws {
        let code = Self.svg(width: 120, height: 60)
        let markdown = "```svg\n\(code)\n```"
        let block = try #require(Self.svgCodeBlocks(in: markdown).first)
        let width: CGFloat = 320

        func height(style: CopyableCodeBlockStyle = CopyableCodeBlockStyle(), preview: CodeBlockPreview? = nil) -> CGFloat {
            UIHostingController(rootView: StructuredText(markdown: markdown)
                .textual.codeBlockStyle(style)
                .environment(\.codeBlockPreview, preview))
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                .height
        }

        let header = height() - height(style: CopyableCodeBlockStyle(piece: .continuation))
        let layout = Constants.UI.CodeBlock.self
        let picture = SVGCodeBlock.fittedSize(of: block.size, width: width - 2 * layout.padding, maxHeight: Constants.UI.SVGPreview.maxHeight)
        let previewed = height(preview: CodeBlockPreview(block: block, showsPreview: true) {})

        #expect(abs(previewed - (header + 2 * layout.padding + picture.height + layout.bottomSpacing)) < 1)
        // Showing its code, the block is as it is without a picture.
        #expect(height(preview: CodeBlockPreview(block: block, showsPreview: false) {}) == height())
    }

    @Test("The picture is drawn at the size and scale asked for, and drawn once")
    func rendererDrawsThePictureOnce() async throws {
        let block = try #require(Self.svgCodeBlocks(in: "```svg\n\(Self.svg(width: 40, height: 20))\n```").first)
        let size = CGSize(width: 80, height: 40)

        let image = await SVGPreviewRenderer.shared.image(of: block, size: size, scale: 2)

        #expect(image.size == size)
        #expect(image.scale == 2)
        let center = try #require(Self.pixel(of: image, x: 80, y: 40))
        #expect(center.red > 200 && center.green < 50 && center.blue < 50 && center.alpha > 200)
        let again = await SVGPreviewRenderer.shared.image(of: block, size: size, scale: 2)
        #expect(again === image)
    }

    /// The colour of a pixel of the image, counted in the image's pixels.
    private static func pixel(of image: UIImage, x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)? {
        guard let cgImage = image.cgImage else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: -x, y: y - cgImage.height + 1, width: cgImage.width, height: cgImage.height))
            return true
        }
        guard drew else { return nil }
        return (bytes[0], bytes[1], bytes[2], bytes[3])
    }
}
