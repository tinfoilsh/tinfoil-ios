import Foundation

/// How a failed turn's error card explains the chat service's error and what
/// it offers: by the error's code when this client knows it, otherwise by
/// the action the error asks for. The copy and the offered actions derive
/// from the same kind, so they never disagree. The service's own message is
/// for logs; the card shows it only as details.
struct StreamErrorPresentation: Equatable {
    enum Kind: Equatable {
        case connection, verification, auth, key, rateLimit, busy, queueFull, contextLength, compaction, tooLarge, model, document, server, storage, revise, refused, bunkerLimit, unfinished, freePlan
    }

    let kind: Kind
    let title: String
    let suggestion: String
    /// When the error asks the client to wait before sending again, the
    /// seconds to wait from when it happened.
    let retryAfter: Int?
    /// Dedicated Bunker destination shown on Bunker time/step limit cards.
    let dedicatedUrl: URL?

    /// A limit of the free plan, which Premium lifts: the day's free
    /// messages, or what a free chat may hold or use.
    var offersUpgrade: Bool { kind == .freePlan }

    /// Whether sending again may succeed. A refusal for an exhausted quota,
    /// the chat's size, a locked key, a document that failed to convert or
    /// the request itself fails the same way until that changes.
    var offersRetry: Bool {
        ![.rateLimit, .tooLarge, .contextLength, .key, .storage, .document, .revise, .refused, .bunkerLimit, .freePlan].contains(kind)
    }

    /// Whether the card offers the service's own message as details. A free
    /// plan limit's card says all the user needs, and offers only the
    /// upgrade.
    let showsDetails: Bool

    /// Whether retrying sends the user's message again, as after a
    /// connection that failed before the service answered.
    var resends: Bool {
        [.connection, .verification, .busy, .queueFull].contains(kind)
    }

    var offersUnlock: Bool { kind == .key }

    /// compactTurn says the failed turn compacted the chat on request rather
    /// than sending a message. firstMessage says the message it sent was the
    /// chat's first, with no message before it.
    init(_ error: HarnessErrorBody, occurredAt: Date?, compactTurn: Bool = false, firstMessage: Bool = false, bunkerDedicatedUrl: URL? = nil) {
        let classified = compactTurn && error.code == HarnessErrorCode.compactionFailed
            ? Self.requestedCompaction
            : Self.classify(error, occurredAt: occurredAt, firstMessage: firstMessage)
        kind = classified.kind
        title = error.display?.title ?? classified.title
        suggestion = error.display?.suggestion ?? classified.suggestion
        showsDetails = error.display == nil && classified.showsDetails
        retryAfter = error.retryAfter
        if classified.kind == .bunkerLimit,
           let url = bunkerDedicatedUrl,
           url.scheme?.lowercased() == "https",
           url.host != nil {
            dedicatedUrl = url
        } else {
            dedicatedUrl = nil
        }
    }

    private init(_ kind: Kind, _ title: String, _ suggestion: String) {
        self.kind = kind
        self.title = title
        self.suggestion = suggestion
        showsDetails = kind != .freePlan
        retryAfter = nil
        dedicatedUrl = nil
    }

    private static let freeDailyQuota = "free_daily"
    private static let freeChat = "free_chat"
    private static let bunker = "bunker"
    private static let hourlyQuota = "hourly"
    private static let documentCodePrefix = "document_"
    private static let notLost = "Your message was not lost."

