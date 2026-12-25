import Testing
@testable import TinfoilChat

@MainActor
struct InlineSegmentGroupingTests {
    private func runs(
        _ segments: [MessageSegment],
        research: Bool = false,
        calls: [ConnectorCallState] = []
    ) -> [MessageView.IdentifiedInlineSegmentRun] {
        var message = Message(role: .assistant, content: "")
        message.isResearch = research
        message.webSearches = ["first", "second", "third"].map {
            WebSearchInstance(id: $0, query: "query-\($0)", status: .completed, sources: [], reason: nil)
        }
        message.urlFetches = [URLFetchState(id: "page", url: "https://example.com/page", status: .completed)]
        message.toolCalls = [GenUIToolCall(id: "widget", name: "render_chart", arguments: "{}")]
        message.connectorCalls = calls
        return MessageView.inlineSegmentRuns(from: segments, message: message)
    }

    private func call(
        _ id: String,
        status: ConnectorCallState.Status = .completed,
        approval: ConnectorCallState.Approval? = nil
    ) -> ConnectorCallState {
        ConnectorCallState(
            id: id, connectorId: "desktop", connectorName: "Desktop Commander", connectorURL: "https://mcp.example.test/mcp",
            tool: "read_process_output", title: "Read Process Output", status: status, approval: approval
        )
    }

    private func workRun(_ run: MessageView.IdentifiedInlineSegmentRun?) -> WorkRun? {
        guard case .work(let work) = run?.run else { return nil }
        return work
    }

    private func workSteps(_ run: MessageView.IdentifiedInlineSegmentRun?) -> [WorkStep]? {
        workRun(run)?.steps
    }

    @Test func collapsesSearchesAndThinkingIntoOneWorkRunAcrossWhitespace() {
        let result = runs([
            .webSearch(searchId: "first"),
            .text("\n\n"),
            .thinking(content: "Compare", isThinking: false, duration: 3),
            .webSearch(searchId: "second"),
            .thinking(content: "Verify", isThinking: true, duration: nil),
            .webSearch(searchId: "third"),
            .text("Answer"),
        ])
        #expect(result.count == 2)
        guard let steps = workSteps(result.first),
              case .text(let answer, let isTrailing) = result.last?.run else {
            Issue.record("Expected one work run followed by the answer, got \(result.map(\.id))")
            return
        }
        #expect(result.first?.id == "work:0:searches:first")
        #expect(answer == "Answer")
        #expect(isTrailing)
        #expect(steps.count == 5)
        guard case .webSearches(let a) = steps[0],
              case .thinking(let compare, let compareActive, let compareDuration, _) = steps[1],
              case .webSearches(let b) = steps[2],
              case .thinking(let verify, let verifyActive, let verifyDuration, _) = steps[3],
              case .webSearches(let c) = steps[4] else {
            Issue.record("Unexpected step shape: \(steps)")
            return
        }
        #expect(a.map(\.id) == ["first"])
        #expect(compare == "Compare")
        #expect(compareActive == false)
        #expect(compareDuration == 3)
        #expect(b.map(\.id) == ["second"])
        #expect(verify == "Verify")
        #expect(verifyActive == true)
        #expect(verifyDuration == nil)
        #expect(c.map(\.id) == ["third"])
    }

    @Test func adjacentSearchesStayMergedInsideAWorkRun() {
        let result = runs([
            .thinking(content: "Plan", isThinking: false, duration: 1),
            .webSearch(searchId: "first"),
            .webSearch(searchId: "second"),
            .urlFetch(fetchId: "page"),
        ])
        guard let steps = workSteps(result.first) else {
            Issue.record("Expected a work run, got \(result.map(\.id))")
            return
        }
        #expect(steps.count == 3)
        guard case .webSearches(let searches) = steps[1],
              case .urlFetches(let fetches) = steps[2] else {
            Issue.record("Unexpected step shape: \(steps)")
            return
        }
        #expect(searches.map(\.id) == ["first", "second"])
        #expect(fetches.map(\.id) == ["page"])
    }

    @Test func widgetsSeparateWorkRunsWhileIntermediateTextFoldsInside() {
        let withWidget = runs([.webSearch(searchId: "first"), .toolCall(toolCallId: "widget"), .webSearch(searchId: "second")])
        #expect(withWidget.count == 3)
        guard case .step(.webSearches(let before)) = withWidget[0].run,
              case .toolCall(let widget) = withWidget[1].run,
              case .step(.webSearches(let after)) = withWidget[2].run else {
            Issue.record("Expected trace, widget, trace rows, got \(withWidget.map(\.id))")
            return
        }
        #expect(before.map(\.id) == ["first"])
        #expect(widget.id == "widget")
        #expect(after.map(\.id) == ["second"])

        let withNarration = runs([
            .webSearch(searchId: "first"),
            .text("Checking another source."),
            .webSearch(searchId: "second"),
            .text("Final answer."),
        ])
        #expect(withNarration.count == 2)
        guard let steps = workSteps(withNarration.first),
              case .text(let answer, let isTrailing) = withNarration.last?.run else {
            Issue.record("Expected folded work run followed by final text, got \(withNarration.map(\.id))")
            return
        }
        #expect(answer == "Final answer.")
        #expect(isTrailing)
        #expect(steps.count == 3)
        guard case .webSearches(let first) = steps[0],
              case .note(let note) = steps[1],
              case .webSearches(let second) = steps[2] else {
            Issue.record("Unexpected step order: \(steps)")
            return
        }
        #expect(first.map(\.id) == ["first"])
        #expect(note == "Checking another source.")
        #expect(second.map(\.id) == ["second"])
    }

