import Combine
import Foundation

/// A report of one reply as the user writes it in the report sheet. It is
/// held in memory only while the sheet is open, so nothing the user enters
/// is kept, and every report starts with no reason picked and the reply's
/// text left out.
@MainActor
final class ReplyReportForm: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case editing
        case sending
        /// The report was not stored; everything chosen is kept for a retry.
        case failed(ReplyReportFailure)
        case sent
        /// The report was given up, or the account it was written under
        /// changed: nothing more is sent.
        case closed
    }

    /// A retry sends the same id, so a report stored before its answer was
    /// lost is stored once.
    let id = UUID()
    /// Whether the report goes linked to the signed-in account.
    let signedIn: Bool
    @Published var reason: ReplyReportReason?
    @Published var note = "" {
        didSet {
            let maxLength = Constants.ReplyReports.noteMaxLength
            if note.utf16.count > maxLength { note = note.leadingCharacters(within: maxLength, measuring: { $0.utf16.count }) }
        }
    }
    @Published var includesReplyText = false
    @Published private(set) var phase: Phase = .editing

    private let reply: Message
    private let sender: ReplyReportSender
    private let clientVersion: String
    private var sending: Task<Void, Never>?
    private var accountChange: AnyCancellable?

    /// accountChanges says the account the report was written under is no
    /// longer the session's.
    init(
        reply: Message,
        signedIn: Bool,
        sender: ReplyReportSender,
        clientVersion: String = ReplyReport.clientVersion(),
        accountChanges: some Publisher<Void, Never>
    ) {
        self.reply = reply
        self.signedIn = signedIn
        self.sender = sender
        self.clientVersion = clientVersion
        accountChange = accountChanges.sink { [weak self] in self?.close() }
    }

    /// Whether the reply has text to include. A reply that only shows
    /// sources, searches or widgets has none, so its report never carries
    /// text.
    var offersReplyText: Bool {
        !reply.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSend: Bool {
        guard reason != nil else { return false }
        switch phase {
        case .editing, .failed: return true
        case .sending, .sent, .closed: return false
        }
    }

    /// Sends the report and waits for Tinfoil's answer.
    func send() async {
        guard canSend, let reason else { return }
        let report = ReplyReport(
            id: id,
            reason: reason,
            model: reply.model,
            clientVersion: clientVersion,
            repliedAt: reply.timestamp,
            note: note,
            replyText: includesReplyText && offersReplyText ? reply.content : nil
        )
        phase = .sending
        let sender = sender
        let task = Task { [weak self] in
            do {
                try await sender.send(report)
                self?.settle(.sent)
            } catch is CancellationError {
                // The report was given up, or the account it was written
                // under is no longer signed in: it is not sent as anyone else.
                self?.settle(.closed)
            } catch {
                self?.settle(.failed(error as? ReplyReportFailure ?? .notStored(status: nil)))
            }
        }
        sending = task
        await task.value
    }

    /// Gives the report up: one being sent is cancelled.
    func close() {
        sending?.cancel()
        sending = nil
        phase = .closed
    }

    private func settle(_ outcome: Phase) {
        guard phase == .sending else { return }
        phase = outcome
    }
}
