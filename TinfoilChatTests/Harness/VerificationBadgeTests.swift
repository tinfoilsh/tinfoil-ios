import Testing
@testable import Tinfoil
@testable import TinfoilChat

@Suite("Verification badge")
struct VerificationBadgeTests {
    private typealias Badge = ChatViewModel.VerificationInfo

    @Test func aVerificationThatFailsAfterOneThatSucceededClearsTheBadgeAndSaysWhatFailed() async throws {
        let transport = ScriptedTransport([])
        let client = HarnessClient(credentials: ScriptedCredentials(), transport: transport)
        var results = client.verifications.makeAsyncIterator()
        var badge = Badge(isVerifying: true)

        transport.report(.success(.succeeded))
        badge.follow(try #require(await results.next()), sessionOpen: true)
        #expect(badge.isVerified && badge.error == nil)

        transport.report(.failure(VerificationReport.rejection("quote: invalid signature", layer: .quote)))
        badge.follow(try #require(await results.next()), sessionOpen: true)
        #expect(!badge.isVerified && !badge.isVerifying)
        #expect(badge.error != nil)
    }

    @Test func aVerificationBeforeTheSessionOpensLeavesTheBadgeVerifying() {
        var badge = Badge(isVerifying: true)
        badge.follow(.success(.succeeded), sessionOpen: false)
        #expect(badge.isVerifying && !badge.isVerified)
    }
}
