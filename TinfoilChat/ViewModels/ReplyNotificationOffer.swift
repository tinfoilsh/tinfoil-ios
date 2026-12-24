import Foundation

/// What the offer above the composer shows of the reply streaming.
enum ReplyNotificationBanner: Equatable {
    case hidden, offer, enabling, confirmed, unconfirmed, failed
    /// Confirmed, and offers to always notify.
    case offerAlways
}

/// Drives the offer to notify the user once a reply is ready. The offer shows
/// once a stored chat's reply has streamed for a while, and asking registers
/// this device for a push and asks the chat service to send one when the
/// reply's run ends. Everything the offer shows belongs to one run: it goes
/// when the run ends or the view moves to another chat, and the next run is
/// offered anew. An account that always asks to be notified is not offered:
/// its run is set up on its own once it has streamed for the same while, and
/// only a setup that fails shows. A run offered before the switch was turned
/// on keeps its offer. Mirrors the web app's useStreamNotifyBanner.
///
/// Where the switch is offered and off, the confirmation of a request also
/// offers to always notify, and stays until it is answered. Once the switch
/// is on, it confirms for a while as any other.
@MainActor
final class ReplyNotificationOffer: ObservableObject {
    /// The work that sets up the notification of a run.
    typealias SetUp = @MainActor (NotifiableRun) async -> ReplyNotificationOutcome

    /// What became of a run's offer once the user answered it. A run answered
    /// is not offered again, whatever the answer came to.
    private enum Answer {
        case enabling, confirmed, unconfirmed, failed, closed
        /// Set up without an offer, until its setup ends.
        case automatic
    }

    @Published private(set) var banner: ReplyNotificationBanner = .hidden
    private var run: NotifiableRun?
    private var offerable = false
    /// Whether a confirmation offers to always notify.
    private var offersAlways = false
    /// Sets up each run without an offer, for an account that always asks
    /// to be notified.
    private var automaticSetUp: SetUp?
    private var answers: [NotifiableRun: Answer] = [:]
    /// The run that has streamed for the offer's delay.
    private var waited: NotifiableRun?
    private var delay: Task<Void, Never>?
    private var answerShown: Task<Void, Never>?
    private let wait: @MainActor (TimeInterval) async throws -> Void

    init(wait: @escaping @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.wait = wait
    }

    /// A notification may be offered to a signed-in user who has not turned
    /// the app's notifications off.
    static func isOfferable(userId: String?, permissionDenied: Bool) -> Bool {
        userId != nil && !permissionDenied
    }

    /// Follows the run streaming the open stored chat's reply, if one is,
    /// whether a notification may be offered, and the work that sets it up
    /// in place of an offer when the account always asks to be notified.
    func follow(_ run: NotifiableRun?, offerable: Bool, offersAlways: Bool = false, automatically setUp: SetUp? = nil) {
        guard run != self.run || offerable != self.offerable || offersAlways != self.offersAlways
            || (setUp != nil) != (automaticSetUp != nil) else { return }
        let runChanged = run != self.run
        let offersAlwaysChanged = offersAlways != self.offersAlways
        self.run = run
        self.offerable = offerable
        self.offersAlways = offersAlways
        automaticSetUp = setUp
        delay?.cancel()
        delay = nil
        if let run, offerable, waited != run {
            let wait = wait
            delay = Task { [weak self] in
                do { try await wait(Constants.ReplyNotifications.offerDelaySeconds) } catch { return }
                guard let self, self.run == run else { return }
                waited = run
                if let setUp = automaticSetUp, answers[run] == nil {
                    answer(run, .automatic)
                    Task { [weak self] in
                        let outcome = await setUp(run)
                        self?.answer(run, outcome == .failed ? .failed : .closed)
                    }
                }
                publish()
            }
        }
        if runChanged || (offersAlwaysChanged && run.flatMap({ answers[$0] }) == .confirmed) { showAnswer() }
        publish()
    }

    /// Sets up the notification of the run offered, through the work given.
    /// A run whose reply is ending needs none, and its offer closes.
    func request(_ setUp: @escaping SetUp) {
        guard let run, banner == .offer else { return }
        answer(run, .enabling)
        Task { [weak self] in
            let outcome = await setUp(run)
            switch outcome {
            case .confirmed: self?.answer(run, .confirmed)
            case .unneeded: self?.answer(run, .closed)
            case .unconfirmed: self?.answer(run, .unconfirmed)
            case .failed: self?.answer(run, .failed)
            }
        }
    }

    func dismiss() {
        if let run { answer(run, .closed) }
    }

    /// A run's offer stays closed once it is, also when a setup the user
    /// dismissed ends afterwards.
    private func answer(_ run: NotifiableRun, _ next: Answer) {
        guard answers[run] != .closed else { return }
        answers[run] = next
        if run == self.run { showAnswer() }
        publish()
    }

    /// The offer says for a while that it will notify, or could not, and
    /// then goes.
    private func showAnswer() {
        answerShown?.cancel()
        answerShown = nil
        guard let run, let answer = answers[run],
              (answer == .confirmed && !offersAlways) || answer == .unconfirmed || answer == .failed else { return }
        let wait = wait
        answerShown = Task { [weak self] in
            do { try await wait(Constants.ReplyNotifications.answerShownSeconds) } catch { return }
            self?.answer(run, .closed)
        }
    }

    private func publish() {
        let next: ReplyNotificationBanner
        if let run {
            switch answers[run] {
            case .enabling: next = .enabling
            case .confirmed: next = offersAlways ? .offerAlways : .confirmed
            case .unconfirmed: next = .unconfirmed
            case .failed: next = .failed
            case .closed, .automatic: next = .hidden
            case nil: next = offerable && waited == run ? .offer : .hidden
            }
        } else {
            next = .hidden
        }
        if banner != next { banner = next }
    }
}
