import Combine
import Foundation
import OSLog

/// The chat the view shows, and how it is stored.
struct OpenChat: Equatable {
    var id: String?
    var temporary = false
    /// The chat is kept on this device rather than by the harness.
    var local: Bool
    /// A new chat the harness has not accepted a turn of, or whose copy on
    /// this device is not written yet.
    var unsaved: String?
    var loadingId: String?
    var failedId: String?
    var notFound = false
    var model = ""
    var failure: HarnessErrorBody?
    /// The user chose the chat's prompt, or the chat was opened with one.
    var presetChosen = false
    var chosenPresetId: String?
    var modelChosen = false
    var webSearch: Bool?
    var thinkingChosen = false
    var thinkingEnabled: Bool?
    var reasoningEffortChosen = false
    var reasoningEffort: ReasoningEffort?
    var threadThinkingEnabled: Bool?
    var threadReasoningEffort: ReasoningEffort?
    var projectId: String?
    /// The user turned deep research on for the chat's next question.
    var research = false
    /// The text the user quoted from a reply, which the chat's next message
    /// is sent with.
    var quote: String?

    var onDevice: Bool { local || temporary }

    /// Whether the open chat carries persisted reasoning overrides of its own.
    var hasThreadReasoningOverride: Bool {
        threadThinkingEnabled != nil || threadReasoningEffort != nil
    }
}

/// A run streaming a stored chat's reply, whose end the account can be
/// notified of.
struct NotifiableRun: Hashable, Sendable {
    let threadId: String
    let runId: String
}

/// What a new chat's saved prompt chooses and the user did not change, which
/// the composer shows until the first turn, when the harness applies it.
struct PresetChoice: Equatable {
    var model: String?
    var webSearchEnabled: Bool?
    var thinkingEnabled: Bool?
    var reasoningEffort: ReasoningEffort?
}

enum OpenChatResult: Equatable {
    case opened
    case notFound
    case superseded
}

/// Why the open chat cannot take a turn yet.
enum SendBlock: Equatable {
    /// The harness refused the account's key, so its stored chats are locked.
    case locked
    /// The account's settings could not load.
    case failed
    /// The account's settings, or its key, are still loading.
    case loading
}

/// What the user wrote in a turn of a stored chat, which only this device
/// keeps until the harness stores the turn.
struct UnacceptedMessage {
    /// The turn's nonce, which is also the id of the message it adds.
    var id: String
    /// The message the turn edits, if it edits one.
    let editedId: String?
    let content: String
    let quote: String?
    let attachments: [Components.Schemas.Attachment]
}

/// The answers picked in a chat's questions widgets that the chat has not
/// saved yet. They are saved one widget at a time.
struct AnswerDrafts: Equatable {
    /// A widget's changes not saved yet, and the reply holding it.
    struct Widget: Equatable {
        var messageId: String
        var changes = AnswerChanges()
    }

    /// By widget call.
    var widgets: [String: Widget] = [:]
    /// A write failed: the changes wait until the user tries again or picks
    /// another option.
    var failed = false
}

/// An attachment converted by the harness, and whether the harness kept its
/// file for a stored chat rather than a chat on this device.
struct UploadedAttachment {
    let attachment: Components.Schemas.Attachment
    let forStoredChat: Bool
}

/// The open chat of an account: which chat is shown, its runs, the stores
/// its chats live in, and the actions on it.
@MainActor
final class ChatSession: ObservableObject, RunControllerDelegate {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Harness")
    /// The id of the block holding a reply's rewritten text when it had none.
    private static let editedContentId = "edited-content"
    /// The turns that ask a question, which research it while deep research
    /// is on.
    private static let researchKinds: Set<Turn.Kind> = [.send, .edit, .regenerate, .retry]
    /// The turns that answer the user, whose replies may call the tools of
    /// the account's connectors.
    private static let connectorKinds: Set<Turn.Kind> = [.send, .edit, .regenerate, .continue, .retry]
    /// The session feature under which the harness keeps the favorites when
    /// it deletes every stored chat.
    private static let keepPinnedFeature = "keepPinned"
    /// The session feature under which the profile keeps whether to always
    /// be notified of replies; a harness without it refuses a change to it.
    private static let alwaysNotifyFeature = "alwaysNotify"
    /// The session feature under which the harness takes an answer the user
    /// writes to a question, which a harness without it is not sent.
    private static let writtenAnswersFeature = "writtenAnswers"

    let account: HarnessAccount
    let controller: RunController
    let list: ChatList
    let attachments = OpenAttachments()
    let device: LocalThreadStore
    private var temporaryStore: LocalThreadStore
    @Published private(set) var open: OpenChat
    @Published private(set) var voice: VoiceConversation?
    /// Chats moving between the cloud and this device, and their moves.
    private var moving: [String: Task<Void, Error>] = [:]
    /// The chat opened last, so updates of the open chat do not reopen it.
    private(set) var opened: String?
    private var refreshedRevision: (id: String, revision: String)?
    /// The messages sent in the open stored chat that the harness has not
    /// accepted, in the order they were sent.
    private var unacceptedMessages: [UnacceptedMessage] = []
    private var cancellables: Set<AnyCancellable> = []
    /// The change whose answer each chat is shown from.
    private var latestShown: [String: Int] = [:]
    private var updates = 0
    /// The answers picked in each chat's questions widgets that it has not
    /// saved yet, by chat.
    @Published private(set) var answerDrafts: [String: AnswerDrafts] = [:]
    /// The write of each chat's answers under way, which saves the changes
    /// made meanwhile once it returns.
    private var answerWrites: [String: Task<Void, Never>] = [:]
    /// Why each chat's answers last could not be saved.
    private var answerFailures: [String: any Error] = [:]
    /// Why a chat refused a widget's answers, which shows the chat as stored
    /// once its other answers are saved.
    private var answerRefusals: [String: HarnessError] = [:]
    /// What the user is typing in answer to the questions of the chats'
    /// questions widgets, which a chat takes as their answers once the user
    /// leaves the field, and before any turn of it.
    let typedAnswers = TypedAnswers()
    enum ArtifactLookup: Equatable {
        case notRequired
        case checking
        case failed
        case ready([ArtifactCall: ThreadArtifact])
    }

    /// The artifacts the open stored chat's cards drew, by card, with the
    /// latest version of those another version followed.
    @Published private(set) var artifactLookup: ArtifactLookup = .notRequired
    /// The read of the open chat's artifacts under way, or the last one.
    private(set) var artifactsRead: Task<Void, Never>?

    private lazy var cloudStore = CloudThreads(account: account, list: list.cloud, attachments: attachments)
    private lazy var deviceStore = DeviceThreads(account: account, store: device, controller: controller, attachments: attachments, list: list.deviceEdits) { [weak self] in self?.markSaved($0) }

    init(account: HarnessAccount, device: LocalThreadStore, cache: ChatListCache, receipts: RunReceiptStore?, listOrder: ChatListOrder = .activity) {
        self.account = account
        self.device = device
        controller = RunController(account: account, receipts: receipts)
        list = ChatList(account: account, device: device, cache: cache, order: listOrder)
        temporaryStore = DeviceThreadStore(directory: nil)
        open = OpenChat(local: !account.cloud)
        controller.delegate = self
        for child in [controller.objectWillChange.eraseToAnyPublisher(), list.objectWillChange.eraseToAnyPublisher(), account.objectWillChange.eraseToAnyPublisher()] {
            child.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        }
        account.$cloud.dropFirst().sink { [weak self] cloud in
            guard let self, !cloud else { return }
            if !self.open.onDevice {
                self.newChat(local: true)
            } else if self.open.research {
                self.patch { $0.research = false }
            }
        }.store(in: &cancellables)
    }

    var state: ChatState { controller.view }
    var running: Bool { [.submitting, .streaming, .queued].contains(state.status) }
    /// The user stopped the open chat's reply, which has not ended yet.
    var stopping: Bool { state.isStopping }
    /// A compaction the user asked for runs, without a reply of its own.
    var compacting: Bool { running && state.compactTurn }

    /// The run streaming the open chat's reply, once it started and until it
    /// ends or the user stops it, when the account can be notified of its
    /// end: the chat is a signed-in account's stored chat. A compaction
    /// streams no reply, and a turn queued behind a run has not started one.
    var notifiableRun: NotifiableRun? {
        guard voice == nil, account.userId != nil, !open.onDevice, let threadId = open.id, let runId = state.runId,
              state.status == .streaming, !state.stopping, !state.compactTurn else { return nil }
        return NotifiableRun(threadId: threadId, runId: runId)
    }

    /// The open chat ends on a reply explicitly marked as failed.
    var hasUnfinishedReply: Bool {
        hasRetryableMessage && state.messages.last?.isError == true
    }

    /// The open chat, at rest, ends on a reply the chat service stopped and
    /// the user did not stop here, as one cut off while the service
    /// restarted, which can go on where it stopped.
    var endsOnStoppedReply: Bool {
        guard state.status == .idle, open.loadingId == nil, open.failure == nil, let last = state.messages.last,
              last.role.value1 == .assistant, last.isInterrupted == true else { return false }
        return !controller.canceled.contains(last.id)
    }

    /// The open chat, at rest, ends on a reply that did not finish or on a
    /// message no reply answers, as one left by a turn that failed.
    private var hasRetryableMessage: Bool {
        guard state.status == .idle, open.loadingId == nil, open.failure == nil, let last = state.messages.last else { return false }
        return last.role.value1 == .user || last.isError == true
    }

    /// Whether the open chat takes a turn now: not while one is being
    /// submitted or waits for the reply to stop, a device chat's turn is
    /// starting, the chat loads or moves.
    var acceptsTurn: Bool {
        guard state.status != .submitting, !controller.holding, open.loadingId == nil else { return false }
        if openStore().local, controller.startingThread != nil { return false }
        if let id = open.id, moving[id] != nil { return false }
        return true
    }

    /// Whether the open chat takes answers to its questions widgets now: it
    /// is stored, no run of it is under way, and it neither loads nor moves.
    var acceptsAnswers: Bool {
        guard let id = open.id, open.unsaved != id, open.loadingId == nil, moving[id] == nil, !running else { return false }
        return controller.deviceRuns[id] == nil && controller.startingThread != id
    }

    /// The open chat is a new chat whose first turn gave it its id, and is
    /// not stored yet: the conversation on screen is the one that was blank.
    var isNewChatsFirstTurn: Bool { open.id != nil && open.unsaved == open.id }

    /// Why the open chat cannot take a turn, if it cannot. A chat on this
    /// device sends the settings this device holds, or kept of the
    /// account's, and reads no key; a stored chat waits for the account's
    /// settings and its key.
    var sendBlock: SendBlock? {
        sendBlock(onDevice: open.onDevice)
    }

    /// Why a chat on this device, or a stored one, could not take a turn.
    func sendBlock(onDevice: Bool) -> SendBlock? {
        if onDevice {
            if account.cloud || account.profileReady { return nil }
        } else {
            if account.keyLocked { return .locked }
            if account.profileReady && account.keyReady { return nil }
        }
        return account.profileFailed ? .failed : .loading
    }

    private func patch(_ change: (inout OpenChat) -> Void) {
        var next = open
        change(&next)
        open = next
    }

