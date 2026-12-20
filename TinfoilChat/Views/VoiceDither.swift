import SwiftUI

enum VoiceTransition {
    private typealias Settings = Constants.Voice.Transition

    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: Settings.fadeDuration) : .spring(duration: Settings.duration, bounce: Settings.bounce)
    }

    static func rise(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .offset(y: Settings.rise).combined(with: .opacity)
    }
}

struct VoiceDither: View {
    private typealias Settings = Constants.Voice.Dither
    let status: VoiceConversation.Status
    let microphoneMuted: Bool
    let levels: () -> VoiceSpectrum.Levels
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let assistant = status == .thinking || status == .speaking
        let muted = !assistant && microphoneMuted
        let still = muted || reduceMotion
        let color = assistant ? Color.primary : accent.highlight
        TimelineView(.animation(minimumInterval: Settings.frameInterval, paused: still)) { timeline in
            let phase = still ? nil : timeline.date.timeIntervalSinceReferenceDate * 2 * .pi / Settings.period
            let bands = still ? .zero : levels()
            Canvas { context, size in
                let dots = Self.dots(in: size, levels: bands, phase: phase)
                context.fill(dots, with: .foreground)
            }
        }
        .foregroundStyle(LinearGradient(colors: [color.opacity(Settings.dotOpacity), color.opacity(0)], startPoint: .bottom, endPoint: .top))
        .animation(.easeInOut(duration: Constants.Voice.Transition.fadeDuration), value: assistant)
        .background(LinearGradient(colors: [.clear, accent.highlight.opacity(Settings.glowOpacity)], startPoint: .top, endPoint: .bottom))
        .opacity(muted ? Settings.mutedOpacity : 1)
        .animation(.easeInOut(duration: Constants.Voice.Transition.fadeDuration), value: muted)
        .frame(maxHeight: Settings.height)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func dots(in size: CGSize, levels: VoiceSpectrum.Levels, phase: Double?) -> Path {
        let cell = Settings.cell
        let columns = Int(ceil(size.width / cell))
        let tile = Settings.bayer.count
        let drift = Settings.drift * sin(phase ?? 0)
        var swings = levels.indices.map { Double(levels[$0]) }
        for (band, rest) in Settings.restingLevels.enumerated() {
            let offset = 2 * .pi * Double(band) / Double(Settings.restingLevels.count)
            let variation = phase.map { Settings.variation * sin($0 + offset) } ?? 0
            swings[band] = max(swings[band], rest + variation)
        }

        var path = Path()
        for column in 0..<columns {
            let along = (Double(column) + 0.5) / Double(columns)
            let angle = .pi * (along + drift * along * (1 - along))
            var wave = 0.0
            for (band, swing) in swings.enumerated() {
                let peaks = Double(band + 1)
                wave = max(wave, swing * abs(sin(peaks * angle)) / sqrt(peaks))
            }
            // Turn the web's horizontal wave up the two sides of the screen.
            let corner = pow(abs(2 * along - 1), Settings.cornerExponent)
            let reach = Settings.baseReach + Settings.cornerReach * corner + Settings.waveReach * wave
            let rows = size.height * reach / cell
            let density = Settings.restingInk + Settings.waveInk * wave + Settings.cornerInk * corner
            for row in 0..<Int(ceil(rows)) {
                let ink = density * (1 - (Double(row) + 0.5) / rows)
                let threshold = (Double(Settings.bayer[row % tile][column % tile]) + 0.5) / Double(tile * tile)
                if ink > threshold {
                    path.addRect(CGRect(x: CGFloat(column) * cell, y: size.height - CGFloat(row + 1) * cell, width: cell, height: cell))
                }
            }
        }
        return path
    }
}
