import Foundation
import Testing
@testable import TinfoilChat

@Suite("Prompt injection status aggregation")
struct PromptInjectionStatusTests {
    private static func source(
        url: String = "https://tinfoil.sh",
        title: String = "Tinfoil",
        check: PromptInjectionCheckStatus? = .passed
    ) -> WebSearchSource {
        WebSearchSource(id: url, title: title, url: url, injectionCheck: check)
    }

    private static func search(
        id: String = "s1",
        status: WebSearchStatus = .completed,
        sources: [WebSearchSource] = [source()],
        promptInjection: PromptInjectionSummary? = PromptInjectionSummary(status: .passed, passed: 1)
    ) -> WebSearchInstance {
        WebSearchInstance(
            id: id,
            query: "tinfoil",
            status: status,
            sources: sources,
            promptInjection: promptInjection
        )
    }

    private static func fetch(
        id: String = "f1",
        url: String = "https://tinfoil.sh/docs",
        status: URLFetchStatus = .completed,
        check: PromptInjectionCheckStatus? = .passed
    ) -> URLFetchState {
        URLFetchState(id: id, url: url, status: status, injectionCheck: check)
    }

    @Test func evaluatesIndividualSearchOutcomes() {
        #expect(searchInjectionStatus(for: Self.search()) == .passed)
        #expect(searchInjectionStatus(for: Self.search(status: .searching)) == nil)
        #expect(searchInjectionStatus(for: Self.search(status: .blocked, sources: [], promptInjection: PromptInjectionSummary(status: .blocked, blocked: 2))) == .blocked)
        #expect(searchInjectionStatus(for: Self.search(status: .failed, sources: [], promptInjection: PromptInjectionSummary(status: .unavailable))) == .unavailable)
        #expect(searchInjectionStatus(for: Self.search(promptInjection: PromptInjectionSummary(status: .passed, passed: 1, blocked: 1))) == .blocked)
        #expect(searchInjectionStatus(for: Self.search(promptInjection: PromptInjectionSummary(status: .passed, passed: 0))) == nil)
        #expect(searchInjectionStatus(for: Self.search(sources: [Self.source(check: .disabled)], promptInjection: PromptInjectionSummary(status: .disabled))) == nil)
        #expect(searchInjectionStatus(for: Self.search(sources: [Self.source(check: .passed)], promptInjection: nil)) == .passed)
        #expect(searchInjectionStatus(for: Self.search(sources: [Self.source(check: nil)], promptInjection: nil)) == nil)
    }

    @Test func evaluatesIndividualFetchOutcomes() {
        #expect(fetchInjectionStatus(for: Self.fetch()) == .passed)
        #expect(fetchInjectionStatus(for: Self.fetch(status: .fetching, check: nil)) == nil)
        #expect(fetchInjectionStatus(for: Self.fetch(status: .blocked, check: .blocked)) == .blocked)
        #expect(fetchInjectionStatus(for: Self.fetch(status: .failed, check: .unavailable)) == .unavailable)
        #expect(fetchInjectionStatus(for: Self.fetch(status: .failed, check: nil)) == nil)
        #expect(fetchInjectionStatus(for: Self.fetch(status: .completed, check: nil)) == nil)
        #expect(fetchInjectionStatus(for: Self.fetch(status: .completed, check: .disabled)) == nil)
    }

    @Test func requiresAllSettledContentToPassForUniformGroupPass() {
        #expect(areAllSearchesPassed([Self.search(id: "s1"), Self.search(id: "s2")]))
        #expect(!areAllSearchesPassed([Self.search(id: "s1"), Self.search(id: "s2", status: .searching)]))
        #expect(!areAllSearchesPassed([Self.search(id: "s1"), Self.search(id: "s2", status: .blocked, sources: [], promptInjection: PromptInjectionSummary(status: .blocked, blocked: 1))]))
        #expect(!areAllSearchesPassed([Self.search(id: "s1"), Self.search(id: "s2", sources: [Self.source(check: nil)], promptInjection: nil)]))

        #expect(areAllFetchesPassed([Self.fetch(id: "f1"), Self.fetch(id: "f2", status: .failed, check: nil)]))
        #expect(!areAllFetchesPassed([Self.fetch(id: "f1"), Self.fetch(id: "f2", status: .completed, check: nil)]))
        #expect(!areAllFetchesPassed([Self.fetch(id: "f1"), Self.fetch(id: "f2", status: .blocked, check: .blocked)]))
        #expect(!areAllFetchesPassed([Self.fetch(id: "f1"), Self.fetch(id: "f2", status: .failed, check: .unavailable)]))
    }

    @Test func summarizesWorkRunOnceSettledAndSurfacesBlockedOrUnavailable() {
        let passedSteps: [WorkStep] = [
            .thinking(content: "Plan", isThinking: false, duration: 1.0, startedAt: nil),
            .webSearches([Self.search(id: "s1"), Self.search(id: "s2")]),
            .urlFetches([Self.fetch(id: "f1")]),
        ]
        #expect(summarizeWorkStepsInjection(passedSteps, isActive: true) == nil)
        #expect(summarizeWorkStepsInjection(passedSteps, isActive: false) == .passed)

        let plugin = WorkStep.connectorCall(ConnectorCallState(
            id: "read", connectorId: "docs", connectorName: "Docs", connectorURL: "https://docs.example.test/mcp",
            tool: "read", status: .completed
        ))
        #expect(summarizeWorkStepsInjection(passedSteps + [plugin], isActive: false) == nil)

        let blockedSteps: [WorkStep] = [
            .webSearches([Self.search(id: "s1")]),
            .urlFetches([Self.fetch(id: "f1"), Self.fetch(id: "f2", status: .blocked, check: .blocked)]),
        ]
        #expect(summarizeWorkStepsInjection(blockedSteps, isActive: false) == .blocked)
        #expect(summarizeWorkStepsInjection(blockedSteps + [plugin], isActive: false) == .blocked)

        let unavailableSteps: [WorkStep] = [
            .thinking(content: "Check", isThinking: false, duration: 1.0, startedAt: nil),
            .urlFetches([Self.fetch(id: "f1", status: .failed, check: .unavailable)]),
        ]
        #expect(summarizeWorkStepsInjection(unavailableSteps, isActive: false) == .unavailable)

        let disabledSteps: [WorkStep] = [
            .webSearches([Self.search(sources: [Self.source(check: .disabled)], promptInjection: PromptInjectionSummary(status: .disabled))]),
        ]
        #expect(summarizeWorkStepsInjection(disabledSteps, isActive: false) == nil)
    }
}