    private static let revise = StreamErrorPresentation(
        .revise, "This message cannot be sent as it is",
        "Change it, for example by removing an attachment or shortening it, then send it again. \(notLost)"
    )
    private static let refused = StreamErrorPresentation(
        .refused, "This request could not be completed", "Sending it again would not help. The details say why."
    )
    private static let auth = StreamErrorPresentation(
        .auth, "Unable to confirm your sign-in", "Sign in again, then resend your message. \(notLost)"
    )
    private static let key = StreamErrorPresentation(
        .key, "Your encryption key is locked", "Unlock it to keep chatting with cloud sync. \(notLost)"
    )
    private static let keyOutOfDate = StreamErrorPresentation(
        .key, "Your encryption key is out of date", "Recover your current key to keep chatting with cloud sync. \(notLost)"
    )
    private static let connection = StreamErrorPresentation(
        .connection, "Connection problem", "Check your internet connection, then resend your message. \(notLost)"
    )
    /// The account is signed in, and its request reached the service too
    /// late to be accepted. It is sent again, as after a lost connection.
    private static let signInUnconfirmed = StreamErrorPresentation(
        .connection, "Your sign-in could not be confirmed in time", connection.suggestion
    )
    private static let verification = StreamErrorPresentation(
        .verification, "Unable to verify the chat service", "Nothing was sent. Resend your message in a moment. \(notLost)"
    )
    private static let rateLimit = StreamErrorPresentation(
        .rateLimit, "Usage limit reached", "Please wait for the limit to reset before trying again."
    )
    private static let busy = StreamErrorPresentation(
        .busy, "Too many requests right now", "Wait a moment, then resend your message. \(notLost)"
    )
    private static let queueFull = StreamErrorPresentation(
        .queueFull, "Too many messages are waiting in this chat", "Wait for a queued message to be sent, then resend yours. \(notLost)"
    )
    private static let tooLarge = StreamErrorPresentation(
        .tooLarge, "This chat is too large to save",
        "Start a new chat, or fork this one from an earlier message to continue with less history."
    )
    private static let model = StreamErrorPresentation(
        .model, "This model is unavailable right now", "Switch to another model, or try again in a moment."
    )
    private static let contextLength = StreamErrorPresentation(
        .contextLength, "This conversation is too long for the model",
        "Remove an attachment, shorten your message, or switch to a model with a larger context window."
    )
    private static let compaction = StreamErrorPresentation(
        .compaction, "Couldn't summarize earlier messages",
        "Earlier messages are summarized to make room for new ones. Try again. \(notLost)"
    )
    private static let requestedCompaction = StreamErrorPresentation(
        .compaction, "Couldn't compact this chat", "Try again. The chat is unchanged."
    )
    private static let nothingToCompact = StreamErrorPresentation(
        .refused, "There's nothing to compact yet",
        "Compacting summarizes the messages before your latest exchange, and this chat has none to summarize."
    )
    private static let storage = StreamErrorPresentation(
        .storage, "This chat could not be saved on this device",
        "The reply arrived, but this device could not store it, so it may be missing when the chat is opened again."
    )
    private static let unfinished = StreamErrorPresentation(
        .unfinished, "This reply didn't finish", "Try again to get a complete reply."
    )
    private static let server = StreamErrorPresentation(
        .server, "The service is having trouble right now",
        "Our servers may be briefly overloaded. Please try again, or switch to a different model."
    )

    private static func classify(_ error: HarnessErrorBody, occurredAt: Date?, firstMessage: Bool) -> StreamErrorPresentation {
        if error.kind == freeChat {
            return freeChatRestriction(error, firstMessage: firstMessage)
        }
        if error.kind == bunker,
           error.code == HarnessErrorCode.runTimeout || error.code == HarnessErrorCode.maxTurns {
            let title = error.code == HarnessErrorCode.maxTurns
                ? Constants.Bunker.maxTurnsFallbackTitle
                : Constants.Bunker.runTimeoutFallbackTitle
            return StreamErrorPresentation(.bunkerLimit, title, Constants.Bunker.limitFallbackSuggestion)
        }
        // A document that failed to convert carries the document service's
        // fixed explanation, which describes nothing in the file.
        if error.upstreamCode?.hasPrefix(documentCodePrefix) == true {
            return error.code == HarnessErrorCode.rateLimited
                ? StreamErrorPresentation(.busy, "The document service is busy", busy.suggestion)
                : StreamErrorPresentation(.document, "A document could not be processed", error.message)
        }
        switch error.code {
        case HarnessErrorCode.unauthenticated: return auth
        case HarnessErrorCode.signInUnconfirmed: return signInUnconfirmed
        case HarnessErrorCode.keyRequired: return key
        case HarnessErrorCode.keyMismatch: return keyOutOfDate
        case HarnessErrorCode.quotaExhausted: return quota(error, occurredAt: occurredAt)
        case HarnessErrorCode.researchLimitReached: return researchLimit(error, occurredAt: occurredAt)
        case HarnessErrorCode.rateLimited: return busy
        case HarnessErrorCode.queueFull: return queueFull
        case HarnessErrorCode.contextTooLarge: return contextLength
        case HarnessErrorCode.compactionFailed: return compaction
        case HarnessErrorCode.nothingToCompact: return nothingToCompact
        case HarnessErrorCode.threadTooLarge: return tooLarge
        case HarnessErrorCode.modelUnavailable: return model
        case HarnessErrorCode.localSaveFailed: return storage
        case HarnessErrorCode.unfinishedReply: return unfinished
        case HarnessErrorCode.streamInterrupted, HarnessErrorCode.connection: return connection
        case HarnessErrorCode.attestation: return verification
        default: return byAction(error, occurredAt: occurredAt)
        }
    }

