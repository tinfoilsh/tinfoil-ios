//
//  QuestionsWidget.swift
//  TinfoilChat
//

import SwiftUI
import TinfoilIcons

private enum QuestionsLayout {
    static let sectionSpacing: CGFloat = 16
    static let headerSpacing: CGFloat = 4
    static let promptSpacing: CGFloat = 8
    static let optionSpacing: CGFloat = 6
    static let indicatorSpacing: CGFloat = 10
    static let optionHorizontalPadding: CGFloat = 12
    static let optionVerticalPadding: CGFloat = 10
    static let optionBorderWidth: CGFloat = 1
    static let selectedFillOpacity = 0.12
    static let selectedBorderOpacity = 0.6
    static let footerSpacing: CGFloat = 10
    static let statusSpacing: CGFloat = 6
    static let submitHorizontalPadding: CGFloat = 14
    static let submitVerticalPadding: CGFloat = 8
    static let disabledSubmitOpacity = 0.4
    static let writtenLineLimit = 4
}

private enum QuestionsSymbol {
    static let singleSelected: TinfoilIcon = .circleDot
    static let single: TinfoilIcon = .circle
    static let multipleSelected: TinfoilIcon = .boxCheck
    static let multiple: TinfoilIcon = .square
    static let saveFailed: TinfoilIcon = .exclamationCircle
}

struct QuestionsWidget: GenUIWidget {
    typealias Args = QuestionSet

    let name = QuestionSet.widgetName

    @MainActor
    func renderInline(args: Args, context: GenUIRenderContext) -> AnyView? {
        guard let answering = context.answering, let writing = answering.writing else {
            return AnyView(QuestionsView(args: args, isDarkMode: context.isDarkMode, answering: context.answering, state: context.answering?.state ?? GenUIAnswersState()))
        }
        return AnyView(TypedAnswersObserver(typed: writing.typed) { texts in
            QuestionsView(args: args, isDarkMode: context.isDarkMode, answering: answering, state: writing.state(), typed: texts[writing.widget] ?? [:])
        })
    }
}

/// Draws a questions widget again as the user types in its fields, which
/// the chat around it does not show.
private struct TypedAnswersObserver<Content: View>: View {
    @ObservedObject var typed: TypedAnswers
    @ViewBuilder let content: ([TypedAnswers.Widget: [String: String]]) -> Content

    var body: some View {
        content(typed.texts)
    }
}

/// The questions and their options, picked in place. What is picked, and
/// whether it can change, come from the chat, so they outlast the view.
private struct QuestionsView: View {
    let args: QuestionSet
    let isDarkMode: Bool
    let answering: GenUIAnswering?
    let state: GenUIAnswersState
    /// What the user is typing in the widget's fields, by question id, which
    /// the chat holds until it takes it as their answers.
    var typed: [String: String] = [:]
    @Environment(\.accent) private var accent
    /// The question whose field the keyboard types in.
    @FocusState private var writingTo: String?

    /// The answers the widget shows: those the chat holds, with what the
    /// user is typing taken as written.
    private var answers: QuestionAnswers {
        args.answers(state.answers, typing: typed)
    }