    func report(_ cause: Error) {
        guard !(cause is CancellationError), !account.disposed else { return }
        if let error = cause as? HarnessError {
            account.reportRateLimit(error.detail.rateLimit)
            // The chat changed from the copy shown, as when a reply ended
            // before the stop sent for it: it shows as the harness has it,
            // which a running reply's stream brings, rather than as failed.
            if error.action == .reload, let threadId = open.id {
                if !running { Task { await showStored(threadId) } }
                return
            }
            patch { $0.failure = error.detail }
            HarnessAccount.noteAuthenticationRequired(error)
        } else {
            patch { $0.failure = HarnessErrorBody(code: HarnessErrorCode.connection, message: cause.localizedDescription, action: .retry) }
        }
    }

    func dismissError() {
        patch { $0.failure = nil }
        controller.updateView { $0.error = nil }
    }

    private func markSaved(_ threadId: String) {
        if open.unsaved == threadId { patch { $0.unsaved = nil } }
    }

    /// The open chat's store. A temporary chat runs as a chat on this device
    /// whose thread lives only in memory, with or without cloud sync.
    func openStore() -> ThreadStore {
        if !open.temporary { return open.local ? deviceStore as ThreadStore : cloudStore }
        return DeviceThreads(account: account, store: temporaryStore, controller: controller, attachments: attachments, list: NoListEdits()) { [weak self] in self?.markSaved($0) }
    }

    /// The store of a chat: the open chat's own, or the one that lists it.
    func storeOf(_ threadId: String) -> ThreadStore {
        if open.id == threadId { return openStore() }
        return !account.cloud || list.isOnDevice(threadId) ? deviceStore as ThreadStore : cloudStore
    }

    func reset() {
        stopVoice()
        controller.reset()
        unacceptedMessages = []
        attachments.clear()
        artifactsRead?.cancel()
        artifactsRead = nil
        artifactLookup = .notRequired
        patch {
            $0.id = nil
            $0.loadingId = nil
            $0.failedId = nil
            $0.failure = nil
            $0.notFound = false
            $0.unsaved = nil
            $0.model = ""
            $0.presetChosen = false
            $0.chosenPresetId = nil
            $0.modelChosen = false
            $0.webSearch = nil
            $0.thinkingChosen = false
            $0.thinkingEnabled = nil
            $0.reasoningEffortChosen = false
            $0.reasoningEffort = nil
            $0.threadThinkingEnabled = nil
            $0.threadReasoningEffort = nil
            $0.research = false
            $0.quote = nil
        }
    }

    // MARK: - Opening

