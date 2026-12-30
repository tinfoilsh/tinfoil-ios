import SwiftUI

@MainActor
struct SidebarLayout {
    let sidebar: SidebarState
    let overlaysChat: Bool
    let verticalFold: CGRect?

    func panes(
        chat: some View, panel: some View,
        changes: ChangesWhileShown, dismissKeyboard: @escaping () -> Void
    ) -> some View {
        GeometryReader { geometry in
            let travel = sidebarTravel(leadingInset: geometry.safeAreaInsets.leading)
            ZStack(alignment: .topLeading) {
                chat.modifier(ChatPosition(layout: self, width: geometry.size.width, travel: travel))

                panel
                    .frame(width: shownSidebarWidth)
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(Color.primary.opacity(Constants.Sidebar.borderOpacity))
                            .frame(width: Constants.Sidebar.borderWidth)
                    }
                    .modifier(SidebarPosition(layout: self, travel: travel, changes: changes))
            }
            .readsVerticalBar()
            .modifier(SidebarInteraction(layout: self, travel: travel, dismissKeyboard: dismissKeyboard))
        }
    }

    /// The fold the sidebar and the chat sit either side of, while the
    /// sidebar sits beside the chat.
    private var chatFold: CGRect? {
        overlaysChat ? nil : verticalFold
    }

    fileprivate var slidesChat: Bool {
        !overlaysChat && chatFold == nil
    }

    /// Beside a fold, the sidebar fills the page before it.
    var shownSidebarWidth: CGFloat {
        chatFold?.minX ?? Constants.Sidebar.width
    }

    /// Where the chat starts: past the sidebar while it sits open beside it,
    /// and past the fold whether or not the sidebar is open, so the chat is
    /// never split by it and stays put as the sidebar opens and closes.
    var chatLeadingEdge: CGFloat {
        if let chatFold {
            return chatFold.maxX
        }
        return !overlaysChat && sidebar.isOpen ? shownSidebarWidth : 0
    }

    /// The sidebar's horizontal offset. A closed one moves past the leading
    /// safe area too, such as a bar or the camera along that edge, so no
    /// sliver of it shows there.
    func sidebarOffset(travel: CGFloat) -> CGFloat {
        if sidebar.isOpen {
            // When open, allow dragging left
            return sidebar.dragOffset
        }
        // When closed, hide completely (extra 1pt for border)
        return -travel + sidebar.dragOffset
    }

    /// How far the sidebar moves between closed and open.
    func sidebarTravel(leadingInset: CGFloat) -> CGFloat {
        shownSidebarWidth + Constants.Sidebar.borderWidth + leadingInset
    }

    /// How far a drag moves the chat beside the sidebar: its leading edge
    /// follows the sidebar's trailing edge, and it takes its new width only
    /// once the finger lifts, so its messages are laid out again once. Past
    /// a fold, or under a sidebar that slides over it, the chat stays put.
    func chatDragShift(travel: CGFloat) -> CGFloat {
        guard slidesChat, sidebar.dragOffset != 0 else { return 0 }
        let sidebarTrailingEdge = sidebarOffset(travel: travel) + shownSidebarWidth
        return max(0, sidebarTrailingEdge) - chatLeadingEdge
    }
}

/// Read the moving offset in the modifiers so a drag leaves the chat,
/// list and navigation bar out of the per-frame updates.
private struct SidebarPosition: ViewModifier {
    let layout: SidebarLayout
    let travel: CGFloat
    let changes: ChangesWhileShown

    func body(content: Content) -> some View {
        content
            .offset(x: layout.sidebarOffset(travel: travel))
            // Moving the closed sidebar off screen does not remove it
            // from VoiceOver, which would otherwise read its sections
            // in the middle of the chat.
            .accessibilityHidden(!layout.sidebar.isOpen)
            .onChange(of: layout.sidebar.isShown, initial: true) { _, shown in
                changes.isShown = shown
            }
    }
}

