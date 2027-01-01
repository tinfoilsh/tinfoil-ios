import SwiftUI
import TinfoilIcons
import UIKit

enum EmptyChatGestureMath {
    enum Axis: Equatable {
        case verticalVoice
        case horizontalTemporary
    }

    static func classifyAxis(
        translation: CGPoint,
        velocity: CGPoint,
        canPullForVoice: Bool,
        canSwipeTemporary: Bool
    ) -> Axis? {
        let vector = (abs(translation.x) + abs(translation.y) > 0) ? translation : velocity
        if abs(vector.y) > abs(vector.x) {
            return vector.y > 0 && canPullForVoice ? .verticalVoice : nil
        }
        return vector.x < 0 && canSwipeTemporary ? .horizontalTemporary : nil
    }

    static func rubberBand(_ distance: CGFloat, limit: CGFloat = Constants.EmptyChatGestures.rubberBandLimit) -> CGFloat {
        guard limit > 0, distance != 0 else { return 0 }
        let sign: CGFloat = distance >= 0 ? 1 : -1
        let magnitude = abs(distance)
        let damped = limit * (1 - 1 / (1 + (magnitude * Constants.EmptyChatGestures.rubberBandCoefficient) / limit))
        return sign * damped
    }

    static func voicePullProgress(translationY: CGFloat) -> CGFloat {
        let net = max(0, translationY - Constants.EmptyChatGestures.voicePullDeadZone)
        return min(1, net / Constants.EmptyChatGestures.voicePullActivationDistance)
    }

    static func shouldActivateVoiceOnRelease(translationY: CGFloat) -> Bool {
        voicePullProgress(translationY: translationY) >= 1
    }

    static func temporarySweepProgress(translationX: CGFloat, containerWidth: CGFloat) -> CGFloat {
        let leftward = max(0, -translationX)
        let span = max(
            Constants.EmptyChatGestures.temporarySwipeActivationDistance,
            containerWidth * Constants.EmptyChatGestures.temporarySwipeWidthFraction
        )
        return min(1, leftward / span)
    }

    static func shouldToggleTemporaryOnRelease(translationX: CGFloat, velocityX: CGFloat) -> Bool {
        if velocityX > Constants.EmptyChatGestures.temporaryCancelVelocity {
            return false
        }
        let leftward = -translationX
        if leftward >= Constants.EmptyChatGestures.temporarySwipeActivationDistance {
            return true
        }
        return leftward >= Constants.EmptyChatGestures.temporaryFlickMinDistance
            && -velocityX >= Constants.EmptyChatGestures.temporaryFlickVelocity
    }

    static func clampedAnchorY(locationY: CGFloat, height: CGFloat) -> CGFloat {
        guard height > 0 else { return 0.5 }
        return min(
            Constants.EmptyChatGestures.clothMaxAnchorY,
            max(Constants.EmptyChatGestures.clothMinAnchorY, locationY / height)
        )
    }
}

struct ClothSweepShape: Shape {
    var leadingFraction: CGFloat
    var bowFraction: CGFloat
    let anchorYFraction: CGFloat
    let edgeOnly: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(leadingFraction, bowFraction) }
        set {
            leadingFraction = newValue.first
            bowFraction = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        let baseX = width * leadingFraction
        let bow = width * bowFraction
        let cornerLag = bow * Constants.EmptyChatGestures.clothCornerLag

        let topX = min(width, max(0, baseX + cornerLag))
        let bottomX = min(width, max(0, baseX + cornerLag))
        let apexX = min(width, max(0, baseX - bow))
        let apexY = height * anchorYFraction

        var path = Path()
        path.move(to: CGPoint(x: topX, y: 0))
        path.addCurve(
            to: CGPoint(x: apexX, y: apexY),
            control1: CGPoint(x: topX, y: apexY * 0.45),
            control2: CGPoint(x: apexX, y: apexY * 0.65)
        )
        path.addCurve(
            to: CGPoint(x: bottomX, y: height),
            control1: CGPoint(x: apexX, y: apexY + (height - apexY) * 0.35),
            control2: CGPoint(x: bottomX, y: apexY + (height - apexY) * 0.55)
        )
        if !edgeOnly {
            path.addLine(to: CGPoint(x: width, y: height))
            path.addLine(to: CGPoint(x: width, y: 0))
            path.closeSubpath()
        }
        return path
    }
}

