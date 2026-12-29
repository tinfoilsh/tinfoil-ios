import SwiftUI

struct DevicePrivacySettings: View {
    @ObservedObject private var lock = AppLock.shared
    @AppStorage(Constants.StorageKeys.Settings.hideDuringCapture) private var hideDuringCapture = false
    @AppStorage(Constants.StorageKeys.Settings.blockAppIntents) private var blockAppIntents = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        List {
            Section {
                Toggle("App Lock", isOn: Binding(get: { lock.enabled }, set: lock.setEnabled))
                    .disabled(lock.authenticating)
                if !lock.locked, let failure = lock.failure {
                    Text(failure).foregroundStyle(.red)
                }
            } header: {
                Text("On this device only")
            } footer: {
                Text("Require Face ID, Touch ID, or your device passcode whenever you reopen Tinfoil.")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            Section {
                Toggle("Hide During Screen Sharing", isOn: $hideDuringCapture)
                    .onChange(of: hideDuringCapture) { PrivacyCover.shared.captureSettingChanged() }
            } footer: {
                Text("Hide Tinfoil during screen recording, sharing, and mirroring. iOS still allows screenshots.")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            Section {
                Toggle("Block Siri and Shortcuts", isOn: $blockAppIntents)
            } footer: {
                Text("Prevent Siri and Shortcuts from starting chats, sending prompts, or starting voice mode or dictation. This doesn’t control what Siri can see on your screen.")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
