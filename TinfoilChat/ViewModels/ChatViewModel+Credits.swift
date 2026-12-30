import Foundation

extension ChatViewModel {
    // MARK: - API credits past the hourly limit

    /// API credits can pay for chat past the hourly limit, which the user
    /// has not allowed yet.
    var offersCredits: Bool {
        guard let credits else { return false }
        return credits.mode == .offered && credits.until > Date()
    }

    /// While chat is paid with API credits, what the composer says in place
    /// of the hourly limit.
    var creditsInUseNotice: String? {
        guard let credits, credits.mode == .using, credits.until > Date() else { return nil }
        return "Using API credits until \(Self.resetTime(credits.until))"
    }

    /// What the hourly limit's notice adds when API credits cannot pay past
    /// it. The app offers no way to buy them, so only a spend limit says
    /// anything.
    var creditsUnavailableNotice: String? {
        guard credits?.mode == .unavailable(.spendLimit) else { return nil }
        return Constants.RateLimit.Credits.spendLimitNotice
    }

    /// What confirming API credits charges, to whom, and until when: the
    /// workspace's owner pays, never a member of an organization.
    var creditsConsentMessage: String {
        guard let credits else { return "" }
        let copy = Constants.RateLimit.Credits.self
        let payer: String
        if let workspace {
            payer = workspace.name.isEmpty ? copy.unnamedOrganizationPayer : "\(workspace.name)'s"
        } else {
            payer = copy.personalPayer
        }
        var message = "Until \(Self.resetTime(credits.until)), replies will be charged to \(payer) API credits at API rates, including web search."
        message += " Continuing turns on API credits for this workspace. We’ll ask again at the next limit."
        if let balance = credits.balanceDollars {
            message += "\n\nBalance: \(balance.formatted(.currency(code: copy.balanceCurrencyCode)))"
        }
        return message
    }

    /// The user confirmed paying with API credits until the hourly limit
    /// resets. A reply that failed at the limit is tried again.
    func useCredits(until: Date) async {
        guard let session, let authManager, let userId = currentUserId, session.account === usageAccount,
              !acceptingCredits, offersCredits, credits?.until == until else { return }
        acceptingCredits = true
        creditsFailure = nil
        defer { if self.session === session { acceptingCredits = false } }
        let chatId = session.open.id
        do {
            try await authManager.enableCredits(userId: userId, workspace: session.account.workspace)
            guard self.session === session, session.account === usageAccount,
                  offersCredits, credits?.until == until else { return }
            try await session.account.useCredits(until: until)
        } catch {
            guard self.session === session, credits?.until == until else { return }
            // A refusal at the limit shows in the composer, as what the
            // control plane said of API credits.
            if let message = actionFailureMessage(error), (error as? HarnessError)?.code != HarnessErrorCode.quotaExhausted {
                creditsFailure = "\(Constants.RateLimit.Credits.failureTitle) \(message)"
            }
            return
        }
        guard self.session === session, session.open.id == chatId, let failure = shownFailure?.error,
              failure.code == HarnessErrorCode.quotaExhausted, failure.kind == HarnessQuotaKind.hourly else { return }
        retryLastResponse()
    }

    private static func resetTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
