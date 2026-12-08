import SwiftUI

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
