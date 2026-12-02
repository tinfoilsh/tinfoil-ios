/// Which chats the user may rename or delete: from their rows in the sidebar,
/// and from the open chat's title in the top bar.
enum ChatManagementPolicy {
    /// Whether a chat may be renamed or deleted: the user is signed in and
    /// the chat has messages.
    static func canManage(isAuthenticated: Bool, isBlankChat: Bool) -> Bool {
        isAuthenticated && !isBlankChat
    }
}
