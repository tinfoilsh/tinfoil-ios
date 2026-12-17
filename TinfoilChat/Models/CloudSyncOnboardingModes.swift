enum CloudSyncOnboardingMode {
    case setup
    case recovery
}

enum CloudKeyActivationMode: Equatable {
    case recoverExisting
    /// Replaces the key whose etag the user confirmed replacing, nil where
    /// none was registered then.
    case explicitStartFresh(confirmedEtag: String?)
}
