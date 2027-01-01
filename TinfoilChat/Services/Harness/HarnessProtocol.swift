import Foundation

// The harness's wire types, as harness-protocol/openapi.yaml describes them
// and Protocol/Schemas.swift generates them, under the names this client uses.
typealias HarnessEvent = Components.Schemas.HarnessEvent
typealias HarnessMessage = Components.Schemas.MessageView
typealias TimelineBlock = Components.Schemas.Block
typealias ThreadSummary = Components.Schemas.ThreadSummary
typealias RecentThreads = Components.Schemas.RecentThreads
typealias QueueItem = Components.Schemas.QueueItem
typealias HarnessRateLimit = Components.Schemas.RateLimit
typealias RateLimitKind = Components.Schemas.RateLimitKind.Value1Payload
/// How a content key came to be registered.
typealias KeyOrigin = Components.Schemas.KeyOrigin.Value1Payload
/// A passkey bundle as it is registered: the key wrapped under the
/// passkey's PRF output.
typealias KeyBundleInput = Components.Schemas.KeyBundleInput
typealias ErrorAction = Components.Schemas.ErrorAction.Value1Payload
typealias ToolActivity = Components.Schemas.ToolActivity
typealias CommittedReply = Components.Schemas.CommittedReply
typealias HarnessSession = Components.Schemas.Session
typealias VoiceSession = Components.Schemas.VoiceSession
typealias VoiceCatalog = Components.Schemas.VoiceCatalog
typealias VoicePreset = VoiceCatalog.VoicesPayloadPayload
typealias RemoteImageReply = Components.Schemas.RemoteImage
typealias ThreadWindow = Components.Schemas.ThreadWindow
/// What a message sent of one questions widget's answers.
typealias WidgetAnswers = Components.Schemas.WidgetAnswers
/// An artifact a reply in a stored chat drew, as a list holds it: where it
/// is and what its card shows, without its source.
typealias ListedArtifact = Components.Schemas.Artifact
/// A project as the list of projects holds it, with when it or one of its
/// chats was last active.
typealias ListedProject = Components.Schemas.ListedProject
/// The fonts a profile can name for the conversation.
typealias ChatFont = Components.Schemas.Profile.ChatFontPayload.Value1Payload
/// The accent colors a profile can name for actions, selections and
/// highlights.
typealias Accent = Components.Schemas.Profile.AccentPayload.Value1Payload
/// A run whose end its caller asks to be notified of, under a tag the
/// notification carries.
typealias NotifyInput = Components.Schemas.NotifyInput
/// A live steering instruction sent to an active deep research run.
typealias SteerInput = Components.Schemas.SteerInput

