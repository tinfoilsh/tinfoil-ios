import Foundation
import Security

/// The secret this device draws to scope a prompt cache at the model
/// enclaves. The chat service hashes it into the scope the gateway routes
/// model requests by, so nothing the gateway can derive from the caller's
/// credential tells which prompts share a cache. An account's devices share
/// the secret its stored profile holds, which the first device to read the
/// profile without one saves from its own; a turn sends this device's own
/// where the profile holds none or is not read. An account keeps this
/// device's in the keychain for as long as it is signed in here; a
/// signed-out caller's lasts the app's run, as the caller's chats do.
enum PromptCacheSecret {
    /// The profile field that holds the secret an account's devices share.
    static let profileField = "promptCacheSecret"

    private static let bytes = 32
    private static let hexDigits = Set("0123456789abcdef")
    private static let lock = NSLock()
    private static var anonymous: String?

    /// This device's own secret, 64 hex characters, or nil when none can be
    /// kept or the kept one cannot be read, in which case the chat service
    /// gives each chat whose turns send none a cache of its own.
    static func secret(userId: String?) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let userId else {
            if anonymous == nil { anonymous = make() }
            return anonymous
        }
        let key = Constants.Harness.promptCacheSecretKeyPrefix + userId
        let stored: String?
        do {
            stored = try KeychainHelper.shared.loadString(for: key)
        } catch {
            return nil
        }
        if let stored, isSecret(stored) { return stored }
        guard let secret = make(), (try? KeychainHelper.shared.save(secret, for: key)) != nil else { return nil }
        return secret
    }

    /// Forgets this device's secret for an account, as when the account is
    /// removed.
    static func forget(userId: String) {
        KeychainHelper.shared.delete(for: Constants.Harness.promptCacheSecretKeyPrefix + userId)
    }

    /// Whether a text has the form the chat service takes a secret in: 64
    /// lowercase hex characters.
    static func isSecret(_ text: String) -> Bool {
        text.count == bytes * 2 && text.allSatisfy(hexDigits.contains)
    }

    private static func make() -> String? {
        var random = [UInt8](repeating: 0, count: bytes)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { return nil }
        return Data(random).hexEncodedString()
    }
}
