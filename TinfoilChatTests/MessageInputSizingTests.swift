import SwiftUI
import Testing
@testable import TinfoilChat

@MainActor
struct MessageInputSizingTests {
    private static let phoneWidth: CGFloat = 320
    private static let paragraph = "This is a transcribed voice message with enough words to wrap across several lines in the message input without requiring the user to open the keyboard or type anything. "

    @Test
    func initialTranscriptionExpandsWithoutKeyboardInput() {
        let proposal = CGSize(width: Self.phoneWidth, height: CGFloat.greatestFiniteMagnitude)
        let emptySize = UIHostingController(rootView: editor(text: "")).sizeThatFits(in: proposal)
        let size = UIHostingController(rootView: editor(text: String(repeating: Self.paragraph, count: 3)))
            .sizeThatFits(in: proposal)

        #expect(size.width == Self.phoneWidth)
        #expect(size.height > emptySize.height)
    }

    @Test
    func programmaticTranscriptionExpandsAndClearingShrinksTheEditor() {
        let host = UIHostingController(rootView: editor(text: "Existing draft"))
        let proposal = CGSize(width: Self.phoneWidth, height: CGFloat.greatestFiniteMagnitude)
        let initialHeight = host.sizeThatFits(in: proposal).height

        host.rootView = editor(text: "Existing draft " + String(repeating: Self.paragraph, count: 3))
        #expect(host.sizeThatFits(in: proposal).height > initialHeight)

        host.rootView = editor(text: "")
        #expect(host.sizeThatFits(in: proposal).height == initialHeight)
    }

    @Test
    func layoutUsesTheProposedWidthRatherThanThePreviousFrame() {
        let host = UIHostingController(rootView: editor(text: Self.paragraph))
        let wideProposal = CGSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        let narrowProposal = CGSize(width: 180, height: CGFloat.greatestFiniteMagnitude)

        let wideSize = host.sizeThatFits(in: wideProposal)
        let narrowSize = host.sizeThatFits(in: narrowProposal)
        let wideAgain = host.sizeThatFits(in: wideProposal)

        #expect(narrowSize.height > wideSize.height)
        #expect(wideAgain == wideSize)
    }

    @Test
    func veryLongTranscriptionStaysWithinTheScrollableHeightLimit() {
        let proposal = CGSize(width: Self.phoneWidth, height: CGFloat.greatestFiniteMagnitude)
        let cappedHeight = UIHostingController(rootView: editor(text: String(repeating: Self.paragraph, count: 3)))
            .sizeThatFits(in: proposal).height
        let veryLongHeight = UIHostingController(rootView: editor(text: String(repeating: Self.paragraph, count: 100)))
            .sizeThatFits(in: proposal).height

        #expect(veryLongHeight == cappedHeight)
    }

    private func editor(text: String) -> CustomTextEditor {
        CustomTextEditor(
            text: .constant(text),
            placeholderText: "Message",
            shouldFocusInput: false,
            onFocusHandled: {},
            onSendMessage: { _ in false }
        )
    }
}