/// The harness's routes. Every one is a POST.
enum HarnessRoute: String, CaseIterable, Sendable {
    case session = "/v1/session"
    case changes = "/v1/changes"
    case profileGet = "/v1/profile/get"
    case profileUpdate = "/v1/profile/update"
    case profileUpgrade = "/v1/profile/upgrade"
    case profileMerge = "/v1/profile/merge"
    case keysCurrent = "/v1/keys/current"
    case keysRegister = "/v1/keys/register"
    case keysAddBundle = "/v1/keys/add-bundle"
    case keysRemoveBundle = "/v1/keys/remove-bundle"
    case keysMigrateAll = "/v1/keys/migrate-all"
    case turn = "/v1/threads/turn"
    case approve = "/v1/threads/approve"
    case steer = "/v1/threads/steer"
    case browserResult = "/v1/threads/browser/result"
    case follow = "/v1/threads/follow"
    case cancel = "/v1/threads/cancel"
    case notify = "/v1/threads/notify"
    case queueSend = "/v1/threads/queue/send"
    case queueRemove = "/v1/threads/queue/remove"
    case list = "/v1/threads/list"
    case recent = "/v1/threads/recent"
    case search = "/v1/threads/search"
    case get = "/v1/threads/get"
    case update = "/v1/threads/update"
    case delete = "/v1/threads/delete"
    case deleteAll = "/v1/threads/delete-all"
    case fork = "/v1/threads/fork"
    case messageDelete = "/v1/threads/messages/delete"
    case messageUpdate = "/v1/threads/messages/update"
    case messageAnswer = "/v1/threads/messages/answer"
    case share = "/v1/threads/share"
    case shareStatus = "/v1/threads/share/status"
    case shareRevoke = "/v1/threads/share/revoke"
    case shareOpen = "/v1/shares/open"
    case transcript = "/v1/threads/transcript"
    case threadImport = "/v1/threads/import"
    case upgrade = "/v1/threads/upgrade"
    case attachmentUpload = "/v1/attachments/upload"
    case attachmentGet = "/v1/attachments/get"
    case attachmentGetPublic = "/v1/attachments/get-public"
    case projectsList = "/v1/projects/list"
    case projectsGet = "/v1/projects/get"
    case projectsCreate = "/v1/projects/create"
    case projectsUpdate = "/v1/projects/update"
    case projectsDelete = "/v1/projects/delete"
    case projectsDeleteAll = "/v1/projects/delete-all"
    case projectDocumentUpload = "/v1/projects/documents/upload"
    case projectDocumentPromote = "/v1/projects/documents/promote"
    case projectDocumentGet = "/v1/projects/documents/get"
    case projectDocumentDownload = "/v1/projects/documents/download"
    case projectDocumentDelete = "/v1/projects/documents/delete"
    case artifactsList = "/v1/artifacts/list"
    case artifactGet = "/v1/artifacts/get"
    case artifactsThread = "/v1/artifacts/thread"
    case connectorsCatalog = "/v1/connectors/catalog"
    case connectorsList = "/v1/connectors/list"
    case connectorsAdd = "/v1/connectors/add"
    case connectorsUpdate = "/v1/connectors/update"
    case connectorsDelete = "/v1/connectors/delete"
    case connectorsAuthorize = "/v1/connectors/authorize"
    case connectorsComplete = "/v1/connectors/complete"
    case connectorsRefresh = "/v1/connectors/refresh"
    case favicon = "/v1/metadata/favicon"
    case remoteImage = "/v1/metadata/image"
    case linkMetadata = "/v1/metadata/link"
    case speech = "/v1/speech"
    case voiceSession = "/v1/voice/session"
    case voiceRuns = "/v1/voice/runs"
    case transcriptions = "/v1/transcriptions"
    case export = "/v1/export"
    case `import` = "/v1/import"
    case importStatus = "/v1/import/status"

    /// A run's stream: a turn starts one, and following one replays it.
    var startsStream: Bool { self == .turn || self == .follow }

    /// The routes about a chat's run, which go to the instance holding it.
    var aboutRun: Bool {
        switch self {
        case .approve, .steer, .browserResult, .follow, .cancel, .notify, .queueSend, .queueRemove: return true
        default: return false
        }
    }

    /// The routes that change nothing the harness keeps, so a request can go
    /// again when it is unknown whether the first one arrived. Following a
    /// run is left to the run's own reconnecting.
    var onlyReads: Bool {
        switch self {
        case .session, .voiceRuns, .changes, .profileGet, .keysCurrent, .list, .recent, .search, .get, .shareStatus, .shareOpen,
             .transcript, .attachmentGet, .attachmentGetPublic, .projectsList, .projectsGet, .projectDocumentGet,
             .projectDocumentDownload, .artifactsList, .artifactGet, .artifactsThread, .connectorsCatalog, .connectorsList, .favicon, .linkMetadata, .remoteImage,
             .importStatus:
            return true
        default:
            return false
        }
    }
}

/// The events of a run's stream. A frame of another type is one a later
/// harness added, which this client ignores.
enum HarnessEventType: String, CaseIterable, Sendable {
    case runStarted = "RUN_STARTED"
    case messagesSnapshot = "MESSAGES_SNAPSHOT"
    case stateSnapshot = "STATE_SNAPSHOT"
    case stateDelta = "STATE_DELTA"
    case textMessageChunk = "TEXT_MESSAGE_CHUNK"
    case reasoningMessageChunk = "REASONING_MESSAGE_CHUNK"
    case reasoningSummary = "REASONING_SUMMARY"
    case toolCallStart = "TOOL_CALL_START"
    case toolCallArgs = "TOOL_CALL_ARGS"
    case toolCallEnd = "TOOL_CALL_END"
    case toolCallResult = "TOOL_CALL_RESULT"
    case activitySnapshot = "ACTIVITY_SNAPSHOT"
    case activityDelta = "ACTIVITY_DELTA"
    case compactionStart = "COMPACTION_START"
    case compactionEnd = "COMPACTION_END"
    case runFinished = "RUN_FINISHED"
    case runError = "RUN_ERROR"
    /// Asks the device a turn gave browser access to act in its browser.
    /// This client gives no turn that access, and reads past the event.
    case browserToolRequest = "BROWSER_TOOL_REQUEST"
}

