import CoreGraphics
import Testing
@testable import TinfoilChat

@Suite("Toolbar title centering")
struct ToolbarTitleCenteringTests {
    @Test func centersTitleAndCapsWidthSymmetricallyWhenTrailingControlsAreWider() {
        let slot = CGRect(x: 60, y: 0, width: 217, height: 44)
        let resolved = ToolbarTitleCentering.resolve(
            containerWidth: 393,
            chatLeadingEdge: 0,
            slotFrame: slot
        )

        #expect(slot.midX + resolved.offsetX == 196.5)
        #expect(resolved.maxWidth == 161)
        let halfWidth = (resolved.maxWidth ?? 0) / 2
        #expect(196.5 - halfWidth >= slot.minX)
        #expect(196.5 + halfWidth <= slot.maxX)
    }

    @Test func centersOverChatPaneBesideOpenSidebar() {
        let slot = CGRect(x: 60, y: 0, width: 848, height: 44)
        let resolved = ToolbarTitleCentering.resolve(
            containerWidth: 1024,
            chatLeadingEdge: 300,
            slotFrame: slot
        )

        #expect(slot.midX + resolved.offsetX == 662)
        #expect(resolved.maxWidth == 492)
    }

    @Test func fallsBackBeforeSlotMeasurement() {
        let resolved = ToolbarTitleCentering.resolve(
            containerWidth: 393,
            chatLeadingEdge: 300,
            slotFrame: .zero
        )

        #expect(resolved == ToolbarTitleCentering(maxWidth: nil, offsetX: 150))
    }
}
