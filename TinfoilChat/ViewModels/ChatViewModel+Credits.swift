import Foundation

extension ChatViewModel {
    // MARK: - API credits past the hourly limit

    /// API credits can pay for chat past the hourly limit, which the user
    /// has not allowed yet.
    var offersCredits: Bool {
        credits?.mode == .offered
    }

    /// While chat is paid with API credits, what the composer says in place
    /// of the hourly limit.
    var creditsInUseNotice: String? {
        guard let credits, credits.mode == .using else { return nil }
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
        if let balance = credits.balanceDollars {
            message += "\n\nBalance: \(balance.formatted(.currency(code: copy.balanceCurrencyCode)))"
        }
        return message
    }

    /// The user confirmed paying with API credits until the hourly limit
    /// resets. A reply that failed at the limit is tried again.
    func useCredits() async {
        guard let session else { return }
        let chatId = session.open.id
        do {
            try await session.account.useCredits()
        } catch {
            guard self.session === session else { return }
            // A refusal at the limit shows in the composer, as what the
            // control plane said of API credits.
            if (error as? HarnessError)?.code != HarnessErrorCode.quotaExhausted {
                reportActionFailure(Constants.RateLimit.Credits.failureTitle, error)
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
