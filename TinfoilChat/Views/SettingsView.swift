//
//  SettingsView.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.
//

import SwiftUI
import ClerkKit
import UIKit
import RevenueCat
import RevenueCatUI
import TinfoilIcons

// Settings Manager to handle persistence
@MainActor
class SettingsManager: ObservableObject {
    static let shared = SettingsManager()
    
    @Published var hapticFeedbackEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hapticFeedbackEnabled, forKey: Constants.StorageKeys.Settings.hapticFeedbackEnabled)
        }
    }

    /// The size the conversation's text is set in on this device, which
    /// stays as the account signs out or its data is deleted.
    @Published var chatTextSize: ChatTextSize {
        didSet {
            UserDefaults.standard.set(chatTextSize.rawValue, forKey: Constants.StorageKeys.Settings.chatTextSize)
        }
    }
    
    /// While true, turning cloud sync off is not announced: clearing the
    /// settings is not the user's change.
    private var isClearingSettings = false

    /// The organization whose workspace's cloud sync settings these are, or
    /// nil for the personal workspace's.
    private(set) var workspace: String?
    /// While true, the settings are those of the workspace being bound,
    /// read rather than changed.
    private var isBindingWorkspace = false

    // Cloud sync toggle
    @Published var isCloudSyncEnabled: Bool {
        didSet {
            guard !isBindingWorkspace else { return }
            UserDefaults.standard.set(isCloudSyncEnabled, forKey: workspaceKey(Constants.StorageKeys.Settings.cloudSyncEnabled))
            if isCloudSyncEnabled != oldValue, !isClearingSettings {
                NotificationCenter.default.post(name: .cloudSyncSettingChanged, object: nil)
            }
        }
    }

    // Local-only mode toggle (only relevant when cloud sync is enabled)
    @Published var isLocalOnlyModeEnabled: Bool {
        didSet {
            guard !isBindingWorkspace else { return }
            UserDefaults.standard.set(isLocalOnlyModeEnabled, forKey: workspaceKey(Constants.StorageKeys.Settings.localOnlyModeEnabled))
        }
    }

    /// The name a setting of the bound workspace's is kept under.
    func workspaceKey(_ key: String) -> String {
        ChatWorkspaceStore.scoped(key, workspace: workspace)
    }

    /// Reads the cloud sync settings of another workspace, as the settings
    /// are read at launch, once its content key is bound. The session
    /// opened for the workspace reads them, so the change is not announced.
    func bindWorkspace(_ workspace: String?) {
        guard workspace != self.workspace else { return }
        self.workspace = workspace
        isBindingWorkspace = true
        defer { isBindingWorkspace = false }
        let defaults = UserDefaults.standard
        let cloudSyncKey = workspaceKey(Constants.StorageKeys.Settings.cloudSyncEnabled)
        if let storedValue = defaults.object(forKey: cloudSyncKey) as? Bool {
            isCloudSyncEnabled = storedValue
        } else if EncryptionService.shared.hasEncryptionKey() {
            isCloudSyncEnabled = true
            defaults.set(true, forKey: cloudSyncKey)
        } else {
            isCloudSyncEnabled = false
        }
        isLocalOnlyModeEnabled = defaults.object(forKey: workspaceKey(Constants.StorageKeys.Settings.localOnlyModeEnabled)) as? Bool ?? false
    }

    // Available personality traits
    let availableTraits = [
        "witty", "encouraging", "formal", "casual", "analytical", "creative",
        "direct", "patient", "enthusiastic", "thoughtful", "forward thinking",
        "traditional", "skeptical", "optimistic"
    ]
    
    private init() {
        // Initialize with stored values or defaults if not present
        self.hapticFeedbackEnabled = UserDefaults.standard.object(forKey: Constants.StorageKeys.Settings.hapticFeedbackEnabled) as? Bool ?? true
        self.chatTextSize = UserDefaults.standard.string(forKey: Constants.StorageKeys.Settings.chatTextSize)
            .flatMap(ChatTextSize.init(rawValue:)) ?? .default

        // Initialize cloud sync setting
        // If no explicit value has been stored, auto-enable for existing users who already have an encryption key
        if let storedValue = UserDefaults.standard.object(forKey: Constants.StorageKeys.Settings.cloudSyncEnabled) as? Bool {
            self.isCloudSyncEnabled = storedValue
        } else if EncryptionService.shared.hasEncryptionKey() {
            self.isCloudSyncEnabled = true
            UserDefaults.standard.set(true, forKey: Constants.StorageKeys.Settings.cloudSyncEnabled)
        } else {
            self.isCloudSyncEnabled = false
        }

        // Initialize local-only mode setting (defaults to false)
        self.isLocalOnlyModeEnabled = UserDefaults.standard.object(forKey: Constants.StorageKeys.Settings.localOnlyModeEnabled) as? Bool ?? false

        // Ensure defaults are saved if they weren't present
        if UserDefaults.standard.object(forKey: Constants.StorageKeys.Settings.hapticFeedbackEnabled) == nil {
            UserDefaults.standard.set(true, forKey: Constants.StorageKeys.Settings.hapticFeedbackEnabled)
        }
    }

    /// Clear all settings (call on logout with data deletion)
    func clearAllSettings() {
        // Clear all user data from UserDefaults
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.hapticFeedbackEnabled)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.selectedLanguage)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.UserPrefs.personalizationEnabled)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.UserPrefs.nickname)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.UserPrefs.profession)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.UserPrefs.traits)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.UserPrefs.additionalContext)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.UserPrefs.customPromptEnabled)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.UserPrefs.customSystemPrompt)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.webSearchEnabled)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.webSearchAvailable)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.piiCheckEnabled)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.genUIEnabled)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.reasoningEffort)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.thinkingEnabled)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.cloudSyncEnabled)
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.localOnlyModeEnabled)

        // Reset in-memory state to defaults.
        isClearingSettings = true
        defer { isClearingSettings = false }
        hapticFeedbackEnabled = true
        isCloudSyncEnabled = false
        isLocalOnlyModeEnabled = false
    }
}

