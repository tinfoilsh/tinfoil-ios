import Testing
@testable import TinfoilChat

struct SuggestedQuestionTests {
    @Test func examplePromptsAreOnlyOfferedOnMac() {
        let desktop = SuggestedQuestion.randomSelection(isOnMac: true)
        #expect(Set(desktop.map(\.id)).count == Constants.SuggestedQuestions.shownCount)
        #expect(SuggestedQuestion.randomSelection(isOnMac: false).isEmpty)
    }
}
