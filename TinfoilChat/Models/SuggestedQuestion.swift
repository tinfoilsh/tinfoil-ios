//
//  SuggestedQuestion.swift
//  TinfoilChat
//
//  Questions the new chat screen suggests asking. Mirrors the webapp's list
//  so both platforms suggest the same questions.
//

import Foundation

struct SuggestedQuestion: Identifiable, Equatable {
    let id: String
    let text: String
    /// The SF Symbol shown beside the question.
    let systemImage: String

    static let all: [SuggestedQuestion] = [
        SuggestedQuestion(id: "weather", text: "What's the weather near me today?", systemImage: "cloud.sun"),
        SuggestedQuestion(id: "trip", text: "What do you recommend I do on my trip?", systemImage: "airplane"),
        SuggestedQuestion(id: "cooking", text: "What can I cook with what's in my fridge?", systemImage: "frying.pan"),
        SuggestedQuestion(id: "email", text: "Can you help me reply to an email?", systemImage: "envelope"),
        SuggestedQuestion(id: "workout", text: "What's a quick workout I can do at home?", systemImage: "dumbbell"),
        SuggestedQuestion(id: "news", text: "What are today's top news stories?", systemImage: "newspaper"),
        SuggestedQuestion(id: "interview", text: "How should I prepare for my job interview?", systemImage: "briefcase"),
        SuggestedQuestion(id: "budget", text: "Can you help me plan a monthly budget?", systemImage: "wallet.bifold"),
        SuggestedQuestion(id: "gift", text: "What's a thoughtful gift for a friend?", systemImage: "gift"),
        SuggestedQuestion(id: "code", text: "Can you help me find a bug in my code?", systemImage: "ladybug"),
    ]

    /// Distinct questions picked at random from `questions`.
    static func randomSelection(
        of count: Int = Constants.SuggestedQuestions.shownCount,
        from questions: [SuggestedQuestion] = all,
        using generator: inout some RandomNumberGenerator
    ) -> [SuggestedQuestion] {
        Array(questions.shuffled(using: &generator).prefix(count))
    }

    static func randomSelection() -> [SuggestedQuestion] {
        var generator = SystemRandomNumberGenerator()
        return randomSelection(using: &generator)
    }
}
