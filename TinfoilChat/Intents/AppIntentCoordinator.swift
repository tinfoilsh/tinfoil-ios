//
//  AppIntentCoordinator.swift
//  TinfoilChat
//
//  Copyright © 2026 Tinfoil. All rights reserved.
//

import Foundation

/// Buffers actions requested by App Intents (Siri, Shortcuts, Action button)
/// until the chat UI is ready to perform them. Intents run before or while
/// the app is foregrounding, so the live ChatViewModel may not exist yet.
@MainActor
final class AppIntentCoordinator: ObservableObject {
    static let shared = AppIntentCoordinator()

    enum Action: Equatable {
        case askQuestion(String)
        case newChat
        case startDictation
        case startVoiceConversation(requireConfirmation: Bool)
        case showProjects
        case showFavorites
        /// Opens the chat a reply notification was tapped for, once the
        /// workspace holding it has opened if it had to.
        case openReplyChat(tag: String, switchedWorkspace: Bool)
    }

    /// Maps an incoming deep link URL (such as `tinfoil://voice`) to the
    /// coordinator action it triggers, or `nil` for unrelated URLs.
    nonisolated static func action(for url: URL) -> Action? {
        guard url.scheme?.caseInsensitiveCompare(Constants.DeepLinks.scheme) == .orderedSame else {
            return nil
        }
        guard url.host?.caseInsensitiveCompare(Constants.DeepLinks.voiceHost) == .orderedSame,
              url.path.isEmpty || url.path == "/" else {
            return nil
        }
        return .startVoiceConversation(requireConfirmation: true)
    }

    @Published private(set) var pendingActions: [Action] = []
    /// When a notification last asked to open a chat. A chat the app opens on
    /// its own as it returns does not replace that one.
    private var chatRequestedAt: Date?

    private init() {}

    func enqueue(_ action: Action) {
        pendingActions.append(action)
    }

    /// A reply notification was tapped.
    func openReplyChat(tag: String) {
        chatRequestedAt = Date()
        enqueue(.openReplyChat(tag: tag, switchedWorkspace: false))
    }

    /// Whether a notification asked to open a chat since the date.
    func requestedChat(since date: Date) -> Bool {
        chatRequestedAt.map { $0 >= date } ?? false
    }

    func peekNextAction() -> Action? {
        pendingActions.first
    }

    func popNextAction() {
        guard !pendingActions.isEmpty else { return }
        pendingActions.removeFirst()
    }
}
