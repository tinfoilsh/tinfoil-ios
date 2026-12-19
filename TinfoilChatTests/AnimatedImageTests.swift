import Foundation
import Testing
@testable import TinfoilChat

@Suite("Animated images")
struct AnimatedImageTests {
    /// Two frames on a 2 x 2 canvas, each shown for 0.2 seconds.
    private static let blink = Data(base64Encoded: "R0lGODlhAgACAPAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQAFAAAACwAAAAAAgACAAACAoRRACH5BAAUAAAALAAAAAACAAIAgP///wAAAAIChFEAOw==")!

    @Test(.timeLimit(.minutes(1)))
    func aCanvasLargerThanTheWholeBudgetNeverPlays() async throws {
        #expect(GIFPlayback.canvasPixels(of: Self.blink) == 4)
        let budget = GIFPlaybackBudget(pixels: 3)
        #expect(await budget.reserve(4) == nil)
        var frames = 0
        for await _ in GIFPlayback.frames(in: Self.blink, budget: budget) { frames += 1 }
        #expect(frames == 0)
        #expect(budget.available == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func aGIFWaitsForPixelsAndPlaysOnceThoseAheadOfItStop() async throws {
        let budget = GIFPlaybackBudget(pixels: 100)
        var playing = await budget.reserve(60)
        #expect(playing != nil)
        let waiting = Task { await budget.reserve(50) }
        while budget.waiting == 0 { await Task.yield() }
        // A smaller canvas that fits beside the one playing does not wait.
        let beside = await budget.reserve(40)
        #expect(beside != nil)
        #expect(budget.available == 0)
        playing = nil
        let started = await waiting.value
        #expect(started?.pixels == 50)
        #expect(budget.available == 10)
        withExtendedLifetime((beside, started)) {}
    }

    @Test(.timeLimit(.minutes(1)))
    func aCanceledWaitHoldsNoPixels() async throws {
        let budget = GIFPlaybackBudget(pixels: 100)
        var playing = await budget.reserve(100)
        #expect(playing != nil)
        let waiting = Task { await budget.reserve(100) }
        while budget.waiting == 0 { await Task.yield() }
        waiting.cancel()
        #expect(await waiting.value == nil)
        #expect(budget.waiting == 0)
        playing = nil
        #expect(budget.available == 100)
        #expect(await budget.reserve(100) != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func playbackHoldsItsCanvasUntilImageIOStops() async throws {
        let budget = GIFPlaybackBudget(pixels: 4)
        let (shown, show) = AsyncStream.makeStream(of: Void.self)
        let playback = Task {
            for await _ in GIFPlayback.frames(in: Self.blink, budget: budget) { show.yield() }
        }
        var frames = shown.makeAsyncIterator()
        _ = await frames.next()
        #expect(budget.available == 0)
        playback.cancel()
        // ImageIO stops at the frame after the one showing, and only then
        // lets the canvas go.
        #expect(await budget.reserve(4) != nil)
    }
}
