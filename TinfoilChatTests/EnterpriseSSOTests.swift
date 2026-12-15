import AuthenticationServices
import ClerkKit
import Foundation
import Testing
@testable import TinfoilChat

struct EnterpriseSSOTests {
    @Test
    func onlyAnUnfinishedSignInThatOffersSSORequiresIt() {
        let sso = Factor(strategy: .enterpriseSSO)

        #expect(requiresEnterpriseSSO(SignIn(id: "sso", status: .needsFirstFactor, supportedFirstFactors: [sso])))
        #expect(!requiresEnterpriseSSO(SignIn(id: "password", status: .needsFirstFactor, supportedFirstFactors: [Factor(strategy: .password)])))
        #expect(!requiresEnterpriseSSO(SignIn(id: "finished", status: .complete, supportedFirstFactors: [sso])))
        #expect(!requiresEnterpriseSSO(SignIn(id: "no-factors", status: .needsFirstFactor)))
    }

    @Test
    func aSignInThatRequiresSSOContinuesWithTheEmailItWasMatchedWith() {
        let ssoFor = { (email: String?) in Factor(strategy: .enterpriseSSO, safeIdentifier: email) }

        let identified = SignIn(id: "identified", status: .needsFirstFactor, identifier: " alice@example.com\n", supportedFirstFactors: [ssoFor("other@example.com")])
        let identifiedByFactor = SignIn(id: "factor", status: .needsFirstFactor, identifier: " ", supportedFirstFactors: [ssoFor(nil), ssoFor("bob@example.com")])

        #expect(enterpriseSSOEmail(for: identified) == "alice@example.com")
        #expect(enterpriseSSOEmail(for: identifiedByFactor) == "bob@example.com")
    }

    @Test
    func aSignInWithoutAnSSORequirementOrAnEmailIsNotHandedOff() {
        let sso = Factor(strategy: .enterpriseSSO)
        let emailCode = Factor(strategy: .emailCode, safeIdentifier: "carol@example.com")

        #expect(enterpriseSSOEmail(for: SignIn(id: "no-email", status: .needsFirstFactor, identifier: "  ", supportedFirstFactors: [sso, emailCode])) == nil)
        #expect(enterpriseSSOEmail(for: SignIn(id: "password", status: .needsFirstFactor, identifier: "dave@example.com", supportedFirstFactors: [Factor(strategy: .password)])) == nil)
        #expect(enterpriseSSOEmail(for: SignIn(id: "finished", status: .complete, identifier: "erin@example.com", supportedFirstFactors: [sso])) == nil)
    }

    @Test
    func failedAttemptsSayWhatWentWrongAndCancellationsSayNothing() throws {
        let unknownEmail = try Self.clerkError(code: Constants.Clerk.identifierNotFoundErrorCode, longMessage: "Couldn't find your account.")
        let refusedByProvider = try Self.clerkError(code: "enterprise_sso_user_attribute_missing", longMessage: "Your identity provider did not send an email address.")

        #expect(enterpriseSSOErrorMessage(for: unknownEmail) == Constants.Clerk.ssoUnavailableMessage)
        #expect(enterpriseSSOErrorMessage(for: refusedByProvider) == "Your identity provider did not send an email address.")
        #expect(enterpriseSSOErrorMessage(for: ASWebAuthenticationSessionError(.canceledLogin)) == nil)
    }

    private static func clerkError(code: String, longMessage: String) throws -> ClerkAPIError {
        let json = try JSONEncoder().encode(["code": code, "longMessage": longMessage])
        return try JSONDecoder().decode(ClerkAPIError.self, from: json)
    }
}