    @Test func repeatedCallsAndShortThoughtsCollapseWithoutLosingTheirOrder() throws {
        var start = call("start", approval: .approved)
        start.tool = "start_process"
        start.title = "Start Terminal Process"
        start.arguments = #"{"command":"pwd"}"#
        let calls = [start, call("read"), call("again")]
        let result = runs([
            .thinking(content: "Start", isThinking: false, duration: 0),
            .connectorCall(callId: "start"),
            .text("\n"),
            .thinking(content: "Check", isThinking: false, duration: 0.4),
            .connectorCall(callId: "read"),
            .connectorCall(callId: "again"),
            .text("Answer"),
        ], calls: calls)
        #expect(result.map(\.id) == ["work:0:thinking", "text:6"])
        let run = try #require(workRun(result.first))
        #expect(run.steps.map(\.id) == ["thinking", "connector:start", "thinking", "connector:read", "connector:again"])
        #expect(run.steps.compactMap(\.connector) == calls)
        #expect(run.summaryLabel == "Used Desktop Commander 3 times")
    }

    @Test func liveCallSharesTheRunAndKeepsItsIdentityWhenItFinishes() throws {
        var reading = call("read", status: .running)
        reading.startedAt = 1_000
        let segments: [MessageSegment] = [.connectorCall(callId: "read"), .connectorCall(callId: "again")]
        let lone = runs([segments[0]], calls: [reading])
        guard case .connectorCall(let card) = lone.first?.run else {
            Issue.record("Expected the single call to keep its card")
            return
        }
        #expect(card == reading)
        reading.status = .completed
        var next = call("again", status: .running)
        let live = runs(segments, calls: [reading, next])
        let active = try #require(workRun(live.first))
        #expect(live.first?.id == lone.first?.id)
        #expect(active.label(isActive: true) == WorkLabel(text: "Read Process Output · Desktop Commander", tone: .live))

        next.status = .completed
        next.endedAt = 4_000
        let finished = runs(segments, calls: [reading, next])
        let settled = try #require(workRun(finished.first))
        #expect(finished.first?.id == live.first?.id)
        #expect(settled.duration == 3)
        #expect(settled.summaryLabel == "Used Desktop Commander 2 times")
    }

    @Test func aConnectorCallStandsOnItsOwnRowUntilApproved() {
        var waiting = call("call", status: .running, approval: .pending(id: "approval", expiresAt: nil))
        let segments: [MessageSegment] = [
            .thinking(content: "Plan", isThinking: false, duration: 1),
            .webSearch(searchId: "first"),
            .connectorCall(callId: "call"),
            .webSearch(searchId: "second"),
            .urlFetch(fetchId: "page"),
        ]
        let result = runs(segments, calls: [waiting])
        #expect(result.map(\.id) == ["work:0:thinking", "connector:2:call", "work:3:searches:second"])
        guard result.count == 3,
              let before = workSteps(result[0]),
              case .connectorCall(let call) = result[1].run,
              let after = workSteps(result[2]) else {
            Issue.record("Expected a work run on each side of the call, got \(result.map(\.id))")
            return
        }
        #expect(call == waiting)
        // The steps after the call start a run of their own.
        #expect(before.map(\.id) == ["thinking", "searches:first"])
        #expect(after.map(\.id) == ["searches:second", "fetches:page"])

        waiting.approval = .approved
        let approved = runs(segments, calls: [waiting])
        #expect(approved.count == 1)
        #expect(workSteps(approved.first)?.map(\.id) == ["thinking", "searches:first", "connector:call", "searches:second", "fetches:page"])
    }

    @Test func unsuccessfulCallsRemainVisible() {
        let unsuccessful = [call("failure", status: .failed), call("declined", approval: .declined), call("expired", approval: .expired)]
        for failed in unsuccessful {
            let result = runs([.webSearch(searchId: "first"), .connectorCall(callId: failed.id)], calls: [failed])
            guard case .connectorCall(let card) = result.last?.run else {
                Issue.record("Expected a separate card for \(failed.id)")
                continue
            }
            #expect(card == failed)
        }
    }

