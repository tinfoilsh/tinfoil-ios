import Testing
@testable import TinfoilChat

@Suite("Chat management")
struct ChatManagementPolicyTests {
    @Test func managingAChatTakesAnAccountAndAChatWithMessages() {
        #expect(ChatManagementPolicy.canManage(isAuthenticated: true, isBlankChat: false))
        #expect(!ChatManagementPolicy.canManage(isAuthenticated: false, isBlankChat: false))
        #expect(!ChatManagementPolicy.canManage(isAuthenticated: true, isBlankChat: true))
    }
}
