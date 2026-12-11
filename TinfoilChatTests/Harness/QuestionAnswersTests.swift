import Foundation
import Testing
@testable import TinfoilChat

@Suite("Question answers")
struct QuestionAnswersTests {
    private static let arguments = #"""
    {"title":"Quiz","questions":[
      {"id":"q1","prompt":"Capital of France?","selection":"single","freeText":true,"options":[{"id":"a","label":"Lyon"},{"id":"b","label":"Paris"}]},
      {"id":"q2","prompt":"Pick the primes","selection":"multiple","freeText":true,"options":[{"id":"x","label":"2"},{"id":"y","label":"3"},{"id":"z","label":"4"}]}
    ]}
    """#

    private static func reply(answers: [String: [String]]? = nil, written: [String: String]? = nil) throws -> HarnessMessage {
        var block: [String: Any] = ["id": "q", "type": "tool_call", "toolCallId": "q", "name": QuestionSet.widgetName, "arguments": arguments, "complete": true]
        if let answers { block["answers"] = answers }
        if let written { block["written"] = written }
        return try HarnessMessage(jsonObject: ["id": "a1", "role": "assistant", "createdAt": "2026-01-01T00:00:00Z", "timeline": [block]])
    }

    /// A question that sent the widget's answers: q1 with the options given,
    /// and q2 unanswered.
    private static func question(id: String, sentQ1 options: [(id: String, label: String)]) throws -> HarnessMessage {
        try HarnessMessage(jsonObject: [
            "id": id, "role": "user", "createdAt": "2026-01-01T00:00:01Z", "content": "",
            "answers": [["toolCallId": "q", "title": "Quiz", "questions": [
                ["id": "q1", "prompt": "Capital of France?", "answered": true, "selected": options.map { ["id": $0.id, "label": $0.label] }],
                ["id": "q2", "prompt": "Pick the primes", "answered": false, "selected": []],
            ]]],
        ])
    }

    /// A question that sent the widget's answers: q1 answered in writing
    /// alone, and q2 with the option 3 and what the user wrote.
    private static func question(id: String, wroteQ1: String, wroteQ2: String) throws -> HarnessMessage {
        try HarnessMessage(jsonObject: [
            "id": id, "role": "user", "createdAt": "2026-01-01T00:00:01Z", "content": "",
            "answers": [["toolCallId": "q", "title": "Quiz", "questions": [
                ["id": "q1", "prompt": "Capital of France?", "answered": true, "selected": [], "written": wroteQ1],
                ["id": "q2", "prompt": "Pick the primes", "answered": true, "selected": [["id": "y", "label": "3"]], "written": wroteQ2],
            ]]],
        ])
    }

    /// Whether the widget's answers differ from those the messages last sent
    /// of it.
    private static func isUnsent(_ answers: QuestionAnswers, in messages: [HarnessMessage]) -> Bool {
        QuestionAnswering.differ(answers, from: QuestionAnswering.sentAnswers(in: messages)["q"] ?? QuestionAnswers())
    }

    private static func asked() throws -> (single: QuestionSet.Question, multiple: QuestionSet.Question) {
        let questions = try #require(QuestionSet(arguments: arguments)?.questions)
        return (questions[0], questions[1])
    }

    @Test func answersNoMessageSentReachTheModelWithTheNextMessage() throws {
        let unanswered = try Self.reply()
        #expect(QuestionAnswering.unsent(in: [unanswered], changes: [:]).isEmpty)
        #expect(!Self.isUnsent(QuestionAnswers(), in: [unanswered]))

        let answered = try Self.reply(answers: ["q1": ["b"]])
        let unsent = QuestionAnswering.unsent(in: [answered], changes: [:])
        #expect(unsent.map(\.toolCallId) == ["q"])
        #expect(unsent.first?.title == "Quiz")
        #expect(unsent.first?.questions.map(\.answered) == [true, false])
        #expect(unsent.first?.questions.first?.selected.map(\.label) == ["Paris"])
        #expect(unsent.first?.questions.map(\.written) == [nil, nil])
        #expect(Self.isUnsent(QuestionAnswers(picked: ["q1": ["b"]]), in: [answered]))
    }

    @Test func answersAMessageSentAreNotSentAgainUntilTheyChange() throws {
        let messages = try [Self.reply(answers: ["q1": ["b"]]), Self.question(id: "u1", sentQ1: [("b", "Paris")])]
        #expect(QuestionAnswering.unsent(in: messages, changes: [:]).isEmpty)
        #expect(!Self.isUnsent(QuestionAnswers(picked: ["q1": ["b"]]), in: messages))
        #expect(Self.isUnsent(QuestionAnswers(picked: ["q1": ["a"]]), in: messages))
        #expect(Self.isUnsent(QuestionAnswers(), in: messages))

        // The latest message to send a widget's answers is the one that counts.
        let resent = try messages + [Self.question(id: "u2", sentQ1: [("a", "Lyon")])]
        #expect(Self.isUnsent(QuestionAnswers(picked: ["q1": ["b"]]), in: resent))
        #expect(!Self.isUnsent(QuestionAnswers(picked: ["q1": ["a"]]), in: resent))
    }

    @Test func changesNotSavedYetAreSentWithTheOptionsInTheOrderOffered() throws {
        let messages = try [Self.reply(answers: ["q1": ["b"]]), Self.question(id: "u1", sentQ1: [("b", "Paris")])]
        let unsent = QuestionAnswering.unsent(in: messages, changes: ["q": AnswerChanges(picked: ["q2": .value(["y", "x"]), "q1": .null])])
        let questions = try #require(unsent.first?.questions)
        #expect(questions.map(\.answered) == [false, true])
        #expect(questions.first?.selected.isEmpty == true)
        #expect(questions.last?.selected.map(\.label) == ["2", "3"])
    }

    @Test func aWrittenAnswerReachesTheModelWithTheNextMessage() throws {
        let answered = try Self.reply(answers: ["q2": ["y"]], written: ["q1": "Marseille", "q2": "and 5"])
        let unsent = try #require(QuestionAnswering.unsent(in: [answered], changes: [:]).first)
        // A question answered in writing alone is answered, with no option.
        #expect(unsent.questions.map(\.answered) == [true, true])
        #expect(unsent.questions.map(\.written) == ["Marseille", "and 5"])
        #expect(unsent.questions.map { $0.selected.map(\.label) } == [[], ["3"]])

        // What is written and not saved yet is sent too, and what is taken
        // back is not.
        let changed = try #require(QuestionAnswering.unsent(in: [answered], changes: ["q": AnswerChanges(written: ["q1": .null, "q2": .value("and 7")])]).first)
        #expect(changed.questions.map(\.answered) == [false, true])
        #expect(changed.questions.map(\.written) == [nil, "and 7"])
    }

    @Test func aWrittenAnswerAMessageSentIsNotSentAgainUntilItChanges() throws {
        let saved = QuestionAnswers(picked: ["q2": ["y"]], written: ["q1": "Marseille", "q2": "and 5"])
        let messages = try [Self.reply(answers: saved.picked, written: saved.written), Self.question(id: "u1", wroteQ1: "Marseille", wroteQ2: "and 5")]
        #expect(QuestionAnswering.unsent(in: messages, changes: [:]).isEmpty)
        #expect(!Self.isUnsent(saved, in: messages))

        var reworded = saved
        reworded.written["q2"] = "and 7"
        #expect(Self.isUnsent(reworded, in: messages))
        var takenBack = saved
        takenBack.written["q1"] = nil
        #expect(Self.isUnsent(takenBack, in: messages))
        var picked = saved
        picked.picked["q1"] = ["b"]
        #expect(Self.isUnsent(picked, in: messages))

        // Answers a message sent before anything was written are unsent once
        // something is.
        let earlier = try [Self.reply(answers: ["q1": ["b"]]), Self.question(id: "u1", sentQ1: [("b", "Paris")])]
        #expect(Self.isUnsent(QuestionAnswers(picked: ["q1": ["b"]], written: ["q2": "and 5"]), in: earlier))
    }

    @Test func aSingleChoiceQuestionHoldsAnOptionOrAWrittenAnswer() throws {
        let asked = try Self.asked()
        let picked = QuestionAnswers(picked: ["q1": ["b"], "q2": ["x"]])
        let written = QuestionAnswers(written: ["q1": "Marseille", "q2": "and 5"])

        // Writing forgets the option picked, and picking takes back what was
        // written.
        #expect(AnswerChanges.writing("Marseille", of: asked.single, shown: picked) == AnswerChanges(picked: ["q1": .null], written: ["q1": .value("Marseille")]))
        #expect(AnswerChanges.picking(["a"], of: asked.single, shown: written) == AnswerChanges(picked: ["q1": .value(["a"])], written: ["q1": .null]))
        // There is nothing to forget where the other was not given, and
        // taking one back leaves the other.
        #expect(AnswerChanges.writing("Marseille", of: asked.single, shown: QuestionAnswers()) == AnswerChanges(written: ["q1": .value("Marseille")]))
        #expect(AnswerChanges.picking(["a"], of: asked.single, shown: QuestionAnswers()) == AnswerChanges(picked: ["q1": .value(["a"])]))
        #expect(AnswerChanges.writing(nil, of: asked.single, shown: picked) == AnswerChanges(written: ["q1": .null]))
        #expect(AnswerChanges.picking(nil, of: asked.single, shown: written) == AnswerChanges(picked: ["q1": .null]))

        // Any other question keeps what the user wrote beside its options.
        #expect(AnswerChanges.writing("and 5", of: asked.multiple, shown: picked) == AnswerChanges(written: ["q2": .value("and 5")]))
        #expect(AnswerChanges.picking(["x"], of: asked.multiple, shown: written) == AnswerChanges(picked: ["q2": .value(["x"])]))
    }

    @Test func whatTheUserIsTypingShowsAsTheAnswersItWillBe() throws {
        let questions = try #require(QuestionSet(arguments: Self.arguments))
        let saved = QuestionAnswers(picked: ["q1": ["b"], "q2": ["x"]], written: ["q2": "and 5"])

        #expect(questions.answers(saved, typing: [:]) == saved)
        // The white space around what is typed is not part of the answer.
        #expect(questions.answers(saved, typing: ["q1": " Marseille\n", "q2": "and 7"])
            == QuestionAnswers(picked: ["q2": ["x"]], written: ["q1": "Marseille", "q2": "and 7"]))
        // A field emptied takes back what was written, and one typed in and
        // emptied again leaves the option picked.
        #expect(questions.answers(saved, typing: ["q1": "  ", "q2": ""]) == QuestionAnswers(picked: ["q1": ["b"], "q2": ["x"]]))
    }

    @Test func aWrittenAnswerIsCutToTheCodePointsTheChatServiceTakes() {
        let limit = Constants.Questions.writtenAnswerMaxScalars
        #expect(limit == 2000)
        #expect(QuestionSet.writtenAnswer(String(repeating: "a", count: limit)) == String(repeating: "a", count: limit))
        #expect(QuestionSet.writtenAnswer(String(repeating: "a", count: limit + 1)) == String(repeating: "a", count: limit))
        // A letter and its accent are two code points, which the chat service
        // counts, in one character.
        let accented = String(repeating: "e\u{301}", count: limit * 3 / 4)
        #expect(accented.count < limit)
        #expect(QuestionSet.writtenAnswer(accented)?.unicodeScalars.count == limit)
        #expect(QuestionSet.cut(accented).unicodeScalars.count == limit)
        #expect(QuestionSet.writtenAnswer(" \n\t") == nil)
        #expect(QuestionSet.writtenAnswer("") == nil)
    }

    @Test func theReturnKeyEndsAnAnswerInsteadOfBreakingItsLine() {
        func keeps(_ kept: String, of text: String, typedInto previous: String, ending: Bool) -> Bool {
            let result = QuestionSet.keeping(text, typedInto: previous)
            return result.text == kept && result.endsAnswer == ending
        }
        // The software keyboard's return key types a line break where the
        // caret is, which the field does not keep.
        #expect(keeps("Marseille", of: "Marseille\n", typedInto: "Marseille", ending: true))
        #expect(keeps("Marseille", of: "Mar\nseille", typedInto: "Marseille", ending: true))
        #expect(keeps("", of: "\n", typedInto: "", ending: true))
        #expect(keeps("one\ntwo", of: "one\n\ntwo", typedInto: "one\ntwo", ending: true))
        // Anything else typed or pasted is kept, line breaks included.
        #expect(keeps("Marseille", of: "Marseille", typedInto: "Marseill", ending: false))
        #expect(keeps("Marseill", of: "Marseill", typedInto: "Marseille", ending: false))
        #expect(keeps("one\ntwo", of: "one\ntwo", typedInto: "", ending: false))
        #expect(keeps("Marseille\n!", of: "Marseille\n!", typedInto: "Marseille", ending: false))
        #expect(keeps("Marseilla\n", of: "Marseilla\n", typedInto: "Marseille", ending: false))
        // What is typed past the length of a written answer is not kept.
        let full = String(repeating: "a", count: Constants.Questions.writtenAnswerMaxScalars)
        #expect(keeps(full, of: full + "b", typedInto: full, ending: false))
    }

    @Test func aQuestionTakesAWrittenAnswerOnlyWhenItSaysSo() throws {
        let arguments = #"""
        {"questions":[
          {"id":"q1","prompt":"A?","selection":"single","freeText":true,"options":[{"id":"a","label":"A"}]},
          {"id":"q2","prompt":"B?","selection":"single","freeText":false,"options":[{"id":"b","label":"B"}]},
          {"id":"q3","prompt":"C?","selection":"multiple","options":[{"id":"c","label":"C"}]}
        ]}
        """#
        let questions = try #require(QuestionSet(arguments: arguments))
        #expect(questions.questions.map(\.freeText) == [true, false, false])
        // What is typed in answer to a question that takes none is no answer.
        #expect(questions.answers(QuestionAnswers(), typing: ["q1": "one", "q2": "two", "q3": "three"]) == QuestionAnswers(written: ["q1": "one"]))
    }

    @MainActor @Test func aSentAnswerShowsWhatTheUserWroteInQuotesAfterTheOptionsPicked() {
        func answered(_ labels: [String], written: String? = nil, answered: Bool = true) -> Components.Schemas.AnsweredQuestion {
            Components.Schemas.AnsweredQuestion(
                id: "q", prompt: "What to bring?", answered: answered,
                selected: labels.enumerated().map { Components.Schemas.QuestionOption(id: "o\($0.offset)", label: $0.element) },
                written: written
            )
        }
        #expect(SentAnswersView.answer(answered(["Maps", "Snacks"], written: "and a tent")) == "Maps, Snacks, “and a tent”")
        #expect(SentAnswersView.answer(answered([], written: "and a tent")) == "“and a tent”")
        #expect(SentAnswersView.answer(answered(["Maps", "Snacks"])) == "Maps, Snacks")
        #expect(SentAnswersView.answer(answered([])) == "None selected")
        #expect(SentAnswersView.answer(answered([], answered: false)) == "Not answered")
    }

    @Test func questionsNeedIdsUsedOnce() throws {
        #expect(QuestionSet(arguments: Self.arguments)?.questions.count == 2)
        let repeatedQuestion = #"{"questions":[{"id":"q1","prompt":"A?","selection":"single","options":[{"id":"a","label":"A"}]},{"id":"q1","prompt":"B?","selection":"single","options":[{"id":"b","label":"B"}]}]}"#
        #expect(QuestionSet(arguments: repeatedQuestion) == nil)
        let repeatedOption = #"{"questions":[{"id":"q1","prompt":"A?","selection":"multiple","options":[{"id":"a","label":"A"},{"id":"a","label":"B"}]}]}"#
        #expect(QuestionSet(arguments: repeatedOption) == nil)
        let unknownSelection = #"{"questions":[{"id":"q1","prompt":"A?","selection":"ranked","options":[{"id":"a","label":"A"}]}]}"#
        #expect(QuestionSet(arguments: unknownSelection) == nil)
    }
}
