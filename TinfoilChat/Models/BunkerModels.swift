import Foundation

/// A Bunker tool call in a reply's timeline, as the chat views show it.
struct BunkerStepState: Identifiable, Equatable, Sendable {
    enum Tool: Equatable, Sendable {
        case remoteBash
        case export
        case viewImage
        case publishArtifact

        init?(toolName: String?) {
            switch toolName {
            case Constants.Bunker.remoteBashTool: self = .remoteBash
            case Constants.Bunker.exportTool: self = .export
            case Constants.Bunker.viewImageTool: self = .viewImage
            case Constants.Bunker.publishArtifactTool: self = .publishArtifact
            default: return nil
            }
        }
    }

    enum Status: Equatable, Sendable {
        case running
        case completed
        case failed
        case stopped
    }

    struct CommandOutput: Equatable, Sendable {
        let exitCode: Int
        let stdout: String
        let stderr: String
        let truncated: Bool
    }

    struct SavedFile: Equatable, Sendable {
        let attachmentId: String
        let fileName: String
        let size: Int?
    }

    struct ViewedImage: Equatable, Sendable {
        let fileName: String
        let size: Int?
        let width: Int?
        let height: Int?
        let tiles: Int?
    }

    struct PublishedArtifact: Equatable, Sendable {
        let artifactId: String
        let title: String
        let kind: String
        let size: Int?
    }

    let id: String
    let tool: Tool
    var summary: String?
    var status: Status
    var isStarting: Bool = false
    var failureCode: String?
    var script: String?
    var output: CommandOutput?
    var path: String?
    var saved: SavedFile?
    var viewed: ViewedImage?
    var published: PublishedArtifact?
    var startedAt: Double?
    var endedAt: Double?

    var failureMessage: String {
        switch failureCode {
        case Constants.Bunker.startingCode:
            return Constants.Bunker.startingFailureTitle
        case Constants.Bunker.unavailableCode:
            return Constants.Bunker.unavailableFailureTitle
        case Constants.Bunker.keyMismatchCode:
            return Constants.Bunker.keyMismatchFailureTitle
        case Constants.Bunker.callInterruptedCode:
            return Constants.Bunker.interruptedFailureTitle
        default:
            return Constants.Bunker.genericFailureTitle
        }
    }

    /// Fallback header title when the step has no model-provided summary yet.
    var statusTitle: String {
        switch status {
        case .running:
            return isStarting ? Constants.Bunker.startingTitle : Constants.Bunker.workingTitle
        case .completed:
            return Constants.Bunker.finishedTitle
        case .stopped:
            return Constants.Bunker.workingTitle + Constants.Bunker.stoppedSuffix
        case .failed:
            return failureMessage
        }
    }

    /// Label shown in a lone work row or inside an expanded work box.
    func headerTitle(alone: Bool) -> String {
        if let summary, !summary.isEmpty {
            return status == .stopped ? summary + Constants.Bunker.stoppedSuffix : summary
        }
        if alone, status == .completed {
            return Constants.Bunker.workedAloneTitle
        }
        return statusTitle
    }

    static func formattedSize(_ bytes: Int) -> String {
        if bytes < Constants.Bunker.bytesPerKilobyte {
            return "\(bytes) B"
        }
        if bytes < Constants.Bunker.bytesPerMegabyte {
            return String(format: "%.1f KB", Double(bytes) / Double(Constants.Bunker.bytesPerKilobyte))
        }
        return String(format: "%.1f MB", Double(bytes) / Double(Constants.Bunker.bytesPerMegabyte))
    }
}