    private var answeredCount: Int {
        args.questions.filter { answers.picked[$0.id] != nil || answers.written[$0.id] != nil }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: QuestionsLayout.sectionSpacing) {
            VStack(alignment: .leading, spacing: QuestionsLayout.headerSpacing) {
                if let title = args.title, !title.isEmpty {
                    GenUITitle(text: title, isDarkMode: isDarkMode)
                        .accessibilityAddTraits(.isHeader)
                }
                Text("\(answeredCount) of \(args.questions.count) answered")
                    .font(.caption)
                    .foregroundColor(GenUIStyle.mutedText(isDarkMode))
            }

            ForEach(args.questions, id: \.id) { question in
                questionView(question)
            }

            if let answering {
                footer(answering)
            }
        }
        .genUICard(isDarkMode: isDarkMode)
        .accessibilityElement(children: .contain)
        .onChange(of: typed) { before, typed in
            settle(typed, after: before)
        }
        // What the user typed is saved once the keyboard leaves its field.
        .onChange(of: writingTo) { left, _ in
            if let left { answering?.writing?.save(left) }
        }
    }

    private func questionView(_ question: QuestionSet.Question) -> some View {
        VStack(alignment: .leading, spacing: QuestionsLayout.promptSpacing) {
            VStack(alignment: .leading, spacing: QuestionsLayout.headerSpacing) {
                Text(question.prompt)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(question.selection == .single ? "Choose one" : "Choose any that apply")
                    .font(.caption)
                    .foregroundColor(GenUIStyle.mutedText(isDarkMode))
            }
            VStack(spacing: QuestionsLayout.optionSpacing) {
                ForEach(question.options, id: \.id) { option in
                    optionRow(option, of: question)
                }
                if question.freeText {
                    writtenAnswer(to: question)
                }
            }
        }
    }

    private func optionRow(_ option: QuestionSet.Option, of question: QuestionSet.Question) -> some View {
        let selected = answers.picked[question.id]?.contains(option.id) == true
        let shape = RoundedRectangle(cornerRadius: GenUIStyle.smallCornerRadius)
        return Button {
            pick(option, of: question)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: QuestionsLayout.indicatorSpacing) {
                Image(tinfoil: indicator(for: question.selection, selected: selected))
                    .font(.body)
                    .foregroundColor(selected ? accent.highlight : GenUIStyle.mutedText(isDarkMode))
                    .accessibilityHidden(true)
                Text(option.label)
                    .font(.subheadline)
                    .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, QuestionsLayout.optionHorizontalPadding)
            .padding(.vertical, QuestionsLayout.optionVerticalPadding)
            .background(
                shape.fill(selected ? accent.highlight.opacity(QuestionsLayout.selectedFillOpacity) : GenUIStyle.subtleBackground(isDarkMode))
            )
            .overlay(
                shape.stroke(
                    selected ? accent.highlight.opacity(QuestionsLayout.selectedBorderOpacity) : GenUIStyle.borderColor(isDarkMode),
                    lineWidth: QuestionsLayout.optionBorderWidth
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!state.canAnswer)
        .accessibilityLabel(option.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(hint(for: question.selection, selected: selected))
    }

    /// A single-choice question takes the option tapped, and is left
    /// unanswered when it is tapped again. A checklist ticks or unticks the
    /// option, and is left unanswered once nothing is ticked.
    private func pick(_ option: QuestionSet.Option, of question: QuestionSet.Question) {
        guard let answering, state.canAnswer else { return }
        let picked = answers.picked[question.id] ?? []
        switch question.selection {
        case .single:
            answering.answer(question.id, picked.contains(option.id) ? nil : [option.id])
        case .multiple:
            let toggled = picked.contains(option.id) ? picked.filter { $0 != option.id } : picked + [option.id]
            let ordered = question.options.map(\.id).filter { toggled.contains($0) }
            answering.answer(question.id, ordered.isEmpty ? nil : ordered)
        }
    }

    /// The answer the user writes to a question, under its options: a field
    /// while the chat takes one, and otherwise what the chat holds written.
    @ViewBuilder
    private func writtenAnswer(to question: QuestionSet.Question) -> some View {
        if state.canWrite, let writing = answering?.writing {
            TextField(
                question.selection == .single ? "Or write your own answer" : "Add your own",
                text: typing(in: writing, answering: question),
                axis: .vertical
            )
            .lineLimit(1...QuestionsLayout.writtenLineLimit)
            .submitLabel(.done)
            .focused($writingTo, equals: question.id)
            .onSubmit {
                writing.save(question.id)
                writingTo = nil
            }
            .tint(accent.highlight)
            .modifier(WrittenAnswerRow(isAnswer: answers.written[question.id] != nil, isDarkMode: isDarkMode) { writingTo = question.id })
            .accessibilityLabel(writtenAnswerLabel(for: question))
        } else if let written = state.answers.written[question.id] {
            Text(written)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(WrittenAnswerRow(isAnswer: true, isDarkMode: isDarkMode))
                .accessibilityLabel(writtenAnswerLabel(for: question))
                .accessibilityValue(written)
        }
    }

    /// What a question's field shows and takes: what the user is typing, or
    /// else what the chat holds written. Typing that changes nothing keeps
    /// nothing.
    private func typing(in writing: GenUIWriting, answering question: QuestionSet.Question) -> Binding<String> {
        let written = state.answers.written[question.id] ?? ""
        let shown = { writing.typed.texts[writing.widget]?[question.id] ?? written }
        return Binding(get: shown) { text in
            if text != shown() { writing.typed.type(text, in: writing.widget, questionId: question.id) }
        }
    }

    /// Sets right what the user just typed: the keyboard's return key ends
    /// an answer rather than breaking its line, and an answer goes no
    /// further than its length allows. A field takes a text other than the
    /// one typed in it only once it is drawn with the one typed, so the
    /// text is kept as typed first and set right here.
    private func settle(_ typed: [String: String], after before: [String: String]) {
        guard let writing = answering?.writing else { return }
        for (questionId, text) in typed where text != before[questionId] {
            let kept = QuestionSet.keeping(text, typedInto: before[questionId] ?? state.answers.written[questionId] ?? "")
            if kept.text != text { writing.typed.type(kept.text, in: writing.widget, questionId: questionId) }
            if kept.endsAnswer, writingTo == questionId { writingTo = nil }
        }
    }

    private func writtenAnswerLabel(for question: QuestionSet.Question) -> String {
        "Your own answer to \(question.prompt)"
    }

    private func indicator(for selection: QuestionSet.Selection, selected: Bool) -> TinfoilIcon {
        switch selection {
        case .single: return selected ? QuestionsSymbol.singleSelected : QuestionsSymbol.single
        case .multiple: return selected ? QuestionsSymbol.multipleSelected : QuestionsSymbol.multiple
        }
    }

    private func hint(for selection: QuestionSet.Selection, selected: Bool) -> String {
        switch selection {
        case .single: return selected ? "Clears this answer" : "Chooses this answer"
        case .multiple: return selected ? "Unticks this option" : "Ticks this option"
        }
    }

    private func footer(_ answering: GenUIAnswering) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: QuestionsLayout.footerSpacing) {
                saveStatus(answering)
                Spacer(minLength: 0)
                submitButton(answering)
            }
            VStack(alignment: .leading, spacing: QuestionsLayout.footerSpacing) {
                saveStatus(answering)
                submitButton(answering)
            }
        }
    }

    @ViewBuilder
    private func saveStatus(_ answering: GenUIAnswering) -> some View {
        switch state.saveStatus {
        case .saving:
            HStack(spacing: QuestionsLayout.statusSpacing) {
                ProgressView()
                    .controlSize(.mini)
                Text("Saving…")
            }
            .font(.caption)
            .foregroundColor(GenUIStyle.mutedText(isDarkMode))
            .accessibilityElement(children: .combine)
        case .failed:
            HStack(spacing: QuestionsLayout.statusSpacing) {
                Image(tinfoil: QuestionsSymbol.saveFailed)
                    .foregroundColor(.red)
                    .accessibilityHidden(true)
                Text("Couldn't save")
                    .foregroundColor(GenUIStyle.mutedText(isDarkMode))
                Button("Try again", action: answering.retry)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(GenUIStyle.primaryText(isDarkMode))
                    .buttonStyle(.plain)
                    .disabled(!state.canAnswer)
            }
            .font(.caption)
        case nil:
            EmptyView()
        }
    }

    private func submitButton(_ answering: GenUIAnswering) -> some View {
        Button(action: answering.submit) {
            Text("Submit answers")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(accent.primaryForeground)
                .padding(.horizontal, QuestionsLayout.submitHorizontalPadding)
                .padding(.vertical, QuestionsLayout.submitVerticalPadding)
                .background(Capsule().fill(accent.primary))
        }
        .buttonStyle(.plain)
        .disabled(!state.canSubmit(answers))
        .opacity(state.canSubmit(answers) ? 1 : QuestionsLayout.disabledSubmitOpacity)
    }
}