private struct ChatPosition: ViewModifier {
    let layout: SidebarLayout
    let width: CGFloat
    let travel: CGFloat
    /// Keep the chat full width until the sidebar arrives, and widen it as
    /// soon as the sidebar starts closing. Animating the width would rewrap
    /// the messages at every intermediate size.
    @State private var settledOpen = false

    func body(content: Content) -> some View {
        let leadingEdge = layout.chatLeadingEdge
        let openBesideChat = layout.slidesChat && layout.sidebar.isOpen
        let inset = openBesideChat && !settledOpen ? 0 : leadingEdge
        content
            .frame(width: width - inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction(value: inset) { $0.animation = nil }
            .geometryGroup()
            .offset(x: leadingEdge + layout.chatDragShift(travel: travel))
            .transaction(value: openBesideChat) { transaction in
                guard openBesideChat else { return }
                transaction.addAnimationCompletion {
                    if layout.sidebar.isOpen { settledOpen = true }
                }
            }
            .onAppear { settledOpen = openBesideChat }
            .onChange(of: openBesideChat) { _, open in
                if !open { settledOpen = false }
            }
            // The open sidebar covers the chat when it slides over it,
            // so VoiceOver should only reach the sidebar and the
            // navigation bar.
            .accessibilityHidden(layout.sidebar.isOpen && layout.overlaysChat)
            .overlay {
                if layout.overlaysChat {
                    sidebarDimming
                }
            }
    }

    /// Dims the chat under the sidebar while it slides over it.
    private var sidebarDimming: some View {
        Color.black
            .opacity({
                // Compute overlay opacity only when the sidebar is active or being dragged
                let base = Constants.Sidebar.dimmingOpacity
                let fraction = layout.sidebar.dragOffset / travel * base
                return layout.sidebar.isOpen ? (base + fraction) : max(0, fraction)
            }())
            .ignoresSafeArea()
            // Prevent a transparent overlay from blocking taps when closed
            .allowsHitTesting(layout.sidebar.isShown)
            .onTapGesture(perform: layout.sidebar.close)
            .accessibilityHidden(true)
    }
}

private struct SidebarInteraction: ViewModifier {
    let layout: SidebarLayout
    let travel: CGFloat
    let dismissKeyboard: () -> Void

    func body(content: Content) -> some View {
        let sidebar = layout.sidebar
        content
            .gesture(SidebarDragGesture(
                isOpen: sidebar.isOpen,
                onBegan: {
                    sidebar.beginDrag(travel: travel)
                    HapticFeedback.prepare(.sidebarSettled)
                },
                onChanged: sidebar.moveDrag,
                onEnded: settleSidebarDrag
            ))
            .animation(.spring(SidebarDrag.settleSpring), value: sidebar.isOpen)
            .onChange(of: sidebar.isOpen) { _, isOpen in
                // Let SwiftUI commit the slide before UIKit lays out the keyboard.
                DispatchQueue.main.async {
                    guard sidebar.isOpen == isOpen else { return }
                    // Dismiss keyboard when opening sidebar
                    if isOpen { dismissKeyboard() }
                    guard layout.overlaysChat else { return }
                    // The overlay swaps which content VoiceOver can reach. After
                    // closing, focus starts over at the menu button instead of
                    // staying on a sidebar row that is now hidden.
                    UIAccessibility.post(
                        notification: isOpen ? .layoutChanged : .screenChanged,
                        argument: nil
                    )
                }
            }
    }

    /// Settles the sidebar open or closed as the finger lifts from a drag,
    /// setting off at the finger's speed.
    private func settleSidebarDrag(translation: CGFloat, velocity: CGFloat) {
        let sidebar = layout.sidebar
        let wasOpen = sidebar.isOpen
        sidebar.endDrag(translation: translation, velocity: velocity)
        if sidebar.isOpen != wasOpen { HapticFeedback.trigger(.sidebarSettled) }
    }
}