    @Test func differentPluginsFoldIntermediateTextAndSplitAtWidgets() throws {
        var other = call("docs")
        other.connectorId = "docs"
        other.connectorName = "Docs"
        let folded = runs([
            .connectorCall(callId: "read"),
            .connectorCall(callId: "docs"),
            .text("Next"),
            .connectorCall(callId: "again"),
            .text("Done"),
        ], calls: [call("read"), other, call("again")])
        #expect(folded.count == 2)
        let first = try #require(workRun(folded.first))
        #expect(first.summaryLabel == "Made 3 calls across 2 plugins")
        #expect(first.steps.map(\.id) == ["connector:read", "connector:docs", "note", "connector:again"])

        let pending = call("wait", status: .running, approval: .pending(id: "approval", expiresAt: nil))
        let beforeApproval = runs([
            .connectorCall(callId: "read"),
            .text("Need your approval to continue."),
            .connectorCall(callId: "wait"),
        ], calls: [call("read"), pending])
        #expect(beforeApproval.map(\.id) == ["work:0:connector:read", "text:1", "connector:2:wait"])
    }

    @Test func loneTraceRowsRenderAsThemselves() {
        let thinking = runs([.thinking(content: "Plan", isThinking: false, duration: 2), .text("Answer")])
        guard case .step(.thinking(let content, let isThinking, let duration, _)) = thinking.first?.run else {
            Issue.record("Expected a plain thinking row, got \(thinking.map(\.id))")
            return
        }
        #expect(content == "Plan")
        #expect(isThinking == false)
        #expect(duration == 2)
        #expect(thinking.first?.id == "work:0:thinking")

        let fetch = runs([.text("Intro"), .urlFetch(fetchId: "page")])
        guard case .step(.urlFetches(let group)) = fetch.last?.run else {
            Issue.record("Expected a plain fetch row, got \(fetch.map(\.id))")
            return
        }
        #expect(group.map(\.id) == ["page"])
        #expect(fetch.last?.id == "work:1:fetches:page")
    }

    @Test func aResearchShowsAsAResearchRunFromItsFirstStep() {
        let lone = runs([.thinking(content: "Plan", isThinking: true, duration: nil)], research: true)
        let grown = runs([.thinking(content: "Plan", isThinking: false, duration: 1), .webSearch(searchId: "first"), .text("Report")], research: true)
        guard case .work(let first) = lone.first?.run, case .work(let research) = grown.first?.run else {
            Issue.record("Expected research runs, got \(lone.map(\.id)) and \(grown.map(\.id))")
            return
        }
        #expect(first.isResearch && research.isResearch)
        #expect(lone.first?.id == grown.first?.id)
    }

    @Test func closedEmptyThoughtDoesNotSplitOrCountAsAStep() {
        let result = runs([
            .webSearch(searchId: "first"),
            .thinking(content: "   ", isThinking: false, duration: nil),
            .webSearch(searchId: "second"),
        ])
        #expect(result.count == 1)
        guard case .step(.webSearches(let group)) = result.first?.run else {
            Issue.record("Expected the searches to merge into one row, got \(result.map(\.id))")
            return
        }
        #expect(group.map(\.id) == ["first", "second"])
    }

    @Test func openEmptyThoughtStillCountsAsAStep() {
        let result = runs([
            .webSearch(searchId: "first"),
            .thinking(content: "", isThinking: true, duration: nil),
        ])
        let steps = workSteps(result.first)
        #expect(steps?.count == 2)
        #expect(steps?.last?.isInFlight == true)
    }

    @Test func growingSearchGroupKeepsItsIdentity() {
        let first = runs([.webSearch(searchId: "first")])
        let expanded = runs([.webSearch(searchId: "first"), .webSearch(searchId: "second")])
        #expect(first.first?.id == expanded.first?.id)
    }

    @Test func loneStepKeepsItsIdentityWhenARunGrowsFromIt() {
        let lone = runs([.thinking(content: "Plan", isThinking: true, duration: nil)])
        let grown = runs([.thinking(content: "Plan", isThinking: false, duration: 1), .webSearch(searchId: "first")])
        guard case .step = lone.first?.run, case .work = grown.first?.run else {
            Issue.record("Expected a lone step growing into a run, got \(lone.map(\.id)) and \(grown.map(\.id))")
            return
        }
        #expect(lone.first?.id == grown.first?.id)
    }

    @Test func workRunKeepsItsIdentityAsStepsArrive() {
        let first = runs([.thinking(content: "Plan", isThinking: false, duration: 1), .webSearch(searchId: "first")])
        let expanded = runs([
            .thinking(content: "Plan", isThinking: false, duration: 1),
            .webSearch(searchId: "first"),
            .urlFetch(fetchId: "page"),
        ])
        #expect(first.first?.id == "work:0:thinking")
        #expect(first.first?.id == expanded.first?.id)
    }
}
