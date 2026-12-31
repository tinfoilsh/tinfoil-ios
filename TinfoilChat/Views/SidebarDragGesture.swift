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
    /// the sidebar started following it.
    var onChanged: (_ translation: CGFloat) -> Void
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
            onChanged(recognizer.translation(in: recognizer.view).x)
        case .ended:
            // The recognizer reports the speed the finger last moved at even
            // once it has come to rest, so a finger held still before
            // lifting counts as still.
            let rested = CACurrentMediaTime() - context.coordinator.lastMovedAt > Constants.Sidebar.restSeconds
            onEnded(
                recognizer.translation(in: recognizer.view).x,
                rested ? 0 : recognizer.velocity(in: recognizer.view).x
            )
        case .cancelled:
            // A drag the system takes over, as for a call, leaves the sidebar
            // as it was.
            onEnded(0, 0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isOpen = false
        /// When the finger last moved the drag.
        var lastMovedAt: CFTimeInterval = 0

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
            guard otherGestureRecognizer is UIPanGestureRecognizer else { return false }
            if let scrollView = otherGestureRecognizer.view as? UIScrollView,
               otherGestureRecognizer === scrollView.panGestureRecognizer {
                return scrollView.scrollsHorizontally
            }
            // A list's swipe-action recognizer may live on the collection or
            // table view itself or on an internal swipe host subview inside it.
            return otherGestureRecognizer.view?.isInsideListScrollView == true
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

private extension UIView {
    var isInsideListScrollView: Bool {
        var current: UIView? = self
        while let view = current {
            if view is UICollectionView || view is UITableView {
                return true
            }
            current = view.superview
        }
        return false
    }
}
