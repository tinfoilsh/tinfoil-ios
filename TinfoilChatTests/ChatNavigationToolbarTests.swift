import Foundation
import Testing
@testable import TinfoilChat

@MainActor
struct ChatNavigationToolbarTests {
    @Test func recentShortcutsChooseTheLatestFiveSavedRootChats() {
        let chats = (1...7).map { index in
            var chat = Chat(id: "chat-\(index)", title: "Chat \(index)")
            chat.messageCount = 1
            chat.activityAt = Date(timeIntervalSince1970: Double(index))
            return chat
        }
        var temporary = Chat(id: "temporary", title: "Temporary")
        temporary.messageCount = 1
        temporary.isTemporary = true
        var project = Chat(id: "project", title: "Project")
        project.messageCount = 1
        project.projectId = "project-1"
        let blank = Chat(id: "blank", title: "New chat")
        let summaries = ([temporary, blank, project] + chats)
            .map { ChatListSummary(from: $0) }

        #expect(ChatNavigationSection.recentChats(summaries).map(\.id) == [
            "chat-7", "chat-6", "chat-5", "chat-4", "chat-3"
        ])
        #expect(ChatNavigationSection.recentChats(Array(summaries.prefix(3))).isEmpty)
        let tied = chats.map { chat in
            var tiedChat = chat
            tiedChat.activityAt = Date(timeIntervalSince1970: 1)
            return ChatListSummary(from: tiedChat)
        }
        #expect(ChatNavigationSection.recentChats(tied).map(\.id) == [
            "chat-7", "chat-6", "chat-5", "chat-4", "chat-3"
        ])
    }
}
