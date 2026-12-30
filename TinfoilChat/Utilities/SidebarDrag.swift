import SwiftUI

/// The panel follows every drag update. The toolbar only observes which
/// buttons to show, so moving the panel need not rebuild the bar.
@MainActor @Observable
final class SidebarState {
    private(set) var isOpen = false
    private(set) var dragOffset: CGFloat = 0
    /// The drag moving the sidebar, while the finger is down.
    @ObservationIgnored private var sidebarDrag: SidebarDrag?
    /// Whether the toolbar shows the sidebar a drag moves as open, while
    /// the drag lasts.
    private(set) var toolbarShowsOpen = false

    /// The sidebar is on screen while open and while dragged open.
    var isShown: Bool {
        isOpen || dragOffset != 0
    }

    func setOpen(_ open: Bool) {
        isOpen = open
        // Snap any stray offset back to zero when we finish closing
        resetDrag()
    }

    func close() {
        setOpen(false)
    }

    func resetDrag() {
        sidebarDrag = nil
        dragOffset = 0
        toolbarShowsOpen = isOpen
    }

    func beginDrag(travel: CGFloat) {
        sidebarDrag = SidebarDrag(travel: travel, startsOpen: isOpen)
    }

    func moveDrag(translation: CGFloat) {
        guard let sidebarDrag else { return }
        dragOffset = sidebarDrag.offset(translation: translation)
        let showsOpen = sidebarDrag.toolbarShowsOpen(translation: translation, showingOpen: toolbarShowsOpen)
        if showsOpen != toolbarShowsOpen {
            withAnimation(.snappy) { toolbarShowsOpen = showsOpen }
        }
    }

    func endDrag(translation: CGFloat, velocity: CGFloat) {
        guard let drag = sidebarDrag else { return }
        let opens = drag.endsOpen(translation: translation, velocity: velocity)
        var transaction = Transaction(animation: .interpolatingSpring(
            SidebarDrag.settleSpring,
            initialVelocity: drag.settleVelocity(translation: translation, velocity: velocity)
        ))
        // The spring carries on from the finger, which the sidebar's own
        // animation would otherwise replace.
        transaction.disablesAnimations = true
        withTransaction(transaction) { setOpen(opens) }
    }
}

/// A drag of the sidebar, over the chat or beside it: how far it moves the
/// sidebar as the finger moves, and whether the sidebar settles open or
/// closed once the finger lifts.
struct SidebarDrag {
    /// How far the sidebar moves between closed and open.
    let travel: CGFloat
    /// Whether the sidebar was open as the drag began.
    let startsOpen: Bool

    /// The spring the sidebar settles with once the finger lifts.
    static let settleSpring = Spring.smooth(duration: Constants.Sidebar.settleDuration)

    /// Whether a drag that has moved `translation` at `velocity` moves the
    /// sidebar: one mostly sideways, toward where the sidebar can go. Where
    /// the window's own gestures hold touches back, as on iPad, a quick
    /// flick can be asked about before it has moved, so its speed tells
    /// which way it goes.
    static func begins(translation: CGPoint, velocity: CGPoint, sidebarIsOpen: Bool) -> Bool {
        let motion = translation == .zero ? velocity : translation
        guard abs(motion.x) > abs(motion.y) else { return false }
        return sidebarIsOpen ? motion.x < 0 : motion.x > 0
    }

    /// How far the sidebar has moved once the finger has moved
    /// `translation` sideways since the drag began: as far as the finger,
    /// but no further than open or closed.
    func offset(translation: CGFloat) -> CGFloat {
        openAmount(translation: translation) - start
    }

    /// Whether the sidebar settles open once the finger lifts, having moved
    /// `translation` and moving at `velocity` points a second. Where the
    /// sidebar would coast to at that speed decides, so a quick flick
    /// settles the way it heads however short it was, and a slow drag
    /// settles on the side of halfway the sidebar is on.
    func endsOpen(translation: CGFloat, velocity: CGFloat) -> Bool {
        openAmount(translation: translation) + Self.coast(velocity)
            > travel * Constants.Sidebar.settleOpenFraction
    }

    /// Whether the toolbar shows the sidebar open once the finger has moved
    /// `translation`, given whether it shows it open now: it changes only
    /// once the sidebar is clearly past halfway one way or the other.
    func toolbarShowsOpen(translation: CGFloat, showingOpen: Bool) -> Bool {
        let openFraction = openAmount(translation: translation) / travel
        let margin = showingOpen ? -Constants.Sidebar.toolbarSwitchMargin : Constants.Sidebar.toolbarSwitchMargin
        return openFraction > Constants.Sidebar.settleOpenFraction + margin
    }

    /// The speed the sidebar sets off at as it settles, which is the
    /// finger's as it lifted, in whole distances left to go a second, as a
    /// spring takes it. It is never faster than the spring's own pace,
    /// which would carry the sidebar past where it stops.
    func settleVelocity(translation: CGFloat, velocity: CGFloat) -> Double {
        let target = endsOpen(translation: translation, velocity: velocity) ? travel : 0
        let distance = target - openAmount(translation: translation)
        guard distance != 0 else { return 0 }
        let fastest = 2 * .pi / Self.settleSpring.duration
        return min(max(Double(velocity / distance), -fastest), fastest)
    }

    /// Where the drag began: 0 closed, `travel` open.
    private var start: CGFloat {
        startsOpen ? travel : 0
    }

    /// How far open the sidebar is, from 0 closed to `travel` open.
    private func openAmount(translation: CGFloat) -> CGFloat {
        min(max(start + translation, 0), travel)
    }

    /// How much further the sidebar would go at `velocity` points a second,
    /// slowing as a scroll view does.
    private static func coast(_ velocity: CGFloat) -> CGFloat {
        let rate = Constants.Sidebar.coastDecelerationRate
        return velocity / Constants.Sidebar.millisecondsPerSecond * rate / (1 - rate)
    }
}
