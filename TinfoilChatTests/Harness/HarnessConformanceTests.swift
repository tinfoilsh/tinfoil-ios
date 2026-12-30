import Foundation
import Testing
@testable import TinfoilChat

/// The runs the harness recorded, which every client replays: applying a
/// run's frames in order must show what the recording expects.
@Suite("Recorded harness runs")
struct HarnessConformanceTests {
    /// The members of a reply's step the recordings name.
    private static let stepMembers = ["id", "type", "content", "toolCallId", "name", "arguments", "complete", "result", "progress", "display"]

    @Test func areVendored() throws {
        #expect(try HarnessProtocolFixtures.recordedRuns().count > 0)
    }

    @Test func deliversBunkerFilesOnceBeforeTheReplyFinishes() throws {
        let run = try #require(try HarnessProtocolFixtures.recordedRuns().first { $0.name == "bunker-files.json" })
        var state = ChatState()
        var delivered: Components.Schemas.AttachmentView?
        for frame in run.frames {
            state = try ChatReducer.reduce(state, frame)
            if case .toolCallResult(let event) = frame.event, event.toolCallId == "out" {
                let files = try #require(state.messages.last?.attachments)
                #expect(files.map(\.fileName) == ["totals.csv"])
                delivered = files.first
                state = try ChatReducer.reduce(state, frame)
                #expect(state.messages.last?.attachments == files)
            }
        }
        let file = try #require(delivered)
        #expect(state.messages.last?.attachments == [file])
    }

    @Test(arguments: try HarnessProtocolFixtures.recordedRuns())
    func showsWhatTheRecordingExpects(run: HarnessProtocolFixtures.RecordedRun) throws {
        let state = try run.frames.reduce(ChatState()) { try ChatReducer.reduce($0, $1) }
        let shown = try Self.projection(of: state)
        #expect(shown == NSDictionary(dictionary: run.expected), "\(run.name): \(run.description)")
    }

    @Test func aRecordedSpokenQuestionShowsEachSpeakersWordsApart() throws {
        let run = try #require(try HarnessProtocolFixtures.recordedRuns().first { $0.name == "spoken-speakers.json" })
        let state = try run.frames.reduce(ChatState()) { try ChatReducer.reduce($0, $1) }
        let question = try #require(state.messages.first { $0.role.value1 == .user })
        let spoken = try #require(question.spoken)
        #expect(question.content == spoken.map(\.text).joined(separator: "\n\n"))
        let shown = ChatViewMapping.message(question)
        #expect(shown.spoken.map(\.speaker) == [1, 2, 1])
        #expect(shown.spoken.map(\.overheard) == [true, true, false])
        #expect(shown.spoken.map(\.text) == spoken.map(\.text))
    }

    /// What the recording names of a chat's state, as JSON.
    private static func projection(of state: ChatState) throws -> NSDictionary {
        let encoder = JSONEncoder()
        var projection: [String: Any] = [
            "status": state.status == .error ? "error" : "idle",
            "messages": try state.messagesWithMarkers.map { message -> [String: Any] in
                var shown: [String: Any] = ["id": message.id, "role": message.role.value1?.rawValue ?? ""]
                if message.role.value1 == .user || message.role.value1 == .compaction { shown["content"] = message.content ?? "" }
                shown["timeline"] = try (message.timeline ?? []).map { step -> [String: Any] in
                    let all = try JSONSerialization.jsonObject(with: encoder.encode(step)) as! [String: Any]
                    return all.filter { stepMembers.contains($0.key) }
                }
                if let research = message.research {
                    shown["research"] = try JSONSerialization.jsonObject(with: encoder.encode(research))
                }
                if let files = message.attachments, !files.isEmpty {
                    shown["attachments"] = try JSONSerialization.jsonObject(with: encoder.encode(files))
                }
                if let spoken = message.spoken {
                    shown["spoken"] = try JSONSerialization.jsonObject(with: encoder.encode(spoken))
                }
                return shown
            },
        ]
        if let thread = state.snapshot.thread {
            projection["title"] = thread.title
            projection["titleState"] = thread.titleState.value1?.rawValue ?? ""
        }
        if let error = state.error {
            var shown: [String: Any] = ["code": error.code, "message": error.message, "action": error.action.rawValue]
            if let kind = error.kind { shown["kind"] = kind }
            if let retryAfter = error.retryAfter { shown["retryAfter"] = retryAfter }
            if let resetsAt = error.resetsAt { shown["resetsAt"] = resetsAt }
            if let status = error.status { shown["status"] = status }
            if let keyId = error.keyId { shown["keyId"] = keyId }
            if let upstreamCode = error.upstreamCode { shown["upstreamCode"] = upstreamCode }
            if let rateLimit = error.rateLimit {
                shown["rateLimit"] = try JSONSerialization.jsonObject(with: encoder.encode(rateLimit))
            }
            projection["error"] = shown
        }
        // A round trip through JSON compares numbers and nested values as the
        // recording's reader sees them.
        return try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: projection)) as! NSDictionary
    }
}
