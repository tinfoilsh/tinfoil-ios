enum CloudSyncOnboardingMode {
    case setup
    case recovery
}

/// What a device whose key a start fresh on another device replaced is told.
enum CloudSyncResetCopy {
    static let title = "Cloud Sync Was Reset"
    private static let explanation = "Cloud Sync was reset on another device, which deleted your cloud data and set up a new key."
    static let passkeyMessage = "\(explanation) Unlock this device with your passkey or enter the new key to sync again."
    static let manualMessage = "\(explanation) Enter the new key to sync again."
    static let noNewKey = "I don't have the new key"
}

enum CloudKeyActivationMode: Equatable {
    case recoverExisting
    /// A key made here for an account that holds none, which the registry
    /// takes as the account's before this device keeps it.
    case newKey
    /// Replaces the key whose etag the user confirmed replacing, nil where
    /// none was registered then, with the new key wrapped under this
    /// device's passkey in `initialBundle` where one answered for it.
    case explicitStartFresh(confirmedEtag: String?, initialBundle: KeyBundleInput? = nil)
}

/// What setting up a key generated here leads to.
enum GeneratedKeyOutcome: Equatable {
    /// The registry holds the key with this device's passkey bundle, which
    /// keeps it, so it need not be shown.
    case keptByPasskey
    /// The registry holds the key, which only this device has: it is shown
    /// for the user to save.
    case showKey(String)
    /// The key was not set up, and is not shown.
    case failed(String)
}

/// Sets up a key generated here so that it is never held only in this
/// device's Keychain: the registry takes it before it is shown as the
/// backup key, and a start fresh with a passkey active wraps it under this
/// device's passkey where one answers, or else shows it.
enum GeneratedKeySetup {
    /// - Parameters:
    ///   - bundleUnderThisDevicesPasskey: The key wrapped under a passkey on
    ///     this device, or nil where none answers.
    ///   - activate: Puts the key in place with the registry, returning why
    ///     it could not.
    ///   - registryHolds: Whether the registry holds the key with the
    ///     bundle's passkey among its bundles, as read once the key is in
    ///     place: a start fresh finding the key already registered, as after
    ///     a lost answer, sends no bundle.
    @MainActor
    static func run(
        key: String,
        startFresh: Bool,
        confirmedEtag: String?,
        passkeyActive: Bool,
        bundleUnderThisDevicesPasskey: (String) async -> KeyBundleInput?,
        activate: (String, CloudKeyActivationMode) async -> String?,
        registryHolds: (String, KeyBundleInput) async -> Bool
    ) async -> GeneratedKeyOutcome {
        guard startFresh else {
            if let failure = await activate(key, .newKey) { return .failed(failure) }
            return .showKey(key)
        }
        let bundle = passkeyActive ? await bundleUnderThisDevicesPasskey(key) : nil
        if let failure = await activate(key, .explicitStartFresh(confirmedEtag: confirmedEtag, initialBundle: bundle)) {
            return .failed(failure)
        }
        guard let bundle, await registryHolds(key, bundle) else { return .showKey(key) }
        return .keptByPasskey
    }
}