struct EmptyChatStageView: View {
    private typealias Gestures = Constants.EmptyChatGestures
    @ObservedObject var authManager: AuthManager
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    let isDarkMode: Bool
    let isSidebarShown: Bool
    let onToggleTemporaryMode: () -> Void

    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var activeAxis: EmptyChatGestureMath.Axis?
    @State private var dragTranslation: CGSize = .zero
    @State private var voicePullArmed = false
    @State private var temporarySweepArmed = false
    @State private var clothLeadingFraction: CGFloat = 1
    @State private var clothBowFraction: CGFloat = 0
    @State private var clothAnchorY: CGFloat = 0.5
    @State private var clothTargetTemporary: Bool?
    @State private var clothSweepTask: Task<Void, Never>?

    private var canPullForVoice: Bool {
        viewModel.messages.isEmpty
            && !viewModel.isLoading
            && viewModel.canRequestVoice
            && viewModel.voiceSetup == nil
            && viewModel.voiceStatus == nil
            && !isSidebarShown
            && clothTargetTemporary == nil
    }

    private var canSwipeTemporary: Bool {
        authManager.isAuthenticated
            && viewModel.activeProject == nil
            && viewModel.messages.isEmpty
            && viewModel.canUseCurrentChatActions
            && !viewModel.isSavingTemporaryChat
            && viewModel.voiceStatus == nil
            && !isSidebarShown
            && clothTargetTemporary == nil
    }

    private var greetingOffset: CGSize {
        guard !reduceMotion else { return .zero }
        switch activeAxis {
        case .verticalVoice:
            return CGSize(width: 0, height: EmptyChatGestureMath.rubberBand(max(0, dragTranslation.height)))
        case .horizontalTemporary:
            return CGSize(width: EmptyChatGestureMath.rubberBand(min(0, dragTranslation.width)), height: 0)
        case nil:
            return .zero
        }
    }

    private var voicePullProgress: CGFloat {
        guard activeAxis == .verticalVoice else { return 0 }
        return EmptyChatGestureMath.voicePullProgress(translationY: dragTranslation.height)
    }

    private var topBarClearance: CGFloat {
        let windowTopInset = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .safeAreaInsets.top ?? 0
        return windowTopInset + Gestures.navigationBarHeight
    }

