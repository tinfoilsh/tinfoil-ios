//
//  EncryptionService.swift
//  TinfoilChat
//
//  Encryption service for end-to-end encryption of chat data
//

import Foundation
import CryptoKit
import OSLog
import Security

/// Represents encrypted data with initialization vector
struct EncryptedData: Codable {
    let iv: String  // Base64 encoded initialization vector
    let data: String  // Base64 encoded encrypted data
}

/// A key a start fresh replaced, with when it was retired. It opens nothing
/// the account stores now, and is kept only for the user to copy.
struct RetiredKey: Codable, Equatable, Identifiable {
    let key: String
    let retiredAt: Date

    var id: String { key }
}

/// Keeps the account's content key, and the keys it replaced, in the
/// Keychain. The key is stored with the account it belongs to, and is used
/// only while that account is the one bound. Each of the account's
/// workspaces keeps a key of its own, apart from the others'.
class EncryptionService: ObservableObject, @unchecked Sendable {
    static let shared = EncryptionService()
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Keys")
    static let defaultKeychainService = "sh.tinfoil.chat"

    private let keychainKey = "sh.tinfoil.encryptionKey"
    private let keychainService: String
    private let keychainHistoryKey = "key_history"
    /// Where the id of the stored key the registry refused is kept, beside
    /// the key, which outlives the app as it does.
    private let keychainRefusedKey = "key_refused"
    private let keychainRetiredKey = "key_retired"
    private let encryptionKeySetupFlagKey = Constants.StorageKeys.Secret.encryptionKeySetUp
    private let unownedKeyClaimKey = Constants.StorageKeys.Secret.encryptionKeyClaim
    private let defaults: UserDefaults
    private let keychainLock = NSLock()

    /// The signed-in account, whose key alone is read and stored.
    private var _owner: String?
    /// The organization whose workspace's key is bound, or nil for the
    /// personal workspace's.
    private var _workspace: String?

    /// Where a workspace keeps its key, the keys it replaced, and whether it
    /// set one up. The personal workspace keeps the names it always had.
    private struct KeyNames {
        let key: String
        let history: String
        let setUp: String
        let refused: String
        let retired: String
    }

    /// The retired keys of a workspace, stored with the account they belong
    /// to as they outlive the key that records it.
    private struct StoredRetiredKeys: Codable {
        let owner: String
        let keys: [RetiredKey]
    }

    private func names(_ workspace: String?) -> KeyNames {
        KeyNames(
            key: ChatWorkspaceStore.scoped(keychainKey, workspace: workspace),
            history: ChatWorkspaceStore.scoped(keychainHistoryKey, workspace: workspace),
            setUp: ChatWorkspaceStore.scoped(encryptionKeySetupFlagKey, workspace: workspace),
            refused: ChatWorkspaceStore.scoped(keychainRefusedKey, workspace: workspace),
            retired: ChatWorkspaceStore.scoped(keychainRetiredKey, workspace: workspace)
        )
    }

    /// The names of the bound workspace's key.
    private var boundNames: KeyNames {
        names(keychainLock.withLock { _workspace })
    }

    /// Primary key staged in memory but not yet written to the Keychain.
    /// Set by `setKey(_:persist:)` with `persist: false` so the registry
    /// checks the new key while the Keychain still holds the previous one.
    /// Committed by `persistCurrentKeyState()` only after the registry
    /// accepts it, or dropped by `discardStagedKeyState()` on failure.
    private var _stagedPrimaryKey: String?

    private var stagedPrimaryKey: String? {
        get { keychainLock.withLock { _stagedPrimaryKey } }
        set { keychainLock.withLock { _stagedPrimaryKey = newValue } }
    }

    /// The id of the stored key the registry refused, for this session,
    /// where the Keychain could not keep the refusal.
    private var _sessionRefusedKeyId: String?
    private var sessionRefusedKeyId: String? {
        get { keychainLock.withLock { _sessionRefusedKeyId } }
        set { keychainLock.withLock { _sessionRefusedKeyId = newValue } }
    }

    /// Where the refusal of a stored key is kept: in the Keychain, beside
    /// the key, unless a test keeps it elsewhere.
    private let refusedKeys: RefusedKeyStore

    /// Where retired keys are kept: in the Keychain, beside the key, unless
    /// a test keeps them elsewhere.
    private let retiredKeyStore: KeychainStore