/// The headers a request says more in than who is asking.
enum HarnessHeader {
    /// Carries a signed-in account's chat access, which the harness checks
    /// before it reads a request's body.
    static let inferenceKey = "X-Tinfoil-Inference-Key"
    /// Names the harness instance holding a run, so a request about the run
    /// can be routed to it.
    static let instance = "X-Tinfoil-Harness-Instance"
    /// Names the last event of a run a client applied, which following the
    /// run resumes after.
    static let lastEventId = "Last-Event-ID"
    /// Names the organization whose workspace a signed-in caller acts in.
    /// Without it the caller acts in their personal workspace.
    static let workspace = "X-Tinfoil-Workspace"
    /// Names the app that opens a session and its version, as name/version,
    /// which the harness counts sessions by.
    static let app = "X-Tinfoil-App"
}

/// Every widget the harness declares is named with this prefix.
let harnessWidgetPrefix = "render_"

/// What a compaction marker at the end of a chat, after its last message,
/// sits before: COMPACTION_START names no message for it.
let chatEndMarkerKey = ""

/// The error codes this client acts on by name. Every other code is handled
/// by its action.
enum HarnessErrorCode {
    /// The harness had applied a turn sent again.
    static let alreadyApplied = "ALREADY_APPLIED"
    /// The run is not live on the instance that answered.
    static let runNotFound = "RUN_NOT_FOUND"
    static let runInFlight = "RUN_IN_FLIGHT"
    static let runTimeout = "RUN_TIMEOUT"
    static let maxTurns = "MAX_TURNS"
    static let voiceSessionEnded = "VOICE_SESSION_ENDED"
    static let quotaExhausted = "QUOTA_EXHAUSTED"
    static let rateLimited = "RATE_LIMITED"
    /// The caller started a deep research within the hour, which allows one.
    static let researchLimitReached = "RESEARCH_LIMIT_REACHED"
    static let keyRequired = "KEY_REQUIRED"
    static let keyMismatch = "KEY_MISMATCH"
    /// The key holds another bundle for the passkey, which is never replaced.
    static let bundleExists = "BUNDLE_EXISTS"
    /// A removal did not prove it holds the bundle's passkey.
    static let bundleProofFailed = "BUNDLE_PROOF_FAILED"
    /// The key no longer holds the bundle a verifier was attached to, as
    /// when another device removed it.
    static let bundleNotFound = "BUNDLE_NOT_FOUND"
    static let unauthenticated = "UNAUTHENTICATED"
    static let badRequest = "BAD_REQUEST"
    static let threadNotFound = "THREAD_NOT_FOUND"
    static let threadExists = "THREAD_EXISTS"
    /// The chat changed while a run that edits it in place ran.
    static let revisionConflict = "REVISION_CONFLICT"
    static let toolUnavailable = "TOOL_UNAVAILABLE"
    /// The safeguards flagged the chat, which takes no more turns.
    static let chatFlagged = "CHAT_FLAGGED"
    static let queueFull = "QUEUE_FULL"
    /// The turn does not fit the model's context window.
    static let contextTooLarge = "CONTEXT_TOO_LARGE"
    /// The chat's earlier messages could not be summarized to make room for
    /// the turn.
    static let compactionFailed = "COMPACTION_FAILED"
    /// A chat compacted on request holds nothing before its latest exchange
    /// to summarize.
    static let nothingToCompact = "NOTHING_TO_COMPACT"
    /// A text read aloud holds nothing to read once its code, images and
    /// bare links are left out.
    static let nothingToRead = "NOTHING_TO_READ"
    /// The chat is too large to store.
    static let threadTooLarge = "THREAD_TOO_LARGE"
    static let modelUnavailable = "MODEL_UNAVAILABLE"
    /// The chats could not be indexed for search.
    static let searchIndexFailed = "SEARCH_INDEX_FAILED"
    static let upstreamRefused = "UPSTREAM_REFUSED"
    /// The request needs the chat access the client mints, which it lacked
    /// or which expired.
    static let credentialRequired = "CREDENTIAL_REQUIRED"
    /// The account holds as many connectors as it may.
    static let connectorLimit = "CONNECTOR_LIMIT"
    static let connectorNotFound = "CONNECTOR_NOT_FOUND"
    /// A sign-in to a connector's server did not finish.
    static let connectorSignInFailed = "CONNECTOR_SIGN_IN_FAILED"
    /// A connector's authorization server no longer accepts what the harness
    /// signs in with.
    static let connectorSignedOut = "CONNECTOR_SIGNED_OUT"
    /// The address did not answer as an MCP server.
    static let connectorUnreachable = "CONNECTOR_UNREACHABLE"
    /// The server signs in only clients registered with it in advance.
    static let connectorUnsupported = "CONNECTOR_UNSUPPORTED"
    /// The caller's seat in the organization whose workspace the request
    /// named is no longer active: the client leaves the workspace.
    static let seatRequired = "SEAT_REQUIRED"
    static let subscriptionRequired = "SUBSCRIPTION_REQUIRED"
    static let attachmentTooLarge = "ATTACHMENT_TOO_LARGE"