/// What the user is told before signing out, which removes every key this
/// device keeps.
enum SignOutWarning {
    static func message(hasWorkspaces: Bool, passkeyActive: Bool, hasRetiredKeys: Bool) -> String {
        let warning: String
        if hasWorkspaces {
            warning = "All local data will be cleared from your personal workspace and every organization's workspace on this device. You will need each workspace's passkey backup or encryption key to recover its chats, and chats kept only on this device will be deleted forever."
        } else if passkeyActive {
            warning = "Signing out clears all local data and permanently deletes any chats stored only on this device. Sign back in to recover your synced chats."
        } else {
            warning = "Signing out clears all local data and permanently deletes any chats stored only on this device. You’ll need your encryption key to recover your synced chats."
        }
        guard hasRetiredKeys else { return warning }
        let place = hasWorkspaces ? "Settings > Cloud Sync in each workspace" : "Settings > Cloud Sync"
        return "\(warning)\n\nYour old keys will also be deleted from this device, and no passkey or backup restores them. To keep them, cancel and copy them from \(place) first."
    }
}

struct SettingsView: View {
    @EnvironmentObject private var authManager: AuthManager
    @EnvironmentObject private var chatViewModel: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(Clerk.self) private var clerk
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var profileManager = ProfileManager.shared
    @ObservedObject private var passkeyManager = PasskeyManager.shared
    @ObservedObject private var replyNotifications = ReplyNotifications.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent
    @State private var showAuthView = false
    @State private var showDeleteConfirmation = false
    @State private var showProfileEditor = false
    @State private var editingFirstName = ""
    @State private var editingLastName = ""
    @State private var isUpdatingProfile = false
    @State private var profileUpdateError: String? = nil
    @State private var showSignOutConfirmation = false
    @State private var signOutDeletesRetiredKeys = false
    @State private var showPremiumModal = false
    @State private var accountDeletionError: String? = nil
    @State private var showDeleteAllChatsConfirm = false
    @State private var isDeletingAllChats = false
    @State private var keepFavorites = true
    @State private var showDeleteAllProjectsConfirm = false
    @State private var isDeletingAllProjects = false
    @State private var dataActionMessage: String? = nil

    // Complete list of languages based on ISO 639-1
    var languages: [String] {
        [ResponseLanguageResolver.systemSelection] + [
            "Afrikaans", "Albanian", "Arabic", "Armenian", "Azerbaijani",
            "Basque", "Belarusian", "Bengali", "Bosnian", "Bulgarian",
            "Catalan", "Chinese (Simplified)", "Chinese (Traditional)", "Croatian", "Czech",
            "Danish", "Dutch", "English", "Estonian", "Filipino",
            "Finnish", "French", "Galician", "Georgian", "German",
            "Greek", "Gujarati", "Haitian Creole", "Hebrew", "Hindi",
            "Hungarian", "Icelandic", "Indonesian", "Irish", "Italian",
            "Japanese", "Kannada", "Kazakh", "Korean", "Latin",
            "Latvian", "Lithuanian", "Macedonian", "Malay", "Malayalam",
            "Maltese", "Marathi", "Mongolian", "Norwegian", "Persian",
            "Polish", "Portuguese", "Romanian", "Russian", "Serbian",
            "Slovak", "Slovenian", "Spanish", "Swahili", "Swedish",
            "Tamil", "Telugu", "Thai", "Turkish", "Ukrainian",
            "Urdu", "Uzbek", "Vietnamese", "Welsh", "Yiddish"
        ].sorted()
    }
    
