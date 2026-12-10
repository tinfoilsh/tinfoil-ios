import Foundation

/// Which chats the user may rename or delete: from their rows in the sidebar,
/// and from the open chat's title in the top bar.
enum ChatManagementPolicy {
    /// Whether a chat may be renamed or deleted: the user is signed in and
    /// the chat has messages.
    static func canManage(isAuthenticated: Bool, isBlankChat: Bool) -> Bool {
        isAuthenticated && !isBlankChat
    }

    /// The rename the top bar offers of the open chat, whose title it shows:
    /// of a chat that may be renamed, is not temporary, and has a title of
    /// its own rather than the placeholder of one still being generated.
    static func rename(of chat: Chat?, isAuthenticated: Bool) -> ChatRename? {
        guard let chat else { return nil }
        return rename(
            chatId: chat.id,
            title: chat.title,
            titleState: chat.titleState,
            isBlankChat: chat.isBlankChat,
            isTemporary: chat.isTemporary,
            isAuthenticated: isAuthenticated
        )
    }

    /// The rename a chat's row offers, of the same chats the top bar offers
    /// one of.
    static func rename(of chat: ChatListSummary, isAuthenticated: Bool) -> ChatRename? {
        rename(
            chatId: chat.id,
            title: chat.title,
            titleState: chat.titleState,
            isBlankChat: chat.isBlankChat,
            isTemporary: chat.isTemporary,
            isAuthenticated: isAuthenticated
        )
    }

    private static func rename(
        chatId: String,
        title: String,
        titleState: Chat.TitleState,
        isBlankChat: Bool,
        isTemporary: Bool,
        isAuthenticated: Bool
    ) -> ChatRename? {
        guard canManage(isAuthenticated: isAuthenticated, isBlankChat: isBlankChat),
              !isTemporary,
              titleState != .placeholder,
              !title.isEmpty else {
            return nil
        }
        return ChatRename(chatId: chatId, originalTitle: title, title: title)
    }

    /// The title a rename sends: without the space around it, and no longer
    /// than the harness keeps one; nil when that leaves nothing.
    static func renamedTitle(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(Constants.ChatTitle.maxLength)))
    }
}

/// A rename of a chat from its title in the top bar, as the prompt the title
/// opens holds it.
struct ChatRename: Equatable {
    /// The chat whose title was tapped, which saving renames whichever chat
    /// is open by then.
    let chatId: String
    /// The title the chat had when it was tapped.
    let originalTitle: String
    /// What the prompt's field holds.
    var title: String

    /// The title saving sends: the field's, without the space around it, or
    /// none when that is empty or the title the chat had.
    var newTitle: String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != originalTitle else { return nil }
        return trimmed
    }
}
