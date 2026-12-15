//
//  AuthenticationHelpers.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.

import AuthenticationServices
import SwiftUI
import ClerkKit
import TinfoilIcons

// MARK: - Error Banner

struct AuthErrorBanner: View {
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Image(tinfoil: .warning)
                .font(.system(size: 14))
                .foregroundColor(.red)

            Text(message)
                .font(.caption)
                .foregroundColor(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.red.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.red.opacity(0.2), lineWidth: 1)
        )
    }
}

// MARK: - Helper Functions

/// Whether the error represents the user backing out of an authentication
/// prompt (browser sheet or Apple sign-in), which should not surface an error.
func isUserCancellation(_ error: Error) -> Bool {
  if error is CancellationError {
    return true
  }
  let nsError = error as NSError
  if nsError.domain == ASWebAuthenticationSessionError.errorDomain,
     nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
    return true
  }
  if nsError.domain == ASAuthorizationError.errorDomain,
     nsError.code == ASAuthorizationError.canceled.rawValue {
    return true
  }
  return false
}

func isIdentifierNotFoundError(_ error: Error) -> Bool {
  (error as? ClerkAPIError)?.code == Constants.Clerk.identifierNotFoundErrorCode
}

func isInvalidStrategyError(_ error: Error) -> Bool {
  (error as? ClerkAPIError)?.code == Constants.Clerk.invalidStrategyErrorCode
}

/// Whether the sign-in waits for a second factor, including the code Clerk
/// asks a device it does not trust yet for.
func needsSecondFactorStep(_ signIn: SignIn) -> Bool {
  signIn.status == .needsSecondFactor || signIn.status == .needsClientTrust
}

/// Whether the sign-in can only be finished through the identity provider of
/// the user's organization.
func requiresEnterpriseSSO(_ signIn: SignIn) -> Bool {
  signIn.status == .needsFirstFactor
    && signIn.supportedFirstFactors?.contains { $0.strategy == .enterpriseSSO } == true
}

func requiresEnterpriseSSO(_ signUp: SignUp) -> Bool {
  signUp.status == .missingRequirements && signUp.missingFields.contains(.enterpriseSSO)
}

/// The work email a sign-in that requires enterprise SSO was matched to the
/// user's organization with, or nil when it does not require SSO or carries
/// no email to continue with.
func enterpriseSSOEmail(for signIn: SignIn) -> String? {
  guard requiresEnterpriseSSO(signIn) else {
    return nil
  }
  let ssoIdentifiers = signIn.supportedFirstFactors?
    .filter { $0.strategy == .enterpriseSSO }
    .map(\.safeIdentifier) ?? []
  return ([signIn.identifier] + ssoIdentifiers)
    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
    .first { !$0.isEmpty }
}

func enterpriseSSOEmail(for signUp: SignUp) -> String? {
  guard requiresEnterpriseSSO(signUp),
        let trimmedEmail = signUp.emailAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
        !trimmedEmail.isEmpty else {
    return nil
  }
  return trimmedEmail
}

enum SocialSignInAction: Equatable {
  case continueSignInWithEnterpriseSSO(SignIn, email: String?)
  case continueSignUpWithEnterpriseSSO(email: String)
  case requireEnterpriseSSO
  case handleResult
}

func socialSignInAction(for result: TransferFlowResult) -> SocialSignInAction {
  switch result {
  case .signIn(let signIn):
    guard requiresEnterpriseSSO(signIn) else {
      return .handleResult
    }
    return .continueSignInWithEnterpriseSSO(signIn, email: enterpriseSSOEmail(for: signIn))
  case .signUp(let signUp):
    guard requiresEnterpriseSSO(signUp) else {
      return .handleResult
    }
    guard let workEmail = enterpriseSSOEmail(for: signUp) else {
      return .requireEnterpriseSSO
    }
    return .continueSignUpWithEnterpriseSSO(email: workEmail)
  }
}

