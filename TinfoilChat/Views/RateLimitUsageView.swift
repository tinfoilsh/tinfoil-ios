import SwiftUI

struct RateLimitUsageView: View {
    let limit: RateLimitInfo
    let refreshUsage: () async -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        if let usagePlan = limit.usagePlan, let reset = limit.usageWindows.compactMap(\.refreshAt).min() {
            let now = Date.now
            TimelineView(.explicit(reset > now ? [now, reset] : [reset])) { context in
                VStack(alignment: .leading) {
                    Text(limit.usageTitle)
                        .font(.subheadline.weight(.semibold))
                    ForEach(limit.usageWindows) { window in
                        let usage = "\(window.usedPercentLabel) used"
                        usageBar(window.label(for: usagePlan), fraction: window.usedPercent / Constants.RateLimit.fullPercent,
                                 exhausted: window.usedPercent >= Constants.RateLimit.fullPercent,
                                 value: usage, accessibilityValue: usage)
                        if window.refreshAt != nil {
                            let date = window.scheduledReset?.formatted(date: .abbreviated, time: .standard)
                            Text(date.map { "Resets \($0)" } ?? "Refills gradually")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .task(id: context.date >= reset ? reset : nil) {
                    if context.date >= reset { await refreshUsage() }
                }
            }
        } else if let reset = limit.resetsAt {
            TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: Constants.RateLimit.countdownMinute)) { context in
                if reset > context.date {
                    let remaining = Duration.seconds(reset.timeIntervalSince(context.date))
                    usageSummary(countdown: remaining.formatted(.units(
                        allowed: [.hours, .minutes], width: .narrow, fractionalPart: .hide(rounded: .up)
                    )))
                } else {
                    Text("Current usage unavailable")
                        .foregroundStyle(.secondary)
                        .task(id: reset) { await refreshUsage() }
                }
            }
        } else {
            usageSummary(countdown: nil)
        }
    }

    private func usageSummary(countdown: String?) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(limit.usageTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let countdown {
                    Text(limit.kind == .hourly ? "Next refill in \(countdown)" : "Resets in \(countdown)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if let used = limit.requestsUsed {
                let usage = "\(used) / \(limit.maxRequests)"
                usageBar("Messages", fraction: Double(used) / Double(limit.maxRequests), exhausted: limit.exhausted,
                         value: usage, accessibilityValue: "\(used) of \(limit.maxRequests) used")
            }
            if let input = limit.inputTokens {
                usageBar("Input tokens", budget: input)
            }
            if let output = limit.outputTokens {
                usageBar("Output tokens", budget: output)
            }
        }
    }

    private func usageBar(_ label: String, budget: Components.Schemas.TokenBudget) -> some View {
        let used = max(0, budget.used)
        let maximum = max(0, budget.max)
        let fraction = maximum > 0 ? min(1, Double(used) / Double(maximum)) : 0
        let format = IntegerFormatStyle<Int>.number.notation(.compactName)
            .precision(.fractionLength(0...1)).rounded(rule: .toNearestOrAwayFromZero)
        return usageBar(label, fraction: fraction, exhausted: budget.remaining <= 0,
                        value: "\(used.formatted(format)) / \(maximum.formatted(format))",
                        accessibilityValue: "\(used) of \(maximum) used")
    }

    private func usageBar(_ label: String, fraction: Double, exhausted: Bool, value: String, accessibilityValue: String) -> some View {
        let fill: Color = if exhausted {
            .red
        } else if fraction >= Constants.RateLimit.usageWarningFraction {
            accent.highlight
        } else {
            .secondary
        }
        return VStack(alignment: .leading) {
            HStack {
                Text(label)
                Spacer()
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(exhausted ? Color.red : .secondary)
            }
            .font(.caption)
            ProgressView(value: fraction)
                .tint(fill)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValue)
    }
}
