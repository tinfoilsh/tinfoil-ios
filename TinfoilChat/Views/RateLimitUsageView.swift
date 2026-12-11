import SwiftUI

struct RateLimitUsageView: View {
    let limit: RateLimitInfo
    let refreshUsage: () async -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        if let reset = limit.resetsAt {
            TimelineView(.periodic(from: reset, by: Constants.RateLimit.countdownMinute)) { context in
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
                Text(limit.kind == .hourly ? "\(Constants.RateLimit.usageWindow) usage" : "Daily usage")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let countdown {
                    Text("Resets in \(countdown)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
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
        let exhausted = budget.remaining <= 0
        let fill: Color = if exhausted {
            .red
        } else if fraction >= Constants.RateLimit.usageWarningFraction {
            accent.highlight
        } else {
            .secondary
        }
        let format = IntegerFormatStyle<Int>.number.notation(.compactName)
            .precision(.fractionLength(0...1)).rounded(rule: .toNearestOrAwayFromZero)

        return VStack(alignment: .leading) {
            HStack {
                Text(label)
                Spacer()
                Text("\(used.formatted(format)) / \(maximum.formatted(format))")
                    .monospacedDigit()
                    .foregroundStyle(exhausted ? Color.red : .secondary)
            }
            .font(.caption)
            ProgressView(value: fraction)
                .tint(fill)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(used) of \(maximum) used")
    }
}
