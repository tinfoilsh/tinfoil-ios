import SwiftUI
import UIKit

/// A sideways drag that opens the sidebar from the chat, or closes it from
/// the open sidebar or the chat beside it. Only a drag mostly sideways,
/// toward where the sidebar can go, moves it, so the chat and the sidebar's
/// list still scroll. Content that scrolls sideways, as a long code block,
/// and a list row's swipe actions take a drag before the sidebar does.
///
/// A UIKit recognizer rather than a SwiftUI drag, as only it can tell the
/// scroll views and swipe actions under the finger which drags are theirs.
struct SidebarDragGesture: UIGestureRecognizerRepresentable {
    /// Whether the sidebar is open, which only a drag toward closing it
    /// moves.
    var isOpen: Bool
    /// Called as the sidebar starts following the finger.
    var onBegan: () -> Void
    /// Called as the finger moves, with how far it has moved sideways since
    /// the sidebar started following it and how fast it is moving, in points
    /// a second.
    var onChanged: (_ translation: CGFloat, _ velocity: CGFloat) -> Void
    /// Called as the finger lifts, with how far it moved sideways and how
    /// fast it was moving, in points a second.
    var onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        context.coordinator.isOpen = isOpen
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isOpen = isOpen
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            // The finger has already moved the distance a drag starts at, so
            // the sidebar follows it from here rather than jumping that far.
            recognizer.setTranslation(.zero, in: recognizer.view)
            context.coordinator.lastMovedAt = CACurrentMediaTime()
            onBegan()
        case .changed:
            context.coordinator.lastMovedAt = CACurrentMediaTime()
            let translation = recognizer.translation(in: recognizer.view).x
            onChanged(translation, recognizer.velocity(in: recognizer.view).x)
            // A finger that stops sends no more moves, so it is reported
            // still once it has rested as long as lifting it would count it
            // still.
            context.coordinator.rest?.cancel()
            context.coordinator.rest = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Constants.Sidebar.restSeconds))
                guard !Task.isCancelled else { return }
                onChanged(translation, 0)
            }
        case .ended:
            // The recognizer reports the speed the finger last moved at even
            // once it has come to rest, so a finger held still before
            // lifting counts as still.
            context.coordinator.rest?.cancel()
            let rested = CACurrentMediaTime() - context.coordinator.lastMovedAt > Constants.Sidebar.restSeconds
            onEnded(
                recognizer.translation(in: recognizer.view).x,
                rested ? 0 : recognizer.velocity(in: recognizer.view).x
            )
        case .cancelled:
            // A drag the system takes over, as for a call, leaves the sidebar
            // as it was.
            context.coordinator.rest?.cancel()
            onEnded(0, 0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isOpen = false
        /// When the finger last moved the drag.
        var lastMovedAt: CFTimeInterval = 0
        /// Reports the drag still once the finger has rested, until it moves.
        var rest: Task<Void, Never>?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            return SidebarDrag.begins(
                translation: pan.translation(in: pan.view),
                velocity: pan.velocity(in: pan.view),
                sidebarIsOpen: isOpen
            )
        }

        /// Content that scrolls sideways, and a list row's swipe actions,
        /// take a sideways drag before the sidebar does.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard otherGestureRecognizer is UIPanGestureRecognizer,
                  let scrollView = otherGestureRecognizer.view as? UIScrollView else { return false }
            if otherGestureRecognizer === scrollView.panGestureRecognizer {
                return scrollView.scrollsHorizontally
            }
            // A list's other drags swipe its rows.
            return scrollView is UICollectionView
        }

        /// Content that would only bounce sideways, as a short code block,
        /// leaves a drag to the sidebar.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let scrollView = otherGestureRecognizer.view as? UIScrollView,
                  otherGestureRecognizer === scrollView.panGestureRecognizer else { return false }
            return scrollView.alwaysBounceHorizontal && !scrollView.scrollsHorizontally
        }
    }
}

private extension UIScrollView {
    /// Whether the content is wider than the scroll view shows, so it
    /// scrolls sideways.
    var scrollsHorizontally: Bool {
        let shownWidth = bounds.width - adjustedContentInset.left - adjustedContentInset.right
        return contentSize.width > shownWidth + Constants.Sidebar.scrollableOverflowTolerance
    }
}