    /// A first message too long for the free plan is too long in any chat,
    /// so it is not one a new chat would take.
    private static func freeChatRestriction(_ error: HarnessErrorBody, firstMessage: Bool) -> StreamErrorPresentation {
        let suggestion: String
        switch error.code {
        case HarnessErrorCode.contextTooLarge where firstMessage:
            suggestion = "This message is too long for the free plan. Send a shorter message or a smaller file."
        case HarnessErrorCode.contextTooLarge:
            suggestion = "This chat is too long for the free plan. Start a new chat to keep going for free."
        case HarnessErrorCode.modelUnavailable:
            suggestion = "This model needs Premium. Choose another model to keep going for free."
        case HarnessErrorCode.attachmentTooLarge:
            suggestion = "This file is too large for the free plan. Remove it or choose a smaller file to keep going for free."
        default:
            suggestion = "This feature needs Premium. Start a new chat to keep going for free."
        }
        return StreamErrorPresentation(.freePlan, "Free plan limit", suggestion)
    }

    /// A code this client has no copy for is explained by what its error
    /// asks the client to do.
    private static func byAction(_ error: HarnessErrorBody, occurredAt: Date?) -> StreamErrorPresentation {
        switch error.action {
        case .reauthenticate: return auth
        case .unlock: return key
        case .wait: return quota(error, occurredAt: occurredAt)
        case .revise: return revise
        case .stop: return refused
        default: return server
        }
    }

    private static func quota(_ error: HarnessErrorBody, occurredAt: Date?) -> StreamErrorPresentation {
        let resets = resetTime(error, occurredAt: occurredAt)
        switch error.kind {
        case hourlyQuota:
            let window = Constants.RateLimit.usageWindow(error.rateLimit?.windowHours)
            return StreamErrorPresentation(
                .rateLimit, window.map { "\($0) usage limit reached" } ?? rateLimit.title,
                resets.map { "Your limit resets at \($0). \(notLost)" } ?? rateLimit.suggestion
            )
        case freeDailyQuota:
            return StreamErrorPresentation(
                .freePlan, "Daily free limit reached",
                "You've used today's free messages. Upgrade to Premium to keep chatting, or come back \(resets.map { "after \($0)" } ?? "later")."
            )
        case HarnessQuotaKind.credits:
            return StreamErrorPresentation(.rateLimit, "API credits ran out", "Wait for your usage limit to reset.")
        default:
            return StreamErrorPresentation(
                .rateLimit, rateLimit.title,
                resets.map { "The limit resets at \($0). \(notLost)" } ?? rateLimit.suggestion
            )
        }
    }

    /// Deep research has a limit of its own, apart from the chat quota, so
    /// other messages still send.
    private static func researchLimit(_ error: HarnessErrorBody, occurredAt: Date?) -> StreamErrorPresentation {
        let resets = resetTime(error, occurredAt: occurredAt)
        return StreamErrorPresentation(
            .rateLimit, "Deep research limit reached",
            "You can start one Deep Research request an hour\(resets.map { ", and the next at \($0)" } ?? ""). You can still send regular messages."
        )
    }

    /// When the error says its limit resets, as a local time of day.
    private static func resetTime(_ error: HarnessErrorBody, occurredAt: Date?) -> String? {
        let at = error.resetsAt.flatMap(ChatAccessCache.date(of:))
            ?? error.retryAfter.map { (occurredAt ?? Date()).addingTimeInterval(TimeInterval($0)) }
        return at?.formatted(date: .omitted, time: .shortened)
    }
}
