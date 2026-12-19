import Combine
import Foundation

/// What the questions of a questions widget are answered with, by question
/// id: the options picked, and what the user wrote. A question in neither is
/// unanswered.
struct QuestionAnswers: Equatable, Sendable {
    var picked: [String: [String]] = [:]
    var written: [String: String] = [:]
}

extension QuestionAnswers {
    /// The answers a questions widget's call holds.
    init(_ block: TimelineBlock) {
        self.init(picked: block.answers?.additionalProperties ?? [:], written: block.written?.additionalProperties ?? [:])
    }
}

/// Changes to a questions widget's answers, by question id: the options a
/// question takes, or null to forget those picked, and what the user wrote,
/// or null to take it back.
struct AnswerChanges: Equatable, Sendable {
    var picked: [String: Nullable<[String]>] = [:]
    var written: [String: Nullable<String>] = [:]

    var isEmpty: Bool { picked.isEmpty && written.isEmpty }

    /// Adds later changes, which replace those of the questions they name.
    mutating func merge(_ later: AnswerChanges) {
        picked.merge(later.picked) { $1 }
        written.merge(later.written) { $1 }
    }
}

extension AnswerChanges {
    /// The change that picks a question's options, or forgets those picked
    /// with nil, where its widget shows the answers given. A single-choice
    /// question holds an option or a written answer, so picking one takes
    /// back what the user wrote.
    static func picking(_ optionIds: [String]?, of question: QuestionSet.Question, shown: QuestionAnswers) -> AnswerChanges {
        var changes = AnswerChanges(picked: [question.id: Nullable(optionIds)])
        if optionIds != nil, question.selection == .single, shown.written[question.id] != nil {
            changes.written[question.id] = .null
        }
        return changes
    }

    /// The change that takes what the user wrote as a question's answer, or
    /// takes it back with nil, where its widget shows the answers given.
    /// Writing an answer to a single-choice question forgets its option.
    static func writing(_ text: String?, of question: QuestionSet.Question, shown: QuestionAnswers) -> AnswerChanges {
        var changes = AnswerChanges(written: [question.id: Nullable(text)])
        if text != nil, question.selection == .single, shown.picked[question.id] != nil {
            changes.picked[question.id] = .null
        }
        return changes
    }
}

/// How saving the answers picked in a questions widget goes.
enum AnswerSaveStatus: Equatable, Sendable {
    case saving
    /// The answers wait to be saved until the user tries again.
    case failed
}

/// A questions widget's arguments: the multiple-choice questions the model
/// asks, which the user answers in place.
struct QuestionSet: Decodable, Equatable {
    /// The widget the model asks its questions with.
    static let widgetName = "render_questions"

    enum Selection: String, Decodable {
        /// Exactly one option is the answer, as in a quiz.
        case single
        /// Any number of options may be picked, as in a checklist.
        case multiple
    }

    struct Option: Decodable, Equatable {
        let id: String
        let label: String
    }

    struct Question: Decodable, Equatable {
        let id: String
        let prompt: String
        let selection: Selection
        let options: [Option]
        /// The user may write an answer of their own: in place of an option
        /// of a single-choice question, or beside those picked of any other.
        let freeText: Bool

        private enum CodingKeys: String, CodingKey {
            case id, prompt, selection, options, freeText
        }
    }

    let title: String?
    let questions: [Question]

    private enum CodingKeys: String, CodingKey {
        case title, questions
    }
}

extension QuestionSet.Question {
    /// A question that does not say whether it takes a written answer takes
    /// none.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            prompt: try container.decode(String.self, forKey: .prompt),
            selection: try container.decode(QuestionSet.Selection.self, forKey: .selection),
            options: try container.decode([QuestionSet.Option].self, forKey: .options),
            freeText: try container.decodeIfPresent(Bool.self, forKey: .freeText) ?? false
        )
    }
}

