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
        let missingConnection = try Self.clerkError(code: Constants.Clerk.enterpriseSSOSignUpConnectionMissingErrorCode, longMessage: "No enterprise SSO connection found.")
        let refusedByProvider = try Self.clerkError(code: "enterprise_sso_user_attribute_missing", longMessage: "Your identity provider did not send an email address.")

        #expect(enterpriseSSOErrorMessage(for: unknownEmail) == Constants.Clerk.ssoUnavailableMessage)
        #expect(enterpriseSSOErrorMessage(for: missingConnection) == Constants.Clerk.ssoUnavailableMessage)
        #expect(enterpriseSSOErrorMessage(for: refusedByProvider) == "Your identity provider did not send an email address.")
        #expect(enterpriseSSOErrorMessage(for: ASWebAuthenticationSessionError(.canceledLogin)) == nil)
    }

    @Test
    func onlyAnIncompleteSignUpMissingEnterpriseSSORequiresIt() {
        let ssoSignUp = Self.signUp(status: .missingRequirements, missingFields: [.enterpriseSSO, .legalAccepted], emailAddress: " alice@example.com ")
        let legalOnly = Self.signUp(status: .missingRequirements, missingFields: [.legalAccepted], emailAddress: "bob@example.com")
        let completed = Self.signUp(status: .complete, missingFields: [.enterpriseSSO], emailAddress: "carol@example.com")
        let abandoned = Self.signUp(status: .abandoned, missingFields: [.enterpriseSSO], emailAddress: "dave@example.com")

        #expect(requiresEnterpriseSSO(ssoSignUp))
        #expect(enterpriseSSOEmail(for: ssoSignUp) == "alice@example.com")
        #expect(!requiresEnterpriseSSO(legalOnly))
        #expect(enterpriseSSOEmail(for: legalOnly) == nil)
        #expect(!requiresEnterpriseSSO(completed))
        #expect(!requiresEnterpriseSSO(abandoned))
    }

    @Test
    func socialSignInHandsOffBothSignInAndSignUpEnterpriseSSOAttempts() {
        let ssoFactor = Factor(strategy: .enterpriseSSO)
        let ssoSignInWithoutEmail = SignIn(id: "sso-no-email", status: .needsFirstFactor, supportedFirstFactors: [ssoFactor])
        let ssoSignInWithEmail = SignIn(id: "sso-email", status: .needsFirstFactor, identifier: "alice@example.com", supportedFirstFactors: [ssoFactor])
        let completeSignIn = SignIn(id: "complete", status: .complete)
        let ssoSignUpWithEmail = Self.signUp(status: .missingRequirements, missingFields: [.enterpriseSSO, .legalAccepted], emailAddress: " new@example.com ")
        let ssoSignUpWithoutEmail = Self.signUp(status: .missingRequirements, missingFields: [.enterpriseSSO], emailAddress: "  ")
        let legalSignUp = Self.signUp(status: .missingRequirements, missingFields: [.legalAccepted], emailAddress: "normal@example.com")

        #expect(socialSignInAction(for: .signIn(ssoSignInWithoutEmail)) == .continueSignInWithEnterpriseSSO(ssoSignInWithoutEmail, email: nil))
        #expect(socialSignInAction(for: .signIn(ssoSignInWithEmail)) == .continueSignInWithEnterpriseSSO(ssoSignInWithEmail, email: "alice@example.com"))
        #expect(socialSignInAction(for: .signIn(completeSignIn)) == .handleResult)
        #expect(socialSignInAction(for: .signUp(ssoSignUpWithEmail)) == .continueSignUpWithEnterpriseSSO(email: "new@example.com"))
        #expect(socialSignInAction(for: .signUp(ssoSignUpWithoutEmail)) == .requireEnterpriseSSO)
        #expect(socialSignInAction(for: .signUp(legalSignUp)) == .handleResult)
    }

    @Test
    func enterpriseSSOFallsBackToSignUpOnlyWhenIdentifierIsNotFound() async throws {
        let expectedSignUp = Self.signUp(status: .missingRequirements, missingFields: [.legalAccepted], emailAddress: "new@example.com")
        var signUpCalledWith: String?
        let fallbackResult = try await authenticateEnterpriseSSO(
            emailAddress: "new@example.com",
            signIn: { _ in
                throw try Self.clerkError(code: Constants.Clerk.identifierNotFoundErrorCode, longMessage: "Couldn't find your account.")
            },
            signUp: { email in
                signUpCalledWith = email
                return .signUp(expectedSignUp)
            }
        )
        #expect(signUpCalledWith == "new@example.com")
        guard case .signUp(let returnedSignUp) = fallbackResult else {
            Issue.record("Expected sign-up fallback result")
            return
        }
        #expect(returnedSignUp == expectedSignUp)

        var invalidStrategySignUpCalled = false
        do {
            _ = try await authenticateEnterpriseSSO(
                emailAddress: "existing@example.com",
                signIn: { _ in
                    throw try Self.clerkError(code: Constants.Clerk.invalidStrategyErrorCode, longMessage: "Invalid strategy.")
                },
                signUp: { _ in
                    invalidStrategySignUpCalled = true
                    return .signUp(expectedSignUp)
                }
            )
            Issue.record("Expected invalid strategy error to propagate")
        } catch {
            #expect(!invalidStrategySignUpCalled)
            #expect(enterpriseSSOErrorMessage(for: error) == Constants.Clerk.ssoUnavailableMessage)
        }

        do {
            _ = try await authenticateEnterpriseSSO(
                emailAddress: "no-sso@example.com",
                signIn: { _ in
                    throw try Self.clerkError(code: Constants.Clerk.identifierNotFoundErrorCode, longMessage: "Couldn't find your account.")
                },
                signUp: { _ in
                    throw try Self.clerkError(code: Constants.Clerk.enterpriseSSOSignUpConnectionMissingErrorCode, longMessage: "No connection.")
                }
            )
            Issue.record("Expected missing connection error to propagate")
        } catch {
            #expect(enterpriseSSOErrorMessage(for: error) == Constants.Clerk.ssoUnavailableMessage)
        }
    }

    private static func signUp(
        status: SignUp.Status,
        missingFields: [SignUp.Field],
        unverifiedFields: [SignUp.Field] = [],
        optionalFields: [SignUp.Field] = [],
        emailAddress: String? = nil,
        passwordEnabled: Bool = false
    ) -> SignUp {
        SignUp(
            id: "signup-test",
            status: status,
            requiredFields: missingFields,
            optionalFields: optionalFields,
            missingFields: missingFields,
            unverifiedFields: unverifiedFields,
            verifications: [:],
            emailAddress: emailAddress,
            passwordEnabled: passwordEnabled,
            abandonAt: .distantFuture
        )
    }

    private static func clerkError(code: String, longMessage: String) throws -> ClerkAPIError {
        let json = try JSONEncoder().encode(["code": code, "longMessage": longMessage])
        return try JSONDecoder().decode(ClerkAPIError.self, from: json)
    }
}
