//
//  PromptInjectionStatus.swift
//  TinfoilChat
//

import SwiftUI
import TinfoilIcons

/// Summarized prompt-injection screening outcome rendered in step rows and box footers.
enum PromptInjectionNoticeStatus: Equatable {
    case passed
    case blocked
    case unavailable
}

/// Evaluates the screening outcome for a single web search.
func searchInjectionStatus(for instance: WebSearchInstance) -> PromptInjectionNoticeStatus? {
    let pi = instance.promptInjection
    let sources = instance.sources ?? []
    switch instance.status {
    case .searching:
        return nil
    case .blocked:
        return pi?.status == .blocked ? .blocked : nil
    case .failed:
        return pi?.status == .unavailable ? .unavailable : nil
    case .completed:
        if pi?.status == .blocked || (pi?.blocked ?? 0) > 0 || sources.contains(where: { $0.injectionCheck == .blocked }) {
            return .blocked
        }
        if pi?.status == .unavailable || sources.contains(where: { $0.injectionCheck == .unavailable }) {
            return .unavailable
        }
        if pi?.status == .disabled || sources.contains(where: { $0.injectionCheck == .disabled }) {
            return nil
        }
        if pi?.status == .passed && (pi?.passed ?? 0) > 0 {
            return .passed
        }
        if pi == nil && !sources.isEmpty && sources.allSatisfy({ $0.injectionCheck == .passed }) {
            return .passed
        }
        return nil
    }
}

/// Evaluates the screening outcome for a single fetched URL.
func fetchInjectionStatus(for fetch: URLFetchState) -> PromptInjectionNoticeStatus? {
    switch fetch.status {
    case .fetching:
        return nil
    case .blocked:
        return .blocked
    case .failed:
        return fetch.injectionCheck == .unavailable ? .unavailable : nil
    case .completed:
        if fetch.injectionCheck == .blocked { return .blocked }
        return fetch.injectionCheck == .passed ? .passed : nil
    }
}

/// Whether every settled search in a search group passed prompt-injection screening.
func areAllSearchesPassed(_ group: [WebSearchInstance]) -> Bool {
    var hasPassed = false
    for instance in group {
        if instance.status == .searching { return false }
        let pi = instance.promptInjection
        let sources = instance.sources ?? []
        if pi?.status == .disabled || sources.contains(where: { $0.injectionCheck == .disabled }) {
            return false
        }
        switch searchInjectionStatus(for: instance) {
        case .blocked, .unavailable:
            return false
        case .passed:
            hasPassed = true
        case nil:
            if instance.status == .completed && !sources.isEmpty {
                return false
            }
        }
    }
    return hasPassed
}

/// Whether every settled link read in a fetch group passed prompt-injection screening.
func areAllFetchesPassed(_ group: [URLFetchState]) -> Bool {
    var hasPassed = false
    for fetch in group {
        if fetch.status == .fetching { return false }
        if fetch.injectionCheck == .disabled || fetch.injectionCheck == .unavailable {
            return false
        }
        switch fetchInjectionStatus(for: fetch) {
        case .blocked, .unavailable:
            return false
        case .passed:
            hasPassed = true
        case nil:
            if fetch.status == .completed {
                return false
            }
        }
    }
    return hasPassed
}

/// Summarizes prompt-injection screening across a work run so one footer row covers
/// every search and link read inside it.
func summarizeWorkStepsInjection(_ steps: [WorkStep], isActive: Bool) -> PromptInjectionNoticeStatus? {
    var hasRunning = false
    var hasPassed = false
    var hasBlocked = false
    var hasUnavailable = false
    var hasDisabled = false
    var hasUnscreened = false

    for step in steps {
        switch step {
        case .thinking, .bunkerStep, .researchSubtopics, .researchSteer, .note:
            continue
        case .connectorCall:
            hasUnscreened = true
        case .webSearches(let group):
            for instance in group {
                if instance.status == .searching {
                    hasRunning = true
                    continue
                }
                let pi = instance.promptInjection
                let sources = instance.sources ?? []
                switch searchInjectionStatus(for: instance) {
                case .blocked:
                    hasBlocked = true
                case .unavailable:
                    hasUnavailable = true
                case .passed:
                    hasPassed = true
                case nil:
                    if pi?.status == .disabled || sources.contains(where: { $0.injectionCheck == .disabled }) {
                        hasDisabled = true
                    } else if instance.status == .completed && !sources.isEmpty {
                        hasUnscreened = true
                    }
                }
            }
        case .urlFetches(let group):
            for fetch in group {
                if fetch.status == .fetching {
                    hasRunning = true
                    continue
                }
                switch fetchInjectionStatus(for: fetch) {
                case .blocked:
                    hasBlocked = true
                case .unavailable:
                    hasUnavailable = true
                case .passed:
                    hasPassed = true
                case nil:
                    if fetch.injectionCheck == .disabled {
                        hasDisabled = true
                    } else if fetch.status == .completed {
                        hasUnscreened = true
                    }
                }
            }
        }
    }

    if hasBlocked { return .blocked }
    if hasUnavailable { return .unavailable }
    if !isActive && !hasRunning && hasPassed && !hasDisabled && !hasUnscreened {
        return .passed
    }
    return nil
}

extension WorkStep {
    /// Whether every search or link read in this step passed screening.
    var allScreenedContentPassed: Bool {
        switch self {
        case .thinking, .connectorCall, .bunkerStep, .researchSubtopics, .researchSteer, .note:
            return false
        case .webSearches(let group):
            return areAllSearchesPassed(group)
        case .urlFetches(let group):
            return areAllFetchesPassed(group)
        }
    }
}

/// Single-line or wrapped screening notice with its icon aligned to the first line.
struct PromptInjectionNoticeView: View {
    let status: PromptInjectionNoticeStatus
    let isDarkMode: Bool
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(alignment: .top, spacing: Constants.UI.WorkSteps.screeningNoticeSpacing) {
            Image(tinfoil: icon)
                .font(.caption.weight(.medium))
                .foregroundColor(iconColor)
                .frame(height: Constants.UI.WorkSteps.screeningIconLineHeight)
                .accessibilityHidden(true)
            Text(label)
                .font(.caption)
                .foregroundColor(textColor)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var icon: TinfoilIcon {
        switch status {
        case .passed: return .checkmark
        case .blocked: return .xmarkCircle
        case .unavailable: return .warning
        }
    }

    private var label: String {
        switch status {
        case .passed: return "No prompt injection detected"
        case .blocked: return "Prompt injection detected"
        case .unavailable: return "Check unavailable · Results discarded"
        }
    }

    private var iconColor: Color {
        switch status {
        case .passed: return accent.highlight
        case .blocked, .unavailable: return .red.opacity(0.7)
        }
    }

    private var textColor: Color {
        switch status {
        case .passed: return isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5)
        case .blocked, .unavailable: return .red.opacity(0.7)
        }
    }
}

/// Hairline-separated footer row placed at the bottom of an expanded work or step box.
struct PromptInjectionFooter: View {
    let status: PromptInjectionNoticeStatus
    let isDarkMode: Bool
    let horizontalPadding: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(workStepsBorderColor(isDarkMode: isDarkMode))
                .frame(height: Constants.UI.WorkSteps.boxBorderWidth)
            PromptInjectionNoticeView(status: status, isDarkMode: isDarkMode)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, Constants.UI.WorkSteps.screeningFooterVerticalPadding)
        }
    }
}
