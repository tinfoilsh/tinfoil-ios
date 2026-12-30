import SwiftUI
import Testing
@testable import TinfoilChat

@Suite("Sidebar drag")
struct SidebarDragTests {
    private static let travel: CGFloat = 300
    private static let opening = SidebarDrag(travel: travel, startsOpen: false)
    private static let closing = SidebarDrag(travel: travel, startsOpen: true)
    /// How fast a finger moves as it lifts from a slow drag, and from a
    /// flick, in points a second.
    private static let slow: CGFloat = 20
    private static let flick: CGFloat = 1_000

    @Test func onlyASidewaysDragTowardWhereTheSidebarCanGoMovesIt() {
        #expect(SidebarDrag.begins(translation: CGPoint(x: 6, y: 2), velocity: .zero, sidebarIsOpen: false))
        #expect(!SidebarDrag.begins(translation: CGPoint(x: 2, y: 6), velocity: .zero, sidebarIsOpen: false))
        #expect(!SidebarDrag.begins(translation: CGPoint(x: -6, y: 2), velocity: .zero, sidebarIsOpen: false))
        #expect(SidebarDrag.begins(translation: CGPoint(x: -6, y: 2), velocity: .zero, sidebarIsOpen: true))
        #expect(!SidebarDrag.begins(translation: CGPoint(x: 6, y: 2), velocity: .zero, sidebarIsOpen: true))
    }

    /// iPad's window gestures can hold a quick flick's touches back until
    /// the sidebar is asked about it, before it has moved at all.
    @Test func aFlickAskedAboutBeforeItMovesGoesTheWayItsSpeedDoes() {
        #expect(SidebarDrag.begins(translation: .zero, velocity: CGPoint(x: Self.flick, y: 40), sidebarIsOpen: false))
        #expect(!SidebarDrag.begins(translation: .zero, velocity: CGPoint(x: -Self.flick, y: 40), sidebarIsOpen: false))
        #expect(SidebarDrag.begins(translation: .zero, velocity: CGPoint(x: -Self.flick, y: 40), sidebarIsOpen: true))
        #expect(!SidebarDrag.begins(translation: .zero, velocity: CGPoint(x: 40, y: Self.flick), sidebarIsOpen: false))
    }

    /// A finger lingering near halfway moves back and forth by a few
    /// points: the toolbar changes once, when the sidebar is clearly past
    /// halfway, and back only once it is clearly short of it.
    @Test func theToolbarChangesOnceForAFingerWaveringNearHalfway() {
        var showingOpen = false
        var changes = 0
        for translation: CGFloat in [120, 160, 140, 165, 145, 200, 170, 140, 155, 130, 160, 100, 140] {
            let showsOpen = Self.opening.toolbarShowsOpen(translation: translation, showingOpen: showingOpen)
            if showsOpen != showingOpen { changes += 1 }
            showingOpen = showsOpen
        }
        // Open past 180 of 300, then closed below 120 of 300.
        #expect(changes == 2)
        #expect(!showingOpen)
    }

    @Test func aClosingDragChangesTheToolbarAsAnOpeningOneDoes() {
        #expect(Self.closing.toolbarShowsOpen(translation: -140, showingOpen: true))
        #expect(!Self.closing.toolbarShowsOpen(translation: -200, showingOpen: true))
        #expect(!Self.closing.toolbarShowsOpen(translation: -140, showingOpen: false))
        #expect(Self.closing.toolbarShowsOpen(translation: -100, showingOpen: false))
    }

    @MainActor @Test func cancelingADragRestoresTheToolbarAndIgnoresALateRelease() {
        let sidebar = SidebarState()
        sidebar.beginDrag(travel: Self.travel)
        sidebar.moveDrag(translation: Self.travel)
        #expect(sidebar.isShown && sidebar.toolbarShowsOpen && !sidebar.isOpen)
        sidebar.resetDrag()
        sidebar.endDrag(translation: Self.travel, velocity: Self.flick)
        #expect(!sidebar.isShown && !sidebar.toolbarShowsOpen && !sidebar.isOpen)

        sidebar.setOpen(true)
        sidebar.beginDrag(travel: Self.travel)
        sidebar.moveDrag(translation: -Self.travel)
        #expect(!sidebar.toolbarShowsOpen && sidebar.isOpen)
        sidebar.close()
        sidebar.endDrag(translation: 0, velocity: Self.flick)
        #expect(!sidebar.isShown && !sidebar.toolbarShowsOpen && !sidebar.isOpen)
    }