    init(
        keychainService: String = EncryptionService.defaultKeychainService,
        defaults: UserDefaults = .standard,
        refusedKeys: RefusedKeyStore? = nil,
        retiredKeyStore: KeychainStore = KeychainHelper.shared
    ) {
        self.keychainService = keychainService
        self.defaults = defaults
        self.refusedKeys = refusedKeys ?? KeychainRefusedKeyStore(service: keychainService)
        self.retiredKeyStore = retiredKeyStore
    }

    // MARK: - Account

    /// Binds the key to the signed-in account, or to none when signed out,
    /// in the given organization's workspace or the personal one. A key
    /// stored for another account, or for none, is removed: keychain
    /// items outlive the app, so a key that records no account may be one
    /// a deleted install kept for someone else. The key an older version
    /// kept on this install records its account through
    /// `claimUnownedKey(for:)` first. Binding a workspace leaves every other
    /// workspace's key as it is.
    func bind(userId: String?, workspace: String? = nil) {
        stagedPrimaryKey = nil
        sessionRefusedKeyId = nil
        // A workspace no organization's id names keeps no key: nothing is
        // read or stored for it.
        let validWorkspace = workspace.map(ChatWorkspace.isOrganizationId) ?? true
        keychainLock.withLock {
            _owner = validWorkspace ? userId : nil
            _workspace = userId == nil ? nil : workspace
        }
        guard let userId, validWorkspace else { return }
        completeUnownedKeyClaim()
        removeRetiredKeysOfOthers(than: userId)
        let stored: StoredKey?
        do {
            stored = try loadStoredKey(account: boundNames.key)
        } catch {
            Self.logger.error("Failed to read the encryption key's account: \(error, privacy: .private)")
            return
        }
        guard let stored else {
            // The keys a key replaced record no account, so without that key
            // they may be another account's.
            let status = deleteKeyHistoryFromKeychain(boundNames.history)
            if status != errSecSuccess, status != errSecItemNotFound {
                Self.logger.error("Failed to remove replaced keys without their key: \(status, privacy: .public)")
            }
            return
        }
        guard stored.owner != userId else { return }
        clearKey()
    }

    /// Records the account of a key stored before keys recorded their
    /// account. Only this install's own record of who was signed in under
    /// the older version may name it. The claim waits in the defaults,
    /// which go with the app, until the keychain can be read, as it cannot
    /// while the device is locked; binding an account completes it first.
    func claimUnownedKey(for userId: String) {
        defaults.set(userId, forKey: unownedKeyClaimKey)
        completeUnownedKeyClaim()
    }

    private func completeUnownedKeyClaim() {
        guard let claimant = defaults.string(forKey: unownedKeyClaimKey) else { return }
        let stored: StoredKey?
        do {
            stored = try loadStoredKey(account: keychainKey)
        } catch {
            Self.logger.error("Failed to read the encryption key's account: \(error, privacy: .private)")
            return
        }
        if let stored, stored.owner == nil {
            let status = SecItemUpdate(
                itemQuery(account: keychainKey) as CFDictionary,
                [kSecAttrGeneric as String: Data(claimant.utf8)] as CFDictionary
            )
            guard status == errSecSuccess else {
                Self.logger.error("Failed to record the encryption key's account: \(status, privacy: .public)")
                return
            }
        }
        defaults.removeObject(forKey: unownedKeyClaimKey)
    }

    // MARK: - Key Generation and Management

    /// Generate a new encryption key
    func generateKey() -> String {
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }

        // Convert to alphanumeric format with key_ prefix (matching React format)
        return "key_" + bytesToAlphanumeric(keyData)
    }

    /// Initialize with existing key (does NOT generate new keys)
    func initialize() async throws -> String {
        // Check if we have a stored key in Keychain
        guard let storedKey = try loadCurrentKey() else {
            throw EncryptionError.keyNotInitialized
        }

        try await setKey(storedKey)
        return storedKey
    }

    /// Set encryption key from alphanumeric string.
    ///
    /// When `persist` is false the key is staged in memory (so the
    /// registry requests and `getKey()` use it) but not written to the
    /// Keychain. Callers must follow up with `persistCurrentKeyState()`
    /// once the registry accepts the key, or `discardStagedKeyState()` to
    /// roll back.
    ///
    /// The replaced key joins the history, unless `retiringReplaced`,
    /// which retires it and every older one, as a start-fresh does once the
    /// registry deleted the rows they sealed.
    func setKey(_ keyString: String, persist: Bool = true, retiringReplaced: Bool = false) async throws {
        let (normalizedKey, _) = try normalizeKeyInput(keyString)

        guard persist else {
            stagedPrimaryKey = normalizedKey
            return
        }

        try store(normalizedKey, retiringReplaced: retiringReplaced)
        stagedPrimaryKey = nil
    }
    
    /// Get current encryption key as alphanumeric string, or nil when none
    /// is set or the Keychain cannot be read.
    func getKey() -> String? {
        return stagedPrimaryKey ?? (try? loadCurrentKey())
    }

    /// Check if an encryption key exists in the keychain
    /// Returns true if key exists OR if we previously set up a key (to handle temporary keychain failures)
    func hasEncryptionKey() -> Bool {
        if let stored = try? loadKeyFromKeychain(), let refused = try? refused(stored) {
            return !refused
        }
        return defaults.bool(forKey: boundNames.setUp)
    }

    /// Get the primary key and all alternative (fallback) keys as a bundle.
    /// Used by passkey backup to snapshot the full key state for encryption.
    ///
    /// The primary is the stored one even where the registry refused it, so
    /// a snapshot put back keeps that key and the keys it replaced.
    func getAllKeys() throws -> (primary: String?, alternatives: [String]) {
        return (primary: try loadKeyFromKeychain(), alternatives: try loadKeyHistory())
    }

    /// Return the raw 32-byte CEK for the primary key. Throws when no
    /// primary key is loaded. The chat service expects the raw CEK,
    /// base64-encoded, with every request about stored chats.
    func getKeyBytesOrThrow() throws -> Data {
        guard let key = try stagedPrimaryKey ?? loadCurrentKey() else {
            throw EncryptionError.keyNotInitialized
        }
        let (_, bytes) = try normalizeKeyInput(key)
        return bytes
    }

    /// Decode an arbitrary `key_xxx` alphanumeric string to its raw
    /// bytes. Used by the migration-sweep path which iterates over the
    /// primary + every alternative key.
    func getAlternativeKeyBytes(_ key: String) throws -> Data {
        let (_, bytes) = try normalizeKeyInput(key)
        return bytes
    }

    /// Set the primary key from a CEK provided as raw 32 bytes, e.g. one
    /// freshly generated or recovered from a passkey bundle. Encodes the
    /// bytes back into the alphanumeric keychain format so the rest of the
    /// app keeps working unchanged.
    func setKeyBytes(_ bytes: Data, retiringReplaced: Bool = false) async throws {
        try await setKey(encodeKeyFromBytes(bytes), retiringReplaced: retiringReplaced)
    }

    /// Encode raw CEK bytes into the canonical `key_<base36>` string
    /// the rest of the app stores and compares. Mirrors the webapp's
    /// `encodeKeyFromBytes`.
    func encodeKeyFromBytes(_ bytes: Data) -> String {
        return "key_" + bytesToAlphanumeric(bytes)
    }

    /// Replace the full key bundle exactly, preserving only the provided primary and fallback keys.
    func replaceKeyBundle(primary: String?, alternatives: [String]) throws {
        if let primary {
            let (normalizedPrimary, _) = try normalizeKeyInput(primary)
            try saveKeyToKeychain(normalizedPrimary)

            let normalizedAlternatives = alternatives.compactMap { key -> String? in
                guard key != normalizedPrimary else { return nil }
                return try? normalizeKeyInput(key).0
            }

            var seenAlternatives = Set<String>()
            let deduplicatedAlternatives = normalizedAlternatives.filter {
                seenAlternatives.insert($0).inserted
            }
            try saveKeyHistory(deduplicatedAlternatives)
            return
        }

        clearKey()
    }

    /// Commit a key staged via `setKey(_:persist:false)` to the Keychain.
    /// No-op when nothing is staged. Call this only after the registry has
    /// accepted the key. `retiringReplaced` is as for `setKey`.
    func persistCurrentKeyState(retiringReplaced: Bool = false) throws {
        guard let staged = stagedPrimaryKey else { return }

        try store(staged, retiringReplaced: retiringReplaced)

        stagedPrimaryKey = nil
    }

    /// Drop the keys the primary replaced, once no row sealed under one
    /// remains.
    func clearKeyHistory() throws {
        try saveKeyHistory([])
    }

    /// Drop a staged key without persisting it, so the persisted Keychain
    /// key is the active one again.
    func discardStagedKeyState() {
        stagedPrimaryKey = nil
    }

    // MARK: - Retired Keys

    /// The keys retired on this device for the bound account and workspace,
    /// the last retired first; none where they cannot be read.
    func retiredKeys() -> [RetiredKey] {
        do {
            return try loadRetiredKeys()
        } catch {
            Self.logger.error("Failed to read the retired encryption keys: \(error, privacy: .private)")
            return []
        }
    }

    /// Whether signing out would remove retired keys of any workspace. Keys
    /// that cannot be looked for may be there.
    var hasRetiredKeysOnDevice: Bool {
        do {
            let workspacePrefix = keychainRetiredKey + Constants.Workspaces.storageSeparator
            return try retiredKeyStore.keys(service: keychainService).contains { $0 == keychainRetiredKey || $0.hasPrefix(workspacePrefix) }
        } catch {
            Self.logger.error("Failed to look for retired encryption keys: \(error, privacy: .private)")
            return true
        }
    }

    /// Retires the stored key and the keys it replaced, once a start fresh
    /// on another device deleted the rows they sealed. They are kept as
    /// retired first, so a failure leaves the stored key in place. A staged
    /// key stays staged.
    func retireStoredKeys() throws {
        let stored = try getAllKeys()
        guard let primary = stored.primary else { return }
        try addRetiredKeys([primary] + stored.alternatives)
        let slot = boundNames
        try saveKeyHistory([])
        let status = deleteKeyFromKeychain(slot.key)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
        defaults.removeObject(forKey: slot.setUp)
    }

    /// Removes a retired key from this device for good.
    func deleteRetiredKey(_ key: String) throws {
        try saveRetiredKeys(loadRetiredKeys().filter { $0.key != key })
    }

    private func addRetiredKeys(_ keys: [String]) throws {
        let kept = try loadRetiredKeys()
        let retiredAt = Date()
        let added = keys.filter { key in !kept.contains { $0.key == key } }
        guard !added.isEmpty else { return }
        try saveRetiredKeys(added.map { RetiredKey(key: $0, retiredAt: retiredAt) } + kept)
    }

    private func loadRetiredKeys() throws -> [RetiredKey] {
        guard let owner = keychainLock.withLock({ _owner }),
              let stored = try loadStoredRetiredKeys(), stored.owner == owner else { return [] }
        return stored.keys
    }

    private func loadStoredRetiredKeys() throws -> StoredRetiredKeys? {
        guard let data = try retiredKeyStore.load(for: boundNames.retired, service: keychainService) else { return nil }
        // The decoder's own error may quote what it read, which is a key.
        guard let stored = try? JSONDecoder().decode(StoredRetiredKeys.self, from: data) else {
            throw KeychainError.failed(errSecDecode)
        }
        return stored
    }

    private func saveRetiredKeys(_ keys: [RetiredKey]) throws {
        guard let owner = keychainLock.withLock({ _owner }) else { throw EncryptionError.noAccount }
        let account = boundNames.retired
        guard !keys.isEmpty else {
            guard retiredKeyStore.delete(for: account, service: keychainService) else {
                throw KeychainError.failed(errSecIO)
            }
            return
        }
        try retiredKeyStore.save(JSONEncoder().encode(StoredRetiredKeys(owner: owner, keys: keys)), for: account, service: keychainService)
    }

    /// Removes retired keys another account left in the bound workspace's
    /// slot, as binding does its key.
    private func removeRetiredKeysOfOthers(than userId: String) {
        do {
            guard let stored = try loadStoredRetiredKeys(), stored.owner != userId else { return }
            try saveRetiredKeys([])
        } catch {
            Self.logger.error("Failed to check the retired encryption keys' account: \(error, privacy: .private)")
        }
    }

    /// The id of the stored key, one the registry refused included, or nil
    /// where none is stored or it cannot be read. A staged key is not held
    /// yet, and is not the one named.
    func storedKeyId() -> String? {
        (try? loadKeyFromKeychain()).flatMap(keyId(of:))
    }

    /// Records that the registry refused `key`, where it is still the stored
    /// key. The key stays stored with the keys it replaced, as the only copy
    /// of a key that may still open older chats, but is no longer the
    /// current key: nothing reads it as the key, and a key the user enters
    /// takes its place. Returns whether it was recorded.
    @discardableResult
    func markRefused(_ key: String) -> Bool {
        guard let stored = try? loadKeyFromKeychain(), stored == key, let keyId = keyId(of: key) else { return false }
        do {
            try saveRefusedKeyId(keyId)
        } catch {
            // The key is refused all the same, for as long as the app runs.
            Self.logger.error("Failed to record the refused encryption key: \(error, privacy: .private)")
            sessionRefusedKeyId = keyId
        }
        return true
    }

    /// Whether the registry refused `key` as the stored key. A refusal that
    /// cannot be read counts as one, so a refused key is never taken for the
    /// current key.
    func isRefused(_ key: String) -> Bool {
        do {
            return try refused(key)
        } catch {
            Self.logger.error("Failed to read the refused encryption key: \(error, privacy: .private)")
            return true
        }
    }

    /// Whether the registry refused `key`, as this session or the Keychain
    /// records; throws where the Keychain's record cannot be read.
    private func refused(_ key: String) throws -> Bool {
        guard let id = keyId(of: key) else { return false }
        if id == sessionRefusedKeyId { return true }
        return try loadRefusedKeyId() == id
    }

    private func keyId(of key: String) -> String? {
        guard let bytes = try? normalizeKeyInput(key).1 else { return nil }
        return try? ContentKeyBundle.deriveKeyIdHex(cek: bytes)
    }

    /// Remove the encryption key and the keys it replaced. Returns whether
    /// both are gone; a failure is logged. Retired keys stay, as this also
    /// undoes a key that could not be put in place.
    @discardableResult
    func clearKey() -> Bool {
        stagedPrimaryKey = nil
        sessionRefusedKeyId = nil
        let workspace = keychainLock.withLock { _workspace }
        if workspace == nil { defaults.removeObject(forKey: unownedKeyClaimKey) }
        return clear(names(workspace))
    }

    /// Remove an organization's workspace's key and the keys it replaced,
    /// whichever workspace is bound, as when the account signs out.
    @discardableResult
    func clearKey(workspace: String) -> Bool {
        guard ChatWorkspace.isOrganizationId(workspace) else { return false }
        if keychainLock.withLock({ _workspace }) == workspace {
            stagedPrimaryKey = nil
            sessionRefusedKeyId = nil
        }
        let slot = names(workspace)
        let retiredCleared = retiredKeyStore.delete(for: slot.retired, service: keychainService)
        if !retiredCleared { Self.logger.error("Failed to remove the retired encryption keys") }
        return clear(slot) && retiredCleared
    }

    /// Remove every content key this device keeps, with the keys each
    /// replaced, of every account and workspace, whichever is bound, as when
    /// the account signs out. The keychain service holds nothing else.
    /// Returns whether all are gone; a failure is logged.
    @discardableResult
    func clearAllKeys() -> Bool {
        stagedPrimaryKey = nil
        sessionRefusedKeyId = nil
        let status = SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
        ] as CFDictionary)
        let workspaceSetUpPrefix = encryptionKeySetupFlagKey + Constants.Workspaces.storageSeparator
        for key in defaults.dictionaryRepresentation().keys where key == encryptionKeySetupFlagKey || key.hasPrefix(workspaceSetUpPrefix) {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: unownedKeyClaimKey)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            Self.logger.error("Failed to remove the encryption keys from the keychain: \(status, privacy: .public)")
            return false
        }
        return true
    }

    private func clear(_ slot: KeyNames) -> Bool {
        let keyStatus = deleteKeyFromKeychain(slot.key)
        let historyStatus = deleteKeyHistoryFromKeychain(slot.history)
        var refusalCleared = true
        do {
            try refusedKeys.save(nil, account: slot.refused)
        } catch {
            refusalCleared = false
            Self.logger.error("Failed to remove the refused encryption key: \(error, privacy: .private)")
        }
        defaults.removeObject(forKey: slot.setUp)
        let failures = [keyStatus, historyStatus].filter { $0 != errSecSuccess && $0 != errSecItemNotFound }
        for status in failures {
            Self.logger.error("Failed to remove the encryption key from the keychain: \(status, privacy: .public)")
        }
        return failures.isEmpty && refusalCleared
    }
    
    // MARK: - Helper Methods

    private func normalizeKeyInput(_ keyString: String) throws -> (String, Data) {
        guard keyString.hasPrefix("key_") else {
            throw EncryptionError.invalidKeyFormat
        }

        let processedKey = String(keyString.dropFirst(4))
        let allowedCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        if processedKey.rangeOfCharacter(from: allowedCharacters.inverted) != nil {
            throw EncryptionError.invalidKeyCharacters
        }

        let keyData = try alphanumericToBytes(processedKey)
        guard keyData.count == ContentKeyBundle.cekByteCount else {
            throw EncryptionError.invalidKeyLength
        }
        let normalizedKey = "key_" + processedKey
        return (normalizedKey, keyData)
    }

    private func store(_ key: String, retiringReplaced: Bool) throws {
        let previousKey = try loadKeyFromKeychain()
        // A refused key stored again is one the registry took since. Another
        // key leaves the refusal, which a refused key put back keeps. The
        // refusal goes first, so a failure leaves the key unstored.
        if try refused(key) {
            try saveRefusedKeyId(nil)
            sessionRefusedKeyId = nil
        }
        // The replaced keys are kept as retired first, so a failure leaves
        // them stored as they were.
        if retiringReplaced {
            let replaced = [previousKey].compactMap { $0 } + (try loadKeyHistory())
            try addRetiredKeys(replaced.filter { $0 != key })
        }
        try saveKeyToKeychain(key)
        if retiringReplaced {
            try saveKeyHistory([])
        } else {
            try updateKeyHistory(withNewKey: key, previousKey: previousKey)
        }
    }

    private func updateKeyHistory(withNewKey newKey: String, previousKey: String?) throws {
        var history = try loadKeyHistory()

        // Remove any existing occurrences of the current default key
        history.removeAll { $0 == newKey }

        if let previousKey = previousKey, previousKey != newKey {
            // Move previous key to the front to preserve recency ordering
            history.removeAll { $0 == previousKey }
            history.insert(previousKey, at: 0)
        }

        try saveKeyHistory(history)
    }

    /// The replaced keys, newest first; none when no history is stored.
    /// Throws when the Keychain cannot be read, as while the device is
    /// locked.
    private func loadKeyHistory() throws -> [String] {
        var query = itemQuery(account: boundNames.history)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainError(status: status)
        }
        guard let history = try? JSONDecoder().decode([String].self, from: data) else {
            Self.logger.error("The stored key history could not be read")
            return []
        }
        return history
    }

    /// Stores the history in place, so a failed save leaves the previous
    /// one; an empty history removes it.
    private func saveKeyHistory(_ history: [String]) throws {
        let account = boundNames.history
        if history.isEmpty {
            let status = deleteKeyHistoryFromKeychain(account)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw EncryptionError.keychainSaveFailed(status: status)
            }
            return
        }

        let data = try JSONEncoder().encode(history)
        let query = itemQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        if status != errSecSuccess {
            throw EncryptionError.keychainSaveFailed(status: status)
        }
    }

    private func deleteKeyHistoryFromKeychain(_ account: String) -> OSStatus {
        SecItemDelete(itemQuery(account: account) as CFDictionary)
    }

    private func itemQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
    }

    /// Convert bytes to alphanumeric string (a-z, 0-9)
    private func bytesToAlphanumeric(_ data: Data) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var result = ""
        
        for byte in data {
            result.append(chars[Int(byte / UInt8(chars.count))])
            result.append(chars[Int(byte % UInt8(chars.count))])
        }
        
        return result
    }
    
    /// Convert alphanumeric string back to bytes
    private func alphanumericToBytes(_ str: String) throws -> Data {
        // Validate input length is even (required for proper decoding)
        guard str.count % 2 == 0 else {
            throw EncryptionError.invalidKeyLength
        }
        
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var bytes = Data()
        
        let characters = Array(str)
        for i in stride(from: 0, to: characters.count, by: 2) {
            guard let highIndex = chars.firstIndex(of: characters[i]),
                  let lowIndex = chars.firstIndex(of: characters[i + 1]) else {
                throw EncryptionError.invalidKeyCharacters
            }
            
            // Validate that the combined value doesn't exceed UInt8 max (255)
            let combinedValue = highIndex * chars.count + lowIndex
            guard combinedValue <= 255 else {
                throw EncryptionError.invalidKeyCharacters
            }
            
            let byte = UInt8(combinedValue)
            bytes.append(byte)
        }
        
        return bytes
    }
    
    // MARK: - Keychain Management
    
    /// Stores the primary key for the bound account.
    func saveKeyToKeychain(_ key: String) throws {
        keychainLock.lock()
        defer { keychainLock.unlock() }

        guard let owner = _owner else { throw EncryptionError.noAccount }
        let slot = names(_workspace)
        let query = itemQuery(account: slot.key)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrGeneric as String: Data(owner.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)

        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }

        if status != errSecSuccess {
            throw EncryptionError.keychainSaveFailed(status: status)
        }

        defaults.set(true, forKey: slot.setUp)
    }

    /// The bound account's primary key, or nil when none is stored or the
    /// stored one is another account's. Throws when the Keychain cannot be
    /// read, as while the device is locked.
    private func loadKeyFromKeychain() throws -> String? {
        let (owner, workspace) = keychainLock.withLock { (_owner, _workspace) }
        guard let stored = try loadStoredKey(account: names(workspace).key) else { return nil }
        guard let owner, stored.owner == owner else { return nil }
        return stored.key
    }

    /// The id of the stored key the registry refused, if any.
    private func loadRefusedKeyId() throws -> String? {
        try refusedKeys.load(account: boundNames.refused)
    }

    /// Records `keyId` as the refused key's, or none for nil.
    private func saveRefusedKeyId(_ keyId: String?) throws {
        try refusedKeys.save(keyId, account: boundNames.refused)
    }

    /// The bound account's primary key, unless the registry refused it.
    private func loadCurrentKey() throws -> String? {
        guard let stored = try loadKeyFromKeychain(), !isRefused(stored) else { return nil }
        return stored
    }

    /// A stored primary key and the account it records, if any.
    private struct StoredKey {
        let key: String
        let owner: String?
    }

    private func loadStoredKey(account: String) throws -> StoredKey? {
        keychainLock.lock()
        defer { keychainLock.unlock() }

        var query = itemQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data else {
            throw KeychainError(status: status)
        }
        guard let key = String(data: data, encoding: .utf8) else { return nil }
        let owner = (item[kSecAttrGeneric as String] as? Data).flatMap { String(data: $0, encoding: .utf8) }
        return StoredKey(key: key, owner: owner)
    }
    
    private func deleteKeyFromKeychain(_ account: String) -> OSStatus {
        SecItemDelete(itemQuery(account: account) as CFDictionary)
    }
}

