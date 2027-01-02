import Foundation
import OSLog

/// Recognizes a start fresh made on another device, which deleted the rows
/// the key held here sealed, and retires that key.
@MainActor
enum CloudSyncReset {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Keys")

    enum Outcome: Equatable {
        /// The key held here, if any, was not replaced by a start fresh.
        case none
        case retired
        /// The replaced key could not be kept as retired, and is still the
        /// stored key.
        case retirementFailed
    }

    /// Whether a start fresh replaced the held key with the registry's.
    static func replaced(_ heldKeyId: String?, by state: KeyState) -> Bool {
        guard let heldKeyId, let registeredKeyId = state.keyId else { return false }
        return heldKeyId != registeredKeyId && state.createdVia == KeyOrigin.startFresh.rawValue
    }

    /// Reads the registry, and retires the stored key where a start fresh
    /// replaced it. A registry that cannot be read throws, and retires
    /// nothing.
    ///
    /// - Parameter mayRetire: Asked once the registry answered: false while
    ///   this device starts fresh itself, or once the account changed.
    static func check(
        registry: KeyRegistryCalls,
        keys: EncryptionService,
        mayRetire: () -> Bool
    ) async throws -> (state: KeyState, outcome: Outcome) {
        let heldKeyId = keys.storedKeyId()
        let state = try await registry.current()
        // A key put in place while the registry answered may be newer than
        // the answer, which then says nothing of it.
        guard mayRetire(), replaced(heldKeyId, by: state), keys.storedKeyId() == heldKeyId else {
            return (state, .none)
        }
        do {
            try keys.retireStoredKeys()
            return (state, .retired)
        } catch {
            logger.error("Failed to retire the replaced encryption key: \(error, privacy: .private)")
            return (state, .retirementFailed)
        }
    }
}