    @MainActor @Test(arguments: [true, false])
    func anOverlayOrFoldKeepsTheChatStillDuringADrag(overlaysChat: Bool) {
        let fold = CGRect(x: 400, y: 0, width: 12, height: 700)
        let sidebar = SidebarState()
        let layout = SidebarLayout(sidebar: sidebar, overlaysChat: overlaysChat, verticalFold: fold)
        let inset: CGFloat = 20
        let travel = layout.sidebarTravel(leadingInset: inset)
        let leadingEdge: CGFloat = overlaysChat ? 0 : fold.maxX
        #expect(layout.shownSidebarWidth == (overlaysChat ? Constants.Sidebar.width : fold.minX))
        #expect(layout.sidebarOffset(travel: travel) + layout.shownSidebarWidth < -inset)
        sidebar.beginDrag(travel: travel)
        sidebar.moveDrag(translation: travel / 2)
        #expect(layout.sidebarOffset(travel: travel) == -travel / 2)
        #expect(layout.chatLeadingEdge == leadingEdge)
        #expect(layout.chatDragShift(travel: travel) == 0)
        sidebar.endDrag(translation: travel, velocity: 0)
        #expect(layout.sidebarOffset(travel: travel) == 0)
        #expect(layout.chatLeadingEdge == leadingEdge)
    }

    private struct Transcript: UIViewRepresentable {
        let table: MessageListTableView

        func makeUIView(context: Context) -> MessageListTableView { table }
        func updateUIView(_ table: MessageListTableView, context: Context) {}
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func aChatBesideTheSidebarLaysOutOnlyAtItsFinalWidths() async throws {
        let sidebar = SidebarState()
        let layout = SidebarLayout(sidebar: sidebar, overlaysChat: false, verticalFold: nil)
        let fullWidth = layout.shownSidebarWidth * 2
        let table = MessageListTableView(frame: .zero, style: .plain)
        let panes = layout.panes(chat: Transcript(table: table), panel: Color.gray, changes: ChangesWhileShown(), dismissKeyboard: {})
            .frame(width: fullWidth)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: panes)
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try #require(table.bounds.width == fullWidth)
        let (widths, sizes) = AsyncStream<CGFloat>.makeStream()
        table.onWidthChange = { sizes.yield(table.bounds.width) }
        defer {
            table.onWidthChange = nil
            sizes.finish()
        }
        var measured = widths.makeAsyncIterator()
        sidebar.setOpen(true)
        #expect(await measured.next() == fullWidth - layout.shownSidebarWidth)
        sidebar.close()
        #expect(await measured.next() == fullWidth)
    }

    @Test func theSidebarFollowsTheFingerAsFarAsOpenOrClosed() {
        #expect(Self.opening.offset(translation: 80) == 80)
        #expect(Self.opening.offset(translation: -40) == 0)
        #expect(Self.opening.offset(translation: 380) == Self.travel)
        #expect(Self.closing.offset(translation: -80) == -80)
        #expect(Self.closing.offset(translation: 40) == 0)
        #expect(Self.closing.offset(translation: -380) == -Self.travel)
    }

    @Test func aShortFlickOpensTheSidebar() {
        #expect(Self.opening.endsOpen(translation: 30, velocity: Self.flick))
    }

    @Test func aSlowDragPastHalfwayOpensTheSidebar() {
        #expect(Self.opening.endsOpen(translation: 170, velocity: Self.slow))
    }

    @Test func aSlowDragShortOfHalfwayLeavesTheSidebarClosed() {
        #expect(!Self.opening.endsOpen(translation: 130, velocity: Self.slow))
    }

    @Test func aFlickBackLeavesTheSidebarClosedHoweverFarItWasDragged() {
        #expect(!Self.opening.endsOpen(translation: 220, velocity: -Self.flick))
    }

    @Test func closingMirrorsOpening() {
        #expect(!Self.closing.endsOpen(translation: -30, velocity: -Self.flick))
        #expect(!Self.closing.endsOpen(translation: -170, velocity: -Self.slow))
        #expect(Self.closing.endsOpen(translation: -130, velocity: -Self.slow))
        #expect(Self.closing.endsOpen(translation: -220, velocity: Self.flick))
    }

    @Test func theSidebarSetsOffAtTheFingersSpeed() {
        // Opening from 100 points, with 200 to go at 400 points a second.
        #expect(Self.opening.settleVelocity(translation: 100, velocity: 400) == 2)
        // Falling back closed from 100 points, moving back at 200 points a
        // second: toward where it settles, so ahead.
        #expect(Self.opening.settleVelocity(translation: 100, velocity: -200) == 2)
    }

    @Test func aSidebarAlreadyWhereItSettlesSetsOffStill() {
        #expect(Self.opening.settleVelocity(translation: 400, velocity: Self.flick) == 0)
    }

    @Test func aHardFlickNearTheEndSettlesWithoutOvershooting() {
        let velocity = Self.opening.settleVelocity(translation: 290, velocity: 3_000)
        #expect(velocity > 0)
        // How far along the spring takes the sidebar, as a share of its way
        // to go, over twice the time the spring takes.
        let samples = 200
        let furthest = (0...samples).map { sample in
            SidebarDrag.settleSpring.value(
                target: 1.0,
                initialVelocity: velocity,
                time: SidebarDrag.settleSpring.duration * 2 * Double(sample) / Double(samples)
            )
        }.max() ?? 0
        // What floating point can leave past the end.
        let rounding = 1e-9
        #expect(furthest <= 1 + rounding)
    }
}