    @ViewBuilder
    private var userAvatar: some View {
        if let user = clerk.user, user.hasImage, !user.imageUrl.isEmpty {
            AsyncImage(url: URL(string: user.imageUrl)) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                PixelAvatarView(name: user.id, size: 40)
            }
        } else if let userData = authManager.localUserData,
                  (userData["hasImage"] as? Bool) == true,
                  let imageUrlString = userData["imageUrl"] as? String,
                  !imageUrlString.isEmpty,
                  let url = URL(string: imageUrlString) {
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                PixelAvatarView(name: authManager.localUserId ?? "user", size: 40)
            }
        } else {
            PixelAvatarView(name: clerk.user?.id ?? authManager.localUserId ?? "user", size: 40)
        }
    }
    
    /// Signing out clears the keys of the organizations' workspaces opened
    /// on this device too, whose backups the open workspace's cannot show.
    private var hasWorkspacesOnDevice: Bool {
        guard let userId = authManager.localUserId else { return false }
        return !ChatViewModel.workspacesOnDevice(userId: userId).isEmpty
    }

    /// Shared destructive cleanup used by both "Delete Everything" and "Delete Account".
    private func performFullDataCleanup() async {
        ProfileManager.shared.clearLocalProfileForAccountRemoval()
        await chatViewModel.clearAllChatsFromDevice()
        await PasskeyManager.shared.reset()
        EncryptionService.shared.clearAllKeys()
        await DeviceEncryptionService.shared.clearKey()
        UserDefaults.standard.removeObject(forKey: Constants.StorageKeys.Settings.hasLaunchedBefore)
        settings.clearAllSettings()
    }

    private var accountSection: some View {
        Section {
            if authManager.isAuthenticated {
                NavigationLink(destination: manageAccountPage) {
                    accountSummaryRow
                }
                if chatViewModel.showsWorkspaceSwitcher {
                    NavigationLink {
                        WorkspaceSwitcherView(viewModel: chatViewModel) { dismiss() }
                    } label: {
                        HStack {
                            Text("Workspace")
                            Spacer()
                            Text(chatViewModel.workspace?.name ?? Constants.Workspaces.personalName)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            } else {
                Button(action: {
                    showAuthView = true
                }) {
                    HStack {
                        Text("Sign up or Log In")
                            .foregroundColor(.primary)
                        Spacer()
                    }
                }
            }
        } header: {
            Text("Account")
        }
        .listRowBackground(Color.cardSurface(for: colorScheme))
    }

    private var accountSummaryRow: some View {
        HStack {
            userAvatar
                .frame(width: 40, height: 40)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                if let user = clerk.user {
                    Text("\(user.firstName ?? "") \(user.lastName ?? "")")
                        .font(.body)
                        .foregroundColor(.primary)
                    if let email = user.emailAddresses.first?.emailAddress {
                        Text(email)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else if let userData = authManager.localUserData {
                    Text((userData["name"] as? String) ?? "User")
                        .font(.body)
                        .foregroundColor(.primary)
                    if let email = userData["email"] as? String {
                        Text(email)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }

    private var manageAccountPage: some View {
        Form {
            Section {
                accountSummaryRow
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            Section {
                Button(action: {
                    if let user = clerk.user {
                        editingFirstName = user.firstName ?? ""
                        editingLastName = user.lastName ?? ""
                        showProfileEditor = true
                    }
                }) {
                    HStack {
                        Text("Edit Profile")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(tinfoil: .chevronRight)
                            .font(.caption2)
                            .foregroundColor(Color(UIColor.quaternaryLabel))
                            .accessibilityHidden(true)
                    }
                }

                Button(action: {
                    signOutDeletesRetiredKeys = EncryptionService.shared.hasRetiredKeysOnDevice
                    showSignOutConfirmation = true
                }) {
                    HStack {
                        Text("Sign Out")
                            .foregroundColor(.primary)
                        Spacer()
                    }
                }
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            if clerk.user != nil {
                Section {
                    NavigationLink {
                        AuthenticatorMFASettingsView()
                    } label: {
                        HStack {
                            Text("Authenticator App")
                            Spacer()
                            Text(clerk.user?.totpEnabled == true ? "On" : "Off")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Security")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }

            Section {
                Button(action: {
                    showDeleteConfirmation = true
                }) {
                    HStack {
                        Text("Delete Account")
                            .foregroundColor(.red)
                        Spacer()
                    }
                }
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Manage Account")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Sign Out", isPresented: $showSignOutConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Sign Out") {
                Task {
                    await performFullDataCleanup()
                    await authManager.signOut(unregisteringDevice: true)
                    dismiss()
                }
            }
        } message: {
            Text(SignOutWarning.message(
                hasWorkspaces: hasWorkspacesOnDevice,
                passkeyActive: passkeyManager.passkeyActive,
                hasRetiredKeys: signOutDeletesRetiredKeys
            ))
        }
        .alert("Delete Account", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                Task {
                    // Require a live Clerk session before wiping anything:
                    // without it the server-side account would survive while
                    // local data is destroyed and the user is signed out.
                    guard let user = clerk.user else {
                        accountDeletionError = "Couldn't reach your account session. Please sign in again and retry."
                        return
                    }
                    do {
                        try await user.delete()
                        await performFullDataCleanup()
                        await authManager.signOut(unregisteringDevice: false)
                        dismiss()
                    } catch {
                        accountDeletionError = error.localizedDescription
                    }
                }
            }
        } message: {
            Text("Are you sure you want to delete your account? This action cannot be undone.")
        }
        .alert("Account Deletion Failed", isPresented: Binding(
            get: { accountDeletionError != nil },
            set: { if !$0 { accountDeletionError = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(accountDeletionError ?? "")
        }
        .sheet(isPresented: $showProfileEditor) {
            ProfileEditorView(
                firstName: $editingFirstName,
                lastName: $editingLastName,
                isUpdating: $isUpdatingProfile,
                errorMessage: $profileUpdateError,
                onSave: {
                    Task {
                        await updateProfile()
                    }
                },
                onCancel: {
                    showProfileEditor = false
                }
            )
            .environment(clerk)
        }
    }

    private var generalPage: some View {
        Form {
            preferencesSection
            advancedSection
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var preferencesSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Constants.AccentPicker.rowSpacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Constants.AccentPicker.label)
                    Text(Constants.AccentPicker.detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                AccentPicker(selection: profileManager.accent) { profileManager.setAccent($0) }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Constants.AccentPicker.label)
            }
            Toggle("Haptic Feedback", isOn: $settings.hapticFeedbackEnabled)
                .tint(accent.controlTrack)
            Picker("Read Aloud Speed", selection: Binding(
                get: { profileManager.readAloudSpeed },
                set: { profileManager.setReadAloudSpeed($0) }
            )) {
                ForEach(Constants.Speech.speeds, id: \.self) { speed in
                    Text("\(speed.formatted())×").tag(speed)
                }
            }
            if authManager.isAuthenticated && chatViewModel.offersAlwaysNotify {
                Toggle(isOn: Binding(
                    get: { profileManager.alwaysNotifyEnabled },
                    set: { chatViewModel.setAlwaysNotifyEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Always Notify Me")
                        Text("Get a notification when a reply takes a while, without being asked each time, on each of your devices that allows notifications.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if profileManager.alwaysNotifyEnabled && replyNotifications.permissionDenied {
                            Text("Notifications for Tinfoil are off in iOS Settings.")
                                .font(.caption)
                                .foregroundColor(accent.highlight)
                        }
                    }
                }
                .tint(accent.controlTrack)
            }
        }
        .listRowBackground(Color.cardSurface(for: colorScheme))
    }

    private var advancedSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { profileManager.webSearchAvailable },
                set: { profileManager.setWebSearchAvailable($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Web Search")
                    Text("Show web search controls and allow chats to search the web.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .tint(accent.controlTrack)
            if profileManager.webSearchAvailable {
                if chatViewModel.offersWebFetchMaxChars {
                    NavigationLink(destination: PageTruncationLimitPickerView()) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Page truncation limit")
                                Text("Maximum text read from each fetched web page.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.leading)
                            Spacer()
                            Text(Constants.WebSearch.fetchMaxCharsLabel(for: profileManager.webFetchMaxChars))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Toggle(isOn: Binding(
                    get: { profileManager.piiCheckEnabled },
                    set: { profileManager.setPIICheckEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automatic PII Blocking")
                        Text("Remove personal information from web search queries. Web search fails if the check can't run.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.leading)
                }
                .tint(accent.controlTrack)
                if chatViewModel.offersPromptInjectionCheck {
                    Toggle(isOn: Binding(
                        get: { profileManager.promptInjectionCheckEnabled },
                        set: { profileManager.setPromptInjectionCheckEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Prompt Injection Protection")
                            Text("Screen web results for instructions aimed at the assistant. Web search fails if screening can't run.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.leading)
                    }
                    .tint(accent.controlTrack)
                }
            }
            Toggle(isOn: Binding(
                get: { profileManager.genUIEnabled },
                set: { profileManager.setGenUIEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Generative UI")
                    Text("Let the AI render interactive widgets like charts and timelines. When off, no tool capabilities are sent to the model.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .tint(accent.controlTrack)
        } header: {
            Text("Advanced Settings")
        }
        .listRowBackground(Color.cardSurface(for: colorScheme))
    }

    private var chatSettingsPage: some View {
        Form {
            chatSettingsSection
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Chat Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var voiceSettingsPage: some View {
        Form {
            if let catalog = chatViewModel.voiceCatalog {
                Section {
                    VoiceSettingsView(catalog: catalog, viewModel: chatViewModel)
                        .id(catalog)
                } footer: {
                    Text(Constants.Voice.backgroundNotice)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Voice Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var chatSettingsSection: some View {
        Section {
            NavigationLink(destination: LanguagePickerView(
                languages: languages
            )) {
                HStack {
                    Text("Response Language")
                    Spacer()
                    Text(ResponseLanguageResolver.displayName(for: profileManager.language))
                        .foregroundColor(.secondary)
                }
            }

            NavigationLink(destination: ChatFontPickerView()) {
                HStack {
                    Text("Chat Font")
                    Spacer()
                    Text(profileManager.chatFont.displayName)
                        .foregroundColor(.secondary)
                }
            }

            NavigationLink(destination: ChatTextSizePickerView()) {
                HStack {
                    Text("Text Size")
                    Spacer()
                    Text(settings.chatTextSize.displayName)
                        .foregroundColor(.secondary)
                }
            }

            NavigationLink(destination: DefaultPromptPresetView()) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default Prompt")
                            .font(.body)
                        Text("Prompt new chats start with")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Text(
                        profileManager.defaultPromptPreset?.name
                            ?? (profileManager.defaultPromptPresetId.isEmpty ? "Tinfoil default" : "Unavailable")
                    )
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            NavigationLink(destination: PromptLibraryView(
                viewModel: chatViewModel,
                onStarted: { dismiss() }
            )) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Constants.PromptLibrary.title)
                            .font(.body)
                        Text("Browse and manage prompt presets")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
            }

            NavigationLink(destination: PersonalizationView()) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Personalization")
                            .font(.body)
                        Text("Customize how the AI responds to you")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if profileManager.isUsingPersonalization {
                        Image(tinfoil: .checkmarkCircle)
                            .font(.caption)
                            .foregroundColor(accent.highlight)
                            .accessibilityLabel("Enabled")
                    }
                }
            }
        }
        .listRowBackground(Color.cardSurface(for: colorScheme))
    }

    private var privacySection: some View {
        Section {
            NavigationLink(destination: DevicePrivacySettings()) {
                Label("Privacy", tinfoil: .lock)
                    .foregroundColor(.primary)
            }
            if authManager.isAuthenticated {
                NavigationLink {
                    CloudSyncSettingsView(
                        viewModel: chatViewModel,
                        onRequestCloseSettings: { dismiss() }
                    )
                } label: {
                    HStack {
                        Label("Cloud Sync", tinfoil: .cloudSync)
                            .foregroundColor(.primary)
                        if settings.isCloudSyncEnabled && chatViewModel.account?.keyLocked == true {
                            Circle()
                                .fill(accent.highlight)
                                .frame(
                                    width: Constants.CloudSync.attentionBadgeSize,
                                    height: Constants.CloudSync.attentionBadgeSize
                                )
                                .accessibilityLabel(Constants.CloudSync.attentionAccessibilityLabel)
                        }
                        Spacer()
                        Text(settings.isCloudSyncEnabled ? "On" : "Off")
                            .foregroundColor(.secondary)
                    }
                }
                NavigationLink {
                    SafeguardsSettingsView(
                        store: authManager.safeguards,
                        onOpenChat: { dismiss() }
                    )
                } label: {
                    Label("Safeguards", tinfoil: .shield)
                        .foregroundColor(.primary)
                }
            }
            NavigationLink(destination: manageDataPage) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Manage Data")
                            .font(.body)
                        Text(authManager.isAuthenticated
                             ? "Export or delete your chats and projects"
                             : "Export chats on the web or delete chats on this device")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } icon: {
                    Image(tinfoil: .folder)
                        .foregroundColor(.primary)
                }
            }
        }
        .listRowBackground(Color.cardSurface(for: colorScheme))
    }

    private var manageDataPage: some View {
        Form {
            Section {
                Button(action: {
                    UIApplication.shared.open(Constants.WebApp.exportChatsURL)
                }) {
                    HStack {
                        Text("Export Chats")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(tinfoil: .externalLink)
                            .font(.footnote)
                            .foregroundColor(Color(UIColor.tertiaryLabel))
                    }
                }
            } header: {
                Text("Export")
            } footer: {
                Text("Chats are exported from the Tinfoil web app. Sign in with the same account to download your conversations.")
                    .font(.caption)
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            Section {
                Button(action: {
                    showDeleteAllChatsConfirm = true
                }) {
                    HStack {
                        Text("Delete All Chats")
                            .foregroundColor(.red)
                        Spacer()
                        if isDeletingAllChats {
                            ProgressView()
                        }
                    }
                }
                .disabled(isDeletingAllChats)

                if chatViewModel.canKeepFavoritesOnDeleteAll {
                    Toggle(isOn: $keepFavorites) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep Favorites")
                            Text("Leave your favorite chats when deleting all chats.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.leading)
                    }
                    .tint(accent.controlTrack)
                    .disabled(isDeletingAllChats)
                }

                if authManager.isAuthenticated && settings.isCloudSyncEnabled {
                    Button(action: {
                        showDeleteAllProjectsConfirm = true
                    }) {
                        HStack {
                            Text("Delete All Projects")
                                .foregroundColor(.red)
                            Spacer()
                            if isDeletingAllProjects {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isDeletingAllProjects)
                }
            } header: {
                Text("Delete")
            } footer: {
                Text(authManager.isAuthenticated
                     ? "Permanently delete data from this device and your encrypted cloud backup. This cannot be undone."
                     : "Permanently delete every chat from this device. This cannot be undone.")
                    .font(.caption)
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Manage Data")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Delete All Chats", isPresented: $showDeleteAllChatsConfirm) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                confirmDeleteAllChats()
            }
        } message: {
            Text(keepsFavoritesOnDeleteAll
                 ? "This permanently deletes every chat except your favorites and cannot be undone."
                 : "This permanently deletes every chat and cannot be undone.")
        }
        .alert("Delete All Projects", isPresented: $showDeleteAllProjectsConfirm) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                confirmDeleteAllProjects()
            }
        } message: {
            Text("This permanently deletes every project and cannot be undone.")
        }
        .alert("Manage Data", isPresented: Binding(
            get: { dataActionMessage != nil },
            set: { if !$0 { dataActionMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(dataActionMessage ?? "")
        }
    }

    private var keepsFavoritesOnDeleteAll: Bool {
        keepFavorites && chatViewModel.canKeepFavoritesOnDeleteAll
    }

    private func confirmDeleteAllChats() {
        let keepingFavorites = keepsFavoritesOnDeleteAll
        bulkDelete(
            itemsName: keepingFavorites ? "chats except your favorites" : "chats",
            setDeleting: { isDeletingAllChats = $0 }
        ) {
            try await chatViewModel.deleteAllChats(keepingFavorites: keepingFavorites)
        }
    }

    private func confirmDeleteAllProjects() {
        bulkDelete(
            itemsName: "projects",
            setDeleting: { isDeletingAllProjects = $0 }
        ) {
            try await chatViewModel.deleteAllProjects()
        }
    }

    private func bulkDelete(
        itemsName: String,
        setDeleting: @escaping (Bool) -> Void,
        delete: @escaping () async throws -> Void
    ) {
        setDeleting(true)
        Task {
            do {
                try await delete()
                dataActionMessage = "All \(itemsName) have been deleted."
            } catch {
                dataActionMessage = "Failed to delete all \(itemsName). Please try again."
            }
            setDeleting(false)
        }
    }

    private var subscriptionSection: some View {
        Section {
            if let workspace = chatViewModel.workspace {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan provided by \(workspace.name)")
                        .foregroundColor(.primary)
                    Text("Seats are managed by your organization's admins.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else if authManager.hasActiveSubscription {
                Button(action: {
                    let url = SubscriptionAccessPolicy.manageSubscriptionURL(for: clerk.user?.publicMetadata)
                    UIApplication.shared.open(url)
                }) {
                    HStack {
                        Text("Manage Subscription")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(tinfoil: .externalLink)
                            .font(.footnote)
                            .foregroundColor(Color(UIColor.tertiaryLabel))
                            .accessibilityHidden(true)
                    }
                }
            } else {
                Button(action: {
                    showPremiumModal = true
                }) {
                    HStack(spacing: 8) {
                        Spacer()
                        Image(tinfoil: .sparkle)
                            .font(.subheadline.weight(.semibold))
                        Text("Subscribe to Premium")
                            .font(.body.weight(.semibold))
                        Spacer()
                    }
                    .foregroundColor(accent.primaryForeground)
                    .padding(.vertical, 4)
                }
                .listRowBackground(accent.primary)
            }
            if let account = chatViewModel.usageAccount, let limit = chatViewModel.rateLimit, limit.hasUsage {
                RateLimitUsageView(limit: limit) {
                    guard chatViewModel.usageAccount === account else { return }
                    await account.credentials.renewChatAccess(creditsRanOut: false)
                }
            }
            if chatViewModel.hasPremiumAccess, let account = chatViewModel.usageAccount,
               let user = clerk.user, user.id == chatViewModel.currentUserId {
                switch authManager.creditRefresh {
                case .ready:
                    ChatCreditsSetting(account: account, workspace: chatViewModel.workspace, userId: user.id)
                        .id(ObjectIdentifier(account))
                case .pending:
                    ProgressView(Constants.RateLimit.Credits.settingLabel)
                case .failed:
                    Button("Couldn’t load API credit settings. Try again.") {
                        Task { await authManager.refreshCreditPreference() }
                    }
                }
            }
        } header: {
            Text("Subscription")
        }
        .listRowBackground(Color.cardSurface(for: colorScheme))
    }

    private var contactSection: some View {
        Section {
            Link(destination: URL(string: "mailto:contact@tinfoil.sh")!) {
                HStack {
                    Text("Send Email")
                        .foregroundColor(.primary)
                    Spacer()
                    Text("contact@tinfoil.sh")
                        .font(.caption)
                        .foregroundColor(colorScheme == .dark ? .white : .black)
                }
            }
        } header: {
            Text("Contact Us")
        }
        .listRowBackground(Color.cardSurface(for: colorScheme))
    }

    private var legalSection: some View {
        Section {
            Button(action: {
                UIApplication.shared.open(Constants.Legal.termsOfServiceURL)
            }) {
                HStack {
                    Text("Terms of Service")
                        .foregroundColor(.primary)
                    Spacer()
                    Image(tinfoil: .externalLink)
                        .font(.footnote)
                        .foregroundColor(Color(UIColor.tertiaryLabel))
                        .accessibilityHidden(true)
                }
            }

            Button(action: {
                UIApplication.shared.open(Constants.Legal.privacyPolicyURL)
            }) {
                HStack {
                    Text("Privacy Policy")
                        .foregroundColor(.primary)
                    Spacer()
                    Image(tinfoil: .externalLink)
                        .font(.footnote)
                        .foregroundColor(Color(UIColor.tertiaryLabel))
                        .accessibilityHidden(true)
                }
            }
        } header: {
            Text("Legal")
        } footer: {
            Text("Version \(AppConfig.shared.currentAppVersion)")
                .font(.caption)
                .textSelection(.enabled)
        }
        .listRowBackground(Color.cardSurface(for: colorScheme))
    }

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                if authManager.isAuthenticated {
                    subscriptionSection
                }
                Section {
                    NavigationLink(destination: generalPage) {
                        Label("General", tinfoil: .setting)
                            .foregroundColor(.primary)
                    }
                    NavigationLink(destination: chatSettingsPage) {
                        Label("Chat Settings", tinfoil: .chat)
                            .foregroundColor(.primary)
                    }
                    if chatViewModel.voiceCatalog != nil {
                        NavigationLink(destination: voiceSettingsPage) {
                            Label("Voice Settings", tinfoil: .microphone)
                                .foregroundColor(.primary)
                        }
                    }
                    if authManager.isAuthenticated && chatViewModel.connectorsOffered {
                        NavigationLink {
                            ConnectorsSettingsView(
                                store: chatViewModel.connectors,
                                viewModel: chatViewModel
                            )
                        } label: {
                            Label(Constants.Connectors.label, tinfoil: Constants.Connectors.icon)
                                .foregroundColor(.primary)
                        }
                    }
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
                privacySection
                contactSection
                legalSection
            }
            .task(id: chatViewModel.usageAccount.map(ObjectIdentifier.init)) {
                guard let account = chatViewModel.usageAccount, !Task.isCancelled else { return }
                await account.credentials.renewChatAccess(creditsRanOut: false)
            }
            .scrollContentBackground(.hidden)
            .background(Color.settingsBackground(for: colorScheme))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: { dismiss() }) {
                        Image(tinfoil: .xmark)
                            .font(.system(size: 18, weight: .medium))
                    }
                    .accessibilityLabel("Close")
                }
            }
        }
        // Outside the navigation stack, so a change refused on any page of
        // Settings shows where it was made.
        .alert("Couldn't Save Settings", isPresented: Binding(
            get: { profileManager.saveError != nil },
            set: { if !$0 { profileManager.saveError = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Your change was not saved. \(profileManager.saveError ?? "")")
        }
        .sheet(isPresented: $showAuthView) {
            AuthenticationView()
                .environment(Clerk.shared)
                .environmentObject(authManager)
        }
        .sheet(isPresented: $showPremiumModal) {
            GatedPaywallView {
                showPremiumModal = false
                // The subscription status will update automatically via webhook
            }
                .onDisappear {
                    // Check subscription status when paywall is dismissed
                    Task {
                        await authManager.fetchSubscriptionStatus()
                    }
                }
        }

    }
    
    private func updateProfile() async {
        isUpdatingProfile = true
        profileUpdateError = nil
        
        do {
            var updateParams = User.UpdateParams()
            updateParams.firstName = editingFirstName
            updateParams.lastName = editingLastName
            try await clerk.user?.update(updateParams)
            
            await authManager.initializeAuthState()
            showProfileEditor = false
        } catch {
            profileUpdateError = error.localizedDescription
        }
        
        isUpdatingProfile = false
    }
}

private struct ChatCreditsSetting: View {
    @Environment(Clerk.self) private var clerk
    @EnvironmentObject private var chatViewModel: ChatViewModel
    @Environment(\.accent) private var accent
    @State private var saving = false
    @State private var failed = false
    let account: HarnessAccount
    let workspace: ChatWorkspace?
    let userId: String

    private var enabled: Bool {
        ChatCreditsPreference.enabled(metadata: clerk.user?.unsafeMetadata, workspace: account.workspace)
    }

    private var payer: String {
        guard let workspace else { return Constants.RateLimit.Credits.personalPayer }
        return workspace.name.isEmpty ? Constants.RateLimit.Credits.unnamedOrganizationPayer : "\(workspace.name)'s"
    }

    var body: some View {
        Toggle(isOn: Binding(get: { enabled }, set: save)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Constants.RateLimit.Credits.settingLabel)
                Text("We’ll ask before charging \(payer) API credits at each usage limit. Turn it off to stop using credits for the current limit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if failed {
                    Text("Couldn’t save this setting. Try again.")
                        .font(.caption)
                        .foregroundStyle(accent.highlight)
                }
            }
        }
        .tint(accent.controlTrack)
        .disabled(saving)
    }

    private func save(_ allowed: Bool) {
        guard !saving else { return }
        saving = true
        failed = false
        Task { @MainActor in
            defer { saving = false }
            guard let user = clerk.user, user.id == userId, chatViewModel.usageAccount === account else { return }
            do {
                try await ChatCreditsPreference.save(
                    metadata: user.unsafeMetadata, workspace: account.workspace, enabled: allowed
                ) { patch in
                    guard clerk.user?.id == userId, chatViewModel.usageAccount === account else { throw CancellationError() }
                    return try await user.updateMetadata(unsafeMetadata: patch).unsafeMetadata
                }
                guard clerk.user?.id == userId, chatViewModel.usageAccount === account else { return }
                await account.credentials.renewChatAccess(creditsRanOut: false)
            } catch {
                failed = true
            }
        }
    }
}

// Page Truncation Limit Picker View
struct PageTruncationLimitPickerView: View {
    @ObservedObject private var profileManager = ProfileManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    var body: some View {
        let options = Constants.WebSearch.fetchMaxCharOptions(including: profileManager.webFetchMaxChars)
        List(options, id: \.self) { limit in
            Button(action: {
                profileManager.setWebFetchMaxChars(limit)
                dismiss()
            }) {
                HStack {
                    Text(Constants.WebSearch.fetchMaxCharsLabel(for: limit))
                    Spacer()
                    if profileManager.webFetchMaxChars == limit {
                        Image(tinfoil: .checkmark)
                            .foregroundColor(accent.highlight)
                    }
                }
            }
            .foregroundColor(.primary)
            .accessibilityAddTraits(profileManager.webFetchMaxChars == limit ? .isSelected : [])
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Page truncation limit")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// Language Picker View
struct LanguagePickerView: View {
    let languages: [String]
    @ObservedObject private var profileManager = ProfileManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    var body: some View {
        let normalizedSelection = ResponseLanguageResolver.normalizedSelection(profileManager.language)
        List(languages, id: \.self) { language in
            Button(action: {
                profileManager.setLanguage(language)
                dismiss()
            }) {
                HStack {
                    Text(ResponseLanguageResolver.displayName(for: language))
                    Spacer()
                    if normalizedSelection == language {
                        Image(tinfoil: .checkmark)
                            .foregroundColor(accent.highlight)
                    }
                }
            }
            .foregroundColor(.primary)
            .accessibilityAddTraits(normalizedSelection == language ? .isSelected : [])
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Response Language")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// Chat Font Picker View
struct ChatFontPickerView: View {
    @ObservedObject private var profileManager = ProfileManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    var body: some View {
        List(ChatFont.choices, id: \.self) { font in
            Button(action: {
                profileManager.setChatFont(font)
                dismiss()
            }) {
                HStack {
                    Text(font.displayName)
                        .font(font.font(.body))
                    Spacer()
                    if profileManager.chatFont == font {
                        Image(tinfoil: .checkmark)
                            .foregroundColor(accent.highlight)
                    }
                }
            }
            .foregroundColor(.primary)
            .accessibilityAddTraits(profileManager.chatFont == font ? .isSelected : [])
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Chat Font")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// Chat Text Size Picker View
struct ChatTextSizePickerView: View {
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var profileManager = ProfileManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    var body: some View {
        List {
            Section {
                ForEach(ChatTextSize.allCases, id: \.self) { size in
                    Button(action: {
                        settings.chatTextSize = size
                        dismiss()
                    }) {
                        HStack {
                            Text(size.displayName)
                                .font(profileManager.chatFont.font(.body))
                                .chatTextSize(size)
                            Spacer()
                            if settings.chatTextSize == size {
                                Image(tinfoil: .checkmark)
                                    .foregroundColor(accent.highlight)
                            }
                        }
                    }
                    .foregroundColor(.primary)
                    .accessibilityAddTraits(settings.chatTextSize == size ? .isSelected : [])
                    .listRowBackground(Color.cardSurface(for: colorScheme))
                }
            } footer: {
                Text("Sets the size of chat messages on this device, relative to the text size in iOS Settings.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Text Size")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// Profile Editor View
struct ProfileEditorView: View {
    @Binding var firstName: String
    @Binding var lastName: String
    @Binding var isUpdating: Bool
    @Binding var errorMessage: String?
    let onSave: () -> Void
    let onCancel: () -> Void
    
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focusedField: Field?
    
    enum Field {
        case firstName, lastName
    }
    
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("First Name", text: $firstName)
                        .textContentType(.givenName)
                        .focused($focusedField, equals: .firstName)
                        .disabled(isUpdating)
                    
                    TextField("Last Name", text: $lastName)
                        .textContentType(.familyName)
                        .focused($focusedField, equals: .lastName)
                        .disabled(isUpdating)
                } header: {
                    Text("Name")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
                
                if let error = errorMessage {
                    Section {
                        Text(error)
                            .foregroundColor(.red)
                            .font(.caption)
                    }
                    .listRowBackground(Color.cardSurface(for: colorScheme))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.settingsBackground(for: colorScheme))
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") {
                        onSave()
                    }
                    .fontWeight(.semibold)
                    .disabled(isUpdating)
                }
            }
            .overlay {
                if isUpdating {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.3))
                }
            }
        }
        .onAppear {
            focusedField = .firstName
        }
    }
}

// Default Prompt Preset View
struct DefaultPromptPresetView: View {
    @ObservedObject private var profileManager = ProfileManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    private var customPresets: [PromptPreset] {
        profileManager.allPromptPresets.filter { !$0.isBuiltIn }
    }

    private var builtInPresets: [PromptPreset] {
        profileManager.allPromptPresets.filter { $0.isBuiltIn }
    }

    /// A stored default that does not resolve locally (deleted elsewhere or
    /// not yet synced). New chats fall back to the Tinfoil default meanwhile.
    private var isDefaultUnavailable: Bool {
        !profileManager.defaultPromptPresetId.isEmpty && profileManager.defaultPromptPreset == nil
    }

    var body: some View {
        Form {
            Section {
                presetRow(id: nil, name: "Tinfoil default", icon: .quote)
                if isDefaultUnavailable {
                    HStack(spacing: 12) {
                        Image(tinfoil: .warning)
                            .font(.system(size: 16))
                            .foregroundColor(.secondary)
                            .frame(width: 24)
                        Text("Unavailable")
                            .font(.body)
                        Spacer()
                        Image(tinfoil: .checkmark)
                            .font(.body.weight(.semibold))
                            .foregroundColor(accent.highlight)
                            .accessibilityLabel("Selected")
                    }
                }
            } footer: {
                Text(
                    isDefaultUnavailable
                        ? "Your default prompt is unavailable. It may have been deleted or not finished syncing; new chats use the Tinfoil default until it is."
                        : "New chats start with this prompt. You can still switch prompts in any chat."
                )
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            if !customPresets.isEmpty {
                Section {
                    ForEach(customPresets) { preset in
                        presetRow(id: preset.id, name: preset.name, icon: preset.icon)
                    }
                } header: {
                    Text("Your Prompts")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }

            Section {
                ForEach(builtInPresets) { preset in
                    presetRow(id: preset.id, name: preset.name, icon: preset.icon)
                }
            } header: {
                Text("Built-in")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Default Prompt")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func presetRow(id: String?, name: String, icon: TinfoilIcon) -> some View {
        let isSelected = id == nil
            ? profileManager.defaultPromptPresetId.isEmpty
            : profileManager.defaultPromptPresetId == id
        Button {
            profileManager.setDefaultPromptPreset(id)
        } label: {
            HStack(spacing: 12) {
                Image(tinfoil: icon)
                    .font(.system(size: 16))
                    .foregroundColor(.secondary)
                    .frame(width: 24)
                Text(name)
                    .font(.body)
                    .foregroundColor(.primary)
                Spacer()
                if isSelected {
                    Image(tinfoil: .checkmark)
                        .font(.body.weight(.semibold))
                        .foregroundColor(accent.highlight)
                        .accessibilityLabel("Selected")
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