    var body: some View {
        GeometryReader { proxy in
            let stageSize = proxy.size
            let topInset = topBarClearance
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismissKeyboard)

                ZStack {
                    if let status = viewModel.voiceStatus {
                        let call = viewModel.session?.voice
                        VoiceEmptyWaveformView(
                            status: status,
                            microphoneMuted: call?.microphoneMuted == true,
                            levels: { call?.levels ?? .zero }
                        )
                        .transition(VoiceTransition.rise(reduceMotion: reduceMotion))
                    } else {
                        WelcomeView(
                            authManager: authManager,
                            isTemporaryMode: viewModel.isTemporaryMode
                        )
                        .frame(maxWidth: Constants.UI.messageColumnMaxWidth)
                        .offset(greetingOffset)
                        .transition(.opacity)
                    }

                    if activeAxis == .verticalVoice && dragTranslation.height > 2 {
                        voicePullIndicator
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
                .padding(.top, min(topInset, stageSize.height * 0.25))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if canSwipeTemporary && activeAxis == nil {
                        Text(viewModel.isTemporaryMode ? Gestures.temporarySwipeOffHint : Gestures.temporarySwipeOnHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, Gestures.swipeHintHorizontalPadding)
                            .padding(.bottom, Gestures.swipeHintBottomPadding)
                            .allowsHitTesting(false)
                    }
                }

                if let targetTemporary = clothTargetTemporary ?? (activeAxis == .horizontalTemporary ? !viewModel.isTemporaryMode : nil) {
                    clothOverlay(targetTemporary: targetTemporary, size: stageSize)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .gesture(EmptyChatPanGesture(
                canPullForVoice: viewModel.voiceStatus == nil && canPullForVoice,
                canSwipeTemporary: viewModel.voiceStatus == nil && canSwipeTemporary,
                onBegan: { axis, location in
                    beginPan(axis: axis, location: location, size: stageSize)
                },
                onChanged: { axis, translation, location in
                    updatePan(axis: axis, translation: translation, location: location, size: stageSize)
                },
                onEnded: { axis, translation, velocity in
                    endPan(axis: axis, translation: translation, velocity: velocity, size: stageSize)
                }
            ))
            .animation(VoiceTransition.animation(reduceMotion: reduceMotion), value: viewModel.voiceStatus != nil)
            .onDisappear {
                clothSweepTask?.cancel()
                clothSweepTask = nil
            }
        }
    }

    private var voicePullIndicator: some View {
        let progress = voicePullProgress
        let isReady = progress >= 1
        let drop = reduceMotion ? 0 : EmptyChatGestureMath.rubberBand(dragTranslation.height, limit: Gestures.voiceRingMaxDrop)
        return ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.14), lineWidth: Gestures.voiceRingStrokeWidth)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    isReady ? accent.highlight : Color.primary.opacity(0.75),
                    style: StrokeStyle(lineWidth: Gestures.voiceRingStrokeWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            Image(tinfoil: .soundWave)
                .font(.system(size: Gestures.voiceRingIconSize, weight: .semibold))
                .foregroundStyle(isReady ? accent.highlight : Color.secondary)
                .scaleEffect(isReady ? 1.06 : (0.88 + 0.12 * progress))
        }
        .frame(width: Gestures.voiceRingDiameter, height: Gestures.voiceRingDiameter)
        .background(.ultraThinMaterial, in: Circle())
        .opacity(min(1, Double(dragTranslation.height) / 18))
        .padding(.top, Gestures.voiceRingTopPadding + drop)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func clothOverlay(targetTemporary: Bool, size: CGSize) -> some View {
        let fill = Color.chatBackground(isDarkMode: isDarkMode, isTemporary: targetTemporary)
        let apexX = max(0, size.width * (clothLeadingFraction - clothBowFraction))
        let iconProgress = min(1, max(0, (1 - clothLeadingFraction) / 0.25))
        return ZStack(alignment: .topLeading) {
            ClothSweepShape(
                leadingFraction: clothLeadingFraction,
                bowFraction: reduceMotion ? 0 : clothBowFraction,
                anchorYFraction: clothAnchorY,
                edgeOnly: false
            )
            .fill(fill)
            .shadow(
                color: Color.black.opacity(isDarkMode ? Gestures.clothShadowOpacity * 2.2 : Gestures.clothShadowOpacity),
                radius: 14,
                x: -6,
                y: 0
            )

            ClothSweepShape(
                leadingFraction: clothLeadingFraction,
                bowFraction: reduceMotion ? 0 : clothBowFraction,
                anchorYFraction: clothAnchorY,
                edgeOnly: true
            )
            .stroke(
                Color.primary.opacity(isDarkMode ? 0.14 : 0.08),
                lineWidth: Gestures.clothSeamLineWidth
            )

            if clothTargetTemporary == nil && iconProgress > 0.05 {
                Image(tinfoil: targetTemporary ? .ghostFilled : .ghost)
                    .font(.system(size: Gestures.clothGhostIconSize, weight: .semibold))
                    .foregroundStyle(targetTemporary ? accent.highlight : Color.secondary)
                    .opacity(Double(iconProgress))
                    .scaleEffect(temporarySweepArmed ? 1.08 : 0.92)
                    .position(
                        x: min(size.width - Gestures.clothGhostInset, apexX + Gestures.clothGhostInset),
                        y: size.height * clothAnchorY
                    )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func beginPan(axis: EmptyChatGestureMath.Axis, location: CGPoint, size: CGSize) {
        clothSweepTask?.cancel()
        clothSweepTask = nil
        activeAxis = axis
        dragTranslation = .zero
        voicePullArmed = false
        temporarySweepArmed = false
        if axis == .horizontalTemporary {
            clothAnchorY = EmptyChatGestureMath.clampedAnchorY(locationY: location.y, height: size.height)
            clothLeadingFraction = 1
            clothBowFraction = 0
        }
    }

    private func updatePan(
        axis: EmptyChatGestureMath.Axis,
        translation: CGPoint,
        location: CGPoint,
        size: CGSize
    ) {
        guard activeAxis == axis else { return }
        dragTranslation = CGSize(width: translation.x, height: translation.y)

        switch axis {
        case .verticalVoice:
            let armed = EmptyChatGestureMath.shouldActivateVoiceOnRelease(translationY: translation.y)
            if armed != voicePullArmed {
                voicePullArmed = armed
                HapticFeedback.trigger(.selection)
            }
        case .horizontalTemporary:
            clothAnchorY = EmptyChatGestureMath.clampedAnchorY(locationY: location.y, height: size.height)
            let progress = EmptyChatGestureMath.temporarySweepProgress(
                translationX: translation.x,
                containerWidth: size.width
            )
            clothLeadingFraction = 1 - progress * Gestures.clothDragCoverage
            clothBowFraction = sin(progress * .pi * 0.65) * Gestures.clothMaxBowFraction
            let armed = -translation.x >= Gestures.temporarySwipeActivationDistance
            if armed != temporarySweepArmed {
                temporarySweepArmed = armed
                HapticFeedback.trigger(.selection)
            }
        }
    }

    @discardableResult
    static func triggerVoicePullOnRelease(
        translationY: CGFloat,
        messages: [Message],
        isLoading: Bool,
        viewModel: TinfoilChat.ChatViewModel
    ) -> Bool {
        guard EmptyChatGestureMath.shouldActivateVoiceOnRelease(translationY: translationY),
              messages.isEmpty,
              !isLoading,
              viewModel.messages.isEmpty,
              viewModel.canRequestVoice,
              viewModel.voiceSetup == nil,
              viewModel.voiceStatus == nil else {
            return false
        }
        HapticFeedback.trigger(.impact(.medium))
        viewModel.requestVoice()
        return true
    }

    private func endPan(
        axis: EmptyChatGestureMath.Axis,
        translation: CGPoint,
        velocity: CGPoint,
        size: CGSize
    ) {
        guard activeAxis == axis else { return }
        switch axis {
        case .verticalVoice:
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                activeAxis = nil
                dragTranslation = .zero
                voicePullArmed = false
            }
            if clothTargetTemporary == nil {
                Self.triggerVoicePullOnRelease(
                    translationY: translation.y,
                    messages: viewModel.messages,
                    isLoading: viewModel.isLoading,
                    viewModel: viewModel
                )
            }

        case .horizontalTemporary:
            let shouldToggle = EmptyChatGestureMath.shouldToggleTemporaryOnRelease(
                translationX: translation.x,
                velocityX: velocity.x
            )
            activeAxis = nil
            temporarySweepArmed = false
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                dragTranslation = .zero
            }

            if shouldToggle {
                let target = !viewModel.isTemporaryMode
                let sameOpenChat = viewModel.session?.controller.track() ?? { false }
                if reduceMotion {
                    clothLeadingFraction = 1
                    clothBowFraction = 0
                    clothTargetTemporary = nil
                    if sameOpenChat() && viewModel.isTemporaryMode != target {
                        onToggleTemporaryMode()
                    }
                    return
                }
                clothTargetTemporary = target
                withAnimation(.easeOut(duration: Gestures.clothCompleteDuration)) {
                    clothLeadingFraction = 0
                    clothBowFraction = 0
                }
                clothSweepTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(Gestures.clothCompleteDuration))
                    guard !Task.isCancelled else { return }
                    if sameOpenChat() && viewModel.isTemporaryMode != target {
                        onToggleTemporaryMode()
                    }
                    clothTargetTemporary = nil
                    clothLeadingFraction = 1
                    clothBowFraction = 0
                }
            } else {
                let target = !viewModel.isTemporaryMode
                clothTargetTemporary = target
                withAnimation(.spring(duration: Gestures.clothCancelDuration, bounce: 0.1)) {
                    clothLeadingFraction = 1
                    clothBowFraction = 0
                }
                clothSweepTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(Gestures.clothCancelDuration))
                    guard !Task.isCancelled else { return }
                    clothTargetTemporary = nil
                }
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private struct VoiceEmptyWaveformView: View {
    private typealias Waveform = Constants.Voice.EmptyWaveform
    let status: VoiceConversation.Status
    let microphoneMuted: Bool
    let levels: () -> VoiceSpectrum.Levels

    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let assistant = status == .thinking || status == .speaking
        let muted = !assistant && microphoneMuted
        let paused = muted || reduceMotion
        let barColor = assistant ? Color.primary : accent.highlight

        VStack(spacing: Waveform.statusSpacing) {
            TimelineView(.animation(minimumInterval: Constants.Voice.Dither.frameInterval, paused: paused)) { timeline in
                let time = paused ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let bands = paused ? .zero : levels()
                HStack(spacing: Waveform.barSpacing) {
                    ForEach(0..<Waveform.barCount, id: \.self) { index in
                        let level = barLevel(at: index, bands: bands, time: time, paused: paused)
                        Capsule()
                            .fill(barColor.opacity(muted ? Constants.Voice.Dither.mutedOpacity : 0.9))
                            .frame(
                                width: Waveform.barWidth,
                                height: Waveform.minBarHeight + (Waveform.maxBarHeight - Waveform.minBarHeight) * level
                            )
                    }
                }
                .frame(height: Waveform.frameHeight)
            }
            .accessibilityHidden(true)

            Text(muted ? "Microphone muted" : status.rawValue)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(muted ? "Voice mode, microphone muted" : "Voice mode, \(status.rawValue)")
    }

    private func barLevel(
        at index: Int,
        bands: VoiceSpectrum.Levels,
        time: TimeInterval,
        paused: Bool
    ) -> CGFloat {
        let center = Double(Waveform.barCount - 1) / 2.0
        let distanceFromCenter = abs(Double(index) - center)
        let bandIndex = min(7, Int(round(distanceFromCenter * 2)))
        let live = Double(bands[bandIndex])
        let envelope = 1.0 - (distanceFromCenter / max(1, center)) * 0.45
        let idle = paused
            ? 0.16 * envelope
            : Waveform.idleAmplitude * envelope * (0.55 + 0.45 * sin(time * Waveform.idleFrequency + Double(index) * 0.7))
        return CGFloat(min(1, max(idle, live * envelope)))
    }
}

private struct EmptyChatPanGesture: UIGestureRecognizerRepresentable {
    var canPullForVoice: Bool
    var canSwipeTemporary: Bool
    var onBegan: (_ axis: EmptyChatGestureMath.Axis, _ location: CGPoint) -> Void
    var onChanged: (_ axis: EmptyChatGestureMath.Axis, _ translation: CGPoint, _ location: CGPoint) -> Void
    var onEnded: (_ axis: EmptyChatGestureMath.Axis, _ translation: CGPoint, _ velocity: CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = true
        context.coordinator.canPullForVoice = canPullForVoice
        context.coordinator.canSwipeTemporary = canSwipeTemporary
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.canPullForVoice = canPullForVoice
        context.coordinator.canSwipeTemporary = canSwipeTemporary
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard let view = recognizer.view else { return }
        switch recognizer.state {
        case .began:
            guard let axis = context.coordinator.lockedAxis else { return }
            recognizer.setTranslation(.zero, in: view)
            onBegan(axis, recognizer.location(in: view))
        case .changed:
            guard let axis = context.coordinator.lockedAxis else { return }
            onChanged(axis, recognizer.translation(in: view), recognizer.location(in: view))
        case .ended:
            guard let axis = context.coordinator.lockedAxis else { return }
            context.coordinator.lockedAxis = nil
            onEnded(axis, recognizer.translation(in: view), recognizer.velocity(in: view))
        case .cancelled, .failed:
            if let axis = context.coordinator.lockedAxis {
                context.coordinator.lockedAxis = nil
                onEnded(axis, .zero, .zero)
            }
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canPullForVoice = false
        var canSwipeTemporary = false
        var lockedAxis: EmptyChatGestureMath.Axis?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return false }
            let axis = EmptyChatGestureMath.classifyAxis(
                translation: pan.translation(in: view),
                velocity: pan.velocity(in: view),
                canPullForVoice: canPullForVoice,
                canSwipeTemporary: canSwipeTemporary
            )
            lockedAxis = axis
            return axis != nil
        }
    }
}
