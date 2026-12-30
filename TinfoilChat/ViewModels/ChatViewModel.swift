//
//  ChatViewModel.swift
//  TinfoilChat
//
//  What the chat views bind to. The chat service runs every chat; the view
//  model opens the account's session with it, shows the open chat and the
//  chat list, and keeps the state only the app has: what is picked, shown
//  and recorded.
//

import AVFoundation
import Combine
import Foundation
import OSLog
import SwiftUI
import Tinfoil
import VisionKit

enum ChatStorageTab: String, Sendable, Hashable {
    case cloud
    case local
}

enum ChatNavigationDestination: Hashable {
    case chat
    case projects
    case favorites
}

struct ChatNavigationRequest: Equatable {
    let id = UUID()
    let destination: ChatNavigationDestination
    /// The composer keeps what the user typed, as the chat it belongs to
    /// stays open.
    var keepsDraft = false
}

/// An action on a chat that failed outside the open chat's turn, as renaming
/// or deleting a chat in the list, which an alert explains.
struct ChatActionFailure: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

/// The rows atop the cloud and local chat lists that stand for a new chat.
enum NewChatRow {
    static let cloudId = "new-chat-cloud"
    static let localId = "new-chat-local"

    static func id(local: Bool) -> String { local ? localId : cloudId }
}

/// Graded reasoning effort exposed to the user, in the chat service's
/// vocabulary.
enum ReasoningEffort: String, CaseIterable, Sendable {
    case low
    case medium
    case high

    var displayLabel: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }
}

struct MessageEditSession: Identifiable, Equatable {
    let id: UUID
    let chatId: String
    let messageId: String
    let originalContent: String
}

enum MessageEditSessionTransition {
    static func begin(
        id: UUID = UUID(),
        chatId: String?,
        messages: [Message],
        messageIndex: Int,
        canUseActions: Bool,
        isLoading: Bool
    ) -> MessageEditSession? {
        guard canUseActions,
              !isLoading,
              let chatId,
              messages.indices.contains(messageIndex),
              messages[messageIndex].role == .user else {
            return nil
        }
        let message = messages[messageIndex]
        return MessageEditSession(
            id: id,
            chatId: chatId,
            messageId: message.id,
            originalContent: message.content
        )
    }

    static func saveIndex(
        for session: MessageEditSession,
        chatId: String?,
        messages: [Message],
        newContent: String,
        canUseActions: Bool,
        isLoading: Bool
    ) -> Int? {
        guard canUseActions,
              !isLoading,
              session.chatId == chatId,
              !newContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let messageIndex = messages.firstIndex(where: { $0.id == session.messageId }),
              messages[messageIndex].role == .user else {
            return nil
        }
        return messageIndex
    }

    static func reconcile(
        _ session: MessageEditSession?,
        chatId: String?,
        messages: [Message]
    ) -> MessageEditSession? {
        guard let session,
              session.chatId == chatId,
              messages.contains(where: { $0.id == session.messageId && $0.role == .user }) else {
            return nil
        }
        return session
    }
}

/// Changes to the open chat's transcript that nothing else shows.
final class TranscriptChanges: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
}

/// The chat's changes for a view that is not always on screen, such as the
/// sidebar: changes made while it is hidden publish once as it shows.
@MainActor
final class ChangesWhileShown: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private var missed = false

    var isShown = false {
        didSet {
            guard isShown, missed else { return }
            missed = false
            objectWillChange.send()
        }
    }

    func changed() {
        if isShown { objectWillChange.send() } else { missed = true }
    }
}

@MainActor
class ChatViewModel: ObservableObject {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Chat")

    // MARK: - Session

    private struct ComposerSteerRetryKey: Hashable {
        let chatId: String
        let runId: String
        let content: String
    }

    /// The account's use of the chat service, made anew as the account
    /// changes: a signed-out caller has one too.
    @Published var session: ChatSession? {
        didSet {
            oldValue?.stopVoice()
            pendingVoice = nil
            voiceSetup = nil
            clearPendingResearchSteers()
            sessionGeneration += 1
            // A message held for the session before is not sent through another.
            checkHeldMessage()
        }
    }
    private var sessionCancellables: Set<AnyCancellable> = []

    var account: HarnessAccount? { session?.account }

    var usageAccount: HarnessAccount? {
        guard let owner = workspaceOwnerId, let account, account.userId == owner,
              !account.disposed, workspace?.active != false else { return nil }
        return account
    }

    // MARK: - Open chat

    @Published var activeStorageTab: ChatStorageTab = .cloud
    /// The order every chat list on this device shows its chats in.
    @Published private(set) var chatListOrder: ChatListOrder = .activity
    @Published private(set) var messageEditSession: MessageEditSession?
    private var previousChatIdBeforeTemporary: String?
    @Published private(set) var forkingChatId: String?

    // MARK: - Settings

    @Published var currentModel: ModelType
    /// The model shown was picked from the models the last session offered,
    /// as the account's session has not loaded yet.
    private var showsKeptModels = true
    @Published var reasoningEffort: ReasoningEffort = .medium {
        didSet { if !isApplyingProfile { saveSetting("reasoningEffort", reasoningEffort.rawValue) } }
    }
    @Published var thinkingEnabled: Bool = true {
        didSet { if !isApplyingProfile { saveSetting("thinkingEnabled", thinkingEnabled) } }
    }
    @Published var autoIntelligence: AutoIntelligence = .default {
        didSet { if !isApplyingProfile { saveSetting("autoIntelligence", autoIntelligence.rawValue) } }
    }
    private var isApplyingProfile = false

    // MARK: - Verification

    struct VerificationInfo {
        var isVerifying: Bool = false
        var isVerified: Bool = false
        var error: String? = nil

        /// Follows a verification of the enclave. A success shows once the
        /// session has opened; a failure, after a success too, says what
        /// failed.
        mutating func follow(_ result: EnclaveVerificationResult, sessionOpen: Bool) {
            switch result {
            case .success(let report):
                if sessionOpen { self = VerificationInfo(isVerified: report.verifiedFacts != nil) }
            case .failure(let error):
                self = VerificationInfo(error: Self.failure(error))
            }
        }

        /// What a failed verification says failed, in plain words.
        static func failure(_ error: TinfoilError) -> String {
            switch error {
            case .networkError:
                return "The enclave could not be reached to verify it. Check your connection and try again."
            case .configurationError:
                return "The app could not set up the enclave's verification."
            case .attestationError(let details):
                switch details.verificationError?.layer {
                case .envelope?: return "The enclave's attestation could not be read."
                case .provenance?: return "The enclave's published code could not be authenticated."
                case .quote?: return "The enclave's hardware evidence could not be authenticated."
                case .policy?: return "The enclave does not meet the required security checks."
                default: return "The enclave could not be verified."
                }
            }
        }
    }
    @Published var verification = VerificationInfo()
    @Published var enclaveVerification: VerifiedFacts? = nil
    /// The latest verification of the session's enclave, or nil before the
    /// first.
    private var latestVerification: EnclaveVerificationResult?
    private var verificationWatch: Task<Void, Never>?
    private var isRetryingSession = false
    var isVerifying: Bool { verification.isVerifying }
    var isVerified: Bool { verification.isVerified }
    var verificationError: String? { verification.error }

    // MARK: - UI state

    @Published var showVerifierSheet: Bool = false
    @Published var showAddSheet: Bool = false
    @Published var showModelSelectorSheet: Bool = false
    @Published var showDocumentPicker: Bool = false
    @Published var showPhotoPicker: Bool = false
    @Published var showCamera: Bool = false
    @Published var showDocumentScanner: Bool = false
    @Published var showMessageSheet: Bool = false
    @Published var showSidebarSettings: Bool = false
    @Published var showCloudSyncOnboarding: Bool = false {
        didSet { if showCloudSyncOnboarding, !oldValue { cloudSyncOnboardingWorkspace = workspace?.orgId } }
    }
    /// The workspace whose key the cloud sync onboarding shown sets up.
    private(set) var cloudSyncOnboardingWorkspace: String?
    @Published var cloudSyncOnboardingMode: CloudSyncOnboardingMode = .setup
    /// Counts how often the stored data cached here was cleared, as a start
    /// fresh on another device deleted it, so views drop what they hold.
    @Published var clearedCloudDataCount = 0
    @Published var passkeySetupFailure: PasskeyFlowFailure?
    @Published var shouldExpandProjectsInSidebar: Bool = false
    @Published private(set) var navigationRequest: ChatNavigationRequest?
    @Published var isViewingProjectChat: Bool = false
    @Published var shouldFocusInput: Bool = false
    var focusInputAfterDismiss = false
    @Published var scrollToBottomTrigger: UUID = UUID()
    @Published private(set) var isLoadingEarlierMessages = false
    @Published var scrollToUserMessageTrigger: UUID = UUID()
    @Published var imageViewerImages: [Attachment] = []
    @Published var imageViewerIndex: Int = 0
    @Published var showImageViewer: Bool = false
    @Published private var rateLimitPaywallRequested = false
    /// The paywall shows only where Premium is offered: never in an
    /// organization's workspace.
    var showRateLimitPaywall: Bool {
        get { rateLimitPaywallRequested && offersUpgrade }
        set { rateLimitPaywallRequested = newValue && offersUpgrade }
    }
    @Published var actionFailure: ChatActionFailure?
    /// Tinfoil stored the user's report of a reply, which the chat thanks
    /// them for above the composer for a while.
    @Published private(set) var isReplyReportSentShown = false
    private var replyReportSentShown: Task<Void, Never>?
    /// The offer above the composer to notify the user once the reply
    /// streaming is ready.
    let replyNotificationOffer = ReplyNotificationOffer()
    @Published var verifierView: VerifierView?
    @Published var shouldShowKeyImport: Bool = false
    @Published private(set) var isPasskeyRecoverySkipped: Bool = false

    // MARK: - Connectors

    /// The account's connectors, which Settings and the composer show.
    let connectors = ConnectorStore()

    // MARK: - Audio

    let speechPlayer = SpeechPlayer()
    let dictation = Dictation()
    let audioRecorder: AudioRecordingService
    @Published var isRecording: Bool = false
    @Published var isTranscribing: Bool = false
    /// Dictated recordings being transcribed again, and ones that could not
    /// be, which wait for the user.
    @Published var dictationRetrying = 0
    @Published var dictationFailed = 0
    /// The chats whose composer has dictated text to take.
    @Published var dictationReadyChatIds: Set<String> = []
    @Published var audioError: String? = nil
    @Published var showMicrophonePermissionAlert: Bool = false
    @Published var voiceSetup: VoiceSetup?
    @Published private var pendingVoice: AnyCancellable?
    var audioRecordingStartId: UUID?
    /// The dictation being recorded.
    var recordingDictationId: String?

    // MARK: - Attachments

    @Published var pendingAttachments: [Attachment] = []
    @Published var attachmentError: String? = nil
    @Published var pendingImageThumbnails: [String: String] = [:]
    let attachmentProcessingStore = AttachmentProcessingStore()
    var attachmentErrorPublicationFence = AttachmentErrorPublicationFence()
    /// The attachments the chat service converted, by the pending
    /// attachment they stand for, which the next turn sends.
    var uploadedAttachments: [String: UploadedAttachment] = [:]
    /// Local file sources retained until each pending or held attachment is
    /// sent, removed, or fails, so it can upload again for another chat store.
    var pendingAttachmentSources: [String: PendingAttachmentSource] = [:]
    /// A message sent while some of its files were still uploading, which
    /// waits for them on this device.
    @Published var heldMessage: HeldMessage?
    var heldMessageWatch: AnyCancellable?
    /// The look at the held message that is due; the one that sends it runs
    /// on through the turn, so it is never canceled.
    var heldMessageCheck: Task<Void, Never>?
    /// The text of a held message that came back to the composer unsent,
    /// until the composer takes it.
    @Published var returnedDraft: String?
    /// Live steering updates submitted to active deep research runs, keyed by
    /// chat id so switching chats preserves pending steers until reconciled.
    @Published private(set) var pendingResearchSteersByChat: [String: [PendingResearchSteer]] = [:]
    @Published private var steeringQueueIdsByChat: [String: Set<String>] = [:]
    private var composerSteerRetryNonces: [ComposerSteerRetryKey: String] = [:]
    private var queuedSteerNonces: [String: String] = [:]
    private var steeredQueueKeys: Set<String> = []
    /// The attachment of the open chat whose file, as it was uploaded, is
    /// downloading, and the file once saved for the share sheet or for the
    /// preview inside the app.
    @Published var downloadingAttachmentId: String?
    var attachmentDownloadTask: Task<Void, Never>?
    @Published var sharedAttachmentFile: ExportedFile?
    @Published var previewedAttachmentFile: ExportedFile?

    // MARK: - Safeguards

    @Published private(set) var safeguardFlaggedChatIds: Set<String> = []
    @Published private(set) var safeguardsHaveLoaded = false
    private var safeguardsCancellable: AnyCancellable?

    // MARK: - Projects

    @Published var projects: [Project] = []
    @Published var activeProject: Project? {
        didSet {
            session?.setProject(activeProject?.id)
            session?.list.listProject(activeProject?.id)
        }
    }
    let projectFileSaves = ProjectFileSaves()
    @Published var projectDocuments: [ProjectDocument] = [] {
        didSet { projectFileSaves.update(projectDocuments) }
    }
    @Published var isLoadingProjects: Bool = false
    @Published var isLoadingProject: Bool = false
    @Published var isUploadingProjectDocument: Bool = false
    @Published var projectError: String?
    var projectListLoadGeneration = 0
    /// A newer project load supersedes one in flight.
    var projectLoadGeneration = 0
    /// A new document read or write supersedes an older read.
    var projectDocumentChanges = 0

    // MARK: - Account

    let passkeyManager = PasskeyManager.shared
    var isAppPresentationReady = false
    var needsSignInWhenPresentationReady = false
    var signInTask: Task<Void, Never>?
    var heldKeyRegistrationTask: Task<Void, Never>?
    var accountOperationFence = AccountOperationFence()
    let accountOperationTracker = AccountOperationTracker()
    var activeSignInToken: AccountOperationFence.Token?
    @Published var isAccountTeardownInProgress = false
    @Published var readyForAccountActionsUserId: String? {
        didSet { if readyForAccountActionsUserId != nil { passkeyManager.resumeAccountOperations() } }
    }
    @Published var rateLimit: RateLimitInfo?
    @Published var credits: ChatCredits? {
        didSet {
            if credits?.until != oldValue?.until { creditsFailure = nil }
        }
    }
    @Published var dismissedCreditLimit: Date?
    @Published var acceptingCredits = false
    @Published var creditsFailure: String?

    // MARK: - Workspaces

    /// The organization's workspace open, or nil for the user's personal
    /// one.
    @Published var workspace: ChatWorkspace?
    /// The workspaces the user holds a seat in, as the control plane last
    /// listed them.
    @Published var workspaces: [ChatWorkspace] = []
    /// The workspace open is being left for another, until the other's
    /// session opens.
    @Published var isSwitchingWorkspace = false
    /// The user is asked which workspace to work in, and the sign-in waits
    /// for their choice.
    @Published var showWorkspaceChoice = false
    /// The organization that refused its seat while the workspace changed,
    /// which the workspace open then leaves if it is that one.
    var pendingSeatLoss: String?