/// Keeps the id of the stored key the registry refused, by the name of the
/// slot it is kept under.
protocol RefusedKeyStore {
    /// The id kept under `account`, if any; throws where what is kept there
    /// cannot be read.
    func load(account: String) throws -> String?
    /// Keeps `keyId` under `account`, or removes what is kept for nil.
    func save(_ keyId: String?, account: String) throws
}

/// Keeps a refusal in the Keychain beside the key, which outlives the app
/// as the key does.
struct KeychainRefusedKeyStore: RefusedKeyStore {
    let service: String

    private func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    func load(account: String) throws -> String? {
        var query = query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        guard let keyId = String(data: data, encoding: .utf8) else { throw KeychainError(status: errSecDecode) }
        return keyId
    }

    func save(_ keyId: String?, account: String) throws {
        let query = query(account: account)
        guard let keyId else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw EncryptionError.keychainSaveFailed(status: status)
            }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(keyId.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        if status != errSecSuccess {
            throw EncryptionError.keychainSaveFailed(status: status)
        }
    }
}

// MARK: - Encryption Errors

enum EncryptionError: LocalizedError {
    case keyNotInitialized
    case invalidKeyFormat
    case invalidKeyCharacters
    case invalidKeyLength
    case invalidEncryptedData
    case invalidBase64
    case keychainSaveFailed(status: OSStatus)
    case noAccount

    var errorDescription: String? {
        switch self {
        case .keyNotInitialized:
            return "Encryption key not initialized"
        case .invalidKeyFormat:
            return "Key must start with 'key_' prefix"
        case .invalidKeyCharacters:
            return "Key must only contain lowercase letters and numbers after the prefix"
        case .invalidKeyLength:
            return "Key must decode to exactly \(ContentKeyBundle.cekByteCount) bytes"
        case .invalidEncryptedData:
            return "Missing IV or data in encrypted data"
        case .invalidBase64:
            return "Invalid base64 encoding"
        case .keychainSaveFailed(let status):
            return "Failed to save encryption key to keychain (error: \(status))"
        case .noAccount:
            return "Sign in to keep an encryption key on this device."
        }
    }
}
