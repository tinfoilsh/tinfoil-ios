import SwiftUI
import Testing
import Textual
import UIKit
@testable import TinfoilChat

@MainActor
@Suite("Code Block Copy Tests")
struct CodeBlockCopyTests {
    private static let narrowWidth: CGFloat = 320

    /// The size a code block takes in a narrow chat.
    private func fittingSize(of markdown: String, textSize: DynamicTypeSize) -> CGSize {
        UIHostingController(rootView: StructuredText(markdown: markdown)
            .textual.codeBlockStyle(CopyableCodeBlockStyle())
            .environment(\.dynamicTypeSize, textSize))
            .sizeThatFits(in: CGSize(width: Self.narrowWidth, height: .greatestFiniteMagnitude))
    }

    @Test("Names a code block's language by the first word after its fence")
    func namesLanguageByFirstWordAfterFence() {
        #expect(CopyableCodeBlockStyle.languageName(from: "python title=\"main.py\"") == "python")
        #expect(CopyableCodeBlockStyle.languageName(from: "swift") == "swift")
        #expect(CopyableCodeBlockStyle.languageName(from: " ") == nil)
        #expect(CopyableCodeBlockStyle.languageName(from: nil) == nil)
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