extension QuestionSet {
    /// The chat keeps answers by question and option ids, so a widget asks
    /// at least one question, offers each at least one option, and names
    /// each question, and each option of a question, once.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let title = try container.decodeIfPresent(String.self, forKey: .title)
        let questions = try container.decode([Question].self, forKey: .questions)
        let unique = Set(questions.map(\.id)).count == questions.count && questions.allSatisfy { question in
            !question.options.isEmpty && Set(question.options.map(\.id)).count == question.options.count
        }
        guard !questions.isEmpty, unique else {
            throw DecodingError.dataCorruptedError(forKey: .questions, in: container, debugDescription: "Questions need options and ids used once")
        }
        self.init(title: title, questions: questions)
    }

    /// A widget call's arguments, when they are a questions widget's.
    init?(arguments: String) {
        guard let data = arguments.data(using: .utf8), let questions = try? JSONDecoder().decode(QuestionSet.self, from: data) else { return nil }
        self = questions
    }

    /// The answers as a message sends them: every question with its text,
    /// the options picked of those it offers, in the order offered, and
    /// what the user wrote.
    func sent(toolCallId: String, answers: QuestionAnswers) -> WidgetAnswers {
        WidgetAnswers(
            toolCallId: toolCallId,
            title: title?.isEmpty == false ? title : nil,
            questions: questions.map { question -> Components.Schemas.AnsweredQuestion in
                let picked = answers.picked[question.id]
                let written = answers.written[question.id]
                return Components.Schemas.AnsweredQuestion(
                    id: question.id,
                    prompt: question.prompt,
                    answered: picked != nil || written != nil,
                    selected: question.options.filter { picked?.contains($0.id) == true }.map { Components.Schemas.QuestionOption(id: $0.id, label: $0.label) },
                    written: written
                )
            }
        )
    }

    /// A text cut to the length the chat service takes of a written answer.
    static func cut(_ text: String) -> String {
        String(text.unicodeScalars.prefix(Constants.Questions.writtenAnswerMaxScalars))
    }

    /// What a field keeps of the text typed into it, and whether that ends
    /// the answer. The software keyboard's return key breaks the line of a
    /// field that grows, which a question's field takes as the end of the
    /// answer instead: a text that is the one before it with a line break
    /// typed in stays as it was. Any other text is kept as far as a written
    /// answer goes.
    static func keeping(_ text: String, typedInto previous: String) -> (text: String, endsAnswer: Bool) {
        isReturn(text, typedInto: previous) ? (previous, true) : (cut(text), false)
    }

    private static func isReturn(_ text: String, typedInto previous: String) -> Bool {
        guard text.count == previous.count + 1 else { return false }
        var typed = text.startIndex
        var kept = previous.startIndex
        while kept < previous.endIndex, text[typed] == previous[kept] {
            typed = text.index(after: typed)
            kept = previous.index(after: kept)
        }
        return text[typed].isNewline && text[text.index(after: typed)...] == previous[kept...]
    }

    /// What the user typed as a question takes it for its answer: without
    /// the white space around it, or nil when it says nothing.
    static func writtenAnswer(_ typed: String) -> String? {
        let text = cut(typed).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The answers the widget shows while the user types in its fields, by
    /// question id: each question typed in is answered with what is typed,
    /// as it is once that is saved.
    func answers(_ answers: QuestionAnswers, typing typed: [String: String]) -> QuestionAnswers {
        var shown = answers
        for question in questions where question.freeText {
            guard let text = typed[question.id] else { continue }
            shown = QuestionAnswering.applying(.writing(Self.writtenAnswer(text), of: question, shown: shown), to: shown)
        }
        return shown
    }
}

/// How the answers of questions widgets reach the model, as the chat
/// service decides: the next message the user sends carries each widget
/// whose answers changed since a message last carried them.
enum QuestionAnswering {
    /// A widget's answers with changes applied: a question takes the options
    /// picked and what the user wrote, or loses them.
    static func applying(_ changes: AnswerChanges, to answers: QuestionAnswers) -> QuestionAnswers {
        var applied = answers
        for (questionId, change) in changes.picked {
            applied.picked[questionId] = change.value
        }
        for (questionId, change) in changes.written {
            applied.written[questionId] = change.value
        }
        return applied
    }