    // The codes of errors this client meets on its own, which the harness
    // never sends.
    static let configuration = "CONFIGURATION"
    static let connection = "CONNECTION"
    /// The enclave could not be verified, so the request was not sent.
    static let attestation = "ATTESTATION"
    static let invalidStream = "INVALID_STREAM"
    /// A refusal or a run's error without the members the protocol requires
    /// of it.
    static let invalidResponse = "INVALID_RESPONSE"
    /// A stream that closed before its run ended. The run may go on.
    static let streamInterrupted = "STREAM_INTERRUPTED"
    /// A reply this device could not store.
    static let localSaveFailed = "LOCAL_SAVE_FAILED"
    /// A change that needs the account's settings before they have loaded.
    static let profileLoading = "PROFILE_LOADING"
    /// The harness refused a sign-in or chat access the account had just
    /// renewed.
    static let signInUnconfirmed = "SIGN_IN_UNCONFIRMED"
    /// The chat ends on a reply that did not finish or on a message no reply
    /// answers.
    static let unfinishedReply = "UNFINISHED_REPLY"
    /// The session the chat service opened serves another workspace than
    /// the one the client asked for.
    static let workspaceMismatch = "WORKSPACE_MISMATCH"
    /// The file was uploaded for a chat kept elsewhere and can no longer be
    /// uploaded again from this device.
    static let attachAgain = "ATTACH_AGAIN"
}

/// The quotas a QUOTA_EXHAUSTED error names as its kind that this client
/// acts on by name.
enum HarnessQuotaKind {
    static let hourly = "hourly"
    /// The API credits paying for replies past the hourly limit can pay no
    /// more.
    static let credits = "credits"
}

/// A list of values the protocol leaves open to values a later harness
/// sends: the value this client names, if it does, and the value as sent.
protocol OpenValue {
    associatedtype Named: RawRepresentable where Named.RawValue == String
    init(value1: Named?, value2: String?)
}

extension OpenValue {
    /// A value as it is decoded from the harness.
    init(raw: String) { self.init(value1: Named(rawValue: raw), value2: raw) }

    /// A value this client names, equal to the same value decoded.
    static func named(_ value: Named) -> Self { Self(raw: value.rawValue) }
}

extension Components.Schemas.Role: OpenValue {}
extension Components.Schemas.Block._TypePayload: OpenValue {}
extension Components.Schemas.TitleState: OpenValue {}
extension Components.Schemas.AttachmentKind: OpenValue {}
extension Components.Schemas.RateLimitKind: OpenValue {}
extension Components.Schemas.Artifact.SourceTypePayload: OpenValue {}

extension HarnessMessage {
    /// Whether a chat shows the message as a message of its own.
    var isShown: Bool { role.value1 != nil && role.value1 != .compaction }
}

extension Array where Element == HarnessMessage {
    /// The messages a chat shows: a message whose role this client does not
    /// know is left out, as the protocol says, and a compaction marker shows
    /// above the message after it rather than as a message of its own.
    var shown: [HarnessMessage] { filter(\.isShown) }

    /// The compaction markers among the messages, by the id of the message
    /// each one sits before. One after the last of them sits before
    /// `following`, the message they come before, when it is named, and
    /// otherwise at the end of the chat, under chatEndMarkerKey.
    func markers(before following: String? = nil) -> [String: HarnessMessage] {
        var markers: [String: HarnessMessage] = [:]
        var open: HarnessMessage?
        for message in self {
            switch message.role.value1 {
            case .compaction:
                open = message
            case nil:
                continue
            default:
                if let marker = open { markers[message.id] = marker }
                open = nil
            }
        }
        if let marker = open { markers[following ?? chatEndMarkerKey] = marker }
        return markers
    }
}

extension ErrorAction {
    /// The action an error asks for. One this client does not know, as a
    /// later harness may ask for, fails the request: the client shows the
    /// error and offers nothing more.
    static func of(_ action: String) -> ErrorAction {
        ErrorAction(rawValue: action) ?? .stop
    }
}
