import SwiftUI
import Testing
@testable import TinfoilChat

@MainActor
struct VoiceDitherTests {
    private let window = Constants.Voice.Spectrum.windowSamples

    private func tone(_ hz: Double, rate: Double) -> [Float] {
        (0..<window).map { Float(sin(2 * .pi * hz * Double($0) / rate)) }
    }

    @Test func microphoneTracksPitchAcrossChunksAndDecaysInSilence() {
        let rate = Constants.Voice.inputRate
        var spectrum = VoiceSpectrum(sampleRate: rate)
        let samples = tone(220, rate: rate).map { Int16($0 * Float(Int16.max)) }
        let bytes = samples.withUnsafeBytes { Data($0) }
        let split = bytes.count / 2
        spectrum.capture(bytes.prefix(split))
        #expect(spectrum.levels == .zero)
        spectrum.capture(bytes.suffix(split))
        #expect(spectrum.levels[1] == 1)
        #expect(spectrum.levels[5] == 0)
        spectrum.capture(Data(count: bytes.count))
        #expect(spectrum.levels[1] > 0 && spectrum.levels[1] < 1)
    }

    @Test func replyFollowsPlaybackInsteadOfTheNetwork() {
        let rate = Constants.Voice.outputRate
        var reply = VoicePlaybackSpectrum()
        let samples = tone(140, rate: rate) + tone(2_500, rate: rate)
        let split = window + window / 2
        reply.schedule(Array(samples.prefix(split)))
        reply.schedule(Array(samples.dropFirst(split)))
        let first = reply.levels(at: Int64(window - 1))
        let second = reply.levels(at: Int64(window))
        #expect(first[0] == 1 && first[6] == 0)
        #expect(second[6] > second[0])
        #expect(second[0] < first[0])
        #expect(reply.levels(at: Int64(samples.count)) == .zero)
    }

    @Test func dotsRiseAtTheCornersAndRespondToBothPitchAndVolume() {
        let size = CGSize(width: 390, height: 340)
        let quiet = VoiceDither.dots(in: size, levels: .zero, phase: nil)
        let middle = CGRect(x: 180, y: 0, width: 30, height: size.height)
        let left = CGRect(x: 0, y: 0, width: 30, height: size.height)
        let right = left.offsetBy(dx: size.width - left.width, dy: 0)
        func top(_ path: Path, in region: CGRect) -> CGFloat {
            path.intersection(Path(region)).boundingRect.minY
        }
        let center = top(quiet, in: middle)
        #expect(quiet.boundingRect.maxY == size.height)
        #expect(top(quiet, in: left) < center && top(quiet, in: right) < center)
        var levels = VoiceSpectrum.Levels.zero
        levels[0] = 1
        let low = VoiceDither.dots(in: size, levels: levels, phase: nil)
        levels = .zero
        levels[1] = 1
        let high = VoiceDither.dots(in: size, levels: levels, phase: nil)
        #expect(top(low, in: middle) < center)
        #expect(top(low, in: middle) < top(high, in: middle))
        #expect(VoiceDither.dots(in: size, levels: .zero, phase: .pi) != quiet)
    }
}
