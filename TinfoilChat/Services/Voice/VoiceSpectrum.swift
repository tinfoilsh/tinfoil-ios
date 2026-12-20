import Accelerate
import Foundation

/// The eight bands of the web voice display, measured on the PCM already
/// crossing the client. Each voice follows its own recent peak.
@MainActor
struct VoiceSpectrum {
    typealias Levels = SIMD8<Float>
    private typealias Settings = Constants.Voice.Spectrum
    private static let transform = try? vDSP.DiscreteFourierTransform(
        count: Settings.windowSamples, direction: .forward, transformType: .complexComplex, ofType: Float.self
    )
    private static let window = vDSP.window(
        ofType: Float.self, usingSequence: .blackman, count: Settings.windowSamples, isHalfWindow: false
    )
    private static let zeros = [Float](repeating: 0, count: Settings.windowSamples)

    private let bins: [Int]
    private let decay: Float
    private let release: Float
    private var peak = Settings.roomDB
    private var pending: [Float] = []
    private(set) var levels = Levels.zero

    init(sampleRate: Double) {
        let seconds = Double(Settings.windowSamples) / sampleRate
        bins = Settings.bandEdgesHz.map { Int(($0 * seconds).rounded()) }
        decay = Settings.peakDecayDBPerSecond * Float(seconds)
        release = Float(exp(-seconds / Settings.releaseSeconds))
    }

    mutating func capture(_ bytes: Data) {
        let samples = bytes.withUnsafeBytes {
            vDSP.integerToFloatingPoint($0.bindMemory(to: Int16.self), floatingPointType: Float.self)
        }
        append(vDSP.divide(samples, Constants.Speech.pcmScale))
    }

    mutating func append(_ samples: [Float], onWindow: (Levels) -> Void = { _ in }) {
        guard let transform = Self.transform else { return }
        var remaining = samples[...]
        while !remaining.isEmpty {
            let part = remaining.prefix(Settings.windowSamples - pending.count)
            pending.append(contentsOf: part)
            remaining = remaining.dropFirst(part.count)
            guard pending.count == Settings.windowSamples else { return }

            let spectrum = transform.transform(real: vDSP.multiply(pending, Self.window), imaginary: Self.zeros)
            pending.removeAll(keepingCapacity: true)
            let power = vDSP.add(vDSP.square(spectrum.real), vDSP.square(spectrum.imaginary))
            var bands = Levels.zero
            for band in bands.indices {
                let loudest = vDSP.maximum(power[bins[band]..<bins[band + 1]])
                bands[band] = 10 * log10(loudest / Float(Settings.windowSamples * Settings.windowSamples))
            }
            let now = bands.max()
            peak = max(Settings.roomDB, peak - decay, now)
            let voice = min(1, max(0, (now - Settings.roomDB) / Settings.roomFadeDB))
            for band in bands.indices {
                let strength = voice * max(0, 1 + (bands[band] - peak) / Settings.spanDB)
                levels[band] = max(strength, levels[band] * release)
            }
            onWindow(levels)
        }
    }
}

/// Reply packets can arrive well ahead of the speaker. Keep only the band
/// levels for each window and select them with the transcript's playhead.
@MainActor
struct VoicePlaybackSpectrum {
    private var spectrum = VoiceSpectrum(sampleRate: Constants.Voice.outputRate)
    private var windows: [VoiceSpectrum.Levels] = []

    mutating func schedule(_ samples: [Float]) {
        spectrum.append(samples) { windows.append($0) }
    }

    func levels(at sample: Int64) -> VoiceSpectrum.Levels {
        let index = Int(sample) / Constants.Voice.Spectrum.windowSamples
        return windows.indices.contains(index) ? windows[index] : .zero
    }
}
