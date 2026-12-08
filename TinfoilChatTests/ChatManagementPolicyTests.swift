import Foundation
import Testing
@testable import TinfoilChat

@Suite("Chat management")
struct ChatManagementPolicyTests {
    /// A chat as the views show it, from what the chat service lists of it.
    private static func chat(
        id: String = "chat-a",
        title: String = "Cats",
        titleState: String = "generated",
        messageCount: Int = 2,
        temporary: Bool = false
    ) throws -> Chat {
        let summary = try ThreadSummary(jsonObject: [
            "id": id, "title": title, "titleState": titleState, "activityAt": "2026-01-01T00:00:00Z",
            "model": "auto", "webSearchEnabled": true, "pinned": false, "messageCount": messageCount,
        ])
        return ChatViewMapping.chat(summary, local: temporary, temporary: temporary)
    }

    /// A title is cut to as many Unicode scalars as the harness keeps, which
    /// a flag holds two of.
    @Test func aRenamedTitleKeepsAsMuchAsTheHarnessKeeps() throws {
        let flags = String(repeating: "🇫🇷", count: Constants.ChatTitle.maxLength)
        let title = try #require(ChatManagementPolicy.renamedTitle("  \(flags)\n"))
        #expect(title == String(repeating: "🇫🇷", count: Constants.ChatTitle.maxLength / 2))
        #expect(ChatManagementPolicy.renamedTitle(" \n") == nil)
    }

    @Test func managingAChatTakesAnAccountAndAChatWithMessages() {
        #expect(ChatManagementPolicy.canManage(isAuthenticated: true, isBlankChat: false))
        #expect(!ChatManagementPolicy.canManage(isAuthenticated: false, isBlankChat: false))
        #expect(!ChatManagementPolicy.canManage(isAuthenticated: true, isBlankChat: true))
    }

    @Test(arguments: ["generated", "manual"])
    func aChatWithATitleOfItsOwnOffersARenameFromIt(_ titleState: String) throws {
        let chat = try Self.chat(titleState: titleState)
        let rename = ChatManagementPolicy.rename(of: chat, isAuthenticated: true)
        #expect(rename == ChatRename(chatId: "chat-a", originalTitle: "Cats", title: "Cats"))
    }

    @Test func aSignedOutUserIsOfferedNoRename() throws {
        let chat = try Self.chat()
        #expect(ChatManagementPolicy.rename(of: chat, isAuthenticated: false) == nil)
    }

    @Test func aBlankChatOffersNoRename() throws {
        let blank = try Self.chat(messageCount: 0)
        #expect(blank.isBlankChat)
        #expect(ChatManagementPolicy.rename(of: blank, isAuthenticated: true) == nil)
        #expect(ChatManagementPolicy.rename(of: nil, isAuthenticated: true) == nil)
    }

    @Test func aChatWaitingForItsGeneratedTitleOffersNoRename() throws {
        let waiting = try Self.chat(title: Chat.placeholderTitle, titleState: "placeholder")
        #expect(!waiting.isBlankChat)
        #expect(ChatManagementPolicy.rename(of: waiting, isAuthenticated: true) == nil)
    }

    @Test func aChatWithAnEmptyTitleOffersNoRename() throws {
        let untitled = try Self.chat(title: "")
        #expect(ChatManagementPolicy.rename(of: untitled, isAuthenticated: true) == nil)
    }

    @Test func aTemporaryChatOffersNoRename() throws {
        let temporary = try Self.chat(temporary: true)
        #expect(!temporary.isBlankChat)
        #expect(ChatManagementPolicy.rename(of: temporary, isAuthenticated: true) == nil)
    }

    @Test func aChatsRowOffersTheRenameTheChatDoes() throws {
        let chats = [
            try Self.chat(titleState: "generated"),
            try Self.chat(titleState: "manual"),
            try Self.chat(title: Chat.placeholderTitle, titleState: "placeholder"),
            try Self.chat(messageCount: 0),
            try Self.chat(title: ""),
            try Self.chat(temporary: true),
        ]
        for chat in chats {
            for isAuthenticated in [true, false] {
                let row = ChatListSummary(from: chat)
                #expect(
                    ChatManagementPolicy.rename(of: row, isAuthenticated: isAuthenticated)
                        == ChatManagementPolicy.rename(of: chat, isAuthenticated: isAuthenticated)
                )
            }
        }
    }

    @Test func savingAnEmptyOrUnchangedTitleSendsNothing() throws {
        let chat = try Self.chat()
        var rename = try #require(ChatManagementPolicy.rename(of: chat, isAuthenticated: true))
        #expect(rename.newTitle == nil)
        rename.title = " \n\t "
        #expect(rename.newTitle == nil)
        rename.title = "  Cats\n"
        #expect(rename.newTitle == nil)
    }

    @Test func savingANewTitleSendsItTrimmedToTheChatWhoseTitleWasTapped() throws {
        let chat = try Self.chat(id: "chat-a")
        var rename = try #require(ChatManagementPolicy.rename(of: chat, isAuthenticated: true))
        rename.title = "  Dogs \n"
        #expect(rename.chatId == "chat-a")
        #expect(rename.newTitle == "Dogs")
    }
}
