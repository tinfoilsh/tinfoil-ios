import SwiftUI
import Testing
import UIKit
@testable import TinfoilChat

@MainActor
struct StreamingTextFadeTests {
    private static let width: CGFloat = 320
    private static let first = "MMMM"
    private static let updated = "MMMM MMMM"

    /// A reply's text as a message row draws it, without the text selection
    /// a row turns off while the reply streams.
    private func reply(_ markdown: String, isStreaming: Bool) -> some View {
        LaTeXMarkdownView(
            content: markdown,
            isDarkMode: false,
            isStreaming: isStreaming,
            textSelectionEnabled: false
        )
            .equatable()
            .markdownStyleHost(isDarkMode: false, chatFont: .system)
            .frame(width: Self.width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// How much ink each column of an image holds.
    private func inkByColumn(of image: CGImage) throws -> [Double] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(
            CGContext(
                data: &pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (0..<width).map { column in
            (0..<height).reduce(0) { total, row in
                total + Double(pixels[(row * width + column) * 4 + 3]) / 255
            }
        }
    }

    @Test(arguments: [true, false])
    func onlyTheTextAStreamingReplyAddsStartsHidden(isStreaming: Bool) throws {
        let renderer = ImageRenderer(content: reply(Self.first, isStreaming: isStreaming))
        let first = try inkByColumn(of: try #require(renderer.cgImage))
        let firstWidth = try #require(first.lastIndex { $0 > 0 }) + 1

        renderer.content = reply(Self.updated, isStreaming: isStreaming)
        let updated = try inkByColumn(of: try #require(renderer.cgImage))

        #expect(updated[..<firstWidth].reduce(0, +) > 0)
        #expect((updated[firstWidth...].reduce(0, +) > 0) == !isStreaming)
    }
}
