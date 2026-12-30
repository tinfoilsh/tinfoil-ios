import Testing
@testable import TinfoilChat

@MainActor
struct ReplyIndicatorTests {
    private func reply(_ segments: [MessageSegment], searching: Bool = false, calling: Bool = false) -> Message {
        var message = Message(role: .assistant, content: "")
        message.webSearches = [WebSearchInstance(id: "search", query: "tides", status: searching ? .searching : .completed, sources: [], reason: nil)]
        message.toolCalls = [GenUIToolCall(id: "widget", name: "render_chart", arguments: "{}")]
        message.connectorCalls = [ConnectorCallState(
            id: "call", connectorId: "connector", connectorName: "Fake", connectorURL: "https://mcp.example.test/mcp", tool: "create_page",
            title: nil, status: calling ? .running : .completed, approval: nil, startedAt: nil, endedAt: nil
        )]
        message.segments = segments
        for case .text(let text) in segments { message.content += text }
        return message
    }

    private func showsIndicator(_ message: Message) -> Bool {
        MessageView.showsIndicatorBelowReply(message, isRenderingStream: true)
    }

    @Test func showsUnderTextThatIsStreaming() {
        let message = reply([.thinking(content: "Plan", isThinking: false, duration: 2), .text("The answer")])
        #expect(showsIndicator(message))
        #expect(!MessageView.showsIndicatorBelowReply(message, isRenderingStream: false))
    }

    @Test func hidesWhileTheLatestStepShowsItIsWorking() {
        #expect(!showsIndicator(reply([.text("Intro"), .thinking(content: "Hmm", isThinking: true, duration: nil)])))
        #expect(!showsIndicator(reply([.webSearch(searchId: "search")], searching: true)))
        // A run of steps that is the latest row reads "Working" once its steps settle.
        #expect(!showsIndicator(reply([.thinking(content: "Plan", isThinking: false, duration: 2), .webSearch(searchId: "search")])))
    }

    @Test func showsUnderAStepThatSettledOnItsOwn() {
        #expect(showsIndicator(reply([.webSearch(searchId: "search")])))
        #expect(showsIndicator(reply([.text("Intro"), .thinking(content: "Plan", isThinking: false, duration: 2)])))
    }

    @Test func waitingSteerLeavesProgressInTheRunningBunkerHeader() throws {
        var message = Message(role: .assistant, content: "")
        message.bunkerSteps = [
            BunkerStepState(id: "first", tool: .remoteBash, status: .completed),
            BunkerStepState(id: "second", tool: .export, status: .running),
        ]
        message.researchSteers = [ResearchSteerState(id: "note", content: "Include the chart", isApplied: false)]
        message.segments = [.bunkerStep(stepId: "first"), .bunkerStep(stepId: "second"), .researchSteer(stepId: "note")]
        let runs = MessageView.inlineSegmentRuns(from: try #require(message.segments), message: message)
        let first = try #require(runs.first)
        guard case .work(let work) = first.run, case .steerNote = runs.last?.run else {
            Issue.record("Expected a work group followed by a steering note")
            return
        }
        #expect(MessageView.isWorkRunActive(work, id: first.id, in: runs, isRenderingStream: true))
        #expect(!MessageView.isWorkRunActive(work, id: first.id, in: runs, isRenderingStream: false))
        #expect(!showsIndicator(message))
        message.bunkerSteps[1].status = .completed
        #expect(showsIndicator(message))

        message.segments = [.bunkerStep(stepId: "second"), .researchSteer(stepId: "note")]
        message.bunkerSteps[1].status = .running
        #expect(!showsIndicator(message))
        message.bunkerSteps[1].status = .completed
        #expect(showsIndicator(message))
    }

    @Test func showsUnderAWidget() {
        #expect(showsIndicator(reply([.thinking(content: "Plan", isThinking: false, duration: 2), .toolCall(toolCallId: "widget")])))
    }

    @Test func hidesWhileAConnectorCallRunsAndShowsOnceItEnded() {
        // A call that runs, or waits for the user, says so in its own row.
        #expect(!showsIndicator(reply([.text("Intro"), .connectorCall(callId: "call")], calling: true)))
        #expect(showsIndicator(reply([.text("Intro"), .connectorCall(callId: "call")])))
    }

    @Test func leavesAReplyNothingArrivedOfToItsWaitingDots() {
        #expect(!showsIndicator(Message(role: .assistant, content: "")))
    }

    @Test func followsAReplyWithoutSegments() {
        var thinking = Message(role: .assistant, content: "")
        thinking.isThinking = true
        thinking.thoughts = "Hmm"
        #expect(!showsIndicator(thinking))

        thinking.isThinking = false
        thinking.content = "The answer"
        #expect(showsIndicator(thinking))
    }
}