    /// The prompt of the open chat: the one chosen for it, or the profile's
    /// default for a new one.
    var presetId: String? {
        if open.presetChosen { return open.chosenPresetId }
        let preset = account.profile["defaultPromptPresetId"] as? String
        return preset.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The reasoning overrides named by a new chat's active custom preset,
    /// whether or not the user has changed them in the composer.
    private func activePresetReasoning() -> (thinkingEnabled: Bool?, reasoningEffort: ReasoningEffort?) {
        guard open.id == nil, account.supportsPromptPresetReasoning, let presetId,
              let presets = account.profile["customPromptPresets"] as? [[String: Any]],
              let preset = presets.first(where: { $0["id"] as? String == presetId }) else {
            return (nil, nil)
        }
        let thinking = preset["thinkingEnabled"] as? Bool
        let effort = (preset["reasoningEffort"] as? String).flatMap(ReasoningEffort.init(rawValue:))
        return (thinking, effort)
    }

    /// Whether the open blank chat's active preset sets a thinking or
    /// reasoning effort override.
    var hasPresetReasoningOverride: Bool {
        let preset = activePresetReasoning()
        return preset.thinkingEnabled != nil || preset.reasoningEffort != nil
    }

    /// What a new chat's saved prompt chooses and the user did not change. A
    /// model the catalog no longer offers is not shown.
    func presetChoice() -> PresetChoice {
        guard open.id == nil, let presetId,
              let presets = account.profile["customPromptPresets"] as? [[String: Any]],
              let preset = presets.first(where: { $0["id"] as? String == presetId }) else { return PresetChoice() }
        var choice = PresetChoice()
        if !open.modelChosen, let model = preset["model"] as? String, account.models.contains(where: { $0.id == model && !$0.deprecated }) {
            choice.model = model
        }
        if open.webSearch == nil, let webSearch = preset["webSearchEnabled"] as? Bool { choice.webSearchEnabled = webSearch }
        if account.supportsPromptPresetReasoning {
            if !open.thinkingChosen, let thinking = preset["thinkingEnabled"] as? Bool {
                choice.thinkingEnabled = thinking
            }
            if !open.reasoningEffortChosen,
               let effort = (preset["reasoningEffort"] as? String).flatMap(ReasoningEffort.init(rawValue:)) {
                choice.reasoningEffort = effort
            }
        }
        return choice
    }

    /// The model a new chat follows: the one the user picked last while the
    /// session offers it, or the session's default. A free session offers
    /// neither Auto nor the models reserved for subscribers.
    var pickedModel: String {
        let picked = account.profile["selectedModel"] as? String ?? ""
        guard let session = account.session else { return picked }
        return session.models.contains { $0.id == picked && !$0.deprecated } ? picked : session.defaultModel
    }

    func newChat(local: Bool? = nil) {
        opened = nil
        reset()
        patch {
            $0.local = !account.cloud || (local ?? false)
            $0.temporary = false
        }
        temporaryStore = DeviceThreadStore(directory: nil)
    }

    @discardableResult
    func openChat(_ threadId: String, local: Bool? = nil) async throws -> OpenChatResult {
        let local = local ?? (!account.cloud || list.isOnDevice(threadId))
        reset()
        opened = threadId
        let shown = controller.track()
        patch { $0.loadingId = threadId; $0.temporary = false; $0.local = local }
        defer { if shown() { patch { $0.loadingId = nil } } }
        do {
            let store: ThreadStore = local ? deviceStore : cloudStore
            let result = try await store.get(threadId)
            guard shown() else { return .superseded }
            guard let result else {
                patch { $0.temporary = false; $0.local = local; $0.notFound = true; $0.failedId = threadId }
                return .notFound
            }
            controller.setView(ChatState(thread: result.window))
            patch {
                $0.id = result.window.id
                $0.temporary = false
                $0.local = local
                $0.model = result.window.model
                $0.presetChosen = true
                $0.chosenPresetId = result.window.presetId
                $0.webSearch = nil
                $0.thinkingChosen = false
                $0.thinkingEnabled = nil
                $0.reasoningEffortChosen = false
                $0.reasoningEffort = nil
                $0.threadThinkingEnabled = result.window.thinkingEnabled
                $0.threadReasoningEffort = result.window.reasoningEffort.flatMap(ReasoningEffort.init(rawValue:))
            }
            followArtifacts()
            // A run of the chat may still be live: one this app started, one
            // a relaunched app left behind, or one the harness names.
            guard let live = store.liveRun(result.window) else { return .opened }
            if controller.isFinishedRun(live.runId) {
                if !local, let refreshed = try await store.get(threadId) {
                    guard shown() else { return .superseded }
                    controller.setView(ChatState(thread: refreshed.window))
                    followArtifacts()
                }
                return .opened
            }
            await account.client.locate(threadId: threadId, instance: live.instance)
            let (body, run) = try await store.follow(threadId, runId: live.runId)
            guard shown() else { return .superseded }
            if controller.isFinishedRun(live.runId) {
                if let refreshed = try await store.get(threadId) {
                    guard shown() else { return .superseded }
                    controller.setView(ChatState(thread: refreshed.window))
                    followArtifacts()
                }
                return .opened
            }
            Task { await controller.run(.follow, body, options: RunOptions(device: run, quiet: run != nil)) }
            return .opened
        } catch {
            guard shown() else { return .superseded }
            patch { $0.failedId = threadId }
            if (error as? HarnessError)?.code == HarnessErrorCode.threadNotFound {
                patch { $0.notFound = true }
                return .notFound
            }
            throw error
        }
    }

    /// Shows the open chat as it is stored once its run is over, as when the
    /// harness no longer has the run or had applied a turn sent again. A
    /// chat never saved keeps what it shows. A chat on this device keeps the
    /// replies its run streamed that its stored copy lacks, as interrupted,
    /// and stores them, since only the run's final event returns them; the
    /// harness stores a stored chat's replies itself, and its copy is shown
    /// as it is. The run of a turn the harness had applied may still go on,
    /// on another instance of the harness the chat names, so the chat
    /// follows it.
    private func showStored(_ threadId: String, run: DeviceRun? = nil, followingLiveRun: Bool = false) async {
        guard open.id == threadId else { return }
        let shown = controller.track()
        let store = openStore()
        do {
            let result = try await store.get(threadId)
            guard shown() else { return }
            if result != nil { markSaved(threadId) }
            // A turn's message is stored under the turn's nonce.
            let storedIds = Set(result?.window.messages.map(\.id) ?? [])
            unacceptedMessages.removeAll { storedIds.contains($0.id) }
            let streamed = state
            let replies = run.map { ChatReducer.cutOffReplies(streamed, storedIds: Set(result?.window.messages.map(\.id) ?? []), unstored: !$0.threadStored) } ?? []
            if var window = result?.window {
                window.messages = ChatReducer.withReplies(window.messages, replies, shown: streamed.messages) { $0.id }
                controller.setView(ChatState(thread: window))
                patch {
                    $0.threadThinkingEnabled = window.thinkingEnabled
                    $0.threadReasoningEffort = window.reasoningEffort.flatMap(ReasoningEffort.init(rawValue:))
                }
            } else {
                controller.updateView { state in
                    state.messages = ChatReducer.withReplies(state.messages, replies, shown: streamed.messages) { $0.id }
                    state.status = .idle
                    state.error = nil
                    state.stopping = false
                }
            }
            if let run, !replies.isEmpty { await runCutOff(run, state: streamed) }
            if shown(), result != nil { followArtifacts() }
            guard followingLiveRun, shown(), let window = result?.window, let live = store.liveRun(window) else { return }
            await account.client.locate(threadId: threadId, instance: live.instance)
            let (body, followed) = try await store.follow(threadId, runId: live.runId)
            guard shown() else { return }
            Task { await controller.run(.follow, body, options: RunOptions(device: followed, quiet: followed != nil)) }
        } catch {
            report(error)
        }
    }

    /// Another device changed the open stored chat: it is read again, with
    /// the earlier pages the view had loaded. Returns whether the chat was
    /// deleted there, which leaves the list and the view.
    @discardableResult
    func refreshIfChanged() async -> Bool {
        guard voice == nil, let revision = account.chatRevision, account.keyReady, !open.onDevice, let id = open.id,
              open.loadingId == nil, open.unsaved != id, state.status == .idle else { return false }
        if let refreshed = refreshedRevision, refreshed.id == id, refreshed.revision == revision { return false }
        let shown = controller.track()
        do {
            guard var result = try await cloudStore.get(id) else { return false }
            // The chat is read back as far as the first message the view
            // shows, with the compaction marker above it, and no further: the
            // messages above the reader stay as they were.
            if let first = state.messages.first?.id {
                while result.window.hasOlder, !result.window.messages.contains(where: { $0.id == first }) {
                    let before = result.window.messages.first?.id
                    let older = try await cloudStore.older(id, before: before)
                    guard let next = older.messages.first?.id, next != before else { break }
                    result.window.messages.insert(contentsOf: older.messages, at: 0)
                    result.window.hasOlder = older.hasOlder
                }
                if let start = result.window.messages.firstIndex(where: { $0.id == first }),
                   let above = result.window.messages[..<start].lastIndex(where: \.isShown) {
                    result.window.messages.removeFirst(above + 1)
                    result.window.hasOlder = true
                }
            }
            guard shown(), voice == nil, state.status == .idle else { return false }
            // The compaction the chat points out outlives the chat read
            // again, as the compaction itself changes the chat's revision.
            var reread = ChatState(thread: result.window)
            reread.cursors = state.cursors
            reread.compacted = state.compacted
            controller.setView(reread)
            refreshedRevision = (id, revision)
            patch {
                $0.model = result.window.model
                $0.chosenPresetId = result.window.presetId
                $0.presetChosen = true
                $0.webSearch = nil
                $0.thinkingChosen = false
                $0.thinkingEnabled = nil
                $0.reasoningEffortChosen = false
                $0.reasoningEffort = nil
                $0.threadThinkingEnabled = result.window.thinkingEnabled
                $0.threadReasoningEffort = result.window.reasoningEffort.flatMap(ReasoningEffort.init(rawValue:))
            }
            followArtifacts()
        } catch {
            guard shown() else { return false }
            if (error as? HarnessError)?.code == HarnessErrorCode.threadNotFound {
                list.cloud.remove(id)
                reset()
                patch { $0.notFound = true }
                return true
            }
            report(error)
        }
        return false
    }

    // MARK: - RunControllerDelegate

    func runStarted(threadId: String, runId: String) {}

    func turnAccepted(_ turn: Turn) {
        // The chat goes on from the turn accepted, without what was refused
        // before it.
        if let index = unacceptedMessages.firstIndex(where: { $0.id == turn.clientRequestId }) {
            unacceptedMessages.removeFirst(index + 1)
            return
        }
        switch turn.kind {
        case .edit, .regenerate, .continue, .retry, .compact: unacceptedMessages = []
        case .send, .ask, .retryToolCall: break
        }
    }

    func turnRemoved(_ turn: Turn) {
        unacceptedMessages.removeAll { $0.id == turn.clientRequestId }
    }

    func runAccepted(threadId: String) {
        markSaved(threadId)
    }

    /// The chat list shows a stored chat as its run reports it.
    func runReported(_ summary: ThreadSummary) {
        if !open.onDevice, open.id == summary.id { list.cloud.reported(summary) }
        if open.id == summary.id {
            patch {
                $0.threadThinkingEnabled = summary.thinkingEnabled
                $0.threadReasoningEffort = summary.reasoningEffort.flatMap(ReasoningEffort.init(rawValue:))
            }
        }
    }

    func runSaved(_ run: DeviceRun, event: RunEvent, attached: Bool) async -> Bool {
        do {
            guard let saved = try await DeviceRunStorage.store(run, event: event, changedSince: controller.settingsChangedSince(run), storedRuns: controller.storedRuns) else { return true }
            run.threadStored = true
            markSaved(saved.id)
            relist(saved, storedBy: run)
            guard open.id == saved.id else { return true }
            patch {
                $0.threadThinkingEnabled = saved.thinkingEnabled
                $0.threadReasoningEffort = saved.reasoningEffort.flatMap(ReasoningEffort.init(rawValue:))
            }
            attachments.rememberThread(saved)
            controller.updateView { state in
                guard var shown = state.snapshot.thread, shown.id == saved.id, shown.title != saved.title else { return }
                shown.title = saved.title
                shown.titleState = saved.titleState
                state.snapshot.thread = shown
            }
            return true
        } catch {
            Self.logger.error("Failed to save a local chat: \(error, privacy: .private)")
            if attached {
                patch { $0.failure = HarnessErrorBody(code: HarnessErrorCode.localSaveFailed, message: "This chat could not be saved on this device.", action: .stop) }
            }
            return false
        }
    }

    func runEnded(threadId: String) {
        list.reload()
        if open.id == threadId { followArtifacts() }
    }

    func runGone(threadId: String, applied: Bool, device: DeviceRun?) async {
        if applied { unacceptedMessages = [] }
        await showStored(threadId, run: device, followingLiveRun: applied)
    }

    func runCutOff(_ run: DeviceRun, state: ChatState) async {
        do {
            guard let saved = try await DeviceRunStorage.storeCutOff(run, state: state, storedRuns: controller.storedRuns) else { return }
            relist(saved, storedBy: run)
        } catch {
            Self.logger.error("Failed to save a cut-off reply on this device: \(error, privacy: .private)")
        }
    }

    /// The list shows a chat on this device as a run stored it. A temporary
    /// chat is not listed.
    private func relist(_ thread: StoredThread, storedBy run: DeviceRun) {
        if run.store === device { list.deviceEdits.replace(thread.summary) }
    }

    // MARK: - Turns

    /// Keeps what the user wrote in a turn of a stored chat until the harness
    /// accepts the turn. A turn that only sends answers is kept too, as its
    /// acceptance settles the messages before it. An edit that leaves the text as it was, as asking
    /// again for a reply sends, writes nothing.
    private func keepUnaccepted(_ fields: TurnFields, turnId: String) {
        guard !open.onDevice else { return }
        let kind = fields.kind ?? .send
        let content = fields.content ?? ""
        var quote = fields.quote
        var files = fields.attachments?.compactMap(\.uploaded) ?? []
        if kind == .edit {
            guard let edited = state.messages.first(where: { $0.id == fields.messageId }), edited.content != content else { return }
            // An edit of a message not accepted either takes its place, with
            // what it was sent with.
            if let index = unacceptedMessages.firstIndex(where: { $0.id == edited.id || $0.editedId == edited.id }) {
                let replaced = unacceptedMessages.remove(at: index)
                quote = quote ?? replaced.quote
                files = files.isEmpty ? replaced.attachments : files
            }
        } else if kind != .send {
            return
        }
        unacceptedMessages.append(UnacceptedMessage(id: turnId, editedId: kind == .edit ? fields.messageId : nil, content: content, quote: quote, attachments: files))
    }

    /// The messages of the open chat the harness has not accepted, which are
    /// the caller's to keep as the chat closes.
    func takeUnacceptedMessages() -> [UnacceptedMessage] {
        defer { unacceptedMessages = [] }
        return unacceptedMessages.filter { !$0.content.isEmpty || $0.quote != nil || !$0.attachments.isEmpty }
    }

    /// The fields every turn of the open chat has.
    private func turnDefaults(_ threadId: String) -> Turn {
        let offered = account.session?.widgets ?? []
        return Turn(
            clientRequestId: UUID().uuidString.lowercased(),
            threadId: threadId,
            widgets: GenUIRegistry.widgetNames.filter { offered.contains($0) },
            options: TurnOptions(model: open.model, timezone: TimeZone.current.identifier)
        )
    }

    private func turnSettings() -> TurnSettings {
        TurnSettings(first: open.id == nil || open.unsaved == open.id, presetId: presetId, presetChosen: open.presetChosen, projectId: open.projectId, profile: account.profile)
    }

    /// A new chat takes its id with its first turn, and keeps showing the
    /// prompt it started with and the settings the prompt chose.
    private func startChat(_ choice: PresetChoice) -> String {
        if let id = open.id { return id }
        let threadId = Chat.generateReverseId()
        opened = threadId
        patch {
            if !$0.presetChosen {
                $0.presetChosen = true
                $0.chosenPresetId = presetId
            }
            if let model = choice.model { $0.model = model }
            if let webSearch = choice.webSearchEnabled { $0.webSearch = webSearch }
            let appliedThinking = $0.thinkingChosen ? $0.thinkingEnabled : choice.thinkingEnabled
            let appliedEffort = $0.reasoningEffortChosen ? $0.reasoningEffort : choice.reasoningEffort
            if let appliedThinking { $0.threadThinkingEnabled = appliedThinking }
            if let appliedEffort { $0.threadReasoningEffort = appliedEffort }
            $0.thinkingChosen = false
            $0.thinkingEnabled = nil
            $0.reasoningEffortChosen = false
            $0.reasoningEffort = nil
            $0.id = threadId
            $0.unsaved = threadId
        }
        return threadId
    }

    /// A new chat's first turn leaves the settings its prompt chooses to the
    /// harness, which applies the prompt. Web search turned off in Settings
    /// stays off whatever the prompt chooses.
    private func leaveToPreset(_ options: TurnOptions?, _ choice: PresetChoice, thinkingChosen: Bool = false) -> TurnOptions? {
        guard var left = options else { return nil }
        if choice.model != nil { left.model = nil }
        if choice.webSearchEnabled != nil, left.webSearch != false { left.webSearch = nil }
        if choice.thinkingEnabled != nil || (choice.reasoningEffort != nil && !thinkingChosen) {
            left.thinking = nil
        }
        if choice.reasoningEffort != nil { left.reasoningEffort = nil }
        return left
    }

    var offersVoice: Bool {
        guard let session = account.session, !account.disposed, account.userId != nil,
              session.features.additionalProperties[Constants.Voice.feature] == true else { return false }
        return open.onDevice || (account.keyReady && !account.keyLocked && session.features.additionalProperties[Constants.Voice.storedFeature] == true)
    }

    /// The chat service keeps who said each part of a spoken turn apart
    /// from its words, so a voice conversation can ask who speaks.
    var tellsVoiceSpeakers: Bool {
        account.session?.features.additionalProperties[Constants.Voice.Speakers.feature] == true
    }

    func startVoice(choice: VoiceChoice, options: TurnOptions, recorder: AudioRecordingService, onFailure: @escaping (Error) -> Void) {
        guard voice == nil, offersVoice, acceptsTurn, !running, sendBlock == nil, open.failedId == nil else { return }
        let call = VoiceConversation(chat: self, onFailure: onFailure)
        voice = call
        call.start(choice: choice, options: options, recorder: recorder)
    }

    func stopVoice() {
        guard let call = voice else { return }
        voice = nil
        call.close()
    }

    func openVoiceSession(options: TurnOptions) async throws -> VoiceSession {
        guard offersVoice, acceptsTurn, !running, sendBlock == nil else { throw CancellationError() }
        let shown = controller.track()
        let store = openStore()
        patch { $0.failure = nil }
        let settings = turnSettings()
        let choice = presetChoice()
        let thinkingChosen = open.thinkingChosen
        let threadId = startChat(choice)
        let context = try await store.askContext(threadId, profile: settings.profile)
        try Task.checkCancellation()
        guard shown(), open.id == threadId, offersVoice else { throw CancellationError() }
        let request = VoiceSessionRequest(
            threadId: threadId,
            thread: context.thread.map { JSONObject($0.fields) },
            profile: context.profile.map(ProfileFieldsInput.init),
            projectId: settings.first && !store.local ? settings.projectId : nil,
            presetId: settings.first && settings.presetChosen ? Nullable(settings.presetId) : nil,
            options: leaveToPreset(options, choice, thinkingChosen: thinkingChosen)
        )
        let opened: VoiceSession = try await account.post(.voiceSession, request, keyless: store.local)
        try Task.checkCancellation()
        guard shown(), open.id == threadId, offersVoice else { throw CancellationError() }
        guard opened.threadId == threadId, !opened.instance.isEmpty, !opened.ticket.isEmpty else { throw HarnessError.invalidResponse }
        return opened
    }

    func followVoice(_ opened: VoiceSession) async throws {
        guard open.id == opened.threadId, offersVoice else { return }
        if open.local, !open.temporary {
            try await device.withVoiceThread(opened.threadId) {
                try await self.followVoiceRuns(opened)
            }
        } else {
            try await followVoiceRuns(opened)
        }
    }

    private func followVoiceRuns(_ opened: VoiceSession) async throws {
        guard !Task.isCancelled, open.id == opened.threadId, offersVoice else { return }
        var after: String?
        let shown = controller.track()
        // Read the stored chat's key while unlocked. The call is canceled
        // when the account loses the key or the user leaves this chat.
        let store = openStore()
        let key = try store.runKey()
        while !Task.isCancelled, shown(), open.id == opened.threadId, offersVoice {
            let runId: String?
            do {
                runId = try await account.client.nextVoiceRun(in: opened, after: after)
            } catch let error as HarnessError where error.code == HarnessErrorCode.voiceSessionEnded {
                return
            } catch let error as HarnessError where error.code == HarnessErrorCode.connection {
                try await Task.sleep(for: Constants.Voice.retry)
                continue
            }
            guard let runId else { continue }
            guard !Task.isCancelled, shown(), offersVoice else { return }
            after = runId
            await account.client.locate(threadId: opened.threadId, instance: opened.instance)
            let (body, run) = if let key {
                (RunBody(key: key, threadId: opened.threadId, runId: runId), DeviceRun?.none)
            } else {
                try await store.follow(opened.threadId, runId: runId)
            }
            guard !Task.isCancelled, shown(), offersVoice else { return }
            await controller.run(.follow, body, options: RunOptions(device: run, quiet: true))
        }
    }

    /// The message a turn adds, under the id the harness stores it with,
    /// with the answers it sends. A message queued behind a running reply
    /// shows in the queue instead, and a turn with nothing to send adds none.
    private func sentMessage(_ turn: Turn) -> Components.Schemas.MessageRecord? {
        guard turn.kind == .send, state.status != .streaming, state.status != .queued else { return nil }
        let sent = (turn.attachments ?? []).compactMap(\.uploaded)
        let answers = QuestionAnswering.unsent(in: state.messages, changes: answerDrafts[turn.threadId]?.widgets.mapValues(\.changes) ?? [:])
        guard !(turn.content ?? "").isEmpty || !(turn.quote ?? "").isEmpty || !sent.isEmpty || !answers.isEmpty else { return nil }
        let research = turn.options?.research == true
            ? Components.Schemas.Research(version: Constants.Research.defaultVersion)
            : nil
        return Components.Schemas.MessageRecord(
            id: turn.clientRequestId, role: .named(.user), createdAt: StoredThread.timestamp(Date()), content: turn.content ?? "", quote: turn.quote,
            attachments: sent.isEmpty ? nil : sent, answers: answers.isEmpty ? nil : answers, research: research
        )
    }

    /// A message as the view shows it, without its uploads' contents.
    private func shownMessage(_ record: Components.Schemas.MessageRecord) -> HarnessMessage {
        HarnessMessage(
            id: record.id, role: record.role, createdAt: record.createdAt, content: record.content, timeline: record.timeline,
            quote: record.quote, model: record.model, modelDisplayName: record.modelDisplayName, isError: record.isError,
            isInterrupted: record.isInterrupted, usage: record.usage, annotations: record.annotations,
            attachments: record.attachments?.map {
                Components.Schemas.AttachmentView(id: $0.id, kind: $0.kind, fileName: $0.fileName, mimeType: $0.mimeType, size: $0.size, thumbnail: $0.thumbnail, textContent: $0.textContent, description: $0.description)
            },
            answers: record.answers, research: record.research
        )
    }

    /// The messages a turn that regenerates, edits or continues leaves, as
    /// the harness applies it. A turn queued behind a running reply changes
    /// nothing yet.
    private func appliedTurn(_ turn: Turn) -> [HarnessMessage]? {
        let messages = state.messages
        guard state.status != .streaming, state.status != .queued,
              let index = messages.firstIndex(where: { $0.id == turn.messageId }) else { return nil }
        let target = messages[index]
        switch turn.kind {
        case .regenerate, .continue:
            guard target.role.value1 == .assistant else { return nil }
            return Array(messages[..<(turn.kind == .continue ? index + 1 : index)])
        case .edit:
            guard target.role.value1 == .user else { return nil }
            let sent = turn.attachments.map { $0.compactMap(\.uploaded) }
            var record = Components.Schemas.MessageRecord(id: turn.clientRequestId, role: .named(.user), createdAt: StoredThread.timestamp(Date()), content: turn.content ?? target.content ?? "", quote: turn.quote ?? target.quote)
            var edited = shownMessage(record)
            if let sent { record.attachments = sent.isEmpty ? nil : sent; edited = shownMessage(record) } else { edited.attachments = target.attachments }
            // An edited question still asks for deep research if it did.
            edited.research = target.research
            return Array(messages[..<index]) + [edited]
        default:
            return nil
        }
    }

    /// The compaction markers of messages a turn changed: a message it
    /// replaces, as an edit replaces its question, keeps the marker above it,
    /// and a marker at the end of the chat goes with the messages it covered.
    private static func keptMarkers(_ markers: [String: HarnessMessage], of messages: [HarnessMessage], replacedBy applied: [HarnessMessage]) -> [String: HarnessMessage] {
        var kept = markers
        for (index, message) in applied.enumerated() where messages.indices.contains(index) && messages[index].id != message.id {
            if let marker = markers[messages[index].id] { kept[message.id] = marker }
        }
        kept.removeValue(forKey: chatEndMarkerKey)
        return kept
    }

    /// Sends a turn of the open chat. Returns whether its run finished
    /// while the view still showed the chat.
    @discardableResult
    func send(_ fields: TurnFields) async -> Bool {
        await send(fields, keptAs: nil)
    }

    /// Sends a turn whose message is already kept as unaccepted under
    /// `waitingId`, if it waited for a reply to stop.
    private func send(_ fields: TurnFields, keptAs waitingId: String?) async -> Bool {
        stopVoice()
        // A turn sent while the reply stops goes once it stopped, since the
        // harness ends the turns queued behind a reply it stops.
        if stopping {
            guard !controller.holding else { return false }
            controller.holding = true
            let shown = controller.track()
            let waiting = UUID().uuidString.lowercased()
            keepUnaccepted(fields, turnId: waiting)
            await controller.stopped()
            controller.holding = false
            guard shown() else { return false }
            return await send(fields, keptAs: waiting)
        }
        let threads = openStore()
        guard acceptsTurn else { return false }
        patch { $0.failure = nil }
        var fields = fields
        // An upload made for a stored chat names where the harness kept its
        // file. A chat on this device neither sends nor keeps that.
        if threads.local { fields.attachments = fields.attachments?.map(\.withoutOriginal) }
        attachments.rememberSent(fields.attachments)
        // A turn the key could not be read for is not shown as sent.
        do { _ = try threads.runKey() } catch { report(error); return false }
        if open.id == nil, open.model.isEmpty { patch { $0.model = pickedModel } }
        let settings = turnSettings()
        let choice = presetChoice()
        let thinkingChosen = open.thinkingChosen
        let threadId = startChat(choice)
        var defaults = turnDefaults(threadId)
        defaults.options = leaveToPreset(defaults.options, choice, thinkingChosen: thinkingChosen)
        fields.options = fields.options.flatMap { leaveToPreset($0, choice, thinkingChosen: thinkingChosen) }
        // Where the harness offers it, a compaction on request summarizes the
        // latest exchange too, as the chat shows a marker at its end.
        if compactsLatestExchange, (fields.kind ?? defaults.kind) == .compact {
            defaults.compactLatest = true
        }
        // Deep research asks for the next question alone. The harness then
        // researches the turns that go on with it, as the answers to what the
        // research asked first, or an edit or regeneration of the question.
        if !isOpenChatStored {
            fields.options?.research = nil
            fields.options?.connectors = nil
        } else if researching, Self.researchKinds.contains(fields.kind ?? defaults.kind) {
            var options = fields.options ?? defaults.options ?? TurnOptions()
            options.research = true
            fields.options = options
            setResearch(false)
        }
        // This client shows the calls a reply makes to the account's
        // connectors and answers their approvals, which the harness offers
        // only to a client that asks. A question researched in depth calls
        // none.
        if offersConnectors, Self.connectorKinds.contains(fields.kind ?? defaults.kind), fields.options?.research != true {
            var options = fields.options ?? defaults.options ?? TurnOptions()
            options.connectors = true
            fields.options = options
        }
        let shown = controller.track()
        if let index = unacceptedMessages.firstIndex(where: { $0.id == waitingId }) {
            unacceptedMessages[index].id = defaults.clientRequestId
        } else {
            keepUnaccepted(fields, turnId: defaults.clientRequestId)
        }
        let before = state.messages
        let markers = state.markers
        // What the user typed in the chat's questions widgets is among the
        // answers the turn waits for and sends.
        writeTypedAnswers()
        let sent = sentMessage(fields.applied(to: defaults))
        if let sent {
            controller.updateView {
                $0.messages.append(shownMessage(sent))
                // A marker that ended the chat sits before the question sent
                // after it.
                if let end = $0.markers.removeValue(forKey: chatEndMarkerKey) { $0.markers[sent.id] = end }
            }
        }
        let applied = appliedTurn(fields.applied(to: defaults))
        if let applied { controller.updateView { $0.markers = Self.keptMarkers($0.markers, of: $0.messages, replacedBy: applied); $0.messages = applied } }
        // A turn that did not start leaves the chat as the harness stores it.
        let unapply = { [weak self] in
            guard let self, let applied, shown(), state.messages == applied else { return }
            controller.updateView { $0.messages = before; $0.markers = markers }
        }
        let status = state.status
        let submission = status == .streaming || status == .queued ? nil : Submission(threadId: threadId)
        func submit() async -> Bool {
            controller.retryPreparation = nil
            if let submission {
                controller.submission = submission
                controller.updateView { $0.status = .submitting; $0.runId = nil; $0.error = nil; $0.stopping = false; $0.compactTurn = fields.kind == .compact; $0.compacted = nil }
            }
            defer {
                if let submission, controller.submission === submission {
                    controller.submission = nil
                    controller.updateView { if $0.status == .submitting { $0.status = .idle; $0.stopping = false } }
                }
            }
            do {
                // The chat carries the answers picked so far once they are
                // saved, so the turn sends them.
                try await answersSaved(threadId)
                guard shown() else {
                    unapply()
                    return false
                }
                // Each attempt reads the key it is sent with, so a retry after
                // the key changed carries the current one.
                let key = try threads.runKey()
                guard let turn = try await threads.prepareTurn(threadId, defaults: defaults, fields: fields, key: key, settings: settings), shown() else {
                    unapply()
                    return false
                }
                let pending = PendingTurn(input: turn.resend, run: turn.run)
                controller.pending = pending
                if let sent, let keep = turn.keep { await keep(sent) }
                if !shown() || submission?.cancelled == true {
                    if let run = turn.run { controller.settle(run) }
                    if shown() { controller.pending = nil }
                    // The message a device chat kept shows the reply it never
                    // asked for as stopped.
                    if shown(), let sent, turn.keep != nil { controller.markCanceled([sent.id]) }
                    unapply()
                    return false
                }
                let ran = await controller.run(.turn, .turn(turn.input), options: RunOptions(submission: submission, device: turn.run))
                if controller.pending?.input == pending.input { unapply() }
                return ran
            } catch {
                if shown() {
                    if submission != nil { controller.retryPreparation = submit }
                    report(error)
                }
                unapply()
                return false
            }
        }
        return await submit()
    }

    /// Sends the answers picked since the last message as a message of their
    /// own, once those being saved are saved, while the chat they were
    /// submitted in is open.
    @discardableResult
    func submitAnswers(in threadId: String, options: TurnOptions? = nil) async -> Bool {
        guard open.id == threadId else { return false }
        return await send(TurnFields(kind: .send, options: options))
    }

    /// Stops the open chat's reply. The chat shows it stopping at once, and a
    /// stop asked again while it does sends nothing.
    func cancel() async throws {
        guard !stopping else { return }
        let request = RunRequest(key: try openStore().runKey(), threadId: open.id ?? "", runId: state.snapshot.thread?.activeRun?.runId ?? state.runId)
        guard running else { return try await controller.cancel(request) }
        let shown = controller.track()
        controller.updateView { $0.stopping = true }
        // A reply already streaming is the one stopped, which keeps saying so
        // even if the chat is left before its run ends. A compaction streams
        // no reply.
        if let last = state.messages.last, last.role.value1 == .assistant, !state.compactTurn { controller.markCanceled([last.id]) }
        do {
            try await controller.cancel(request)
        } catch {
            // A stop the harness refused leaves the reply running; a run it
            // no longer has ends with the reply's stream.
            if shown(), (error as? HarnessError)?.action != .reload { controller.updateView { $0.stopping = false } }
            throw error
        }
    }

    /// Answers a call of the open chat's reply that waits for the user's
    /// approval. The reply's stream then shows how the call went.
    func approve(_ approvalId: String, approved: Bool) async throws {
        guard let threadId = open.id, let runId = state.snapshot.thread?.activeRun?.runId ?? state.runId else {
            throw HarnessError(code: HarnessErrorCode.revisionConflict, message: "This action is not waiting for approval.", action: .reload)
        }
        try await controller.approve(Components.Schemas.ApprovalInput(
            key: try openStore().runKey(), threadId: threadId, runId: runId, approvalId: approvalId, approved: approved
        ))
    }

    /// Delivers a live steering instruction to the open chat's active run
    /// without canceling it, returning the server-assigned timeline `toolCallId`.
    @discardableResult
    func steerResearch(
        _ content: String,
        in targetThreadId: String? = nil,
        runId targetRunId: String? = nil,
        clientRequestId: String = UUID().uuidString.lowercased()
    ) async throws -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw HarnessError(code: HarnessErrorCode.badRequest, message: "Enter a steering instruction.", action: .stop)
        }
        guard offersResearchSteer || offersBunkerSteer, account.cloud else {
            throw HarnessError(code: HarnessErrorCode.runInFlight, message: "This reply is not accepting steering updates.", action: .reload)
        }
        let threadId: String
        let runId: String
        if let targetThreadId, let targetRunId {
            if open.id == targetThreadId {
                guard !open.onDevice, activeSteerKind != nil else {
                    throw HarnessError(code: HarnessErrorCode.runInFlight, message: "This reply is not accepting steering updates.", action: .reload)
                }
            } else {
                guard !list.isOnDevice(targetThreadId) else {
                    throw HarnessError(code: HarnessErrorCode.runInFlight, message: "This reply is not accepting steering updates.", action: .reload)
                }
            }
            threadId = targetThreadId
            runId = targetRunId
        } else {
            guard !open.onDevice,
                  activeSteerKind != nil,
                  let openId = open.id,
                  let activeRunId = state.runId ?? state.snapshot.thread?.activeRun?.runId else {
                throw HarnessError(code: HarnessErrorCode.runInFlight, message: "This reply is not accepting steering updates.", action: .reload)
            }
            threadId = openId
            runId = activeRunId
        }
        return try await controller.steerResearch(SteerInput(
            key: try storeOf(threadId).runKey(),
            threadId: threadId,
            runId: runId,
            clientRequestId: clientRequestId,
            content: trimmed
        ))
    }

    /// Has the account notified, on the device the push token names alone,
    /// once a run of a chat ends, and says whether it will be. The request
    /// carries what a stop of the run would: the content key of a chat the
    /// harness stores.
    func notifyWhenDone(_ run: NotifiableRun, tag: String, device: String) async throws -> Bool {
        try await controller.notify(NotifyInput(key: try storeOf(run.threadId).runKey(), threadId: run.threadId, runId: run.runId, tag: tag, device: device))
    }

    /// The harness regenerates the reply it is named. A message is named by
    /// its index: a reply, or the user message it answers. A user message
    /// left without a reply is sent again with its own text. A run in
    /// progress is stopped first.
    @discardableResult
    func regenerate(at index: Int, options: TurnOptions? = nil) async -> Bool {
        let messages = state.messages
        guard messages.indices.contains(index) else { return false }
        let target = messages[index]
        let reply = target.role.value1 == .assistant ? target : (messages.indices.contains(index + 1) && messages[index + 1].role.value1 == .assistant ? messages[index + 1] : nil)
        var fields = TurnFields(options: options)
        if let reply {
            fields.kind = .regenerate
            fields.messageId = reply.id
            fields.content = ""
        } else {
            fields.kind = .edit
            fields.messageId = target.id
            fields.content = target.content ?? ""
        }
        if running { try? await cancel() }
        return await send(fields)
    }

    /// Asks the model to resume a reply where it stopped. The harness drops
    /// the messages after it, so the continued reply ends the chat.
    @discardableResult
    func continueReply(at index: Int, options: TurnOptions? = nil) async -> Bool {
        guard state.messages.indices.contains(index), state.messages[index].role.value1 == .assistant else { return false }
        return await send(TurnFields(kind: .continue, content: "", messageId: state.messages[index].id, options: options))
    }

    /// Reconnects to the open chat's run, or sends again the turn whose
    /// acceptance never arrived.
    @discardableResult
    func reconnect() async -> Bool {
        patch { $0.failure = nil }
        if let prepare = controller.retryPreparation { return await prepare() }
        let threads = openStore()
        if let pending = controller.pending {
            var input = pending.input
            do { input.key = try threads.runKey() } catch { report(error); return false }
            if let run = pending.run { controller.begin(run) }
            return await controller.run(.turn, .turn(input), options: RunOptions(device: pending.run))
        }
        if let threadId = open.id, let runId = state.runId ?? state.snapshot.thread?.activeRun?.runId {
            do {
                let (body, run) = try await threads.follow(threadId, runId: runId)
                return await controller.run(.follow, body, options: RunOptions(device: run))
            } catch {
                report(error)
                return false
            }
        }
        if let threadId = open.id {
            do { _ = try await openChat(threadId, local: open.local) } catch { report(error) }
        }
        return false
    }

    /// Retries what failed: a run that ended with an error runs again, as
    /// the harness decides from the chat, and a compaction compacts again,
    /// as the chat shows it does; a refused request or a dropped stream
    /// reconnects.
    @discardableResult
    func retry(options: TurnOptions? = nil) async -> Bool {
        let failedRun = state.failedRun != nil && state.status == .error
        guard failedRun || hasRetryableMessage else { return await reconnect() }
        return await send(TurnFields(kind: failedRun && state.compactTurn ? .compact : .retry, options: options))
    }

    /// The harness summarizes a chat's latest exchange too when the user
    /// asks it to compact the chat, rather than keeping it as it is.
    var compactsLatestExchange: Bool {
        account.session?.features.additionalProperties["compactLatest"] == true
    }

    /// Whether the open chat can be compacted now: it is stored, no reply
    /// runs, and it holds messages for the harness to summarize.
    var canCompact: Bool {
        guard let id = open.id, open.unsaved != id, open.failedId == nil, !running, acceptsTurn else { return false }
        return state.compactable(includingLatest: compactsLatestExchange)
    }

    /// Compacts the open chat on request: the harness summarizes its
    /// messages without asking the model.
    @discardableResult
    func compact(options: TurnOptions? = nil) async -> Bool {
        guard canCompact else { return false }
        return await send(TurnFields(kind: .compact, options: options))
    }

    /// Asks the harness for new arguments for a widget call, while the chat
    /// shows no run or error of its own. Returns why the retry did not repair
    /// the widget, if it did not.
    func retryToolCall(_ toolCallId: String) async -> HarnessErrorBody? {
        let threads = openStore()
        guard let threadId = open.id, open.loadingId == nil, moving[threadId] == nil, !running, state.status != .submitting,
              !(threads.local && controller.startingThread != nil) else {
            return HarnessErrorBody(code: HarnessErrorCode.threadNotFound, message: "This widget cannot be regenerated now.", action: .stop)
        }
        let shown = controller.track()
        let widgetRetry = WidgetRetry()
        do {
            let key = try threads.runKey()
            guard let turn = try await threads.prepareTurn(threadId, defaults: turnDefaults(threadId), fields: TurnFields(kind: .retryToolCall, content: "", toolCallId: toolCallId), key: key, settings: turnSettings()), shown() else {
                return HarnessErrorBody(code: HarnessErrorCode.threadNotFound, message: "This widget cannot be regenerated now.", action: .stop)
            }
            let repaired = await controller.run(.turn, .turn(turn.input), options: RunOptions(device: turn.run, widgetRetry: widgetRetry))
            return repaired ? nil : (widgetRetry.failure ?? RunController.connectionLost)
        } catch {
            return (error as? HarnessError)?.detail ?? RunController.connectionLost
        }
    }

    func sendQueued(_ queueId: String) async throws {
        try await controller.sendQueued(RunRequest(key: try openStore().runKey(), threadId: open.id ?? "", queueId: queueId))
    }

    func removeQueued(_ queueId: String, in targetThreadId: String? = nil) async throws {
        let threadId = targetThreadId ?? open.id ?? ""
        let key = try targetThreadId.map { try storeOf($0).runKey() } ?? openStore().runKey()
        try await controller.removeQueued(RunRequest(key: key, threadId: threadId, queueId: queueId))
    }

    // MARK: - Settings of the open chat

    func setModel(_ model: String) {
        patch { $0.model = model; $0.modelChosen = true }
    }

    /// Deep research searches the web, so turning web search off turns it
    /// off.
    func setWebSearch(_ enabled: Bool) {
        patch {
            $0.webSearch = enabled
            if !enabled { $0.research = false }
        }
    }

    func setThinkingEnabled(_ enabled: Bool) {
        patch {
            if $0.id == nil {
                $0.thinkingChosen = true
                $0.thinkingEnabled = enabled
            } else {
                $0.threadThinkingEnabled = enabled
            }
        }
    }

    func setReasoningEffort(_ effort: ReasoningEffort) {
        patch {
            if $0.id == nil {
                $0.reasoningEffortChosen = true
                $0.reasoningEffort = effort
            } else {
                $0.threadReasoningEffort = effort
            }
        }
    }

    /// Whether the account may research its questions in depth: the harness
    /// offers it to the caller, and web search is not turned off in Settings.
    var researchOffered: Bool {
        account.session?.features.additionalProperties[Constants.Research.feature] == true
            && (account.effectiveProfile.webSearchAvailable ?? ProfileDefaults.webSearchAvailable)
    }

    var researchAvailable: Bool {
        researchOffered && account.cloud && !open.onDevice
    }

    /// Whether the harness accepts live steering updates for active deep
    /// research runs.
    var offersResearchSteer: Bool {
        account.session?.features.additionalProperties[Constants.Research.steerFeature] == true
    }

    /// Whether the harness accepts live steering updates for active Bunker runs.
    var offersBunkerSteer: Bool {
        account.session?.features.additionalProperties[Constants.Bunker.steerFeature] == true
    }

    /// Which kind of active run in the open chat can currently accept live
    /// steering updates.
    var activeSteerKind: ChatState.SteerKind? {
        guard isOpenChatStored, open.id != nil else { return nil }
        if offersResearchSteer && state.isSteerableResearchRun { return .research }
        if offersBunkerSteer && state.isSteerableBunkerRun { return .bunker }
        return nil
    }

    /// Whether the open chat currently streams an active deep research or
    /// Bunker run that can take live steering instructions.
    var canSteerResearch: Bool {
        activeSteerKind != nil
    }

    /// The open chat's next question is researched on the web at length
    /// before it is answered.
    var researching: Bool { open.research && researchAvailable }

    /// Whether the open chat's replies may call the tools of the account's
    /// connectors: the harness offers them to the caller, and stores the
    /// chat.
    var offersConnectors: Bool {
        account.session?.features.additionalProperties[Constants.Connectors.feature] == true
            && account.cloud && !open.onDevice
    }

    /// Whether the open chat's turns may run inside the account's Bunker.
    var offersBunker: Bool {
        account.offersBunker && !open.onDevice
    }

    func setResearch(_ enabled: Bool) {
        patch { $0.research = enabled && researchAvailable }
    }

    /// Quotes text for the open chat's next message, in place of any quoted
    /// before, or quotes none.
    func setQuote(_ quote: String?) {
        patch { $0.quote = quote }
    }

    /// The text quoted for the open chat's next message, which the message
    /// being sent takes: the quote goes with that message alone.
    func takeQuote() -> String? {
        guard let quote = open.quote else { return nil }
        setQuote(nil)
        return quote
    }

    func setTemporary(_ temporary: Bool) {
        stopVoice()
        patch {
            $0.temporary = temporary
            if temporary { $0.research = false }
        }
    }

    func setProject(_ projectId: String?) {
        if projectId != open.projectId { stopVoice() }
        patch { $0.projectId = projectId }
    }

    /// Chooses the open chat's prompt. A new chat shows what the prompt
    /// chooses until its first turn; the harness applies the prompt's
    /// settings to a chat it is named for, and the chat then shows them.
    func selectPreset(_ next: String?) async throws {
        guard let threadId = open.id else {
            patch {
                $0.presetChosen = true
                $0.chosenPresetId = next
                $0.modelChosen = false
                $0.webSearch = nil
                $0.thinkingChosen = false
                $0.thinkingEnabled = nil
                $0.reasoningEffortChosen = false
                $0.reasoningEffort = nil
            }
            return
        }
        let before = (chosen: open.presetChosen, presetId: open.chosenPresetId)
        patch { $0.presetChosen = true; $0.chosenPresetId = next }
        let summary: ThreadSummary?
        do {
            summary = try await update(threadId, ThreadPatch(presetId: Nullable(next)))
        } catch {
            // A refused choice shows the prompt the chat kept.
            if open.id == threadId, open.chosenPresetId == next {
                patch { $0.presetChosen = before.chosen; $0.chosenPresetId = before.presetId }
            }
            throw error
        }
        if let summary, open.id == threadId {
            patch {
                $0.model = summary.model
                $0.webSearch = nil
                $0.thinkingChosen = false
                $0.thinkingEnabled = nil
                $0.reasoningEffortChosen = false
                $0.reasoningEffort = nil
                $0.threadThinkingEnabled = summary.thinkingEnabled
                $0.threadReasoningEffort = summary.reasoningEffort.flatMap(ReasoningEffort.init(rawValue:))
            }
        }
    }

    // MARK: - Actions

    private func showSummary(_ summary: ThreadSummary) {
        controller.updateView { $0.snapshot.thread = summary }
    }

    private func requireIdle(_ threadId: String) throws {
        if moving[threadId] != nil || controller.deviceRuns[threadId] != nil || controller.startingThread == threadId || (open.id == threadId && (running || voice != nil)) {
            throw HarnessTransfers.inFlight
        }
    }

    /// A chat takes no changes until its move has ended, the open chat's
    /// reopening included.
    private func whileMoving<T>(_ threadId: String, _ move: @escaping () async throws -> T) async throws -> T {
        // A move copies the chat as stored, so the answers picked in it are
        // saved first.
        let task = Task { [self] in
            try await answersSaved(threadId)
            return try await move()
        }
        let tracked = Task<Void, Error> { _ = try await task.value }
        moving[threadId] = tracked
        defer { if moving[threadId] == tracked { moving[threadId] = nil } }
        return try await task.value
    }

    /// A new title or favorite state shows at once, and goes back when the
    /// chat's store refuses it.
    @discardableResult
    func update(_ threadId: String, _ patch: ThreadPatch) async throws -> ThreadSummary? {
        guard moving[threadId] == nil else { return nil }
        let store = storeOf(threadId)
        let unlist = list.preview(threadId, patch)
        let shown = state.snapshot.thread
        var titled: ThreadSummary?
        if var current = shown, current.id == threadId, let title = patch.title, open.id == threadId {
            current.title = title
            current.titleState = .named(.manual)
            titled = current
            showSummary(current)
        }
        let undo = { [weak self] in
            unlist()
            if let self, let shown, let titled, state.snapshot.thread == titled { showSummary(shown) }
        }
        updates += 1
        let update = updates
        let summary: ThreadSummary?
        do {
            summary = try await store.update(threadId, patch)
        } catch {
            undo()
            throw error
        }
        guard let summary else {
            undo()
            return nil
        }
        // The latest change answered shows the chat; one asked earlier and
        // answered later does not show it as it was before.
        if open.id == threadId, update > latestShown[threadId, default: 0] {
            latestShown[threadId] = update
            showSummary(summary)
        }
        return summary
    }

    /// A deleted chat leaves the list and the view at once, and is listed
    /// again when its store refuses to delete it.
    func remove(_ threadId: String) async throws {
        _ = try? await moving[threadId]?.value
        if let runId = controller.deviceRuns[threadId]?.run?.runId {
            Task { try? await controller.cancel(RunRequest(threadId: threadId, runId: runId)) }
        }
        let store = storeOf(threadId)
        let finishRemoval = list.previewRemoval(threadId)
        defer { finishRemoval() }
        if open.id == threadId { reset() }
        try await store.remove(threadId)
        controller.forgetReceipt(of: threadId)
    }

    /// Every chat can be deleted but the favorites: only stored chats are
    /// favorites, and the harness keeps them.
    var canKeepFavorites: Bool {
        account.cloud && account.session?.features.additionalProperties[Self.keepPinnedFeature] == true
    }

    /// Whether the profile can keep always being notified of replies.
    var offersAlwaysNotify: Bool {
        account.session?.features.additionalProperties[Self.alwaysNotifyFeature] == true
    }

    /// Deletes every chat the user can see here: the harness's stored chats
    /// with cloud sync, and the chats kept on this device. The favorites
    /// stay stored and listed when they are to be kept and can be.
    func removeAll(keepingFavorites: Bool = false) async throws {
        for move in moving.values { _ = try? await move.value }
        let keepPinned = keepingFavorites && canKeepFavorites
        var cloudDeleted = false
        if account.cloud {
            let _: Deleted = try await account.post(.deleteAll, DeleteAllRequest(keepPinned: keepPinned ? true : nil))
            cloudDeleted = true
        }
        try await device.deleteAll()
        controller.clearReceipts()
        // The harness keeps chats' last replies for a while for this device
        // to collect. They are deleted here whether or not it hears.
        let account = account
        Task {
            do {
                let _: RawJSON = try await account.post(.deleteAll, DeleteAllRequest(local: true), keyless: true)
            } catch {
                Self.logger.error("Failed to tell the chat service chats were deleted: \(error, privacy: .private)")
            }
        }
        reset()
        list.clearCloud(confirmedEmpty: cloudDeleted && !keepPinned, keepingFavorites: keepPinned)
        list.reloadDevice()
        if keepPinned { await list.reload().value }
    }

    /// Forks the open chat from a message into a new chat holding the
    /// messages through it, and opens the fork once `opening` has returned,
    /// unless the view moved to another chat meanwhile.
    func fork(at messageIndex: Int, opening: @MainActor (_ forkId: String) async -> Void = { _ in }) async throws -> String? {
        guard let threadId = open.id, !open.temporary, state.messages.indices.contains(messageIndex) else { return nil }
        let messageId = state.messages[messageIndex].id
        let store = storeOf(threadId)
        let shown = controller.track()
        guard let forkId = try await store.fork(threadId, messageId: messageId), shown() else { return nil }
        await opening(forkId)
        guard shown() else { return nil }
        _ = try await openChat(forkId, local: store.local)
        return forkId
    }

    /// Message actions change one message of the open chat. The change shows
    /// at once and goes back when the chat's store refuses it; the chat then
    /// shows as its store answers, after the earlier messages the view
    /// loaded.
    private func changeMessage(
        at index: Int,
        _ change: (ThreadStore, String, String) async throws -> ThreadResult?,
        _ changeLoaded: @escaping ([HarnessMessage], String) -> [HarnessMessage]
    ) async throws {
        let before = state.messages
        let markers = state.markers
        guard let threadId = open.id, before.indices.contains(index), moving[threadId] == nil else { return }
        let messageId = before[index].id
        let shown = controller.track()
        // A change applies to the messages with their compaction markers, as
        // the harness keeps them.
        let changed = changeLoaded(state.messagesWithMarkers, messageId)
        controller.updateView { $0.messages = changed.shown; $0.markers = changed.markers() }
        let undo = { [weak self] in
            guard let self, shown(), state.messages == changed.shown else { return }
            controller.updateView { $0.messages = before; $0.markers = markers }
        }
        let result: ThreadResult?
        do {
            result = try await change(storeOf(threadId), threadId, messageId)
        } catch {
            undo()
            throw error
        }
        guard let result else {
            undo()
            return
        }
        guard shown() else { return }
        controller.updateView { state in
            var loaded = state
            let reapplied = changeLoaded(state.messagesWithMarkers, messageId)
            loaded.messages = reapplied.shown
            loaded.markers = reapplied.markers()
            let shown = ChatReducer.afterLoaded(loaded, result.window.messages, hasOlder: result.window.hasOlder)
            state.messages = shown.messages
            state.hasOlder = shown.hasOlder
            state.markers = shown.markers
            state.snapshot.thread = ThreadSummary(of: result.window)
        }
    }

    /// The messages without the compaction markers from `start` on, as the
    /// harness removes the markers whose summaries covered a message it
    /// deletes or rewrites.
    private static func withoutMarkers(_ messages: [HarnessMessage], from start: Int) -> [HarnessMessage] {
        Array(messages[..<start]) + messages[start...].filter { $0.role.value1 != .compaction }
    }

    /// Removes one message; its reply, or the message it answers, stays. A
    /// chat keeps its last message.
    func deleteMessage(at index: Int) async throws {
        guard state.messages.count > 1 || state.hasOlder else { return }
        try await changeMessage(at: index) { store, threadId, messageId in
            try await store.deleteMessage(threadId, messageId: messageId)
        } _: { messages, messageId in
            guard let position = messages.firstIndex(where: { $0.id == messageId }) else { return messages }
            var kept = messages
            kept.remove(at: position)
            return Self.withoutMarkers(kept, from: position)
        }
    }

    /// Rewrites a reply's text in place; later messages stay.
    func editReply(at index: Int, content: String) async throws {
        guard state.messages.indices.contains(index), state.messages[index].role.value1 == .assistant else { return }
        try await changeMessage(at: index) { store, threadId, messageId in
            try await store.editReply(threadId, messageId: messageId, content: content)
        } _: { messages, messageId in
            let rewritten = messages.map { $0.id == messageId ? Self.rewrittenReply($0, content) : $0 }
            guard let position = messages.firstIndex(where: { $0.id == messageId }) else { return rewritten }
            return Self.withoutMarkers(rewritten, from: position + 1)
        }
    }

    /// A reply with its text rewritten, as the harness rewrites it: its
    /// content blocks collapse into one holding the text, where the first
    /// was.
    private static func rewrittenReply(_ message: HarnessMessage, _ text: String) -> HarnessMessage {
        let timeline = message.timeline ?? []
        let first = timeline.firstIndex { $0._type.value1 == .content }
        let edited = TimelineBlock(id: first.map { timeline[$0].id } ?? editedContentId, _type: .named(.content), content: text)
        var blocks: [TimelineBlock] = []
        for (index, block) in timeline.enumerated() {
            if index == first, !text.isEmpty { blocks.append(edited) }
            if block._type.value1 != .content { blocks.append(block) }
        }
        if first == nil, !text.isEmpty { blocks.append(edited) }
        var rewritten = message
        rewritten.content = text
        rewritten.timeline = blocks.isEmpty ? nil : blocks
        return rewritten
    }

    // MARK: - Artifacts

    private static func drawsArtifact(_ message: HarnessMessage) -> Bool {
        message.timeline?.contains { $0._type.value1 == .toolCall && $0.name == HarnessArtifacts.widgetName } == true
    }

    func retryArtifactLookup(in threadId: String) {
        guard open.id == threadId, artifactLookup == .failed else { return }
        followArtifacts()
    }

    /// Reads which of the open stored chat's artifact cards another version
    /// followed, where the harness keeps artifacts apart from the chats that
    /// drew them. A chat on this device keeps its artifacts to itself, and a
    /// chat that shows no card has none to read.
    private func followArtifacts() {
        guard account.session?.features.additionalProperties[HarnessArtifacts.versionsFeature] == true,
              !open.onDevice, let threadId = open.id, open.unsaved != threadId,
              state.messages.contains(where: Self.drawsArtifact) else {
            artifactsRead?.cancel()
            artifactsRead = nil
            artifactLookup = .notRequired
            return
        }
        let shown = controller.track()
        let account = account
        artifactsRead?.cancel()
        artifactLookup = .checking
        artifactsRead = Task { [weak self] in
            do {
                let drawn = try await HarnessArtifacts.thread(account, threadId: threadId)
                guard !Task.isCancelled, let self, shown(), self.open.id == threadId else { return }
                self.artifactLookup = .ready(Dictionary(drawn.map { ($0.call, $0) }) { _, last in last })
            } catch {
                guard !Task.isCancelled, let self, shown(), self.open.id == threadId else { return }
                self.artifactLookup = .failed
                Self.logger.error("Failed to read the artifacts of a chat: \(error, privacy: .private)")
            }
        }
    }

    // MARK: - Answers

    private static func isCall(_ block: TimelineBlock, _ toolCallId: String) -> Bool {
        block._type.value1 == .toolCall && (block.toolCallId ?? block.id) == toolCallId
    }

    /// The call of a widget of the open chat, and the reply holding it.
    private func widgetCall(_ toolCallId: String) -> (call: TimelineBlock, messageId: String)? {
        for message in state.messages {
            if let call = message.timeline?.first(where: { Self.isCall($0, toolCallId) }) { return (call, message.id) }
        }
        return nil
    }

    /// The answers a questions widget of the open chat shows: those its chat
    /// saved, under the changes not saved yet. The chat shows none of a
    /// widget it does not hold.
    func answers(toolCallId: String) -> QuestionAnswers? {
        guard let call = widgetCall(toolCallId)?.call else { return nil }
        return answers(toolCallId, savedIn: call)
    }

    private func answers(_ toolCallId: String, savedIn call: TimelineBlock) -> QuestionAnswers {
        let saved = QuestionAnswers(call)
        guard let threadId = open.id, let changes = answerDrafts[threadId]?.widgets[toolCallId]?.changes else { return saved }
        return QuestionAnswering.applying(changes, to: saved)
    }

    /// How saving a questions widget's answers goes, while it has changes
    /// not saved.
    func answerSaveStatus(toolCallId: String) -> AnswerSaveStatus? {
        guard let threadId = open.id, let drafts = answerDrafts[threadId], drafts.widgets[toolCallId] != nil else { return nil }
        return drafts.failed ? .failed : .saving
    }

    /// The answers a message last sent of a questions widget of the open
    /// chat. A widget shows answers the next message sends while they differ
    /// from these.
    func sentAnswers(toolCallId: String) -> QuestionAnswers {
        QuestionAnswering.sentAnswers(in: state.messages)[toolCallId] ?? QuestionAnswers()
    }

    /// Whether a question that asks for one takes an answer the user writes.
    var takesWrittenAnswers: Bool {
        account.session?.features.additionalProperties[Self.writtenAnswersFeature] == true
    }

    /// A question of a questions widget of the open chat, with the answers
    /// the widget shows and the reply holding it.
    private func askedQuestion(_ questionId: String, of toolCallId: String) -> (question: QuestionSet.Question, shown: QuestionAnswers, messageId: String)? {
        guard let widget = widgetCall(toolCallId),
              let question = QuestionSet(arguments: widget.call.arguments ?? "")?.questions.first(where: { $0.id == questionId }) else { return nil }
        return (question, answers(toolCallId, savedIn: widget.call), widget.messageId)
    }

    /// Picks the options of a question in a questions widget of the open
    /// chat, or leaves it unanswered with nil. The answer shows at once; the
    /// chat saves it once the write under way, if any, has returned, with
    /// the latest options picked of each question changed meanwhile. An
    /// option picked of a single-choice question replaces what the user
    /// wrote or is typing in answer to it.
    func answer(toolCallId: String, questionId: String, optionIds: [String]?) {
        guard acceptsAnswers, let threadId = open.id, let asked = askedQuestion(questionId, of: toolCallId) else { return }
        var changes = AnswerChanges.picking(optionIds, of: asked.question, shown: asked.shown)
        // A harness that takes no written answers is not sent any to forget.
        if !takesWrittenAnswers { changes.written = [:] }
        if optionIds != nil, asked.question.selection == .single {
            _ = typedAnswers.take(TypedAnswers.Widget(threadId: threadId, toolCallId: toolCallId), questionId: questionId)
        }
        change(toolCallId, of: asked.messageId, in: threadId, changes)
    }

    /// Takes what the user wrote as the answer to a question in a questions
    /// widget of the open chat, or takes it back when it says nothing. It
    /// shows and is saved as the options picked are. What the question is
    /// already answered with in writing is not saved again.
    func write(toolCallId: String, questionId: String, text: String) {
        guard takesWrittenAnswers, acceptsAnswers, let threadId = open.id,
              let asked = askedQuestion(questionId, of: toolCallId), asked.question.freeText else { return }
        let written = QuestionSet.writtenAnswer(text)
        guard written != asked.shown.written[questionId] else { return }
        change(toolCallId, of: asked.messageId, in: threadId, .writing(written, of: asked.question, shown: asked.shown))
    }

    /// Takes what the user typed in answer to a question of the open chat as
    /// its written answer. It stays typed while the chat takes no answers.
    func writeTyped(toolCallId: String, questionId: String) {
        guard acceptsAnswers, let threadId = open.id,
              let text = typedAnswers.take(TypedAnswers.Widget(threadId: threadId, toolCallId: toolCallId), questionId: questionId) else { return }
        write(toolCallId: toolCallId, questionId: questionId, text: text)
    }

    /// Takes what the user typed in every field of the open chat as answers.
    private func writeTypedAnswers() {
        for (widget, typed) in typedAnswers.texts where widget.threadId == open.id {
            for questionId in typed.keys { writeTyped(toolCallId: widget.toolCallId, questionId: questionId) }
        }
    }

    /// Shows a change to the answers of a questions widget at once. The chat
    /// saves it once the write under way, if any, has returned, with the
    /// latest change to each question changed meanwhile.
    private func change(_ toolCallId: String, of messageId: String, in threadId: String, _ changes: AnswerChanges) {
        var drafts = answerDrafts[threadId] ?? AnswerDrafts()
        var widget = drafts.widgets[toolCallId] ?? AnswerDrafts.Widget(messageId: messageId)
        widget.changes.merge(changes)
        drafts.widgets[toolCallId] = widget
        drafts.failed = false
        answerDrafts[threadId] = drafts
        saveAnswers(threadId)
    }

    /// Saves again the open chat's answers that could not be saved.
    func retryAnswers() {
        guard acceptsAnswers, let threadId = open.id, var drafts = answerDrafts[threadId], drafts.failed else { return }
        drafts.failed = false
        answerDrafts[threadId] = drafts
        saveAnswers(threadId)
    }

    /// Waits until a chat's answers are saved: the write under way, those of
    /// the changes made meanwhile, and those that could not be saved, which
    /// are saved again. Throws why they still could not be, so a turn is not
    /// sent without them.
    func answersSaved(_ threadId: String) async throws {
        if answerDrafts[threadId]?.failed == true {
            answerDrafts[threadId]?.failed = false
            saveAnswers(threadId)
        }
        await answerWrites[threadId]?.value
        if answerDrafts[threadId]?.failed == true, let failure = answerFailures[threadId] { throw failure }
    }

    /// Saves a chat's answers, one widget at a time, unless a write of them
    /// is under way, which saves the changes made meanwhile once it returns.
    private func saveAnswers(_ threadId: String) {
        guard answerWrites[threadId] == nil else { return }
        answerWrites[threadId] = Task { [weak self] in
            while await self?.saveNextAnswers(threadId) == true {}
            self?.answerWrites[threadId] = nil
            // A chat that refused a widget's answers is read again only once
            // its other answers are saved, so the read holds them.
            if let self, let refusal = self.answerRefusals.removeValue(forKey: threadId), self.open.id == threadId { self.report(refusal) }
        }
    }

    /// Saves one widget's changes of a chat, through the chat's store.
    /// Returns whether to go on with the changes left. A widget, question or
    /// option the chat no longer holds drops the changes and shows the chat
    /// as it is stored; any other failure keeps them to try again.
    private func saveNextAnswers(_ threadId: String) async -> Bool {
        guard let drafts = answerDrafts[threadId], !drafts.failed, let next = drafts.widgets.first else { return false }
        let toolCallId = next.key
        let saving = next.value
        do {
            let result = try await storeOf(threadId).answer(threadId, messageId: saving.messageId, toolCallId: toolCallId, answers: saving.changes)
            guard let result else {
                throw HarnessError(code: HarnessErrorCode.localSaveFailed, message: "The answers could not be saved with this chat.", action: .retry)
            }
            if open.id == threadId { showSavedAnswers(toolCallId, saving.changes, result) }
            dropSaved(threadId, toolCallId, saving.changes)
            return true
        } catch let error as HarnessError where error.action == .reload {
            // Only the widget the chat refused loses its picks; the chat's
            // other widgets go on saving theirs.
            answerDrafts[threadId]?.widgets[toolCallId] = nil
            typedAnswers.forget(TypedAnswers.Widget(threadId: threadId, toolCallId: toolCallId))
            if answerDrafts[threadId]?.widgets.isEmpty == true { answerDrafts[threadId] = nil }
            answerRefusals[threadId] = error
            return true
        } catch {
            Self.logger.error("Failed to save the answers to a chat's questions: \(error, privacy: .private)")
            answerFailures[threadId] = error
            answerDrafts[threadId]?.failed = true
            return false
        }
    }

    /// Shows a widget's answers as its chat saved them: as the chat the store
    /// answered with holds them, or else with the changes saved applied.
    private func showSavedAnswers(_ toolCallId: String, _ changes: AnswerChanges, _ result: ThreadResult) {
        let stored = result.window.messages.compactMap { message in message.timeline?.first { Self.isCall($0, toolCallId) } }.first
        controller.updateView { state in
            state.messages = state.messages.map { message -> HarnessMessage in
                guard var timeline = message.timeline, let index = timeline.firstIndex(where: { Self.isCall($0, toolCallId) }) else { return message }
                let saved = stored.map { QuestionAnswers($0) } ?? QuestionAnswering.applying(changes, to: QuestionAnswers(timeline[index]))
                timeline[index].answers = saved.picked.isEmpty ? nil : TimelineBlock.AnswersPayload(additionalProperties: saved.picked)
                timeline[index].written = saved.written.isEmpty ? nil : TimelineBlock.WrittenPayload(additionalProperties: saved.written)
                var shown = message
                shown.timeline = timeline
                return shown
            }
        }
    }

    /// Drops the changes a write saved, but those of questions changed again
    /// while it was under way.
    private func dropSaved(_ threadId: String, _ toolCallId: String, _ saved: AnswerChanges) {
        guard var drafts = answerDrafts[threadId] else { return }
        if var widget = drafts.widgets[toolCallId] {
            widget.changes.picked = widget.changes.picked.filter { saved.picked[$0.key] != $0.value }
            widget.changes.written = widget.changes.written.filter { saved.written[$0.key] != $0.value }
            drafts.widgets[toolCallId] = widget.changes.isEmpty ? nil : widget
        }
        answerDrafts[threadId] = drafts.widgets.isEmpty ? nil : drafts
    }

    func share(_ threadId: String) async throws -> String {
        try await storeOf(threadId).share(threadId)
    }

    /// Every message before those shown, which the store gives a page at a
    /// time.
    func older() async throws {
        guard let threadId = open.id else { return }
        let shown = controller.track()
        // A chat whose cards are all among its earlier messages reads its
        // artifacts once a page shows one.
        defer { if shown(), artifactsRead == nil { followArtifacts() } }
        // Each page is read from the first message of the page after it,
        // which may be one this client leaves out.
        var before = state.messages.first?.id
        while state.hasOlder {
            let page = try await storeOf(threadId).older(threadId, before: before)
            guard shown() else { return }
            let earlier = page.messages.shown.filter { message in !state.messages.contains { $0.id == message.id } }
            controller.updateView { state in
                state.markers.merge(page.messages.markers(before: state.messages.first?.id)) { kept, _ in kept }
                state.messages = earlier + state.messages
                state.hasOlder = page.hasOlder
            }
            guard let first = page.messages.first?.id, first != before else { return }
            before = first
        }
    }

    /// Moves a stored chat to this device under the same id. A chat the
    /// harness stored a moment ago is put back as it was on the device.
    func moveToDevice(_ threadId: String, original: DeviceChatCopy? = nil) async throws {
        try requireIdle(threadId)
        try await whileMoving(threadId) { [self] in
            let moved: StoredThread
            if let original {
                moved = try await HarnessTransfers.placeOnDevice(account, store: device, thread: original.thread, originals: original.originals)
            } else {
                moved = try await HarnessTransfers.moveToDevice(account, store: device, threadId: threadId)
            }
            list.cloud.remove(threadId)
            list.deviceEdits.add(moved.summary)
            if open.id == threadId { _ = try await openChat(threadId, local: true) }
        }
    }

    /// Moves a chat from this device to the cloud under the same id, and
    /// returns the device copy it replaced.
    @discardableResult
    func moveToCloud(_ threadId: String) async throws -> DeviceChatCopy {
        try requireIdle(threadId)
        return try await whileMoving(threadId) { [self] in
            let (summary, original) = try await HarnessTransfers.moveToCloud(account, store: device, threadId: threadId)
            list.deviceEdits.remove(threadId)
            list.cloud.add(summary)
            if open.id == threadId { _ = try await openChat(threadId, local: false) }
            return original
        }
    }

    /// Keeps the open temporary chat under the same id where new chats are
    /// stored: in the cloud with cloud sync, or else on this device, once no
    /// run of it is left, so the reply is stored with it.
    func saveTemporary() async throws {
        guard let threadId = open.id, open.temporary, moving[threadId] == nil else { return }
        stopVoice()
        await runsEnded(threadId)
        try Task.checkCancellation()
        guard open.id == threadId else { return }
        try requireIdle(threadId)
        let cloud = account.cloud && !open.local
        let temporary = temporaryStore
        try await whileMoving(threadId) { [self] in
            if cloud {
                let (summary, _) = try await HarnessTransfers.moveToCloud(account, store: temporary, threadId: threadId)
                list.cloud.add(summary)
            } else {
                let saved = try await HarnessTransfers.moveOnDevice(from: temporary, to: device, threadId: threadId)
                list.deviceEdits.add(saved.summary)
            }
            if open.id == threadId { _ = try await openChat(threadId, local: !cloud) }
        }
    }

    /// Waits until no run of the chat is left: no device run reads it, and
    /// the view, while it shows the chat, runs nothing.
    private func runsEnded(_ threadId: String) async {
        let changes = Publishers.CombineLatest3(controller.$view, controller.$deviceRuns, $open).values
        for await (view, runs, shown) in changes {
            let running = [.submitting, .streaming, .queued].contains(view.status)
            if runs[threadId] == nil, !(shown.id == threadId && running) { return }
        }
    }

    /// Whether the open chat is stored by the harness rather than kept on this
    /// device.
    var isOpenChatStored: Bool {
        account.cloud && !open.onDevice
    }

    /// Converts a file into the attachment the turn that uses it sends. An
    /// image's attachment carries the copy the harness gives models; the
    /// file itself is kept apart, to show and download.
    func upload(_ data: Data, fileName: String, mimeType: String) async throws -> Components.Schemas.Attachment {
        try await uploadForChat(data, fileName: fileName, mimeType: mimeType).attachment
    }

    /// Converts a file for a stored or on-device chat and records which store
    /// the harness uploaded it for.
    func uploadForChat(
        _ data: Data,
        fileName: String,
        mimeType: String,
        forStoredChat: Bool? = nil
    ) async throws -> UploadedAttachment {
        let cloudChat = forStoredChat ?? isOpenChatStored
        if cloudChat && !account.keyReady,
           try await account.loadedSession().features.additionalProperties["imageOriginals"] == true {
            throw HarnessError(code: HarnessErrorCode.keyRequired, message: "Unlock cloud sync before attaching a file so its original can be kept.", action: .unlock)
        }
        let stored = cloudChat && account.keyReady
        let attachment = try await HarnessUploads.upload(account, data: data, fileName: fileName, mimeType: mimeType, forStoredChat: stored)
        if attachment.kind.value1 == .image {
            let originalType = data.starts(with: Constants.Metadata.gifHeader) ? Constants.Metadata.gifContentType : (mimeType.isEmpty ? attachment.mimeType : mimeType)
            attachments.keepOriginal(attachment.id, AttachmentOriginal(base64: data.base64EncodedString(), mimeType: originalType))
        }
        return UploadedAttachment(attachment: attachment, forStoredChat: stored)
    }

    /// The audio of a message of the open chat, read aloud by the harness.
    func speak(_ messageId: String) async throws -> HarnessResponse {
        guard let threadId = open.id else {
            throw HarnessError(code: HarnessErrorCode.threadNotFound, message: "This chat is not saved yet.", action: .stop)
        }
        return try await openStore().speech(threadId, messageId: messageId)
    }

    /// A document's text: a stored chat's messages leave it out, and the
    /// harness reads it from the chat; a chat on this device keeps it.
    func documentText(_ attachment: Attachment) async throws -> String {
        if let text = attachment.textContent { return text }
        return try await openStore().documentText(open.id, attachmentId: attachment.id)
    }

    /// Whether the open chat holds a GIF to show for an image: the chat
    /// service keeps one, or this device holds the GIF a resized upload was
    /// picked as. Others have only the still the model was sent.
    func holdsGIF(_ attachment: Attachment) -> Bool {
        guard attachment.shouldLoadGIF else { return false }
        return attachment.mimeType == Constants.Metadata.gifContentType || open.onDevice || attachments.originals[attachment.id] != nil
    }

    func image(_ attachment: Attachment) async throws -> (data: Data, mimeType: String) {
        if attachment.mimeType == Constants.Metadata.gifContentType, attachment.hasOriginalFile,
           !open.onDevice, attachments.originals[attachment.id] == nil {
            return (try await originalFile(attachment), Constants.Metadata.gifContentType)
        }
        return try await openStore().image(open.id, attachmentId: attachment.id, mimeType: attachment.mimeType)
    }

    /// The file an attachment of the open chat was uploaded as.
    func originalFile(_ attachment: Attachment) async throws -> Data {
        try await openStore().originalFile(open.id, attachmentId: attachment.id)
    }
}

private struct Deleted: Decodable {
    var deleted: Int
}

/// The list edits of a store whose chats are not listed, as a temporary
/// chat's.
@MainActor
private final class NoListEdits: ListEdits {
    func add(_ summary: ThreadSummary) {}
    func replace(_ summary: ThreadSummary) {}
    func remove(_ threadId: String) {}
}
