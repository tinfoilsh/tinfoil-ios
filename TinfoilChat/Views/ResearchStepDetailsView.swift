import SwiftUI
import TinfoilIcons

/// Expanded details for a parallel `research_subtopics` step inside a work box.
struct ResearchSubtopicsDetailsView: View {
    let step: ResearchSubtopicsState
    let isDarkMode: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Constants.Research.sectionSpacing) {
            if !step.tasks.isEmpty {
                VStack(alignment: .leading, spacing: Constants.Research.taskRowSpacing) {
                    ForEach(step.tasks) { task in
                        taskRow(task)
                    }
                }
            }
            if !step.progressNotes.isEmpty {
                progressNotesView
            }
            if let error = step.error, !error.isEmpty {
                HStack(alignment: .top, spacing: Constants.Research.taskRowSpacing) {
                    Image(tinfoil: .warning)
                        .font(.caption)
                        .foregroundColor(.red)
                        .accessibilityHidden(true)
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func taskRow(_ task: ResearchSubtopicTask) -> some View {
        HStack(alignment: .top, spacing: Constants.Research.taskRowSpacing) {
            taskStatusIndicator(task.status)
                .frame(width: Constants.Research.taskIconSize, height: Constants.Research.taskIconSize)
            VStack(alignment: .leading, spacing: Constants.Research.taskTextSpacing) {
                Text(task.title)
                    .font(.caption.weight(.medium))
                    .foregroundColor(primaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                if let question = task.question, question != task.title {
                    Text(question)
                        .font(.caption2)
                        .foregroundColor(mutedColor)
                        .lineLimit(2)
                }
                if let subtitle = taskSubtitle(task) {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(task.status == .failed ? .red : mutedColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Constants.Research.taskHorizontalPadding)
        .padding(.vertical, Constants.Research.taskVerticalPadding)
        .background(surfaceColor)
        .clipShape(RoundedRectangle(cornerRadius: Constants.Research.taskCornerRadius))
        .accessibilityElement(children: .combine)
        .accessibilityValue(task.status.accessibilityLabel)
    }

    @ViewBuilder
    private func taskStatusIndicator(_ status: ResearchSubtopicTask.Status) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
                .accessibilityHidden(true)
        case .completed:
            Image(tinfoil: .checkmark)
                .font(.caption2.weight(.semibold))
                .foregroundColor(mutedColor)
                .accessibilityHidden(true)
        case .failed:
            Image(tinfoil: .warning)
                .font(.caption2)
                .foregroundColor(.red)
                .accessibilityHidden(true)
        case .stopped:
            Image(tinfoil: .xmark)
                .font(.caption2)
                .foregroundColor(mutedColor)
                .accessibilityHidden(true)
        }
    }

    private func taskSubtitle(_ task: ResearchSubtopicTask) -> String? {
        if task.status == .failed, let error = task.error, !error.isEmpty {
            return error
        }
        var parts: [String] = []
        if task.searches > 0 {
            parts.append(task.searches == 1 ? "1 search" : "\(task.searches) searches")
        }
        if task.pagesRead > 0 {
            parts.append(task.pagesRead == 1 ? "1 link read" : "\(task.pagesRead) links read")
        }
        if task.commandsRun > 0 {
            parts.append(task.commandsRun == 1 ? "1 command" : "\(task.commandsRun) commands")
        }
        if parts.isEmpty, task.status == .stopped {
            return "Stopped"
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var progressNotesView: some View {
        VStack(alignment: .leading, spacing: Constants.Research.taskTextSpacing) {
            Text(Constants.Research.progressHeading.uppercased())
                .font(.caption2.weight(.medium))
                .foregroundColor(mutedColor)
            let notesContent = VStack(alignment: .leading, spacing: Constants.Research.progressLineSpacing) {
                ForEach(Array(step.progressNotes.enumerated()), id: \.offset) { _, note in
                    Text(verbatim: note)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(primaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ViewThatFits(in: .vertical) {
                notesContent
                ScrollView { notesContent }
            }
            .frame(maxHeight: Constants.Research.progressMaxHeight)
            .padding(Constants.Research.progressPadding)
            .background(surfaceColor)
            .clipShape(RoundedRectangle(cornerRadius: Constants.Research.taskCornerRadius))
        }
    }

    private var primaryColor: Color {
        isDarkMode ? .white.opacity(0.85) : .black.opacity(0.8)
    }

    private var mutedColor: Color {
        isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5)
    }

    private var surfaceColor: Color {
        isDarkMode ? .white.opacity(0.05) : .black.opacity(0.04)
    }
}

/// Expanded details for a live `research_steer` step inside a work box.
struct ResearchSteerDetailsView: View {
    let step: ResearchSteerState
    let isDarkMode: Bool

    var body: some View {
        if !step.content.isEmpty {
            Text(step.content)
                .font(.caption)
                .foregroundColor(isDarkMode ? .white.opacity(0.85) : .black.opacity(0.8))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Constants.Research.taskHorizontalPadding)
                .padding(.vertical, Constants.Research.taskVerticalPadding)
                .background(isDarkMode ? Color.white.opacity(0.05) : Color.black.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: Constants.Research.taskCornerRadius))
        }
    }
}