/// A written answer set in a row like an option's, and marked like a picked
/// option where it is the question's answer. A touch anywhere in the row of
/// a field is one for the field.
private struct WrittenAnswerRow: ViewModifier {
    let isAnswer: Bool
    let isDarkMode: Bool
    var focus: (() -> Void)? = nil
    @Environment(\.accent) private var accent

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: GenUIStyle.smallCornerRadius)
        content
            .font(.subheadline)
            .foregroundColor(GenUIStyle.primaryText(isDarkMode))
            .padding(.horizontal, QuestionsLayout.optionHorizontalPadding)
            .padding(.vertical, QuestionsLayout.optionVerticalPadding)
            .background {
                if let focus { FieldTouchTarget(focus: focus) }
            }
            .background(
                shape.fill(isAnswer ? accent.highlight.opacity(QuestionsLayout.selectedFillOpacity) : GenUIStyle.subtleBackground(isDarkMode))
            )
            .overlay(
                shape.stroke(
                    isAnswer ? accent.highlight.opacity(QuestionsLayout.selectedBorderOpacity) : GenUIStyle.borderColor(isDarkMode),
                    lineWidth: QuestionsLayout.optionBorderWidth
                )
            )
    }
}

/// The space around a field in its row, which takes a touch for the field.
/// It is a control: the transcript puts the keyboard away at a touch
/// anywhere but on a control or in a field.
private struct FieldTouchTarget: UIViewRepresentable {
    let focus: () -> Void

    final class Coordinator {
        var focus: () -> Void

        init(focus: @escaping () -> Void) {
            self.focus = focus
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(focus: focus)
    }

    func makeUIView(context: Context) -> UIControl {
        let control = UIControl()
        control.isAccessibilityElement = false
        control.addAction(UIAction { [coordinator = context.coordinator] _ in coordinator.focus() }, for: .touchUpInside)
        return control
    }

    func updateUIView(_ control: UIControl, context: Context) {
        context.coordinator.focus = focus
    }
}