    @Published var authManager: AuthManager? {
        didSet {
            if authManager !== oldValue {
                stopVoice()
                speechPlayer.stop()
            }
            bindSafeguardsStore()
            cancelMessageEdit()
            if currentUserId == nil { clearProjectState() }
        }
    }

    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    /// Counts the session's changes, so what the views show is built once
    /// per change rather than on every read.
    private var sessionGeneration = 0
    private var shownChat: (generation: Int, chat: Chat?)?
    private var shownChats: ListedChats?
    /// The open chat's rows, which keep their ids while a turn replaces its
    /// messages, as the chat table expects.
    private var rows = ChatRows()
    /// A reply streams a token at a time, and each change of the session
    /// redraws every view of the chat. Changes publish on the next turn of the
    /// main actor, and while a reply streams at most every uiUpdateInterval; a
    /// change to what the table lays out publishes at once.
    private var publishEvaluation: Task<Void, Never>?
    private var trailingPublish: Task<Void, Never>?
    private var nextPublishAt = Date.distantPast
    private var publishedLayout: SessionLayout?
    private var publishedChrome: SessionChrome?
    /// The session's changes since the last publish, and how many of them
    /// were the open chat's state changing.
    private var unpublishedChanges = 0
    private var unpublishedStateChanges = 0
    /// Publishes a change to the open chat's transcript alone, which only
    /// the chat table draws: a streaming reply then redraws neither the
    /// sidebar nor the composer.
    let transcript = TranscriptChanges()
    /// Publishes the chat's changes to the sidebar while it is open, so a
    /// closed sidebar does not redraw every chat it lists.
    let sidebarChanges = ChangesWhileShown()
    /// The reply whose first text ticks the haptic, and how far it got.
    private var hapticReply: (id: String, ticks: Int, lastAt: Date, length: Int)?
    /// The user stopped the reply, which was announced as stopped rather than
    /// complete.
    private var stopAnnounced = false
    /// A reply asked for again scrolls its message to the top once its turn
    /// starts, when the reply's row has replaced the one it regenerates.
    private var scrollsToTurnOnStart = false
    private lazy var streamingHaptic = UIImpactFeedbackGenerator(style: .light)
    /// Whether the account changed since a session was opened for it.
    private var sessionUserId: String?? = nil

    // MARK: - Init

