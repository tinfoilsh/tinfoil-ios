import GameplayKit
import Testing
@testable import TinfoilChat

@Suite("Suggested questions")
struct SuggestedQuestionTests {
    private static let seeds: [UInt64] = Array(0..<100)

    /// Random numbers that are the same for a seed on every run.
    private struct SeededGenerator: RandomNumberGenerator {
        private let source: GKMersenneTwisterRandomSource

        init(seed: UInt64) {
            source = GKMersenneTwisterRandomSource(seed: seed)
        }

        mutating func next() -> UInt64 {
            let high = UInt64(UInt32(truncatingIfNeeded: source.nextInt()))
            let low = UInt64(UInt32(truncatingIfNeeded: source.nextInt()))
            return high << 32 | low
        }
    }

    private func selection(seed: UInt64) -> [SuggestedQuestion] {
        var generator = SeededGenerator(seed: seed)
        return SuggestedQuestion.randomSelection(using: &generator)
    }

    @Test(arguments: seeds)
    func aSelectionIsDistinctQuestionsFromTheList(seed: UInt64) {
        let picked = selection(seed: seed)

        #expect(picked.count == Constants.SuggestedQuestions.shownCount)
        #expect(Set(picked.map(\.id)).count == picked.count)
        #expect(picked.allSatisfy { SuggestedQuestion.all.contains($0) })
    }

    @Test(arguments: seeds)
    func aSelectionFollowsTheGivenRandomness(seed: UInt64) {
        #expect(selection(seed: seed) == selection(seed: seed))
    }

    @Test func everyQuestionGetsPicked() {
        let everyQuestionPicked = Set(Self.seeds.flatMap { selection(seed: $0).map(\.id) })

        #expect(everyQuestionPicked == Set(SuggestedQuestion.all.map(\.id)))
    }
}