func authenticateEnterpriseSSO(
  emailAddress: String,
  signIn: (String) async throws -> TransferFlowResult,
  signUp: (String) async throws -> TransferFlowResult
) async throws -> TransferFlowResult {
  do {
    return try await signIn(emailAddress)
  } catch {
    guard isIdentifierNotFoundError(error) else {
      throw error
    }
    return try await signUp(emailAddress)
  }
}

/// The message for a failed enterprise SSO attempt, or nil when the user
/// backed out of it.
func enterpriseSSOErrorMessage(for error: Error) -> String? {
  if isUserCancellation(error) {
    return nil
  }
  if let clerkError = error as? ClerkAPIError,
     Constants.Clerk.ssoUnavailableErrorCodes.contains(clerkError.code) {
    return Constants.Clerk.ssoUnavailableMessage
  }
  return handleAuthError(error)
}

/// Handle authentication errors and provide user-friendly messages
func handleAuthError(_ error: Error) -> String {
  let nsError = error as NSError
  
  if nsError.domain == NSURLErrorDomain {
    switch nsError.code {
    case NSURLErrorNotConnectedToInternet:
      return "Please check your internet connection and try again."
    case NSURLErrorTimedOut:
      return "The connection timed out. Please try again."
    case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost:
      return "Unable to connect to authentication service. Please try again later."
    default:
      return "Network error: \(nsError.localizedDescription)"
    }
  } else {
    return nsError.localizedDescription
  }
}

// MARK: - Custom TextField to Avoid Constraint Conflicts

final class AdaptiveBorderTextField: UITextField {
    override init(frame: CGRect) {
        super.init(frame: frame)
        configureBorderAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureBorderAppearance()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateBorderColor()
    }

    private func configureBorderAppearance() {
        updateBorderColor()
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitAccessibilityContrast.self,
            UITraitUserInterfaceLevel.self
        ]) { (textField: AdaptiveBorderTextField, _: UITraitCollection) in
            textField.updateBorderColor()
        }
    }

    private func updateBorderColor() {
        layer.borderColor = UIColor.systemGray4.resolvedColor(with: traitCollection).cgColor
    }
}

struct UIKitTextField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var keyboardType: UIKeyboardType
    var isSecure: Bool
    var autocapitalizationType: UITextAutocapitalizationType
    var textContentType: UITextContentType?

    init(text: Binding<String>, placeholder: String, keyboardType: UIKeyboardType = .default, isSecure: Bool = false, autocapitalizationType: UITextAutocapitalizationType = .none, textContentType: UITextContentType? = nil) {
        self._text = text
        self.placeholder = placeholder
        self.keyboardType = keyboardType
        self.isSecure = isSecure
        self.autocapitalizationType = autocapitalizationType
        self.textContentType = textContentType
    }

    func makeUIView(context: Context) -> UITextField {
        let textField = AdaptiveBorderTextField()
        textField.delegate = context.coordinator
        textField.placeholder = placeholder
        textField.accessibilityLabel = placeholder
        textField.keyboardType = keyboardType
        textField.isSecureTextEntry = isSecure
        textField.textColor = .label
        textField.backgroundColor = .systemBackground
        textField.layer.cornerRadius = 8
        textField.layer.borderWidth = 1
        textField.autocapitalizationType = autocapitalizationType
        textField.autocorrectionType = .no
        textField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: textField.frame.height))
        textField.leftViewMode = .always
        textField.clearButtonMode = .whileEditing
        textField.textContentType = textContentType

        return textField
    }
    
    func updateUIView(_ uiView: UITextField, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }
    
    class Coordinator: NSObject, UITextFieldDelegate {
        @Binding var text: String
        
        init(text: Binding<String>) {
            self._text = text
        }
        
        func textFieldDidChangeSelection(_ textField: UITextField) {
            text = textField.text ?? ""
        }
    }
}