    init() {
        currentModel = ModelType.auto
        audioRecorder = .shared
        loadDeviceSettings()
        passkeyManager.$recoverySkipped
            .receive(on: DispatchQueue.main)
            .assign(to: &$isPasskeyRecoverySkipped)
        Task { await openSession() }
        objectWillChange.sink { [weak self] _ in self?.sidebarChanges.changed() }.store(in: &cancellables)
        observers.append(NotificationCenter.default.addObserver(forName: .cloudSyncSettingChanged, object: nil, queue: .main) { [weak self] _ in
            Task { await self?.storageModeChanged() }
        })
        // A chat service that could not be reached is tried again as the app
        // returns and as the network does.
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.retryClientSetupIfFailed() }
            Task { await self?.refreshWorkspaces() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .chatSeatRequired, object: nil, queue: .main) { [weak self] notification in
            let organization = notification.object as? String
            Task { @MainActor in self?.leaveWorkspaceWithoutSeat(organization) }
        })
        AppConfig.shared.networkMonitor.$isConnected
            .dropFirst()
            .removeDuplicates()
            .filter { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.retryClientSetupIfFailed() }
            .store(in: &cancellables)
    }

    #if DEBUG
    /// A view model over a session opened for it, as a test opens one,
    /// rather than one it opens for the account.
    init(session: ChatSession, audioRecorder: AudioRecordingService? = nil) {
        currentModel = ModelType.auto
        self.audioRecorder = audioRecorder ?? .shared
        self.session = session
    }
    #endif

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func loadDeviceSettings() {
        let defaults = UserDefaults.standard
        if let effort = defaults.string(forKey: Constants.StorageKeys.Settings.reasoningEffort).flatMap(ReasoningEffort.init(rawValue:)) { reasoningEffort = effort }
        if defaults.object(forKey: Constants.StorageKeys.Settings.thinkingEnabled) != nil { thinkingEnabled = defaults.bool(forKey: Constants.StorageKeys.Settings.thinkingEnabled) }
        if let level = defaults.string(forKey: Constants.StorageKeys.Settings.autoIntelligence).flatMap(AutoIntelligence.init(rawValue:)) { autoIntelligence = level }
        if let order = defaults.string(forKey: Constants.StorageKeys.Settings.chatListOrder).flatMap(ChatListOrder.init(rawValue:)) { chatListOrder = order }
    }

    // MARK: - The account's session

    var currentUserId: String? {
        guard authManager?.isAuthenticated == true else { return nil }
        return authManager?.localUserId
    }

    var hasChatAccess: Bool {
        authManager?.isAuthenticated == true
    }

    var hasPremiumAccess: Bool {
        PremiumProjectPolicy.hasAccess(isAuthenticated: authManager?.isAuthenticated == true, hasActiveSubscription: authManager?.hasActiveSubscription == true, workspace: workspace)
    }

    /// Opens the chat service for the current account, in the workspace it
    /// last opened, or for a signed-out caller, replacing the session of the
    /// account or workspace before.
    func openSession() async {
        let userId = currentUserId
        let workspace = userId.flatMap { ChatWorkspaceStore.selected(userId: $0) }
        let owner = userId.map { ChatWorkspaceStore.scoped($0, workspace: workspace?.orgId) }
        if case .some(let opened) = sessionUserId, opened == owner, session != nil { return }
        sessionUserId = .some(owner)
        // The chat a signed-out caller had open stays open once it is the
        // account's.
        var keptOpenChatId: String?
        if let previous = session, previous.account.userId == nil, userId != nil {
            memoryChats = await Self.deviceChats(of: previous.device)
            keptOpenChatId = previous.open.id.flatMap { id in memoryChats.contains { $0.thread.id == id } ? id : nil }
        }
        session?.account.dispose()
        cancelFileDownload()
        sessionCancellables = []
        verificationWatch?.cancel()
        verificationWatch = nil
        latestVerification = nil
        publishEvaluation?.cancel()
        publishEvaluation = nil
        trailingPublish?.cancel()
        trailingPublish = nil
        publishedLayout = nil
        publishedChrome = nil
        unpublishedChanges = 0
        unpublishedStateChanges = 0
        hapticReply = nil
        stopAnnounced = false
        scrollsToTurnOnStart = false
        temporarySave?.cancel()
        temporarySave = nil
        isSavingTemporaryChat = false
        clearPendingResearchSteers()
        rows = ChatRows()
        session = nil
        connectors.bind(nil)
        connectorApprovals = [:]
        rateLimit = nil
        credits = nil
        dismissedCreditLimit = nil
        acceptingCredits = false
        dictation.reset()
        showsKeptModels = true
        verification = VerificationInfo(isVerifying: true)
        // The account's settings load with its key as the session opens,
        // before its sign-in runs.
        if let userId {
            bindWorkspaceStorage(userId: userId, workspace: workspace)
            // The workspace's first chat is made where its settings say.
            restoreStorageTab()
        } else {
            self.workspace = nil
        }
        let account: HarnessAccount
        do {
            account = try Self.makeAccount(userId: userId, workspace: workspace, authManager: authManager)
        } catch {
            verification = VerificationInfo(error: error.localizedDescription)
            return
        }
        let directory = owner.flatMap { try? DeviceThreadStore.directory(userId: $0) }
        let store = DeviceThreadStore(directory: directory)
        let session = ChatSession(account: account, device: store, cache: ChatListCache(directory: directory), receipts: RunReceiptStore(userId: owner), listOrder: chatListOrder)
        session.newChat(local: activeStorageTab == .local)
        self.session = session
        // The account's dictation is transcribed through it, and what an
        // earlier launch left of it is transcribed again.
        openDictation(for: account, store: owner.flatMap { try? DictationStore(userId: $0) })
        ProfileManager.shared.bind(account)
        connectors.bind(account)
        KeyRegistry.shared.bind(account)
        await LinkMetadataService.shared.bind(account)
        // A session opened meanwhile replaced this one.
        guard self.session === session else { return }
        session.objectWillChange.sink { [weak self] _ in self?.sessionChanged() }.store(in: &sessionCancellables)
        session.$open.map(\.id).removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.cancelFileDownload()
        }.store(in: &sessionCancellables)
        session.controller.$view.dropFirst().sink { [weak self] _ in self?.unpublishedStateChanges += 1 }.store(in: &sessionCancellables)
        account.$quota.receive(on: RunLoop.main).sink { [weak self] quota in self?.rateLimit = quota.flatMap(RateLimitInfo.init) }.store(in: &sessionCancellables)
        account.$credits.receive(on: RunLoop.main).sink { [weak self] credits in self?.credits = credits }.store(in: &sessionCancellables)
        account.$profile.receive(on: RunLoop.main).sink { [weak self] _ in self?.applyProfileSettings() }.store(in: &sessionCancellables)
        account.$session.receive(on: RunLoop.main).sink { [weak self] loaded in
            self?.applySessionModels()
            guard loaded != nil, let self, let latest = latestVerification else { return }
            verification.follow(latest, sessionOpen: true)
        }.store(in: &sessionCancellables)
        let verifications = account.client.verifications
        verificationWatch = Task { [weak self, weak account] in
            for await result in verifications {
                guard let self, let account else { return }
                showVerification(result, of: account)
            }
        }
        account.$chatRevision.combineLatest(session.$voice, session.controller.$view.map(\.status).removeDuplicates())
            .filter { _, voice, status in voice == nil && status == .idle }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in Task { await self?.refreshOpenChat() } }
            .store(in: &sessionCancellables)
        account.$projectRevision.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            Task {
                await self?.loadProjects()
                await self?.refreshProjectDocuments()
            }
        }.store(in: &sessionCancellables)
        account.$keyReady.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] ready in
            guard ready else { return }
            self?.session?.list.reload()
            Task { await self?.loadProjects() }
        }.store(in: &sessionCancellables)
        // The chats a signed-out caller kept are the user's own, which their
        // personal workspace keeps, whichever workspace opens.
        if workspace == nil {
            await migrateMemoryChats(into: store)
        } else if let userId {
            await migrateMemoryChats(into: DeviceThreadStore(directory: try? DeviceThreadStore.directory(userId: userId)))
        }
        guard self.session === session else { return }
        session.list.reloadDevice()
        // The stored chats listed last time show while the account loads.
        session.list.reload()
        if let keptOpenChatId, workspace == nil { selectChat(id: keptOpenChatId, isLocalOnly: true) }
        do {
            try await account.refresh(credentials: true)
            guard self.session === session else { return }
        } catch {
            guard self.session === session else { return }
            showSessionFailure(error)
            account.report(error)
            // The settings this device holds show even while the chat
            // service cannot be reached.
            if !account.cloud { await account.refreshProfile() }
        }
        account.watchChanges()
        Task { await upgradeOlderDeviceChats(session) }
    }

    private static func makeAccount(userId: String?, workspace: ChatWorkspace?, authManager: AuthManager?) throws -> HarnessAccount {
        let controlPlane = try URLSessionControlPlane()
        // The quota a mint reports goes to the account, which is made after
        // its chat access.
        let quota = MintedQuotaRelay()
        let owner = userId.map { ChatWorkspaceStore.scoped($0, workspace: workspace?.orgId) }
        var gateStore: WorkspaceTokenStore?
        if workspace != nil, let owner { gateStore = KeychainWorkspaceTokenStore(owner: owner) }
        let chatAccess = ChatAccessCache(
            controlPlane: controlPlane, workspace: workspace?.orgId, gateStore: gateStore,
            creditsPreference: { [weak authManager] in
                await authManager?.creditsEnabled(userId: userId, workspace: workspace?.orgId) == true
            }
        ) { limit in
            Task { @MainActor in quota.account?.reportMintedRateLimit(limit) }
        } onCredits: { credits in
            Task { @MainActor in quota.account?.reportCredits(credits) }
        }
        let credentials = HarnessCredentialProvider(
            // Requests go as the account the session was opened for, or not
            // at all: a signed-in account never falls back to a free key.
            identity: { refresh in
                guard let userId else { return nil }
                let token = try await ClerkIdentity.token(refresh: refresh)
                guard await ClerkIdentity.userId() == userId else { throw CancellationError() }
                guard let token else { throw HarnessError.unauthenticated }
                return token
            },
            chatAccess: chatAccess,
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        let transport = try SealedTransport()
        let client = HarnessClient(credentials: credentials, transport: transport, workspace: workspace?.orgId)
        let account = HarnessAccount(
            userId: owner,
            workspace: workspace?.orgId,
            client: client,
            credentials: credentials,
            keyBytes: {
                do {
                    return try EncryptionService.shared.getKeyBytesOrThrow()
                } catch KeychainError.unavailable {
                    // A key the locked device cannot read may still be held.
                    throw KeychainError.unavailable
                } catch {
                    return nil
                }
            },
            settings: DeviceProfileStorage(workspace: workspace?.orgId),
            cloudSync: SettingsManager.shared.isCloudSyncEnabled
        )
        quota.account = account
        return account
    }

    /// The chats a signed-out caller kept in memory follow the account they
    /// sign in to, onto this device.
    private var memoryChats: [DeviceChatCopy] = []

    private static func deviceChats(of store: LocalThreadStore) async -> [DeviceChatCopy] {
        guard let listed = try? await store.list(order: .activity) else { return [] }
        var copies: [DeviceChatCopy] = []
        for summary in listed {
            guard let thread = try? await store.get(summary.id), !thread.messages.isEmpty else { continue }
            let originals = (try? await store.originals(summary.id, attachmentIds: thread.attachments.map(\.id))) ?? [:]
            copies.append(DeviceChatCopy(thread: thread, originals: originals))
        }
        return copies
    }

    private func migrateMemoryChats(into store: LocalThreadStore) async {
        guard currentUserId != nil, !memoryChats.isEmpty else { return }
        for copy in memoryChats {
            do {
                _ = try await store.add(copy.thread, originals: copy.originals)
            } catch {
                Self.logger.error("Failed to keep a signed-out chat for the account: \(error, privacy: .public)")
            }
        }
        memoryChats = []
    }

    /// Chats this device kept in the previous client's format are converted
    /// once by the chat service, as they are listed. They were the personal
    /// workspace's.
    private func upgradeOlderDeviceChats(_ session: ChatSession) async {
        guard let userId = currentUserId, session.account.workspace == nil else { return }
        await LegacyDeviceChats.upgrade(userId: userId, account: session.account, into: session.device)
        guard self.session === session else { return }
        session.list.reloadDevice()
    }

    /// Cloud sync was turned on or off in Settings.
    private func storageModeChanged() async {
        guard let session else { return }
        let enabled = SettingsManager.shared.isCloudSyncEnabled
        await session.account.storageModeChanged(cloudSync: enabled)
        guard self.session === session, enabled == SettingsManager.shared.isCloudSyncEnabled else { return }
        if !session.account.cloud {
            clearPendingResearchSteers()
            clearProjectState()
            session.list.clearCloud()
            if session.open.id == nil {
                session.newChat(local: true)
            } else if !session.open.onDevice {
                session.newChat(local: true)
            }
            activeStorageTab = .local
        } else {
            restoreStorageTab()
            session.list.reload()
            if session.open.id == nil { session.newChat(local: activeStorageTab == .local) }
        }
    }

    // MARK: - Models and settings from the session

    private func applySessionModels() {
        if let minimum = account?.session?._protocol.minimum { AppConfig.shared.harnessServes(minimumProtocol: minimum) }
        guard let models = account?.session?.models else { return }
        // A model shown from the models the last session offered stays only
        // if this session still offers it; otherwise the model is picked as
        // if none had shown, from Auto.
        if showsKeptModels, !models.contains(where: { $0.id == currentModel.id && !$0.deprecated }) {
            currentModel = .auto
        }
        showsKeptModels = false
        let available = models.map(ModelType.init)
        if session?.open.id == nil, session?.open.modelChosen != true, let shown = openChatModel {
            currentModel = shown
        } else if let current = available.first(where: { $0.id == currentModel.id }) {
            currentModel = current
        } else if let picked = session.flatMap({ session in available.first { $0.id == session.pickedModel } }) {
            currentModel = picked
        } else if let first = available.first {
            currentModel = first
        }
    }

    var availableModels: [ModelType] {
        (account?.models ?? []).filter { !$0.deprecated || $0.id == currentModel.id }.map(ModelType.init)
    }

    /// Models shown in the picker: Auto first, then the real models.
    var selectableModels: [ModelType] {
        let real = availableModels.filter { !$0.isAuto }
        guard let auto = availableModels.first(where: \.isAuto) else { return real }
        return [auto] + real
    }

    /// Resolve a selectable id (Auto or a real model) back to a model.
    func findSelectableModel(id: String) -> ModelType? {
        availableModels.first { $0.id == id }
    }

    private func applyProfileSettings() {
        guard let profile = account?.effectiveProfile else { return }
        isApplyingProfile = true
        defer { isApplyingProfile = false }
        if let effort = profile.reasoningEffort.flatMap(ReasoningEffort.init(rawValue:)), effort != reasoningEffort { reasoningEffort = effort }
        if let thinking = profile.thinkingEnabled, thinking != thinkingEnabled { thinkingEnabled = thinking }
        if let level = profile.autoIntelligence.flatMap(AutoIntelligence.init(rawValue:)), level != autoIntelligence { autoIntelligence = level }
        if session?.open.modelChosen != true, session?.open.id == nil { showOpenChatModel() }
    }

    /// The model the open chat shows: the one it was opened with or the user
    /// picked for it, or for a new chat the one its prompt chooses or the one
    /// new chats follow.
    private var openChatModel: ModelType? {
        guard let session else { return nil }
        let open = session.open
        return findSelectableModel(id: session.presetChoice().model ?? (open.model.isEmpty ? session.pickedModel : open.model))
    }

    /// The model picker shows the open chat's model.
    private func showOpenChatModel() {
        if let model = openChatModel { currentModel = model }
    }

    private func saveSetting(_ field: String, _ value: Any) {
        ProfileManager.shared.save([field: value])
    }

    func changeModel(to model: ModelType) {
        currentModel = model
        session?.setModel(model.id)
        saveSetting("selectedModel", model.id)
        keepWithOpenChat(ThreadPatch(model: model.id))
    }

    /// Whether the open chat searches the web.
    var isWebSearchEnabled: Bool { currentChat?.webSearchEnabled ?? newChatWebSearch }

    /// Whether the web search toggle shows on: a researched question
    /// searches the web whatever its chat's setting.
    var showsWebSearchEnabled: Bool { isWebSearchEnabled || isResearchEnabled }

    /// Whether a new chat searches the web until the user or its prompt
    /// chooses: as the profile says, which the chat service starts new chats
    /// with.
    private var newChatWebSearch: Bool { account?.effectiveProfile.webSearchEnabled ?? true }

    func setWebSearchEnabled(_ enabled: Bool) {
        session?.setWebSearch(enabled)
        keepWithOpenChat(ThreadPatch(webSearchEnabled: enabled))
    }

    /// Whether saved prompts can configure thinking and reasoning effort
    /// overrides for the active account.
    var canOverridePresetReasoning: Bool {
        account?.supportsPromptPresetReasoning == true
    }

    /// Whether thinking is active for the open chat: the chat's or active
    /// preset's override when one is set, or else the account's global
    /// setting. When a preset or thread sets reasoning effort without setting
    /// thinking on a model that supports both, thinking previews active to
    /// match the harness.
    var effectiveThinkingEnabled: Bool {
        guard let session else { return thinkingEnabled }
        let open = session.open
        if open.id == nil {
            if open.thinkingChosen, let chosen = open.thinkingEnabled { return chosen }
            let choice = session.presetChoice()
            if let presetThinking = choice.thinkingEnabled { return presetThinking }
            let effortOverride = open.reasoningEffortChosen ? open.reasoningEffort : choice.reasoningEffort
            if effortOverride != nil, currentModel.supportsThinkingToggle, currentModel.supportsReasoningEffort, !thinkingEnabled {
                return true
            }
            return thinkingEnabled
        }
        if let threadThinking = open.threadThinkingEnabled { return threadThinking }
        if open.threadReasoningEffort != nil, currentModel.supportsThinkingToggle, currentModel.supportsReasoningEffort, !thinkingEnabled {
            return true
        }
        return thinkingEnabled
    }

    /// The reasoning effort for the open chat: the chat's or active preset's
    /// override when one is set, or else the account's global setting.
    var effectiveReasoningEffort: ReasoningEffort {
        guard let session else { return reasoningEffort }
        let open = session.open
        if open.id == nil {
            if open.reasoningEffortChosen, let chosen = open.reasoningEffort { return chosen }
            if let presetEffort = session.presetChoice().reasoningEffort { return presetEffort }
            return reasoningEffort
        }
        if let threadEffort = open.threadReasoningEffort { return threadEffort }
        return reasoningEffort
    }

    func setThinkingEnabled(_ enabled: Bool) {
        guard let session else {
            thinkingEnabled = enabled
            return
        }
        if session.open.id == nil {
            if session.hasPresetReasoningOverride {
                session.setThinkingEnabled(enabled)
            } else {
                thinkingEnabled = enabled
            }
            return
        }
        if session.open.hasThreadReasoningOverride {
            session.setThinkingEnabled(enabled)
            keepWithOpenChat(ThreadPatch(thinkingEnabled: .value(enabled)))
        } else {
            thinkingEnabled = enabled
        }
    }

    func setReasoningEffort(_ effort: ReasoningEffort) {
        guard let session else {
            reasoningEffort = effort
            return
        }
        if session.open.id == nil {
            if session.hasPresetReasoningOverride {
                let needsThinkingOn = currentModel.supportsThinkingToggle
                    && currentModel.supportsReasoningEffort
                    && !session.open.thinkingChosen
                    && session.presetChoice().thinkingEnabled == nil
                    && !thinkingEnabled
                if needsThinkingOn {
                    session.setThinkingEnabled(true)
                }
                session.setReasoningEffort(effort)
            } else {
                reasoningEffort = effort
            }
            return
        }
        if session.open.hasThreadReasoningOverride {
            let needsThinkingOn = currentModel.supportsThinkingToggle
                && currentModel.supportsReasoningEffort
                && session.open.threadThinkingEnabled == nil
                && !thinkingEnabled
            if needsThinkingOn {
                session.setThinkingEnabled(true)
            }
            session.setReasoningEffort(effort)
            keepWithOpenChat(ThreadPatch(
                reasoningEffort: .value(effort.rawValue),
                thinkingEnabled: needsThinkingOn ? .value(true) : nil
            ))
        } else {
            reasoningEffort = effort
        }
    }

    /// A setting changed in the open chat is kept with the chat, wherever it
    /// is stored, so it opens with it here and on other devices. A chat not
    /// written yet takes its settings with its first turn.
    private func keepWithOpenChat(_ patch: ThreadPatch) {
        guard let session, let id = session.open.id, session.open.unsaved != id else { return }
        Task {
            do {
                _ = try await session.update(id, patch)
            } catch {
                Self.logger.error("Failed to keep a setting with the open chat: \(error, privacy: .public)")
            }
        }
    }

    var webSearchAvailable: Bool {
        account?.session?.features.additionalProperties["webSearch"] == true
    }

    /// The chat service summarizes a chat's earlier messages once its prompt
    /// would outgrow the model's window, rather than refusing the turn.
    var compactsChats: Bool {
        account?.session?.features.additionalProperties["compaction"] == true
    }

    /// The chat service compacts a chat when the user asks it to.
    var compactsChatsOnRequest: Bool {
        account?.session?.features.additionalProperties["manualCompaction"] == true
    }

    /// A compaction the user asks for summarizes the latest exchange too.
    var compactsLatestExchange: Bool {
        session?.compactsLatestExchange == true
    }

    /// The chat service lists and opens the artifacts of the account's
    /// stored chats.
    var listsArtifacts: Bool {
        guard let account, account.cloud, account.keyReady else { return false }
        return account.session?.features.additionalProperties["artifacts"] == true
    }

    var researchOffered: Bool { session?.researchOffered == true }

    /// Deep research can be turned on: the chat service offers it to the
    /// account, and web search is not turned off in Settings.
    var canResearch: Bool { session?.researchAvailable == true }

    /// The open chat's next question is researched on the web at length
    /// before it is answered.
    var isResearchEnabled: Bool { session?.researching == true }

    func setResearchEnabled(_ enabled: Bool) {
        session?.setResearch(enabled)
    }

    /// Which kind of active run in the open chat accepts live steering.
    var activeSteerKind: ChatState.SteerKind? {
        canGenerateInCurrentChat ? session?.activeSteerKind : nil
    }

    /// Whether the open chat currently streams an active deep research or
    /// Bunker run that accepts live steering instructions.
    var canSteerResearch: Bool {
        activeSteerKind != nil
    }

    /// Whether the composer has a plain-text-eligible draft context (no edit,
    /// attachments, quote, or held upload).
    private var hasPlainTextSteerDraftContext: Bool {
        messageEditSession == nil
            && pendingAttachments.isEmpty
            && pendingQuote == nil
            && heldMessage == nil
    }

    /// Whether the composer offers the separate live Steer pill for an active
    /// deep research run.
    var canSteerResearchWithDraft: Bool {
        activeSteerKind == .research && hasPlainTextSteerDraftContext
    }

    /// Whether submitting plain text via Send steers the active Bunker run
    /// directly instead of queueing a post-run turn.
    var canSteerBunkerWithDraft: Bool {
        activeSteerKind == .bunker && hasPlainTextSteerDraftContext
    }

    /// Whether a live Bunker steering request is currently in flight for the
    /// open chat.
    var isSendingBunkerSteer: Bool {
        guard let session, let chatId = session.open.id else { return false }
        return pendingResearchSteersByChat[chatId]?.contains {
            $0.steerKind == .bunker && $0.isSending
        } == true
    }

    /// Validated HTTPS URL pointing subscribers to a dedicated Bunker for
    /// longer jobs, when the active harness session provides one.
    var bunkerDedicatedUrl: URL? {
        guard let raw = session?.account.session?.bunker?.dedicatedUrl,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    var activePendingResearchSteers: [PendingResearchSteer] {
        guard let session, let chatId = session.open.id else { return [] }
        return (pendingResearchSteersByChat[chatId] ?? []).filter { $0.steerKind == .research }
    }

    var steeringQueueIds: Set<String> {
        guard let session, let chatId = session.open.id else { return [] }
        return steeringQueueIdsByChat[chatId] ?? []
    }

    func pendingResearchSteers(for chatId: String) -> [PendingResearchSteer] {
        pendingResearchSteersByChat[chatId] ?? []
    }

    /// The text quoted from a reply of the open chat, which its next message
    /// is sent with.
    var pendingQuote: String? { session?.open.quote }

    /// A reply's text can be quoted where a message can be sent, and not
    /// while a message is edited: an edit keeps the quote its message had.
    var canQuote: Bool { canSendInCurrentContext && messageEditSession == nil }

    /// Quotes the text selected in a reply for the next message, in place of
    /// any quoted before, and brings up the composer to write it.
    func quote(_ selection: String) {
        guard let session, canQuote, let quote = MessageQuote.text(ofSelection: selection) else { return }
        session.setQuote(quote)
        shouldFocusInput = true
    }

    func removePendingQuote() {
        session?.setQuote(nil)
    }

    // MARK: - Safeguards

    private func bindSafeguardsStore() {
        safeguardsCancellable?.cancel()
        safeguardsCancellable = nil
        safeguardFlaggedChatIds = []
        safeguardsHaveLoaded = false
        guard let store = authManager?.safeguards else { return }
        #if DEBUG
        safeguardsCancellable = Publishers.CombineLatest3(store.$flaggedChatIds, store.$simulatedFlaggedChatIds, store.$report)
            .receive(on: RunLoop.main)
            .sink { [weak self] flaggedChatIds, simulatedFlaggedChatIds, report in
                self?.applySafeguardsState(flaggedChatIds: flaggedChatIds.union(simulatedFlaggedChatIds), hasLoaded: report != nil)
            }
        #else
        safeguardsCancellable = Publishers.CombineLatest(store.$flaggedChatIds, store.$report)
            .receive(on: RunLoop.main)
            .sink { [weak self] flaggedChatIds, report in
                self?.applySafeguardsState(flaggedChatIds: flaggedChatIds, hasLoaded: report != nil)
            }
        #endif
    }

    private func applySafeguardsState(flaggedChatIds: Set<String>, hasLoaded: Bool) {
        let newlyFlagged = flaggedChatIds.subtracting(safeguardFlaggedChatIds)
        safeguardFlaggedChatIds = flaggedChatIds
        safeguardsHaveLoaded = hasLoaded
        for chatId in newlyFlagged { enforceSafeguardReadOnlyIfNeeded(chatId: chatId) }
    }

    /// A flagged chat takes no more turns: what is being written or recorded
    /// for it is dropped, and a running reply stopped.
    private func enforceSafeguardReadOnlyIfNeeded(chatId: String) {
        guard authManager?.isAuthenticated == true, safeguardFlaggedChatIds.contains(chatId) else { return }
        if currentChat?.id == chatId {
            stopVoice()
            cancelMessageEdit()
            cancelAudioRecording()
            clearPendingAttachments()
            removePendingQuote()
            if isChatStreaming { cancelGeneration() }
        }
    }

    var isCurrentChatSafeguardFlagged: Bool {
        guard authManager?.isAuthenticated == true, let chatId = currentChat?.id else { return false }
        return safeguardFlaggedChatIds.contains(chatId) || session?.state.flagged == true
    }

    private var isSafeguardGenerationBlocked: Bool {
        guard authManager?.isAuthenticated == true else { return false }
        return !safeguardsHaveLoaded || isCurrentChatSafeguardFlagged
    }

    /// The id of the row an error shows in when no reply answers the last
    /// message, after that message's id.
    private static let errorRowSuffix = "-error"
    private static let stoppedRowSuffix = "-stopped"

    // MARK: - Publishing the session

    /// What the chat table lays out: a change to it publishes at once.
    private struct SessionLayout: Equatable {
        let chatId: String?
        let loadingId: String?
        let failedId: String?
        let failed: Bool
        /// A new chat took its id with the turn it is sending.
        let firstTurn: Bool
        /// The chat service titled the chat.
        let titled: Bool
        let status: ChatState.Status
        /// The chat's latest turn compacts it on request.
        let compactTurn: Bool
        let messageCount: Int
        let lastMessageId: String?

        @MainActor init(_ session: ChatSession) {
            chatId = session.open.id
            loadingId = session.open.loadingId
            failedId = session.open.failedId
            failed = session.open.failure != nil
            firstTurn = session.isNewChatsFirstTurn
            titled = session.state.snapshot.thread?.titleState.value1 == .generated
            status = session.state.status
            compactTurn = session.state.compactTurn
            messageCount = session.state.messages.count
            lastMessageId = session.state.messages.last?.id
        }
    }

    /// The open chat's state as the views besides the chat table read it:
    /// all of it but the transcript, and the rows the table shows.
    private struct SessionChrome: Equatable {
        let state: ChatState
        let rowIds: [String]
        let activeSteerKind: ChatState.SteerKind?
        let appliedSteerCount: Int

        @MainActor init(_ session: ChatSession, rows: [Message]) {
            var state = session.state
            let appliedSteerCount = state.messages.last?.timeline?.count(where: {
                $0._type.value1 == .toolCall && $0.name == Constants.Research.researchSteerTool
            }) ?? 0
            state.messages = []
            state.markers = [:]
            state.summaries = [:]
            state.cursors = [:]
            self.state = state
            rowIds = rows.map(\.id)
            activeSteerKind = session.activeSteerKind
            self.appliedSteerCount = appliedSteerCount
        }
    }

    private func sessionChanged() {
        // What the views show is rebuilt on its next read, while the views
        // redraw when the change publishes.
        sessionGeneration += 1
        unpublishedChanges += 1
        guard publishEvaluation == nil else { return }
        publishEvaluation = Task { @MainActor [weak self] in
            self?.publishEvaluation = nil
            self?.publishSessionChange(force: false)
        }
    }

    private func publishSessionChange(force: Bool) {
        if let setup = voiceSetup, !setup.shown() || setup.threadID != session?.open.id {
            voiceSetup = nil
        }
        let layout = session.map(SessionLayout.init)
        let now = Date()
        if !force, session?.state.status == .streaming, layout == publishedLayout, now < nextPublishAt {
            guard trailingPublish == nil else { return }
            let delay = nextPublishAt.timeIntervalSince(now)
            trailingPublish = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * Double(NSEC_PER_SEC)))
                guard !Task.isCancelled, let self else { return }
                self.trailingPublish = nil
                self.publishSessionChange(force: true)
            }
            return
        }
        trailingPublish?.cancel()
        trailingPublish = nil
        reconcilePendingResearchSteers()
        // Only the chat table redraws when nothing changed but the open
        // chat's transcript.
        let chrome = session.map { SessionChrome($0, rows: messages) }
        let transcriptOnly = chrome != nil && layout == publishedLayout && chrome == publishedChrome
            && unpublishedChanges == unpublishedStateChanges
        publishedChrome = chrome
        unpublishedChanges = 0
        unpublishedStateChanges = 0
        announceGenerationStatus(from: publishedLayout, to: layout)
        if layout?.chatId != publishedLayout?.chatId { scrollsToTurnOnStart = false }
        if scrollsToTurnOnStart, let layout, [.submitting, .queued, .streaming].contains(layout.status) {
            scrollsToTurnOnStart = false
            scrollToUserMessageTrigger = UUID()
        }
        publishedLayout = layout
        nextPublishAt = now.addingTimeInterval(Constants.Streaming.uiUpdateInterval)
        tickStreamingHaptic(at: now)
        // Reading aloud stops, and an edit is given up, once its message is
        // no longer shown, as when the chat changes or the message is
        // regenerated or deleted.
        if speechPlayer.snapshot.owner != nil || messageEditSession != nil {
            let chat = currentChat
            speechPlayer.reconcile(chatId: chat?.id, messages: chat?.messages ?? [])
            let edit = MessageEditSessionTransition.reconcile(messageEditSession, chatId: chat?.id, messages: chat?.messages ?? [])
            if edit != messageEditSession { messageEditSession = edit }
        }
        if transcriptOnly {
            transcript.objectWillChange.send()
        } else {
            objectWillChange.send()
        }
    }

    /// VoiceOver hears a reply start, finish or fail in the chat on screen,
    /// as the web app's live region announces it, and a haptic marks a reply
    /// finishing or failing and the chat taking its title.
    private func announceGenerationStatus(from previous: SessionLayout?, to next: SessionLayout?) {
        guard let previous, let next, previous.chatId == next.chatId || (previous.chatId == nil && next.firstTurn) else { return }
        if previous.chatId == next.chatId, !previous.titled, next.titled { HapticFeedback.trigger(.success) }
        guard previous.status != next.status else { return }
        let running: Set<ChatState.Status> = [.submitting, .queued, .streaming]
        let wasRunning = running.contains(previous.status), isRunning = running.contains(next.status)
        if !wasRunning, isRunning {
            stopAnnounced = false
            // A compaction's status announces it as it shows.
            if !next.compactTurn { AccessibilityAnnouncer.announce(Constants.Accessibility.generatingResponse) }
        } else if wasRunning, next.status == .error || next.failed {
            AccessibilityAnnouncer.announce(previous.compactTurn ? Constants.Accessibility.compactionFailed : Constants.Accessibility.responseFailed)
            HapticFeedback.trigger(.error)
        } else if wasRunning, next.status == .idle {
            if !stopAnnounced {
                AccessibilityAnnouncer.announce(previous.compactTurn ? Constants.Accessibility.chatCompacted : Constants.Accessibility.responseComplete)
                HapticFeedback.trigger(.success)
            }
            stopAnnounced = false
        }
    }

    /// A light haptic ticks as a reply's first text arrives, a few times
    /// spaced out, when haptics are on.
    private func tickStreamingHaptic(at now: Date) {
        guard SettingsManager.shared.hapticFeedbackEnabled, let state = session?.state, state.status == .streaming,
              let reply = state.messages.last, reply.role.value1 == .assistant else { return }
        let length = reply.timeline?.reduce(0) { $1._type.value1 == .content ? $0 + ($1.content?.utf8.count ?? 0) : $0 } ?? 0
        var tick = hapticReply?.id == reply.id ? hapticReply! : (id: reply.id, ticks: 0, lastAt: .distantPast, length: 0)
        defer { hapticReply = tick }
        guard length > tick.length else { return }
        tick.length = length
        guard tick.ticks < Constants.Streaming.hapticTicks, now.timeIntervalSince(tick.lastAt) >= Constants.Streaming.hapticInterval else { return }
        tick.ticks += 1
        tick.lastAt = now
        streamingHaptic.impactOccurred(intensity: Constants.Streaming.hapticIntensity)
    }

    // MARK: - The open chat as the views show it

    var messages: [Message] {
        currentChat?.messages ?? []
    }

    /// A reply of the open chat is being generated.
    var isLoading: Bool {
        session?.running == true
    }

    /// The user stopped the open chat's reply, which has not ended yet.
    var isStopping: Bool {
        session?.stopping == true
    }

    /// A compaction the user asked for runs in the open chat.
    var isCompacting: Bool {
        session?.compacting == true
    }

    /// A compaction runs in the open chat: one the user asked for, or one a
    /// turn makes before the model answers.
    var isCompactionRunning: Bool {
        guard let session else { return false }
        return session.compacting || (session.running && session.state.markers.values.contains { $0.compaction == nil })
    }

    /// How many messages the compaction the open chat just completed
    /// summarized, which the chat points out until the user sends again or
    /// dismisses it.
    var compactedMessageCount: Int? {
        guard let state = session?.state, let id = state.compacted else { return nil }
        return state.markers.values.first(where: { $0.id == id })?.compaction?.messages
    }

    func dismissCompactedNotice() {
        session?.controller.updateView { $0.compacted = nil }
    }

    /// The open chat can be compacted on request now.
    var canCompactChat: Bool {
        guard let session, compactsChatsOnRequest, canGenerateInCurrentChat else { return false }
        return session.canCompact
    }

    /// The open chat's last turn compacted it on request, and failed.
    var compactionFailed: Bool {
        guard let state = session?.state else { return false }
        return state.compactTurn && state.status == .error
    }

    /// The open chat's last turn sent its first message: no message comes
    /// before the one the turn asked about.
    var lastTurnSentFirstMessage: Bool {
        session?.state.lastQuestionIsFirst == true
    }

    /// The open chat starts with older messages than those shown.
    var hasEarlierMessages: Bool {
        guard let session else { return false }
        return session.state.hasOlder && session.open.loadingId == nil
    }

    /// Loads the open chat's messages before those shown.
    func loadEarlierMessages() {
        guard let session, !isLoadingEarlierMessages, hasEarlierMessages else { return }
        isLoadingEarlierMessages = true
        Task {
            defer { isLoadingEarlierMessages = false }
            do {
                try await session.older()
            } catch {
                Self.logger.error("Failed to load earlier messages: \(error, privacy: .public)")
            }
        }
    }

    /// The full image of an attachment of the open chat, which the chat keeps
    /// apart from the thumbnail its message shows.
    func fullImageData(for attachment: Attachment) async -> Data? {
        guard let session else { return nil }
        do {
            return try await session.image(attachment).data
        } catch is CancellationError {
            // The viewer moved off the image before it loaded.
            return nil
        } catch {
            Self.logger.error("Failed to load an image of the open chat: \(error, privacy: .public)")
            return nil
        }
    }

    func holdsGIF(_ attachment: Attachment) -> Bool {
        session?.holdsGIF(attachment) == true
    }

    /// The harness's id of the message a row of the open chat shows.
    func messageId(ofRow rowId: String) -> String {
        rows.messageId(ofRow: rowId)
    }

    /// The open chat was blank until the turn it is sending gave it its id.
    var isNewChatsFirstTurn: Bool {
        session?.isNewChatsFirstTurn == true
    }

    /// Whether the given chat has a response currently being generated,
    /// regardless of which chat is on screen.
    func isChatStreaming(_ chatId: String) -> Bool {
        guard let session else { return false }
        if session.open.id == chatId { return session.running }
        if session.controller.deviceRuns[chatId] != nil { return true }
        return listedChats?.activeRuns[chatId]?.isLive(at: Date()) == true
    }

    /// The chat the list shows as open: a new chat outside a project is the
    /// new chat row of the list it will be stored in.
    var selectedChatId: String? {
        guard let session else { return nil }
        if let id = session.open.loadingId ?? session.open.failedId ?? session.open.id { return id }
        guard !session.open.temporary, activeProject == nil else { return nil }
        return NewChatRow.id(local: session.open.local)
    }

    /// The chat loading to be shown; a fork opening shows the fork overlay
    /// instead.
    var hydratingChatId: String? {
        guard let loading = session?.open.loadingId, loading != forkingChatId else { return nil }
        return loading
    }

    var chatHydrationError: String? {
        guard let session, session.open.failedId != nil else { return nil }
        return session.open.notFound ? "This chat could not be found." : session.open.failure?.message ?? "This chat could not be opened."
    }

    var canRetryFailedChatHydration: Bool { session?.open.failedId != nil }

    func retryFailedChatHydration() {
        guard let session, let failed = session.open.failedId else { return }
        Task { do { _ = try await session.openChat(failed, local: session.open.local) } catch { session.report(error) } }
    }

    var isChatStreaming: Bool { session?.running == true }
    var isOpeningChat: Bool { session?.open.loadingId != nil }
    var hasActiveStreams: Bool { session.map { $0.running || !$0.controller.deviceRuns.isEmpty } == true }
    var canUseCurrentChatActions: Bool { session != nil && !isOpeningChat && session?.open.failedId == nil }

    /// The open chat has a run that may still be going: one it streams, one
    /// this device reads for it, or one the chat service reports live.
    var openChatHasLiveRun: Bool {
        guard let session, let id = session.open.id else { return false }
        return session.running || session.controller.deviceRuns[id] != nil || currentChat?.activeRun?.isLive(at: Date()) == true
    }

    var canGenerateInCurrentChat: Bool {
        guard let session, canUseCurrentChatActions, !isSafeguardGenerationBlocked else { return false }
        return session.sendBlock == nil
    }

    /// Why the open chat cannot take a turn, which the composer explains.
    var sendBlock: SendBlock? { session?.sendBlock }

    /// Whether a new chat could send a prompt now: the chat service has
    /// opened, and the account's settings, key and safeguards a new chat
    /// needs have loaded. A prompt asked for from outside the app waits for
    /// this, through a locked key too, rather than being dropped.
    var canSendInNewChat: Bool {
        guard let session, !verification.isVerifying, safeguardsHaveLoaded || authManager?.isAuthenticated != true else { return false }
        let local = !session.account.cloud || newChatIsLocal(projectId: activeProject?.id)
        return session.sendBlock(onDevice: local) == nil
    }

    var canSendInCurrentContext: Bool {
        guard canGenerateInCurrentChat else { return false }
        if activeProject != nil || currentChat?.projectId != nil { return hasPremiumAccess }
        return true
    }

    var canUseReadAloud: Bool {
        voiceStatus == nil && canUseCurrentChatActions && !isCurrentChatSafeguardFlagged && !isRecording && !audioRecorder.isRecording
            && account?.session?.features.additionalProperties["speech"] == true && isVerified
    }

    /// The messages waiting to be sent: one held for its files first, as it
    /// goes first, then those queued behind the running reply.
    var queuedMessages: [QueuedMessage] {
        guard let session else { return heldQueuedMessages }
        return heldQueuedMessages + session.state.snapshot.queue.map {
            ChatViewMapping.queuedMessage($0, originals: session.attachments.originals)
        }
    }

    var isMessageQueueFull: Bool {
        queuedMessages.count >= Constants.MessageQueue.maxQueuedMessages
    }

    /// The open chat, built from what its run and store show.
    var currentChat: Chat? {
        if let shownChat, shownChat.generation == sessionGeneration { return shownChat.chat }
        let chat = buildCurrentChat()
        shownChat = (sessionGeneration, chat)
        return chat
    }

    private func buildCurrentChat() -> Chat? {
        guard let session else { return nil }
        let state = session.state
        let open = session.open
        let running = session.running
        let choice = session.presetChoice()
        let model = choice.model ?? (open.model.isEmpty ? session.pickedModel : open.model)
        let replyModelName = findSelectableModel(id: model)?.responseDisplayName
        let canceled = session.controller.canceled
        let truncated = session.controller.truncated
        // A compaction the user asked for streams no reply, so the last one
        // shows as it was.
        let compacting = session.compacting
        // A reply the user stopped shows as stopped at once, before the
        // harness ends it: the reply, or the message it had not begun
        // answering.
        let stopping = session.stopping && !compacting
        let stoppedId = stopping ? state.messages.last?.id : nil
        let summarized = state.summarizedIds
        let lastId = state.messages.last?.id
        let researchingReply = state.researchingReply
        var messages = rows.rows(
            chatId: open.id, messages: state.messages, running: session.voice == nil && running && !stopping && !compacting,
            replyModelName: replyModelName, voice: session.voice?.transcript
        ).map { message -> Message in
            var view = message
            // A reply the user stopped here, or the model ran out of room for,
            // says so, until a continuation finishes it.
            let id = rows.messageId(ofRow: view.id)
            if view.role == .assistant, id == stoppedId || (view.replyStop != nil && canceled.contains(id)) {
                view.replyStop = .canceledByUser
            } else if view.replyStop == .stopped, truncated.contains(id) {
                view.replyStop = .truncated
            }
            // A compaction marker shows above the message after it; one whose
            // summary is still being written shows while its run goes on.
            if let marker = state.markers[id], marker.compaction != nil || running { view.compaction = ChatViewMapping.compaction(marker) }
            // One that ends the chat shows under its last message.
            if id == lastId, let marker = state.markers[chatEndMarkerKey], marker.compaction != nil || running {
                view.compactionAfter = ChatViewMapping.compaction(marker)
            }
            view.isOutOfContext = summarized.contains(id)
            // The reply a research turn streams is a research before its run
            // commits it as one.
            if id == researchingReply { view.isResearch = true }
            // Only the reply streaming has live summaries of its step.
            if id == lastId {
                view.thinkingSummary = ChatViewMapping.thinkingSummary(of: state)
                view.webSearchSummary = ChatViewMapping.webSearchSummary(of: state)
                if view.role == .assistant, !view.isResearch, running, !stopping, !compacting,
                   let chatId = open.id,
                   let activeRunId = state.runId ?? state.snapshot.thread?.activeRun?.runId,
                   let pending = pendingResearchSteersByChat[chatId] {
                    let appliedIds = Set(view.researchSteers.map(\.id))
                    let waiting = pending.filter { item in
                        item.steerKind == .bunker && item.runId == activeRunId
                            && !(item.toolCallId.map { appliedIds.contains($0) } ?? false)
                    }
                    if !waiting.isEmpty {
                        var segments = view.segments ?? []
                        for item in waiting {
                            let stepId = item.toolCallId ?? item.id
                            guard !view.researchSteers.contains(where: { $0.id == stepId }) else { continue }
                            view.researchSteers.append(ResearchSteerState(id: stepId, content: item.text, isApplied: false))
                            segments.append(.researchSteer(stepId: stepId))
                        }
                        view.segments = segments
                    }
                }
            }
            if open.onDevice, !view.attachments.isEmpty {
                // An image the previous client stored without a thumbnail
                // shows its bytes; others load them when opened.
                view.attachments = view.attachments.map { attachment in
                    guard attachment.thumbnailBase64 == nil, let held = session.attachments.images[attachment.id] else { return attachment }
                    var shown = attachment
                    shown.base64 = held.base64
                    return shown
                }
            }
            return view
        }
        // A message whose reply the user stopped before it began shows so in
        // the row the reply waited in.
        if let last = state.messages.last, last.role.value1 == .user, stopping || (!running && canceled.contains(last.id)) {
            let rowId = rows.awaitedReplyRowId(state.messages) ?? "\(last.id)\(Self.stoppedRowSuffix)"
            var stopped = Message(id: rowId, role: .assistant, content: "", timestamp: ChatAccessCache.date(of: last.createdAt) ?? .distantPast)
            stopped.replyStop = .canceledByUser
            messages.append(stopped)
        }
        let shownMessages = Self.withError(messages, failure: Self.failure(of: session)?.error, replyRowId: rows.awaitedReplyRowId(state.messages))
        let webSearch = open.webSearch ?? choice.webSearchEnabled
        let summary = state.snapshot.thread ?? open.loadingId.flatMap { loading in
            (open.local ? session.list.deviceListed : session.list.cloudListed + session.list.pinnedListed).first { $0.id == loading }
        }
        var chat: Chat
        if let summary {
            chat = ChatViewMapping.chat(summary, messages: shownMessages, local: open.onDevice, temporary: open.temporary, presetId: session.presetId)
            if open.temporary { chat.title = Constants.Harness.temporaryTitle }
            if let webSearch { chat.webSearchEnabled = webSearch }
            chat.pendingSave = open.unsaved == summary.id
        } else {
            let selected = open.loadingId ?? open.failedId ?? open.id
            chat = Chat(id: selected ?? "", title: open.temporary ? Constants.Harness.temporaryTitle : (open.loadingId != nil ? "Loading chat…" : Chat.defaultTitle), messages: shownMessages, createdAt: Date())
            chat.isTemporary = open.temporary
            chat.isLocalOnly = open.onDevice
            chat.pendingSave = open.id != nil && open.unsaved == open.id
            chat.model = model
            chat.projectId = open.onDevice ? nil : open.projectId
            chat.promptPresetId = session.presetId
            chat.webSearchEnabled = webSearch ?? newChatWebSearch
        }
        if state.flagged { chat.flagged = true }
        return chat
    }

    /// The open chat's error, which the card on its last reply explains, and
    /// when its run failed. A request that failed outside a run has no time.
    var shownFailure: (error: HarnessErrorBody, at: Date?)? {
        session.flatMap(Self.failure(of:))
    }

    /// The open chat's error: a request's, its run's, or a stored reply's
    /// explicit failure marker.
    private static func failure(of session: ChatSession) -> (error: HarnessErrorBody, at: Date?)? {
        if let failure = session.open.failure { return (failure, nil) }
        if session.state.status == .error, let error = session.state.error { return (error, session.controller.errorAt) }
        return session.hasUnfinishedReply ? (HarnessErrorBody.unfinishedReply, nil) : nil
    }

    /// A run's error shows on the reply it ended, as the message cards show
    /// errors; a turn that ended before its reply started shows it in the row
    /// the reply waited in.
    private static func withError(_ messages: [Message], failure: HarnessErrorBody?, replyRowId: String?) -> [Message] {
        guard let error = failure, !messages.isEmpty else { return messages }
        var shown = messages
        var last = shown[shown.count - 1]
        if last.role == .user {
            // The row keeps its id across rebuilds, so the table does not
            // reload it each time the chat changes.
            var reply = Message(id: replyRowId ?? "\(last.id)\(Self.errorRowSuffix)", role: .assistant, content: "", timestamp: Date())
            reply.modelDisplayName = nil
            shown.append(reply)
            last = shown[shown.count - 1]
        }
        last.streamError = error.message
        last.isRateLimitError = error.code == HarnessErrorCode.quotaExhausted
        last.isHourlyLimitError = error.kind == "hourly" || error.kind == HarnessQuotaKind.credits
        shown[shown.count - 1] = last
        return shown
    }

    /// What the chat lists are built from. A reply streaming into the open
    /// chat changes none of it, so the lists are not built again for each
    /// part of the reply.
    private struct ChatListInputs: Equatable {
        let cloud: Bool
        let keyLocked: Bool
        let hasChatAccess: Bool
        let order: ChatListOrder
        let cloudListed: [ThreadSummary]
        let pinnedListed: [ThreadSummary]
        let deviceListed: [ThreadSummary]
        let openId: String?
        let shownRun: String?
        /// The run of each device chat this app reads, by chat.
        let deviceRuns: [String: String]
        /// Stand for when the open chat's latest message was written: a
        /// message keeps that time once it is shown.
        let messageCount: Int
        let lastMessageId: String?

        @MainActor init(_ session: ChatSession, hasChatAccess: Bool) {
            cloud = session.account.cloud
            keyLocked = session.account.keyLocked
            self.hasChatAccess = hasChatAccess
            order = session.list.order
            cloudListed = session.list.cloudListed
            pinnedListed = session.list.pinnedListed
            deviceListed = session.list.deviceListed
            openId = session.open.id
            shownRun = session.running ? session.state.runId : nil
            deviceRuns = session.controller.deviceRuns.compactMapValues { $0.run?.runId }
            messageCount = session.state.messages.count
            lastMessageId = session.state.messages.last?.id
        }
    }

    /// The chat lists as built from their inputs.
    private struct ListedChats {
        var inputs: ChatListInputs
        let chats: [Chat]
        let cloudSummaries: [ChatListSummary]
        let localSummaries: [ChatListSummary]
        /// The run each listed chat reports, by chat.
        let activeRuns: [String: ActiveRun]
    }

    private var listedChats: ListedChats? {
        guard let session else { return nil }
        let inputs = ChatListInputs(session, hasChatAccess: hasChatAccess)
        if var shownChats, shownChats.inputs == inputs {
            // A list loaded again with the same chats holds them in arrays of
            // its own. Keeping those makes the next check compare the arrays
            // by identity, at once, rather than chat by chat, which the
            // sidebar would do for each row it draws.
            shownChats.inputs = inputs
            self.shownChats = shownChats
            return shownChats
        }
        let chats = buildChats(session)
        let listed = ListedChats(
            inputs: inputs,
            chats: chats,
            cloudSummaries: chats.filter { !$0.isLocalOnly }.map(ChatListSummary.init),
            localSummaries: chats.filter(\.isLocalOnly).map(ChatListSummary.init),
            activeRuns: Dictionary(chats.compactMap { chat in chat.activeRun.map { (chat.id, $0) } }) { first, _ in first }
        )
        shownChats = listed
        return listed
    }

    /// The chats the sidebar lists, the latest active first, under a new chat
    /// row for each list. A run this app streams is active in the list
    /// before the list next reports it.
    var chats: [Chat] {
        listedChats?.chats ?? []
    }

    private func buildChats(_ session: ChatSession) -> [Chat] {
        let listsCloud = session.account.cloud && !session.account.keyLocked
        var listed: [Chat] = []
        if listsCloud {
            let cloud = session.list.cloudListed
            let favorites = session.list.pinnedListed
            let listedIds = favorites.isEmpty ? [] : Set(cloud.lazy.map(\.id))
            let pins = favorites.filter { !listedIds.contains($0.id) }
            listed += (cloud + pins).map { ChatViewMapping.chat($0, local: false) }
        }
        listed += session.list.deviceListed.map { ChatViewMapping.chat($0, local: true) }
        let sorted = newestFirst(listed, in: session, by: session.list.order)
        guard hasChatAccess else { return sorted }
        let newChats = session.account.cloud ? [Self.newChatRow(local: false), Self.newChatRow(local: true)] : [Self.newChatRow(local: true)]
        return newChats + sorted
    }

    /// Listed chats, the latest active first. A run this app streams is
    /// active before the list next reports it, and the open chat is as
    /// recent as the latest message it shows.
    /// In the order of creation, the latest created come first instead, and
    /// activity moves no chat.
    func newestFirst(_ listed: [Chat], in session: ChatSession, by order: ChatListOrder) -> [Chat] {
        let openId = session.open.id
        let shownRun = session.running ? session.state.runId : nil
        let shownActivity = session.state.messages.compactMap { ChatAccessCache.date(of: $0.createdAt) }.max()
        return order.newestFirst(listed.map { chat in
            var chat = chat
            if chat.activeRun == nil, let runId = session.controller.deviceRuns[chat.id]?.run?.runId ?? (chat.id == openId ? shownRun : nil) {
                chat.activeRun = ActiveRun(runId: runId, expiresAt: "", instance: "")
            }
            if chat.id == openId, let shownActivity, shownActivity > chat.lastActivity { chat.activityAt = shownActivity }
            return chat
        })
    }

    /// The row atop a chat list that starts a new chat stored there.
    private static func newChatRow(local: Bool) -> Chat {
        var chat = Chat(id: NewChatRow.id(local: local), title: Chat.placeholderTitle, createdAt: .distantPast)
        chat.isLocalOnly = local
        return chat
    }

    var cloudSidebarSummaries: [ChatListSummary] {
        listedChats?.cloudSummaries ?? []
    }

    var localSidebarSummaries: [ChatListSummary] {
        listedChats?.localSummaries ?? []
    }

    /// The favorites, the most recently pinned first.
    var favoriteChats: [Chat] {
        guard let session, session.account.cloud, !session.account.keyLocked else { return [] }
        return session.list.pinnedListed.reversed().map { ChatViewMapping.chat($0, local: false) }
    }

    var hasMoreChats: Bool { session?.list.nextCursor != nil }
    var isLoadingMore: Bool { session?.list.loadingMore == true }
    var chatListError: String? { session?.list.error }

    /// Reads again what the chat list failed to read.
    func retryChatList() {
        session?.list.retry()
    }

    func loadMoreChats() async {
        await session?.list.loadMore()?.value
    }

    /// The chat lists offer a choice of order: this device lists its own
    /// chats in either, and the chat service lists stored chats in either
    /// once it says so.
    var canChooseChatListOrder: Bool {
        guard let session else { return false }
        return !session.account.cloud || session.list.sortsStoredChats
    }

    /// Shows every chat list on this device in another order, which the
    /// device keeps across launches and sign-outs.
    func setChatListOrder(_ order: ChatListOrder) {
        chatListOrder = order
        UserDefaults.standard.set(order.rawValue, forKey: Constants.StorageKeys.Settings.chatListOrder)
        session?.list.setOrder(order)
    }

    // MARK: - Navigation

    func requestNavigation(to destination: ChatNavigationDestination, keepingDraft: Bool = false) {
        navigationRequest = ChatNavigationRequest(destination: destination, keepsDraft: keepingDraft)
    }

    func consumeNavigationRequest(id: UUID) {
        if navigationRequest?.id == id { navigationRequest = nil }
    }

    func focusInputIfPending() {
        guard focusInputAfterDismiss else { return }
        focusInputAfterDismiss = false
        shouldFocusInput = true
    }

    func setAppPresentationReady(_ isReady: Bool) {
        isAppPresentationReady = isReady
        guard isReady, needsSignInWhenPresentationReady else { return }
        needsSignInWhenPresentationReady = false
        handleSignIn()
    }

    // MARK: - Chats

    /// Shows the chats of the cloud or of this device, and opens the tab's
    /// most recent chat, or a new chat stored there.
    func switchStorageTab(to tab: ChatStorageTab) {
        guard tab != activeStorageTab, tab == .cloud || SettingsManager.shared.isLocalOnlyModeEnabled else { return }
        activeStorageTab = tab
        UserDefaults.standard.set(tab.rawValue, forKey: SettingsManager.shared.workspaceKey(Constants.StorageKeys.Settings.cloudSyncActiveTab))
        let local = tab == .local
        let listed = local ? localSidebarSummaries : cloudSidebarSummaries
        if currentChat?.isBlankChat == false, let recent = listed.first(where: { isRootSidebarChat($0) && !$0.isBlankChat }) {
            _ = selectChat(id: recent.id, isLocalOnly: local)
        } else {
            createNewChat(isLocalOnly: local, focusInput: false)
        }
    }

    func createNewRootChat(focusInput: Bool = true) {
        leaveProjectContext()
        createNewChat(focusInput: focusInput)
    }

    /// Starts a new chat where new chats go: on this device without cloud
    /// sync or on the Local tab, in the cloud otherwise, in the open
    /// project if any.
    func createNewChat(modelType: ModelType? = nil, isLocalOnly: Bool? = nil, projectId: String? = nil, focusInput: Bool = true) {
        guard let session else { return }
        cancelMessageEdit()
        cancelAudioRecording()
        let projectId = projectId ?? activeProject?.id
        openNewChat(local: newChatIsLocal(isLocalOnly: isLocalOnly, projectId: projectId))
        session.setProject(projectId)
        if let modelType {
            currentModel = modelType
            session.setModel(modelType.id)
        } else {
            showOpenChatModel()
        }
        if focusInput { shouldFocusInput = true }
        scrollToBottomTrigger = UUID()
    }

    /// Whether a new chat is stored on this device rather than in the cloud.
    private func newChatIsLocal(isLocalOnly: Bool? = nil, projectId: String?) -> Bool {
        if projectId != nil { return false }
        if let isLocalOnly { return isLocalOnly }
        if !SettingsManager.shared.isCloudSyncEnabled { return true }
        if !SettingsManager.shared.isLocalOnlyModeEnabled { return false }
        return activeStorageTab == .local
    }

    func selectChat(_ chat: Chat) {
        _ = selectChat(id: chat.id, isLocalOnly: chat.isLocalOnly)
    }

    @discardableResult
    func selectChat(id: String, isLocalOnly: Bool) -> Bool {
        guard let session else { return false }
        if id == NewChatRow.id(local: isLocalOnly) {
            guard selectedChatId != id else { return true }
            leaveProjectContext()
            createNewChat(isLocalOnly: isLocalOnly, focusInput: false)
            return true
        }
        if session.open.id == id, session.open.loadingId == nil { return true }
        cancelMessageEdit()
        cancelAudioRecording()
        // The composer shows the chat's listed model while the chat opens.
        let listedModel = chats.first(where: { $0.id == id })?.model
            ?? session.list.project?.cloudListed.first(where: { $0.id == id })?.model
        if let listedModel, let model = findSelectableModel(id: listedModel) {
            currentModel = model
        }
        let originals = pendingOriginals
        Task {
            do {
                _ = try await session.openChat(id, local: isLocalOnly)
                keepPendingOriginals(originals)
                if !session.open.model.isEmpty { showOpenChatModel() }
                scrollToBottomTrigger = UUID()
            } catch {
                keepPendingOriginals(originals)
                session.report(error)
            }
        }
        return true
    }

    /// Opens a new chat in the session. What the composer holds stays for
    /// it: the pending attachments are converted apart from any chat.
    private func openNewChat(local: Bool) {
        guard let session else { return }
        let originals = pendingOriginals
        session.newChat(local: local)
        keepPendingOriginals(originals)
    }

    /// The original images of the pending attachments, which the open chat
    /// holds until a turn sends them, and which opening another chat clears.
    var pendingOriginals: Originals {
        session?.attachments.originalsOf(uploadedAttachments.values.map(\.attachment)) ?? [:]
    }

    func keepPendingOriginals(_ originals: Originals) {
        for (id, original) in originals { session?.attachments.keepOriginal(id, original) }
    }

    /// An action on a chat failed outside the open chat's turn: an alert
    /// explains it, rather than the open chat's last reply.
    func reportActionFailure(_ title: String, _ cause: Error) {
        guard let message = actionFailureMessage(cause) else { return }
        actionFailure = ChatActionFailure(title: title, message: message)
    }

    func actionFailureMessage(_ cause: Error) -> String? {
        guard !(cause is CancellationError), let account, !account.disposed else { return nil }
        if let error = cause as? HarnessError {
            account.reportRateLimit(error.detail.rateLimit)
            HarnessAccount.noteAuthenticationRequired(error)
        }
        return cause.localizedDescription
    }

    func openSummaryChat(id: String, projectId: String?, isLocalOnly: Bool) {
        openChatInItsContext(id: id, projectId: projectId, isLocalOnly: isLocalOnly)
    }

    func openSearchResult(_ chat: Chat) {
        openChatInItsContext(id: chat.id, projectId: chat.projectId, isLocalOnly: chat.isLocalOnly)
    }

    /// Opens a chat found outside the open context, as a favorite or a
    /// search result: a project chat opens in its project, so it keeps the
    /// project's documents and instructions, and any other chat leaves the
    /// open project.
    private func openChatInItsContext(id: String, projectId: String?, isLocalOnly: Bool) {
        guard let session, PremiumProjectPolicy.includesChat(projectId: projectId, hasPremiumAccess: hasPremiumAccess) else { return }
        guard let projectId else {
            if activeProject != nil { leaveProjectContext() }
            _ = selectChat(id: id, isLocalOnly: isLocalOnly)
            return
        }
        guard activeProject?.id != projectId else {
            _ = selectChat(id: id, isLocalOnly: false)
            isViewingProjectChat = true
            return
        }
        let shown = (session.opened, session.open.id, session.open.loadingId)
        Task {
            guard await loadActiveProject(projectId: projectId) else {
                if let message = projectError {
                    projectError = nil
                    actionFailure = ChatActionFailure(title: "Couldn't Open Chat", message: message)
                }
                return
            }
            // A chat the user opened while the project loaded stays open.
            guard self.session === session, (session.opened, session.open.id, session.open.loadingId) == shown else { return }
            _ = selectChat(id: id, isLocalOnly: false)
            isViewingProjectChat = true
        }
    }

    /// Deletes a chat. Deleting the open chat opens the chat listed first in
    /// its place; one that fails to delete opens again.
    func deleteChat(_ id: String) {
        guard let session else { return }
        let wasOpen = session.open.id == id
        let local = session.list.isOnDevice(id)
        // The session leaves a deleted open chat for a new one; the user may
        // open another while the deletion is in flight.
        let stillLeft = { session.opened == id && session.open.id == nil && session.open.loadingId == nil }
        Task {
            do {
                try await session.remove(id)
                if wasOpen, stillLeft() { openFirstListedChat(local: local) }
            } catch {
                reportActionFailure("Couldn't Delete Chat", error)
                if wasOpen, stillLeft() { _ = selectChat(id: id, isLocalOnly: local) }
            }
        }
    }

    /// Reads the open stored chat again after another device changed it. A
    /// chat deleted there leaves for the chat listed first.
    private func refreshOpenChat() async {
        guard let session, await session.refreshIfChanged(), self.session === session,
              session.open.id == nil, session.open.loadingId == nil else { return }
        openFirstListedChat(local: false)
    }

    /// Opens the chat listed first where the open chat was listed: in the
    /// open project, or in the list of the chats stored where it was. A new
    /// chat opens there when none is listed.
    private func openFirstListedChat(local: Bool) {
        let listed = activeProject != nil ? activeProjectChats : (local ? localSidebarSummaries : cloudSidebarSummaries).filter { isRootSidebarChat($0) && !$0.isBlankChat }
        if let first = listed.first {
            _ = selectChat(id: first.id, isLocalOnly: first.isLocalOnly)
        } else {
            createNewChat(isLocalOnly: local, focusInput: false)
        }
    }

    /// Deleting every chat can keep the favorites.
    var canKeepFavoritesOnDeleteAll: Bool { session?.canKeepFavorites == true }
    var offersAlwaysNotify: Bool { session?.offersAlwaysNotify == true }

    var offersPromptInjectionCheck: Bool {
        account?.session?.features.additionalProperties[Constants.WebSearch.promptInjectionCheckFeature] == true
    }

    var offersWebFetchMaxChars: Bool {
        account?.session?.features.additionalProperties[Constants.WebSearch.webFetchMaxCharsFeature] == true
    }

    func deleteAllChats(keepingFavorites: Bool) async throws {
        guard let session else { return }
        try await session.removeAll(keepingFavorites: keepingFavorites)
        createNewChat(focusInput: false)
    }

    func clearAllChatsFromDevice() async {
        guard let session else { return }
        if (try? await session.device.deleteAll()) != nil {
            session.controller.clearReceipts()
        }
        session.list.reloadDevice()
        if session.open.onDevice { createNewChat(focusInput: false) }
    }

    func updateChatTitle(_ id: String, newTitle: String) async {
        guard let session, let title = ChatManagementPolicy.renamedTitle(newTitle) else { return }
        do { _ = try await session.update(id, ThreadPatch(title: title)) } catch { reportActionFailure("Couldn't Rename Chat", error) }
    }

    func canPinChat(_ chat: Chat) -> Bool {
        !chat.isLocalOnly && !chat.isTemporary && !chat.isBlankChat && session?.account.cloud == true
    }

    func canPinChat(_ chat: ChatListSummary) -> Bool {
        !chat.isLocalOnly && !chat.isTemporary && !chat.isBlankChat && session?.account.cloud == true
    }

    func isChatPinned(_ id: String) -> Bool {
        session?.list.pinnedListed.contains { $0.id == id } == true
    }

    func toggleChatPin(_ chat: Chat) {
        toggleChatPin(id: chat.id)
    }

    func toggleChatPin(_ chat: ChatListSummary) {
        toggleChatPin(id: chat.id)
    }

    private func toggleChatPin(id: String) {
        guard let session else { return }
        let pinned = !isChatPinned(id)
        let limit = Constants.ChatFavorites.maxChats
        if pinned, session.list.pinnedListed.count >= limit {
            actionFailure = ChatActionFailure(
                title: "Favorites Are Full",
                message: "You can pin up to \(limit) chats. Remove one to pin another."
            )
            return
        }
        Task { do { _ = try await session.update(id, ThreadPatch(pinned: pinned)) } catch { reportActionFailure("Couldn't Update Favorites", error) } }
    }

    // MARK: - Temporary chats

    /// The open chat is temporary: it lives in memory and is never stored.
    var isTemporaryMode: Bool { session?.open.temporary == true }

    /// The open temporary chat is being kept, once its reply is stored with it.
    @Published private(set) var isSavingTemporaryChat = false
    /// The save in flight, which the session of another account ends.
    private var temporarySave: Task<Void, Never>?

    private func saveTemporaryChat() {
        guard let session else { return }
        isSavingTemporaryChat = true
        temporarySave = Task {
            defer { if self.session === session { isSavingTemporaryChat = false } }
            do {
                try await session.saveTemporary()
                previousChatIdBeforeTemporary = nil
            } catch {
                reportActionFailure("Couldn't Save Chat", error)
            }
        }
    }

    func toggleTemporaryMode() {
        guard let session, !isSavingTemporaryChat else { return }
        // A temporary chat with messages is kept, where new chats are stored,
        // and stays open.
        if isTemporaryMode, !session.state.messages.isEmpty {
            saveTemporaryChat()
            return
        }
        cancelAudioRecording()
        if isTemporaryMode {
            if let previous = previousChatIdBeforeTemporary {
                previousChatIdBeforeTemporary = nil
                openNewChat(local: activeStorageTab == .local)
                _ = selectChat(id: previous, isLocalOnly: session.list.isOnDevice(previous))
            } else {
                createNewChat()
            }
        } else {
            previousChatIdBeforeTemporary = currentChat?.isBlankChat == false ? session.open.id : nil
            cancelMessageEdit()
            openNewChat(local: true)
            session.setTemporary(true)
            showOpenChatModel()
            shouldFocusInput = true
        }
    }

    // MARK: - Prompts

    /// Chooses the open chat's prompt; the model picker and the web search
    /// toggle show what the prompt chooses.
    func setPromptPreset(_ presetId: String?) {
        guard let session else { return }
        Task {
            do { try await session.selectPreset(presetId) } catch { reportActionFailure("Couldn't Change Prompt", error) }
            showOpenChatModel()
        }
    }

    /// Starts a chat with a preset. The input is focused once the sheet it
    /// was picked in has dismissed, so the keyboard rises in the chat rather
    /// than inside the dismissing sheet.
    func startChat(withPresetId presetId: String) {
        createNewChat(focusInput: false)
        setPromptPreset(presetId)
        focusInputAfterDismiss = true
    }

    // MARK: - Turns

    var voiceCatalog: VoiceCatalog? {
        guard hasPremiumAccess, let loaded = account?.session, loaded.features.additionalProperties[Constants.Voice.feature] == true,
              let catalog = loaded.voiceCatalog, VoiceChoice(catalog: catalog) != nil else { return nil }
        return catalog
    }

    func currentVoice(in catalog: VoiceCatalog, defaults: UserDefaults = .standard) -> VoiceChoice? {
        session?.voice?.choice ?? VoiceChoice.selected(in: catalog, defaults: defaults)
    }

    func chooseVoice(_ next: VoiceChoice, in catalog: VoiceCatalog, defaults: UserDefaults = .standard) {
        var preference = next
        if let current = session?.voice?.choice, let saved = VoiceChoice.selected(in: catalog, defaults: defaults) {
            if current.voice == next.voice { preference.voice = saved.voice }
            if current.speed == next.speed { preference.speed = saved.speed }
        }
        preference.save(to: defaults)
        session?.voice?.choose(next)
        objectWillChange.send()
    }

    var voiceStatus: VoiceConversation.Status? {
        pendingVoice == nil ? session?.voice?.status : .connecting
    }

    var offersVoice: Bool {
        guard let session, hasAudioAccess else { return false }
        guard let loaded = session.account.session else { return preparingAudio }
        guard voiceCatalog != nil else { return false }
        return session.offersVoice || (preparingAudio && loaded.features.additionalProperties[Constants.Voice.storedFeature] == true)
    }

    var canStartVoice: Bool {
        canRequestVoice && !preparingAudio && session?.offersVoice == true && canSendInCurrentContext
    }

    var canRequestVoice: Bool {
        guard voiceStatus == nil, offersVoice, session?.acceptsTurn == true else { return false }
        return (canSendInCurrentContext || preparingAudio) && !openChatHasLiveRun && !isSavingTemporaryChat &&
            !isRecording && audioRecordingStartId == nil && !isTranscribing &&
            !audioRecorder.isRecording && messageEditSession == nil && heldMessage == nil
    }

    func requestVoice() {
        requestVoice(requireConfirmation: false)
    }

    func requestVoice(requireConfirmation: Bool) {
        guard canRequestVoice, let session, let authManager, voiceSetup == nil else { return }
        dismissKeyboard()
        guard preparingAudio else { return startVoiceOrShowSetup(requireConfirmation: requireConfirmation) }

        // A tap belongs to this blank chat, even if another blank chat
        // with the same nil thread ID replaces it before startup finishes.
        let shown = session.controller.track()
        pendingVoice = audioStartupChanges(session: session, authManager: authManager)
            .sink { [weak self] in
                guard let self, pendingVoice != nil else { return }
                guard shown(), self.session?.open.id == nil, hasAudioAccess else {
                    pendingVoice = nil
                    return
                }
                if preparingAudio && offersVoice { return }
                pendingVoice = nil
                guard canStartVoice else {
                    actionFailure = ChatActionFailure(title: "Couldn't Start Voice", message: "Voice is unavailable in this chat. Please try again.")
                    return
                }
                startVoiceOrShowSetup(requireConfirmation: requireConfirmation)
            }
    }

    private func startVoiceOrShowSetup(requireConfirmation: Bool = false) {
        guard canStartVoice, let session, let catalog = voiceCatalog, let choice = VoiceChoice.selected(in: catalog),
              let authManager, let currentUserId, voiceSetup == nil else { return }
        let shown = session.controller.track()
        let setup = VoiceSetup(shown: { [weak self, weak session] in
            self?.session === session && shown()
        }, threadID: session.open.id, userID: currentUserId, catalog: catalog, choice: choice)
        if !requireConfirmation && authManager.hasCompletedVoiceOnboarding { beginVoice(setup, choice: choice) }
        else { voiceSetup = setup }
    }

    func beginVoice(_ setup: VoiceSetup, choice: VoiceChoice) {
        voiceSetup = nil
        guard canStartVoice, let session, setup.shown(),
              setup.threadID == session.open.id, setup.userID == currentUserId, let catalog = voiceCatalog,
              let selected = VoiceChoice(catalog: catalog, saved: choice) else { return }
        selected.save()
        authManager?.completeVoiceOnboarding()
        speechPlayer.stop()
        session.startVoice(choice: selected, options: turnOptions, recorder: audioRecorder) { [weak self, weak session] error in
            guard let self, let session, self.session === session else { return }
            if case AudioRecordingError.permissionDenied = error {
                showMicrophonePermissionAlert = true
            } else if !session.state.messages.isEmpty, error is HarnessError {
                session.report(error)
            } else {
                reportActionFailure("Voice Conversation Failed", error)
            }
        }
    }

    func stopVoice() {
        pendingVoice = nil
        voiceSetup = nil
        session?.stopVoice()
    }

    private var turnOptions: TurnOptions {
        TurnOptions(
            model: currentModel.id,
            autoIntelligence: currentModel.isAuto ? autoIntelligence.rawValue : nil,
            reasoningEffort: effectiveReasoningEffort.rawValue,
            timezone: TimeZone.current.identifier,
            thinking: effectiveThinkingEnabled,
            webSearch: webSearchAvailable && isWebSearchEnabled,
            piiCheck: account?.effectiveProfile.piiCheckEnabled ?? true,
            promptInjectionCheck: offersPromptInjectionCheck ? (account?.effectiveProfile.promptInjectionCheckEnabled ?? ProfileDefaults.promptInjectionCheckEnabled) : nil,
            webFetchMaxChars: offersWebFetchMaxChars ? (account?.effectiveProfile.webFetchMaxChars ?? ProfileDefaults.webFetchMaxChars) : nil,
            genUI: account?.effectiveProfile.genUIEnabled ?? true
        )
    }

    /// A free account that used up its requests is offered an upgrade
    /// instead of sending.
    private var needsUpgradeToSend: Bool {
        guard offersUpgrade, let rateLimit, rateLimit.kind == .freeDaily, rateLimit.exhausted else { return false }
        return authManager?.hasActiveSubscription != true
    }

    @discardableResult
    func sendMessage(text: String) -> Bool {
        guard let session, canGenerateInCurrentChat else { return false }
        guard !isSendingBunkerSteer else { return false }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty || pendingQuote != nil || !pendingAttachments.isEmpty else { return false }
        guard attachmentsCanBeSent(pendingAttachments) else { return false }
        // A message waiting for its files goes before any sent after it.
        guard heldMessage == nil else { return false }
        if canSteerBunkerWithDraft, !content.isEmpty {
            return steerResearch(text: content)
        }
        // A message the chat cannot take now stays in the composer.
        guard session.acceptsTurn else { return false }
        if session.running, isMessageQueueFull { return false }
        if needsUpgradeToSend {
            showRateLimitPaywall = true
            return false
        }
        let refitting = refitAttachments(pendingAttachments, for: session)
        guard attachmentsCanBeSent(pendingAttachments) else { return false }
        guard !refitting, attachmentsAreReadyToSend(pendingAttachments) else {
            holdMessage(content, options: turnOptions, in: session)
            return true
        }
        guard let sent = readyUploadedAttachments(for: pendingAttachments, storedChat: session.isOpenChatStored) else {
            return false
        }
        let acknowledged = pendingAttachments
        pendingAttachments = []
        forget(acknowledged)
        attachmentError = nil
        acknowledgeSharedImports(in: acknowledged)
        let fields = TurnFields(kind: .send, content: content, quote: session.takeQuote(), attachments: sent.isEmpty ? nil : sent, options: turnOptions)
        // A message queued behind a reply keeps the keyboard up for the next.
        if !session.running {
            dismissKeyboard()
            // A reply asked for again that never started does not scroll
            // this message.
            scrollsToTurnOnStart = false
        }
        Task { await session.send(fields) }
        return true
    }

    func cancelGeneration() {
        guard let session else { return }
        stopAnnounced = true
        AccessibilityAnnouncer.announce(Constants.Accessibility.generationStopped)
        Task { do { try await session.cancel() } catch { session.report(error) } }
    }

    /// Generates the chat's last reply again, or answers its last message
    /// when it has no reply.
    func regenerateLastResponse() {
        guard let session, canGenerateInCurrentChat, let index = session.state.messages.indices.last else { return }
        startTurn(scrollingToMessage: true)
        Task { await session.regenerate(at: index, options: turnOptions) }
    }

    /// Continues a reply whose run failed, that a chat was opened on
    /// unfinished, or that the chat service stopped, from what it streamed.
    /// Anything else is retried: a reply whose stream dropped may still be
    /// running.
    func continueLastResponse() {
        guard let session, canGenerateInCurrentChat else { return }
        let state = session.state
        let failed = (state.status == .error && state.failedRun != nil) || session.hasUnfinishedReply || session.endsOnStoppedReply
        guard failed, let index = state.messages.indices.last, state.messages[index].role.value1 == .assistant else {
            retryLastResponse()
            return
        }
        startTurn(scrollingToMessage: false)
        Task { await session.continueReply(at: index, options: turnOptions) }
    }

    /// Tries the failed reply again, or reconnects to a dropped one.
    func retryLastResponse() {
        guard let session, canGenerateInCurrentChat else { return }
        startTurn(scrollingToMessage: true)
        Task { await session.retry(options: turnOptions) }
    }

    /// Compacts the open chat on request, summarizing its earlier messages.
    func compactChat() {
        guard let session, canCompactChat else { return }
        startTurn(scrollingToMessage: false)
        Task { await session.compact(options: turnOptions) }
    }

    /// A turn the user starts puts the keyboard away; one that asks for a
    /// reply again shows its message at the top as the reply comes in.
    private func startTurn(scrollingToMessage: Bool) {
        dismissKeyboard()
        scrollsToTurnOnStart = scrollingToMessage
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func removeQueuedMessage(id: String) {
        if heldMessage?.id == id { return discardHeldMessage() }
        guard let session, let chatId = session.open.id else { return }
        guard steeringQueueIdsByChat[chatId]?.contains(id) != true else { return }
        let queueKey = Self.queueSteerKey(chatId: chatId, queueId: id)
        Task {
            await removeQueuedItem(queueId: id, queueKey: queueKey, chatId: chatId, session: session)
        }
    }

    /// A message held for its files goes only once they have uploaded.
    func sendQueuedMessageNow(id: String) {
        guard let session, heldMessage?.id != id else { return }
        Task { do { try await session.sendQueued(id) } catch { reportActionFailure("Couldn't Send Message", error) } }
    }

    private enum ResearchSteerOrigin {
        case composer
        case queue(queueId: String, queueKey: String)
    }

    private static func queueSteerKey(chatId: String, queueId: String) -> String {
        "\(chatId):\(queueId)"
    }

    private static func isUncertainSteerFailure(_ error: Error) -> Bool {
        guard let harnessError = error as? HarnessError else { return true }
        if harnessError.code == HarnessErrorCode.revisionConflict { return false }
        if harnessError.action == .retry { return true }
        if harnessError.code == HarnessErrorCode.connection || harnessError.code == HarnessErrorCode.streamInterrupted {
            return true
        }
        guard let status = harnessError.status else { return true }
        return status >= 500
    }

    @discardableResult
    func steerResearch(text: String) -> Bool {
        submitResearchSteer(rawText: text, origin: .composer)
    }

    /// Sends a plain-text queued message as a live steering instruction to the
    /// active deep research run and removes it from the post-run queue without
    /// canceling the run.
    func steerQueuedMessage(id: String) {
        guard let session, let chatId = session.open.id, heldMessage?.id != id,
              steeringQueueIdsByChat[chatId]?.contains(id) != true,
              let queued = queuedMessages.first(where: { $0.id == id }),
              queued.canBeSentAsResearchSteer else {
            return
        }
        let queueKey = Self.queueSteerKey(chatId: chatId, queueId: id)
        _ = submitResearchSteer(rawText: queued.text, origin: .queue(queueId: id, queueKey: queueKey))
    }

    private func submitResearchSteer(rawText: String, origin: ResearchSteerOrigin) -> Bool {
        guard let session, let steerKind = activeSteerKind else { return false }
        if steerKind == .bunker, case .composer = origin, isSendingBunkerSteer {
            return false
        }
        let failureTitle = steerKind == .bunker
            ? Constants.Bunker.steerFailureTitle
            : Constants.Research.steerFailureTitle
        let content = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty,
              let chatId = session.open.id,
              let runId = session.state.runId ?? session.state.snapshot.thread?.activeRun?.runId else {
            return false
        }

        if case .queue(let queueId, let queueKey) = origin, steeredQueueKeys.contains(queueKey) {
            markQueueSteering(queueId: queueId, in: chatId, active: true)
            Task {
                defer { if self.session === session { markQueueSteering(queueId: queueId, in: chatId, active: false) } }
                await removeQueuedItem(queueId: queueId, queueKey: queueKey, chatId: chatId, session: session)
            }
            return true
        }

        let retryKey = ComposerSteerRetryKey(chatId: chatId, runId: runId, content: content)
        let requestId: String
        switch origin {
        case .composer:
            requestId = composerSteerRetryNonces.removeValue(forKey: retryKey) ?? UUID().uuidString.lowercased()
        case .queue(let queueId, let queueKey):
            if let existing = queuedSteerNonces[queueKey] {
                requestId = existing
            } else {
                let generated = UUID().uuidString.lowercased()
                queuedSteerNonces[queueKey] = generated
                requestId = generated
            }
            markQueueSteering(queueId: queueId, in: chatId, active: true)
        }

        let existingForChat = pendingResearchSteersByChat[chatId] ?? []
        let expectedCount = appliedResearchSteerCounts()[content, default: 0]
            + existingForChat.count(where: { $0.runId == runId && $0.text == content })
            + 1
        pendingResearchSteersByChat[chatId] = existingForChat + [PendingResearchSteer(
            id: requestId,
            chatId: chatId,
            runId: runId,
            text: content,
            steerKind: steerKind,
            expectedTimelineCount: expectedCount,
            isSending: true
        )]
        if steerKind == .bunker, session.open.id == chatId {
            sessionGeneration += 1
            transcript.objectWillChange.send()
        }

        Task {
            defer {
                if case .queue(let queueId, _) = origin, self.session === session {
                    markQueueSteering(queueId: queueId, in: chatId, active: false)
                }
            }
            let toolCallId: String
            do {
                toolCallId = try await session.steerResearch(content, in: chatId, runId: runId, clientRequestId: requestId)
            } catch {
                guard self.session === session else { return }
                removePendingResearchSteer(id: requestId, in: chatId)
                switch origin {
                case .composer:
                    if Self.isUncertainSteerFailure(error) {
                        composerSteerRetryNonces[retryKey] = requestId
                    }
                    if session.open.id == chatId {
                        returnedDraft = returnedDraft.map { composerDraft(returning: $0, before: content) } ?? content
                        reportActionFailure(failureTitle, error)
                    }
                case .queue(_, let queueKey):
                    if (error as? HarnessError)?.code == HarnessErrorCode.revisionConflict {
                        queuedSteerNonces[queueKey] = nil
                    }
                    if session.open.id == chatId {
                        reportActionFailure(failureTitle, error)
                    }
                }
                return
            }

            guard self.session === session else { return }
            markPendingResearchSteerAccepted(id: requestId, toolCallId: toolCallId, in: chatId)
            if case .queue(_, let queueKey) = origin {
                steeredQueueKeys.insert(queueKey)
            }
            if session.open.id == chatId {
                reconcilePendingResearchSteers()
            }

            if case .queue(let queueId, let queueKey) = origin {
                await removeQueuedItem(queueId: queueId, queueKey: queueKey, chatId: chatId, session: session)
            }
        }
        return true
    }

    private func removeQueuedItem(
        queueId: String,
        queueKey: String,
        chatId: String,
        session: ChatSession
    ) async {
        do {
            try await session.removeQueued(queueId, in: chatId)
            guard self.session === session else { return }
            steeredQueueKeys.remove(queueKey)
            queuedSteerNonces[queueKey] = nil
        } catch {
            guard self.session === session, session.open.id == chatId else { return }
            reportActionFailure("Couldn't Remove Message", error)
        }
    }

    private func markQueueSteering(queueId: String, in chatId: String, active: Bool) {
        var ids = steeringQueueIdsByChat[chatId] ?? []
        if active {
            ids.insert(queueId)
        } else {
            ids.remove(queueId)
        }
        steeringQueueIdsByChat[chatId] = ids.isEmpty ? nil : ids
    }

    private func markPendingResearchSteerAccepted(id: String, toolCallId: String, in chatId: String) {
        guard var list = pendingResearchSteersByChat[chatId],
              let index = list.firstIndex(where: { $0.id == id }) else { return }
        if list.enumerated().contains(where: { $0.offset != index && $0.element.toolCallId == toolCallId }) {
            list.remove(at: index)
        } else {
            list[index].isSending = false
            list[index].toolCallId = toolCallId
        }
        pendingResearchSteersByChat[chatId] = list.isEmpty ? nil : list
        if session?.open.id == chatId {
            sessionGeneration += 1
            transcript.objectWillChange.send()
        }
    }

    private func removePendingResearchSteer(id: String, in chatId: String) {
        guard var list = pendingResearchSteersByChat[chatId],
              let removedIndex = list.firstIndex(where: { $0.id == id }) else { return }
        let removed = list.remove(at: removedIndex)
        for index in removedIndex..<list.count
        where list[index].runId == removed.runId && list[index].text == removed.text {
            list[index].expectedTimelineCount = max(1, list[index].expectedTimelineCount - 1)
        }
        pendingResearchSteersByChat[chatId] = list.isEmpty ? nil : list
        if removed.steerKind == .bunker, session?.open.id == chatId {
            sessionGeneration += 1
            transcript.objectWillChange.send()
        }
    }

    private func appliedResearchSteerCounts() -> [String: Int] {
        guard let blocks = session?.state.messages.last?.timeline else { return [:] }
        var counts: [String: Int] = [:]
        for block in blocks where block._type.value1 == .toolCall && block.name == Constants.Research.researchSteerTool {
            guard let data = block.arguments?.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let content = (object["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty else { continue }
            counts[content, default: 0] += 1
        }
        return counts
    }

    private func appliedResearchSteerIds() -> Set<String> {
        guard let blocks = session?.state.messages.last?.timeline else { return [] }
        var ids: Set<String> = []
        for block in blocks where block._type.value1 == .toolCall && block.name == Constants.Research.researchSteerTool {
            ids.insert(block.toolCallId ?? block.id)
        }
        return ids
    }

    func clearPendingResearchSteers() {
        if !pendingResearchSteersByChat.isEmpty {
            pendingResearchSteersByChat = [:]
            sessionGeneration += 1
        }
        if !steeringQueueIdsByChat.isEmpty {
            steeringQueueIdsByChat = [:]
        }
        composerSteerRetryNonces = [:]
        queuedSteerNonces = [:]
        steeredQueueKeys = []
    }

    func reconcilePendingResearchSteers() {
        guard let session, let chatId = session.open.id else { return }
        let activeRunId = session.state.runId ?? session.state.snapshot.thread?.activeRun?.runId
        let isRunning = session.running
        if !composerSteerRetryNonces.isEmpty {
            composerSteerRetryNonces = composerSteerRetryNonces.filter { key, _ in
                key.chatId != chatId || (isRunning && key.runId == activeRunId)
            }
        }
        guard let current = pendingResearchSteersByChat[chatId], !current.isEmpty else { return }
        let appliedIds = appliedResearchSteerIds()
        let counts = appliedResearchSteerCounts()
        let filtered = current.filter { item in
            if item.isSending { return true }
            guard isRunning, activeRunId == item.runId else { return false }
            if let toolCallId = item.toolCallId {
                return !appliedIds.contains(toolCallId)
            }
            return counts[item.text, default: 0] < item.expectedTimelineCount
        }
        if filtered != current {
            pendingResearchSteersByChat[chatId] = filtered.isEmpty ? nil : filtered
            sessionGeneration += 1
        }
    }

    // MARK: - Message actions

    func canForkMessage(at index: Int) -> Bool {
        guard session?.voice == nil else { return false }
        guard let session, canUseCurrentChatActions, !session.open.temporary, session.open.id != nil, !session.running else { return false }
        return session.state.messages.indices.contains(index)
    }

    /// Forks the open chat from a message and opens the fork. The fork
    /// overlay covers the chat for at least its minimum time, then the fork
    /// while it opens.
    func forkChat(throughMessageIndex index: Int) async {
        guard let session, canForkMessage(at: index), let id = session.open.id else { return }
        let startedAt = Date()
        forkingChatId = id
        defer { forkingChatId = nil }
        do {
            _ = try await session.fork(at: index) { [weak self] forkId in
                let remaining = Constants.ChatFork.overlayMinVisibleSeconds - Date().timeIntervalSince(startedAt)
                if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
                self?.forkingChatId = forkId
            }
        } catch {
            session.report(error)
        }
    }

    func canDeleteMessage(id: String) -> Bool {
        guard session?.voice == nil else { return false }
        guard let session, canUseCurrentChatActions, session.open.id != nil,
              !isCurrentChatSafeguardFlagged, !session.running, session.acceptsTurn,
              messageEditSession == nil, session.state.messages.count > 1 || session.state.hasOlder else { return false }
        let messageId = messageId(ofRow: id)
        return session.state.messages.contains { $0.id == messageId }
    }

    /// Whether the row's reply can be reported: a reply the chat stores that
    /// is finished and shows something, signed in or not, and in a chat a
    /// safeguard flagged too. A reply the chat service failed to write is
    /// not the model's.
    func canReportReply(_ row: Message) -> Bool {
        guard session?.voice == nil else { return false }
        guard let session, row.role == .assistant, row.isError != true, row.hasVisibleAssistantContent else { return false }
        let messageId = messageId(ofRow: row.id)
        guard let index = session.state.messages.lastIndex(where: { $0.id == messageId }) else { return false }
        return !(session.running && index == session.state.messages.count - 1)
    }

    /// A report of the row's reply, sent as the account the session is for.
    /// It closes unsent once the session is another account's.
    func replyReportForm(for row: Message) -> ReplyReportForm? {
        guard let account, canReportReply(row) else { return nil }
        let signedIn = account.userId != nil
        let reportedUnder = ObjectIdentifier(account)
        let accountChanges = $session
            .map { $0.map { ObjectIdentifier($0.account) } }
            .filter { $0 != reportedUnder }
            .map { _ in () }
        return ReplyReportForm(
            reply: row,
            signedIn: signedIn,
            sender: ReplyReportSender(
                credentials: AccountReplyReportCredentials(credentials: account.credentials, signedIn: signedIn),
                transport: URLSessionReplyReportTransport()
            ),
            accountChanges: accountChanges
        )
    }

    func confirmReplyReportSent() {
        replyReportSentShown?.cancel()
        isReplyReportSentShown = true
        replyReportSentShown = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Constants.ReplyReports.sentShownSeconds)) } catch { return }
            self?.isReplyReportSentShown = false
        }
    }

    func dismissReplyReportSent() {
        replyReportSentShown?.cancel()
        replyReportSentShown = nil
        isReplyReportSentShown = false
    }

    func deleteMessage(id: String, in chatId: String) {
        guard let session, session.open.id == chatId else { return }
        let messageId = messageId(ofRow: id)
        Task {
            guard self.session === session, session.open.id == chatId, canDeleteMessage(id: messageId),
                  let index = session.state.messages.firstIndex(where: { $0.id == messageId }) else { return }
            do {
                try await session.deleteMessage(at: index)
            } catch {
                guard self.session === session, session.open.id == chatId else { return }
                session.report(error)
            }
        }
    }

    func editReply(at index: Int, content: String) {
        guard session?.voice == nil else { return }
        guard let session, canUseCurrentChatActions, !session.running else { return }
        Task { do { try await session.editReply(at: index, content: content) } catch { session.report(error) } }
    }

    func beginMessageEdit(at messageIndex: Int) {
        guard session?.voice == nil else { return }
        // The chat is not rewound under a message waiting to be sent at its
        // end.
        guard heldMessage == nil,
              let edit = MessageEditSessionTransition.begin(chatId: currentChat?.id, messages: messages, messageIndex: messageIndex, canUseActions: canUseCurrentChatActions, isLoading: isOpeningChat) else { return }
        clearPendingAttachments()
        removePendingQuote()
        messageEditSession = edit
    }

    func cancelMessageEdit() {
        messageEditSession = nil
    }

    @discardableResult
    func saveMessageEdit(newContent: String) -> Bool {
        guard let session, let edit = messageEditSession,
              let index = MessageEditSessionTransition.saveIndex(for: edit, chatId: currentChat?.id, messages: messages, newContent: newContent, canUseActions: canUseCurrentChatActions, isLoading: isOpeningChat) else { return false }
        messageEditSession = nil
        let messageId = session.state.messages[index].id
        let content = newContent.trimmingCharacters(in: .whitespacesAndNewlines)
        startTurn(scrollingToMessage: false)
        Task {
            if session.running { try? await session.cancel() }
            await session.send(TurnFields(kind: .edit, content: content, messageId: messageId, options: turnOptions))
        }
        return true
    }

    /// Asks the control plane again whether the hourly cap lifted.
    func checkRateLimit() async {
        guard let session else { return }
        do { try await session.account.refresh(credentials: true) } catch { session.account.report(error) }
    }

    /// Asks the chat service for new arguments for a widget call that
    /// could not be rendered.
    func retryGenUIToolCall(toolCallId: String) {
        guard let session, genUIRetryStates[toolCallId] != .generating else { return }
        genUIRetryStates[toolCallId] = .generating
        Task {
            let failure = await session.retryToolCall(toolCallId)
            guard let failure else {
                genUIRetryStates[toolCallId] = nil
                return
            }
            switch failure.code {
            case HarnessErrorCode.threadNotFound, HarnessErrorCode.toolUnavailable, HarnessErrorCode.revisionConflict:
                genUIRetryStates[toolCallId] = .staleOrigin
            default:
                genUIRetryStates[toolCallId] = .requestFailed
            }
        }
    }

    @Published private var genUIRetryStates: [String: GenUIRetryState] = [:]

    func genUIRetryState(toolCallId: String) -> GenUIRetryState? {
        genUIRetryStates[toolCallId]
    }

    // MARK: - Connector calls

    /// Whether the chat service offers connectors to the account: it is
    /// signed in, and its session has the feature.
    var connectorsOffered: Bool {
        account?.userId != nil && account?.session?.features.additionalProperties[Constants.Connectors.feature] == true
    }

    /// Whether the open chat's replies may call the account's connectors.
    var chatUsesConnectors: Bool { session?.offersConnectors == true }

    /// Whether the open chat's turns may use the account's Tinfoil Bunker.
    var chatUsesBunker: Bool { session?.offersBunker == true }

    /// The user's answers to the calls that wait for their approval, as they
    /// are sent, by call.
    @Published private var connectorApprovals: [String: ConnectorApprovalState] = [:]

    func connectorApprovalState(callId: String) -> ConnectorApprovalState? {
        connectorApprovals[callId]
    }

    /// Answers a call of the open chat's reply that waits for the user's
    /// approval. Allowing its tool always also lets the tool run without
    /// asking from then on.
    func answerConnectorApproval(_ call: ConnectorCallState, choice: ConnectorApprovalChoice) {
        guard let session, let approvalId = call.pendingApprovalId(), connectorApprovals[call.id]?.sending == nil else { return }
        connectorApprovals[call.id] = ConnectorApprovalState(sending: choice)
        Task {
            var refusal: Error?
            do {
                try await session.approve(approvalId, approved: choice != .decline)
            } catch {
                refusal = error
            }
            // An answer given to another account's chat changes nothing of
            // the one open since.
            guard self.session === session else { return }
            // A call answered already, as on another device, or no longer
            // waiting says how it went in the reply's stream.
            if let refusal, (refusal as? HarnessError)?.code != HarnessErrorCode.revisionConflict {
                connectorApprovals[call.id] = ConnectorApprovalState(error: ConnectorStore.describe(refusal))
                return
            }
            connectorApprovals[call.id] = ConnectorApprovalState(answered: true)
            guard choice == .always, call.canAlwaysAllow else { return }
            do {
                try await connectors.update(call.connectorId, tools: [call.tool: .allow])
            } catch {
                guard self.session === session else { return }
                reportActionFailure("\(call.toolName) Will Still Ask First", error)
            }
        }
    }

    // MARK: - Artifact cards

    /// The latest version of the artifact a card of the open chat drew, when
    /// another version followed it.
    func artifactVersion(messageId: String, toolCallId: String) -> ArtifactCardVersion {
        switch session?.artifactLookup {
        case .checking: return .checking
        case .failed: return .failed
        case .ready(let versions):
            let call = ArtifactCall(messageId: messageId, toolCallId: toolCallId)
            if let latest = versions[call]?.latest { return .later(latest) }
            return .drawn
        case .notRequired, nil: return .drawn
        }
    }

    /// An artifact's latest version, as its card draws it.
    func latestArtifact(_ artifactId: String) async throws -> ArtifactPreviewWidget.Loaded {
        guard let account else { throw CancellationError() }
        let opened = try await HarnessArtifacts.get(account, artifactId: artifactId)
        guard self.account === account, !account.disposed else { throw CancellationError() }
        return try ArtifactPreviewWidget.Loaded(opened)
    }

    // MARK: - Questions widgets

    /// What a questions widget of the open chat shows: the answers the chat
    /// saved, under those not saved yet, and what the user can do now. A
    /// widget takes no answers while its reply streams, the chat runs, or
    /// the chat cannot take a turn, and written ones only where the chat
    /// service takes them.
    func answersState(of toolCall: GenUIToolCall, isRenderingStream: Bool) -> GenUIAnswersState {
        guard let session else { return GenUIAnswersState(answers: toolCall.answers) }
        let canAnswer = !isRenderingStream && canGenerateInCurrentChat && session.acceptsAnswers
        return GenUIAnswersState(
            answers: session.answers(toolCallId: toolCall.id) ?? toolCall.answers,
            sent: session.sentAnswers(toolCallId: toolCall.id),
            canAnswer: canAnswer,
            canWrite: canAnswer && session.takesWrittenAnswers,
            saveStatus: session.answerSaveStatus(toolCallId: toolCall.id),
            canSend: canAnswer && canSendInCurrentContext && session.acceptsTurn
        )
    }

    /// The fields a questions widget of the open chat takes written answers
    /// in.
    func answerWriting(of toolCall: GenUIToolCall, isRenderingStream: Bool) -> GenUIWriting? {
        guard let session, let threadId = session.open.id else { return nil }
        return GenUIWriting(
            typed: session.typedAnswers,
            widget: TypedAnswers.Widget(threadId: threadId, toolCallId: toolCall.id),
            state: { [weak self] in self?.answersState(of: toolCall, isRenderingStream: isRenderingStream) ?? GenUIAnswersState(answers: toolCall.answers) },
            save: { [weak self] questionId in self?.writeTypedAnswer(toolCallId: toolCall.id, questionId: questionId) }
        )
    }

    /// Picks a question's options in a questions widget of the open chat, or
    /// leaves the question unanswered with nil.
    func answerQuestion(toolCallId: String, questionId: String, optionIds: [String]?) {
        guard let session, canGenerateInCurrentChat else { return }
        session.answer(toolCallId: toolCallId, questionId: questionId, optionIds: optionIds)
    }

    /// Saves what the user typed in answer to a question in a questions
    /// widget of the open chat.
    func writeTypedAnswer(toolCallId: String, questionId: String) {
        guard let session, canGenerateInCurrentChat else { return }
        session.writeTyped(toolCallId: toolCallId, questionId: questionId)
    }

    /// Saves again the open chat's answers that could not be saved.
    func retryAnswers() {
        guard let session, canGenerateInCurrentChat else { return }
        session.retryAnswers()
    }

    /// Sends the answers picked in the open chat's questions widgets that the
    /// model has not read, as a message of their own.
    func submitAnswers() {
        guard let session, canSendInCurrentContext, session.acceptsTurn, !session.running else { return }
        if needsUpgradeToSend {
            showRateLimitPaywall = true
            return
        }
        dismissKeyboard()
        scrollsToTurnOnStart = false
        guard let threadId = session.open.id else { return }
        let options = turnOptions
        Task { await session.submitAnswers(in: threadId, options: options) }
    }

    // MARK: - Verifier

    func showVerifier() {
        verifierView = VerifierView()
        showVerifierSheet = true
    }

    func dismissVerifier() {
        showVerifierSheet = false
        verifierView = nil
    }

    /// Opens the chat service again: the session and the account's settings,
    /// or the whole session when its client could not be made. The open
    /// chat stays.
    func retryClientSetup() {
        guard !verification.isVerifying, !isRetryingSession else { return }
        guard let session else {
            verification = VerificationInfo(isVerifying: true)
            Task {
                sessionUserId = nil
                await openSession()
            }
            return
        }
        isRetryingSession = true
        Task {
            defer { isRetryingSession = false }
            do {
                try await session.account.refresh(credentials: true)
            } catch {
                guard self.session === session else { return }
                if verification.error != nil { showSessionFailure(error) }
                session.account.report(error)
            }
        }
    }

    /// Tries the chat service again when it could not be verified or the
    /// account's settings could not load, and lists the chats again when
    /// they could not be listed.
    private func retryClientSetupIfFailed() {
        if session?.list.error != nil { session?.list.retry() }
        guard verification.error != nil || account?.profileFailed == true else { return }
        retryClientSetup()
    }

    /// Shows how the enclave the account's session reaches was last
    /// verified.
    private func showVerification(_ result: EnclaveVerificationResult, of account: HarnessAccount) {
        guard self.account === account else { return }
        latestVerification = result
        enclaveVerification = (try? result.get())?.verifiedFacts
        verification.follow(result, sessionOpen: account.session != nil)
    }

    /// Shows why the session could not open, unless a failed verification of
    /// the enclave already says what failed.
    private func showSessionFailure(_ error: Error) {
        if case .failure? = latestVerification { return }
        verification = VerificationInfo(error: error.localizedDescription)
    }
}

extension Notification.Name {
    /// Cloud sync was turned on or off in Settings.
    static let cloudSyncSettingChanged = Notification.Name("tinfoil.cloudSyncSettingChanged")
    /// A request failed with an error that asks to sign in again: an account
    /// left without a session has to sign in again.
    static let chatAuthenticationRequired = Notification.Name("tinfoil.chatAuthenticationRequired")
    /// An organization refused the user's seat in its workspace, which the
    /// app leaves. The notification's object is the organization's id.
    static let chatSeatRequired = Notification.Name("tinfoil.chatSeatRequired")
}

/// Hands the quota a mint reports to the account it is for.
@MainActor
private final class MintedQuotaRelay {
    weak var account: HarnessAccount?
}
