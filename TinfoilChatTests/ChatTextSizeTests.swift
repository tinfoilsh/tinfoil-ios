import SwiftUI
import Testing
import UIKit
@testable import TinfoilChat

extension DynamicTypeSize {
    /// The text size the system sets text in, which the tests run at.
    @MainActor static var system: DynamicTypeSize {
        DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .large
    }
}

@Suite("Chat text size")
@MainActor
struct ChatTextSizeTests {
    private static let fieldWidth: CGFloat = 320
    private static let words = "Plain sample words"

    /// The size the system font sets body text in at a text size.
    private static func bodyPointSize(at textSize: DynamicTypeSize) -> CGFloat {
        let sizing = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(textSize))
        return UIFont.preferredFont(forTextStyle: .body, compatibleWith: sizing).pointSize
    }

    /// The width a view takes on one line.
    private func width(of view: some View) -> CGFloat {
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return UIHostingController(rootView: view.fixedSize()).sizeThatFits(in: unbounded).width
    }

    // MARK: - The sizes

    @Test(arguments: DynamicTypeSize.allCases)
    func theDefaultSizeIsTheSystemTextSize(systemTextSize: DynamicTypeSize) {
        #expect(ChatTextSize.default.textSize(from: systemTextSize) == systemTextSize)
    }

    @Test func eachSizeSetsTextLargerThanTheOneBeforeIt() {
        let pointSizes = ChatTextSize.allCases.map { Self.bodyPointSize(at: $0.textSize(from: .large)) }

        #expect(zip(pointSizes, pointSizes.dropFirst()).allSatisfy { $0 < $1 }, "\(pointSizes)")
    }

    @Test func aSizeStaysWithinTheSystemsTextSizes() throws {
        let smallest = try #require(DynamicTypeSize.allCases.first)
        let largest = try #require(DynamicTypeSize.allCases.last)

        #expect(ChatTextSize.small.textSize(from: smallest) == smallest)
        #expect(ChatTextSize.small.textSize(from: .small) == smallest)
        #expect(ChatTextSize.largest.textSize(from: largest) == largest)
        #expect(ChatTextSize.largest.textSize(from: .accessibility4) == largest)
    }

    // MARK: - The conversation

    @Test(arguments: [ChatFont.system, .serif])
    func uiKitTextIsSetAtTheTextSizeAskedFor(font: ChatFont) throws {
        let textSize = ChatTextSize.largest.textSize(from: .large)
        let expected: CGFloat
        if let faceName = font.faceName {
            let face = try #require(UIFont(name: faceName, size: Self.bodyPointSize(at: .large)))
            let sizing = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(textSize))
            expected = UIFontMetrics(forTextStyle: .body).scaledFont(for: face, compatibleWith: sizing).pointSize
        } else {
            expected = Self.bodyPointSize(at: textSize)
        }

        #expect(expected > Self.bodyPointSize(at: .large))
        #expect(font.uiFont(forTextStyle: .body, at: textSize).pointSize == expected)
        #expect(font.uiFont(forTextStyle: .body, traits: .traitBold, at: textSize).pointSize == expected)
    }

    @Test func aSentMessageAndItsCodeAreSetAtTheTextSize() throws {
        let textSize = ChatTextSize.largest.textSize(from: .large)
        let text = userMessageAttributedText(content: "plain **bold** `code`", isDarkMode: false, chatFont: .serif, textSize: textSize)
        func pointSize(of word: String) throws -> CGFloat {
            let range = (text.string as NSString).range(of: word)
            return try #require(text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont).pointSize
        }
        let expected = ChatFont.serif.uiFont(forTextStyle: .body, at: textSize).pointSize

        #expect(expected > ChatFont.serif.uiFont(forTextStyle: .body, at: .large).pointSize)
        #expect(try pointSize(of: "plain") == expected)
        #expect(try pointSize(of: "bold") == expected)
        #expect(try pointSize(of: "code") == expected)
    }

    @Test(arguments: [ChatFont.system, .serif])
    func aReplyIsSetAtTheTextSizeOfItsRow(font: ChatFont) {
        let textSize = ChatTextSize.largest.textSize(from: .large)
        func reply(at textSize: DynamicTypeSize) -> some View {
            LaTeXMarkdownView(content: Self.words, isDarkMode: false, isStreaming: false)
                .equatable()
                .markdownStyleHost(isDarkMode: false, chatFont: font)
                .dynamicTypeSize(textSize)
        }
        let larger = width(of: reply(at: textSize))

        #expect(larger == width(of: Text(Self.words).font(font.font(.body)).dynamicTypeSize(textSize)))
        #expect(larger > width(of: reply(at: .large)))
    }

    @Test func aLargerTextSizeEstimatesATallerRowBeforeItIsMeasured() {
        let message = Message(id: "a", role: .assistant, content: String(repeating: "sample words ", count: 80))
        func estimate(_ size: ChatTextSize) -> CGFloat {
            let scale = ChatFont.system.bodyTextScale(at: size.textSize(from: .system))
            return MessageTableView.Coordinator.rowHeightEstimate(for: message, width: Self.fieldWidth, textScale: scale)
        }

        #expect(estimate(.largest) > estimate(.default))
        #expect(estimate(.small) < estimate(.default))
    }

    @Test func theMessageFieldIsSetAtTheTextSizeAndSizedForIt() throws {
        let draft = "One line\nAnother line\nA third line"
        let largest = ChatTextSize.largest.textSize(from: .system)
        func editor(at size: ChatTextSize, in font: ChatFont = .system) -> some View {
            CustomTextEditor(
                text: .constant(draft),
                placeholderText: "Message",
                shouldFocusInput: false,
                onFocusHandled: {},
                onSendMessage: { _ in false }
            )
            .environment(\.chatFont, font)
            .chatTextSize(size)
        }
        var windows: [UIWindow] = []
        func field(of host: UIHostingController<some View>) throws -> UITextView {
            let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: Self.fieldWidth, height: Self.fieldWidth)))
            windows.append(window)
            window.rootViewController = host
            window.isHidden = false
            window.layoutIfNeeded()
            return try #require(ChatFontTests.textView(in: host.view))
        }
        let proposal = CGSize(width: Self.fieldWidth, height: .greatestFiniteMagnitude)
        let sizing = UIHostingController(rootView: editor(at: .default))
        let defaultHeight = sizing.sizeThatFits(in: proposal).height

        sizing.rootView = editor(at: .largest)
        let largestHeight = sizing.sizeThatFits(in: proposal).height
        #expect(largestHeight > defaultHeight)
        #expect(largestHeight == UIHostingController(rootView: editor(at: .largest)).sizeThatFits(in: proposal).height)

        sizing.rootView = editor(at: .default)
        #expect(sizing.sizeThatFits(in: proposal).height == defaultHeight)

        // The field itself is made once its host is laid out in a window.
        let host = UIHostingController(rootView: editor(at: .default))
        let shown = try field(of: host)
        #expect(shown.font?.pointSize == Self.bodyPointSize(at: .system))

        host.rootView = editor(at: .largest)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(shown.font?.pointSize == Self.bodyPointSize(at: largest))

        // Another font keeps the size the field is set at.
        host.rootView = editor(at: .largest, in: .dyslexic)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(shown.font?.fontName == "OpenDyslexic-Regular")
        #expect(shown.font?.pointSize == ChatFont.dyslexic.uiFont(forTextStyle: .body, at: largest).pointSize)

        host.rootView = editor(at: .default)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(shown.font?.pointSize == Self.bodyPointSize(at: .system))

        // A field made at a size is set at it from the start.
        let made = try field(of: UIHostingController(rootView: editor(at: .largest)))
        #expect(made.font?.pointSize == Self.bodyPointSize(at: largest))
        withExtendedLifetime(windows) {}
    }
}
