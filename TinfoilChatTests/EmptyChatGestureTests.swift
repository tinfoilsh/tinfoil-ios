import CoreGraphics
import SwiftUI
import Testing
@testable import TinfoilChat

@Suite("Empty chat gestures")
struct EmptyChatGestureTests {
    @Test func classifiesDownwardAndLeftwardSwipesWhileLeavingRightwardToSidebar() {
        #expect(
            EmptyChatGestureMath.classifyAxis(
                translation: CGPoint(x: 4, y: 18),
                velocity: .zero,
                canPullForVoice: true,
                canSwipeTemporary: true
            ) == .verticalVoice
        )
        #expect(
            EmptyChatGestureMath.classifyAxis(
                translation: CGPoint(x: -18, y: 4),
                velocity: .zero,
                canPullForVoice: true,
                canSwipeTemporary: true
            ) == .horizontalTemporary
        )
        // Rightward swipes belong to the sidebar opener, never the empty-chat stage.
        #expect(
            EmptyChatGestureMath.classifyAxis(
                translation: CGPoint(x: 20, y: 2),
                velocity: .zero,
                canPullForVoice: true,
                canSwipeTemporary: true
            ) == nil
        )
        // Upward drags on an empty non-scrollable chat do nothing.
        #expect(
            EmptyChatGestureMath.classifyAxis(
                translation: CGPoint(x: 2, y: -20),
                velocity: .zero,
                canPullForVoice: true,
                canSwipeTemporary: true
            ) == nil
        )
    }

    @Test func voicePullActivatesOnlyWhenReleasedAtFullCircumferenceAndCancelsOnDragUp() {
        let fullPull = Constants.EmptyChatGestures.voicePullDeadZone + Constants.EmptyChatGestures.voicePullActivationDistance
        #expect(EmptyChatGestureMath.voicePullProgress(translationY: 0) == 0)
        #expect(EmptyChatGestureMath.voicePullProgress(translationY: fullPull) == 1)
        #expect(EmptyChatGestureMath.shouldActivateVoiceOnRelease(translationY: fullPull))

        // Dragging back up below full circumference before lifting cancels activation.
        let draggedBackUp = fullPull - 12
        #expect(EmptyChatGestureMath.voicePullProgress(translationY: draggedBackUp) < 1)
        #expect(!EmptyChatGestureMath.shouldActivateVoiceOnRelease(translationY: draggedBackUp))
    }

    @Test func temporarySweepTogglesOnDistanceOrLeftFlickAndCancelsWhenDraggedBackRight() {
        #expect(
            EmptyChatGestureMath.shouldToggleTemporaryOnRelease(
                translationX: -Constants.EmptyChatGestures.temporarySwipeActivationDistance,
                velocityX: -40
            )
        )
        #expect(
            EmptyChatGestureMath.shouldToggleTemporaryOnRelease(
                translationX: -44,
                velocityX: -700
            )
        )
        #expect(
            !EmptyChatGestureMath.shouldToggleTemporaryOnRelease(
                translationX: -110,
                velocityX: Constants.EmptyChatGestures.temporaryCancelVelocity + 80
            )
        )
        #expect(
            !EmptyChatGestureMath.shouldToggleTemporaryOnRelease(
                translationX: -30,
                velocityX: -100
            )
        )
    }

    @Test func rubberBandDisplacementStaysBoundedAndPreservesDirection() {
        let down = EmptyChatGestureMath.rubberBand(200, limit: 26)
        let left = EmptyChatGestureMath.rubberBand(-200, limit: 26)
        #expect(down > 0 && down < 26)
        #expect(left < 0 && left > -26)
        #expect(abs(down + left) < 0.001)
    }

    @Test func clothShapeBowsFurtherLeftAtThumbAnchorThanAtCorners() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 800)
        let shape = ClothSweepShape(
            leadingFraction: 0.65,
            bowFraction: 0.12,
            anchorYFraction: 0.5,
            edgeOnly: false
        )
        let bounds = shape.path(in: rect).boundingRect
        #expect(bounds.minX < 400 * 0.65)
        #expect(bounds.maxX == 400)
        #expect(bounds.height == 800)
    }
}