    /// The answers the messages last sent of each widget, by widget call.
    static func sentAnswers(in messages: [HarnessMessage]) -> [String: QuestionAnswers] {
        var sent: [String: QuestionAnswers] = [:]
        for message in messages {
            for widget in message.answers ?? [] {
                var given = QuestionAnswers()
                for question in widget.questions where question.answered {
                    given.picked[question.id] = question.selected.map(\.id)
                    if let written = question.written, !written.isEmpty { given.written[question.id] = written }
                }
                sent[widget.toolCallId] = given
            }
        }
        return sent
    }

    /// The answers the next message sends: those of each questions widget of
    /// the messages' replies, with the changes not saved yet, that differ
    /// from those a message last sent of it.
    static func unsent(in messages: [HarnessMessage], changes: [String: AnswerChanges]) -> [WidgetAnswers] {
        let sent = sentAnswers(in: messages)
        var unsent: [WidgetAnswers] = []
        for message in messages where message.role.value1 == .assistant {
            for block in message.timeline ?? [] where block._type.value1 == .toolCall && block.name == QuestionSet.widgetName {
                guard let questions = QuestionSet(arguments: block.arguments ?? "") else { continue }
                let toolCallId = block.toolCallId ?? block.id
                let answers = applying(changes[toolCallId] ?? AnswerChanges(), to: QuestionAnswers(block))
                if differ(answers, from: sent[toolCallId] ?? QuestionAnswers()) {
                    unsent.append(questions.sent(toolCallId: toolCallId, answers: answers))
                }
            }
        }
        return unsent
    }

    /// Whether a widget's answers differ from those a message last sent of
    /// it, which then reach the model with the next message: a question is
    /// answered in one and not the other, with other options, in whatever
    /// order, or with other words. No message having sent them is as if
    /// every question was left unanswered.
    static func differ(_ answers: QuestionAnswers, from sent: QuestionAnswers) -> Bool {
        given(answers) != given(sent)
    }

    /// What a question is answered with.
    private struct Answer: Equatable {
        var picked: Set<String>
        var written: String?
    }

    /// What each answered question is answered with, whether it was picked
    /// options or written text that answered it.
    private static func given(_ answers: QuestionAnswers) -> [String: Answer] {
        var given: [String: Answer] = [:]
        for questionId in Set(answers.picked.keys).union(answers.written.keys) {
            given[questionId] = Answer(picked: Set(answers.picked[questionId] ?? []), written: answers.written[questionId])
        }
        return given
    }
}

/// What the user is typing in answer to the questions of questions widgets,
/// until their chat takes it as their answers. Only the widgets watch it, so
/// typing draws nothing else again.
@MainActor
final class TypedAnswers: ObservableObject {
    /// A questions widget of a chat.
    struct Widget: Hashable {
        var threadId: String
        var toolCallId: String
    }

    /// What is typed in each widget's fields, by question id.
    @Published private(set) var texts: [Widget: [String: String]] = [:]

    /// Keeps what the user typed in answer to a question.
    func type(_ text: String, in widget: Widget, questionId: String) {
        texts[widget, default: [:]][questionId] = text
    }

    /// Hands over what the user typed in answer to a question, which is
    /// typed no longer.
    func take(_ widget: Widget, questionId: String) -> String? {
        guard var typed = texts[widget], let text = typed.removeValue(forKey: questionId) else { return nil }
        texts[widget] = typed.isEmpty ? nil : typed
        return text
    }

    /// Forgets what the user typed in a widget's fields.
    func forget(_ widget: Widget) {
        if texts[widget] != nil { texts[widget] = nil }
    }
}
