import Foundation
import OpenAPIRuntime
import Testing
@testable import TinfoilChat

@MainActor
struct BunkerStepTests {
    private func json(_ object: Any) throws -> Components.Schemas.Json {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(Components.Schemas.Json.self, from: data)
    }

    private func toolBlock(
        id: String,
        name: String,
        arguments: String? = nil,
        result: Components.Schemas.Json? = nil,
        startedAt: Double? = nil,
        endedAt: Double? = nil
    ) -> TimelineBlock {
        TimelineBlock(
            id: id,
            _type: .init(value1: .toolCall),
            toolCallId: id,
            name: name,
            arguments: arguments,
            complete: true,
            result: result,
            startedAt: startedAt,
            endedAt: endedAt
        )
    }

    private func assistantMessage(
        timeline: [TimelineBlock],
        isInterrupted: Bool? = nil,
        streaming: Bool = false,
        shared: Bool = false
    ) -> Message {
        let wire = HarnessMessage(
            id: "reply-1",
            role: .init(value1: .assistant),
            createdAt: "2026-12-25T00:00:00Z",
            timeline: timeline,
            isInterrupted: isInterrupted
        )
        return ChatViewMapping.message(wire, streaming: streaming, shared: shared)
    }

    @Test func mapsAllFourBunkerToolsWithStructuredDetails() throws {
        let message = assistantMessage(timeline: [
            toolBlock(
                id: "bash1",
                name: Constants.Bunker.remoteBashTool,
                arguments: #"{"script":"wc -l sales.csv","summary":"  Counting rows  "}"#,
                result: try json(["exitCode": 2, "stdout": "12\n", "stderr": "warn\n", "truncated": true]),
                startedAt: 100,
                endedAt: 200
            ),
            toolBlock(
                id: "view1",
                name: Constants.Bunker.viewImageTool,
                arguments: #"{"path":"plots/chart.png","summary":"Checking chart"}"#,
                result: try json(["path": "plots/chart.png", "fileName": "chart.png", "size": 2048, "width": 800, "height": 600, "tiles": 1]),
                startedAt: 200,
                endedAt: 300
            ),
            toolBlock(
                id: "pub1",
                name: Constants.Bunker.publishArtifactTool,
                arguments: #"{"path":"dashboard.html","title":"Q4 Dashboard","kind":"html","summary":"Publishing dashboard"}"#,
                result: try json(["artifactId": "abcdef0123456789", "title": "Q4 Dashboard", "kind": "html", "path": "dashboard.html", "size": 4096]),
                startedAt: 300,
                endedAt: 400
            ),
            toolBlock(
                id: "exp1",
                name: Constants.Bunker.exportTool,
                arguments: #"{"path":"summary.csv","summary":"Exporting CSV"}"#,
                result: try json(["attachmentId": "att_1", "fileName": "summary.csv", "size": 512]),
                startedAt: 400,
                endedAt: 500
            ),
        ])

        #expect(message.bunkerSteps.count == 4)
        #expect(message.segments == [
            .bunkerStep(stepId: "bash1"),
            .bunkerStep(stepId: "view1"),
            .bunkerStep(stepId: "pub1"),
            .bunkerStep(stepId: "exp1"),
        ])

        let bash = message.bunkerSteps[0]
        #expect(bash.tool == .remoteBash)
        #expect(bash.summary == "Counting rows")
        #expect(bash.status == .completed)
        #expect(bash.script == "wc -l sales.csv")
        #expect(bash.output == .init(exitCode: 2, stdout: "12\n", stderr: "warn\n", truncated: true))

        let view = message.bunkerSteps[1]
        #expect(view.tool == .viewImage)
        #expect(view.status == .completed)
        #expect(view.viewed == .init(fileName: "chart.png", size: 2048, width: 800, height: 600, tiles: 1))

        let pub = message.bunkerSteps[2]
        #expect(pub.tool == .publishArtifact)
        #expect(pub.status == .completed)
        #expect(pub.published == .init(artifactId: "abcdef0123456789", title: "Q4 Dashboard", kind: "html", size: 4096))

        let exp = message.bunkerSteps[3]
        #expect(exp.tool == .export)
        #expect(exp.status == .completed)
        #expect(exp.saved == .init(attachmentId: "att_1", fileName: "summary.csv", size: 512))
    }

    @Test func classifiesRunningStartingCutOffFailedAndStoppedStatuses() throws {
        let starting = assistantMessage(
            timeline: [
                toolBlock(id: "s1", name: Constants.Bunker.remoteBashTool, arguments: #"{"script":"ls","summary":"Listing files"}"#),
            ],
            streaming: true
        )
        #expect(starting.bunkerSteps.first?.status == .running)
        #expect(starting.bunkerSteps.first?.isStarting == true)

        let outcomes = assistantMessage(
            timeline: [
                toolBlock(
                    id: "timeout",
                    name: Constants.Bunker.remoteBashTool,
                    arguments: #"{"script":"sleep 999","summary":"Timed out"}"#,
                    result: try json(["exitCode": 124, "stdout": "", "stderr": "", "truncated": false])
                ),
                toolBlock(
                    id: "down",
                    name: Constants.Bunker.remoteBashTool,
                    arguments: #"{"script":"ls","summary":"Unavailable"}"#,
                    result: try json(["error": "down", "code": Constants.Bunker.unavailableCode])
                ),
                toolBlock(
                    id: "stopped_code",
                    name: Constants.Bunker.remoteBashTool,
                    arguments: #"{"script":"ls","summary":"Stopped"}"#,
                    result: try json(["error": "stopped", "code": Constants.Bunker.callStoppedCode])
                ),
                toolBlock(
                    id: "cut_by_stop",
                    name: Constants.Bunker.exportTool,
                    arguments: #"{"path":"a.csv","summary":"Cut off"}"#
                ),
            ],
            isInterrupted: true
        )
        #expect(outcomes.bunkerSteps.map(\.status) == [.failed, .failed, .stopped, .stopped])
        #expect(outcomes.bunkerSteps[1].failureCode == Constants.Bunker.unavailableCode)
        #expect(outcomes.bunkerSteps[1].failureMessage == Constants.Bunker.unavailableFailureTitle)
    }

    @Test func latestStandaloneStepKeepsTheReplyCountAfterItsTimerStops() {
        let step = WorkStep.bunkerStep(BunkerStepState(id: "export", tool: .export, status: .completed))
        var box = WorkStepBox(
            step: step, rowId: step.id, isActive: false, isDarkMode: false,
            thinkingSummary: nil, webSearchSummary: nil, runningBunkerSteps: 2, expansion: WorkStepExpansion()
        )
        #expect(box.bunkerBadgeText == "2 steps")
        box.runningBunkerSteps = 0
        #expect(box.bunkerBadgeText == nil)
    }

    @Test func foldsConsecutiveBunkerStepsIntoWorkRunAndIgnoresInPromptInjectionSummary() throws {
        let message = assistantMessage(timeline: [
            TimelineBlock(id: "th1", _type: .init(value1: .thinking), content: "Plan", complete: true, duration: 2),
            toolBlock(
                id: "b1",
                name: Constants.Bunker.remoteBashTool,
                arguments: #"{"script":"python3 plot.py","summary":"Rendering chart"}"#,
                result: try json(["exitCode": 0, "stdout": "", "stderr": "", "truncated": false])
            ),
            toolBlock(
                id: "b2",
                name: Constants.Bunker.viewImageTool,
                arguments: #"{"path":"chart.png","summary":"Checking chart"}"#,
                result: try json(["path": "chart.png", "fileName": "chart.png", "size": 1000, "width": 400, "height": 300, "tiles": 1])
            ),
            TimelineBlock(id: "c1", _type: .init(value1: .content), content: "Here is the chart."),
        ])

        let runs = MessageView.inlineSegmentRuns(from: message.segments ?? [], message: message)
        #expect(runs.count == 2)
        guard case .work(let workRun) = runs.first?.run else {
            Issue.record("Expected grouped WorkRun, got \(runs.map(\.id))")
            return
        }
        #expect(workRun.steps.count == 3)
        #expect(workRun.summaryLabel == "Thought and worked in a Tinfoil Bunker")
        #expect(summarizeWorkStepsInjection(workRun.steps, isActive: false) == nil)
    }

    @Test func preservesFailedStoppedAndSharedBunkerStepOutcomesInRunSummary() throws {
        let shared = assistantMessage(
            timeline: [
                toolBlock(id: "sh1", name: Constants.Bunker.viewImageTool, arguments: #"{"summary":"Checking chart"}"#),
                toolBlock(id: "sh2", name: Constants.Bunker.publishArtifactTool, arguments: #"{"summary":"Publishing dashboard"}"#),
            ],
            shared: true
        )
        #expect(shared.bunkerSteps.map(\.status) == [.completed, .completed])

        let failedRun = WorkRun(steps: [
            .bunkerStep(BunkerStepState(id: "f1", tool: .remoteBash, summary: "Running", status: .failed, failureCode: Constants.Bunker.unavailableCode)),
            .bunkerStep(BunkerStepState(id: "f2", tool: .export, summary: "Exporting", status: .failed, failureCode: Constants.Bunker.unavailableCode)),
        ])
        #expect(failedRun.summaryLabel == "Failed to work in a Tinfoil Bunker")
        #expect(failedRun.label(isActive: false).tone == .failed)

        let stoppedRun = WorkRun(steps: [
            .bunkerStep(BunkerStepState(id: "s1", tool: .remoteBash, summary: "Running", status: .stopped)),
            .bunkerStep(BunkerStepState(id: "s2", tool: .export, summary: "Exporting", status: .stopped)),
        ])
        #expect(stoppedRun.summaryLabel == "Stopped working in a Tinfoil Bunker")
        #expect(stoppedRun.label(isActive: false).tone == .settled)

        let retriedRun = WorkRun(steps: [
            .bunkerStep(BunkerStepState(id: "r1", tool: .remoteBash, summary: "First try", status: .failed)),
            .bunkerStep(BunkerStepState(id: "r2", tool: .remoteBash, summary: "Second try", status: .completed)),
        ])
        #expect(retriedRun.summaryLabel == "Worked in a Tinfoil Bunker")
        #expect(retriedRun.label(isActive: false).tone == .settled)

        let failedWithNote = WorkRun(steps: [
            .note("Checking the spreadsheet first."),
            .bunkerStep(BunkerStepState(id: "fn1", tool: .remoteBash, summary: "Running", status: .failed, failureCode: Constants.Bunker.unavailableCode)),
        ])
        #expect(failedWithNote.summaryLabel == "Failed to work in a Tinfoil Bunker")
        #expect(failedWithNote.label(isActive: false).tone == .failed)
    }

    @Test func foldsMidWorkNarrationBetweenBunkerStepsAndExcludesItFromVisibleResponse() throws {
        let message = assistantMessage(timeline: [
            TimelineBlock(id: "th1", _type: .init(value1: .thinking), content: "Plan charts", complete: true, duration: 2),
            toolBlock(
                id: "b1",
                name: Constants.Bunker.remoteBashTool,
                arguments: #"{"script":"python3 plot.py","summary":"Rendering charts"}"#,
                result: try json(["exitCode": 0, "stdout": "", "stderr": "", "truncated": false])
            ),
            TimelineBlock(id: "c1", _type: .init(value1: .content), content: "All six files are written. Checking renders."),
            toolBlock(
                id: "b2",
                name: Constants.Bunker.viewImageTool,
                arguments: #"{"path":"chart.png","summary":"Checking chart"}"#,
                result: try json(["path": "chart.png", "fileName": "chart.png", "size": 1000, "width": 400, "height": 300, "tiles": 1])
            ),
            TimelineBlock(id: "c2", _type: .init(value1: .content), content: "Here are your six charts."),
        ])

        let runs = MessageView.inlineSegmentRuns(from: message.segments ?? [], message: message)
        #expect(runs.count == 2)
        guard case .work(let workRun) = runs.first?.run,
              case .text(let finalAnswer, let isTrailing) = runs.last?.run else {
            Issue.record("Expected one work run followed by final answer, got \(runs.map(\.id))")
            return
        }
        #expect(workRun.summaryLabel == "Thought and worked in a Tinfoil Bunker")
        #expect(workRun.steps.map(\.id) == ["thinking", "bunker:b1", "note", "bunker:b2"])
        #expect(finalAnswer == "Here are your six charts.")
        #expect(isTrailing)
        #expect(MessageView.visibleResponseContent(for: message) == "Here are your six charts.")
        #expect(MessageView.rawResponseContent(for: message) == "All six files are written. Checking renders.Here are your six charts.")

        let onlyFolded = assistantMessage(timeline: [
            toolBlock(
                id: "b1",
                name: Constants.Bunker.remoteBashTool,
                arguments: #"{"script":"python3 plot.py","summary":"Rendering charts"}"#,
                result: try json(["exitCode": 0, "stdout": "", "stderr": "", "truncated": false])
            ),
            TimelineBlock(id: "c1", _type: .init(value1: .content), content: "Mid-work update."),
            toolBlock(
                id: "b2",
                name: Constants.Bunker.viewImageTool,
                arguments: #"{"path":"chart.png","summary":"Checking chart"}"#,
                result: try json(["path": "chart.png", "fileName": "chart.png", "size": 1000, "width": 400, "height": 300, "tiles": 1])
            ),
        ])
        #expect(MessageView.visibleResponseContent(for: onlyFolded) == "")
        #expect(MessageView.rawResponseContent(for: onlyFolded) == "Mid-work update.")

        let separatedOutputs = assistantMessage(timeline: [
            TimelineBlock(id: "lead", _type: .init(value1: .content), content: "Intro."),
            toolBlock(
                id: "b1",
                name: Constants.Bunker.remoteBashTool,
                arguments: #"{"script":"python3 plot.py","summary":"Rendering charts"}"#,
                result: try json(["exitCode": 0, "stdout": "", "stderr": "", "truncated": false])
            ),
            TimelineBlock(id: "mid", _type: .init(value1: .content), content: "Checking renders."),
            toolBlock(
                id: "b2",
                name: Constants.Bunker.viewImageTool,
                arguments: #"{"path":"chart.png","summary":"Checking chart"}"#,
                result: try json(["path": "chart.png", "fileName": "chart.png", "size": 1000, "width": 400, "height": 300, "tiles": 1])
            ),
            TimelineBlock(id: "end1", _type: .init(value1: .content), content: "Final "),
            TimelineBlock(id: "end2", _type: .init(value1: .content), content: "answer."),
        ])
        #expect(MessageView.visibleResponseContent(for: separatedOutputs) == "Intro.\n\nFinal answer.")
    }
}
