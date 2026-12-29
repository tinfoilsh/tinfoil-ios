import Combine
import Foundation
import LocalAuthentication

@MainActor
final class AppLock: ObservableObject {
    static let shared = AppLock(defaults: .standard)

    @Published private(set) var enabled: Bool
    @Published private(set) var locked: Bool
    @Published private(set) var failure: String?
    @Published private(set) var hasOpened: Bool
    @Published private var attempt: LAContext?
    var authenticating: Bool { attempt != nil }

    private let defaults: UserDefaults
    private var promptOnActivation: Bool
    private let evaluate: (LAContext, String, @escaping @MainActor (Bool, Error?) -> Void) -> Void

    init(
        defaults: UserDefaults,
        evaluate: @escaping (LAContext, String, @escaping @MainActor (Bool, Error?) -> Void) -> Void = { context, reason, finish in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
                Task { @MainActor in finish(success, error) }
            }
        }
    ) {
        self.defaults = defaults
        self.evaluate = evaluate
        let required = defaults.bool(forKey: Constants.StorageKeys.Settings.appLock)
        enabled = required
        locked = required
        promptOnActivation = required
        hasOpened = !required
    }

    func background() {
        let pending = attempt
        attempt = nil
        pending?.invalidate()
        failure = nil
        locked = enabled
        promptOnActivation = enabled
    }

    func activate() {
        // The system prompt itself can deactivate and reactivate the scene.
        guard promptOnActivation else { return }
        promptOnActivation = false
        unlock()
    }

    func unlock() {
        guard locked else { return }
        authenticate(reason: Constants.Privacy.unlockReason) {
            self.hasOpened = true
            self.locked = false
        }
    }

    func setEnabled(_ value: Bool) {
        guard !locked, value != enabled else { return }
        authenticate(reason: Constants.Privacy.changeLockReason) {
            self.defaults.set(value, forKey: Constants.StorageKeys.Settings.appLock)
            self.enabled = value
        }
    }

    private func authenticate(reason: String, success: @escaping () -> Void) {
        guard attempt == nil else { return }
        failure = nil
        let context = LAContext()
        attempt = context
        evaluate(context, reason) { [weak self] verified, error in
            guard let self, self.attempt === context else { return }
            self.attempt = nil
            if verified {
                success()
            } else {
                switch (error as? LAError)?.code {
                case .userCancel, .systemCancel, .appCancel: break
                case .passcodeNotSet: self.failure = Constants.Privacy.needsPasscode
                default: self.failure = Constants.Privacy.authenticationFailed
                }
            }
        }
    }
}
