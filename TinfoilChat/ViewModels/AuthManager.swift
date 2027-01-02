//
//  AuthManager.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.

import SwiftUI
import ClerkKit
import Combine
import OSLog
import Sentry

enum SubscriptionAccessPolicy {
    static func requiresCredentialRefresh(previous: Bool, current: Bool) -> Bool {
        previous != current
    }

    static func expirationDate(from expiresAt: String?) -> Date? {
        guard let expiresAt, !expiresAt.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let expirationDate = formatter.date(from: expiresAt) {
            return expirationDate
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: expiresAt)
    }

    static func isActive(status: String?, expiresAt: String?, now: Date = Date()) -> Bool {
        switch status {
        case "active", "trialing":
            guard let expiresAt, !expiresAt.isEmpty else { return true }
            guard let expirationDate = expirationDate(from: expiresAt) else { return false }
            return expirationDate > now
        case "canceled":
            guard let expirationDate = expirationDate(from: expiresAt) else { return false }
            return expirationDate > now
        default:
            return false
        }
    }

    static func scheduledExpiration(status: String?, expiresAt: String?, now: Date = Date()) -> Date? {
        guard isActive(status: status, expiresAt: expiresAt, now: now),
              let expirationDate = expirationDate(from: expiresAt) else { return nil }
        return expirationDate
    }

    static func manageSubscriptionURL(for publicMetadata: JSON?) -> URL {
        let source = publicMetadata?[Constants.Subscription.sourceMetadataKey]?.stringValue
        let store = publicMetadata?[Constants.Subscription.storeMetadataKey]?.stringValue
        return manageSubscriptionURL(source: source, store: store)
    }

    static func manageSubscriptionURL(source: String?, store: String?) -> URL {
        guard source == Constants.Subscription.revenueCatSource else {
            return Constants.Subscription.dashboardURL
        }
        if store == Constants.Subscription.playStore {
            return Constants.Subscription.playStoreSubscriptionsURL
        }
        return Constants.Subscription.appStoreSubscriptionsURL
    }
}

/// The signed-in user's details as last seen, kept between launches in the
/// keychain, on this device only. Older versions kept them, and whether the
/// user subscribed, in the defaults; the first read moves the details and
/// drops the rest.
struct CachedUserDataStore {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Auth")

    let keychain: KeychainStore
    let defaults: UserDefaults
    private let key = Constants.StorageKeys.Auth.userData
    /// The keychain can keep a write waiting for seconds, so the details are
    /// saved off the caller's thread, in the order they were given. A read or
    /// a removal waits for the saves before it, whichever store made them:
    /// the stores share the queue as they share the item they keep.
    private static let writes = DispatchQueue(label: "CachedUserDataStore", qos: .userInitiated)

    /// The details, and whether they are the copy an older version kept in
    /// the defaults, which go with the app: only this install can have kept
    /// that copy.
    func load() -> (data: Data, isFromOlderVersion: Bool)? {
        Self.writes.sync { read() }
    }

    private func read() -> (data: Data, isFromOlderVersion: Bool)? {
        defaults.removeObject(forKey: Constants.StorageKeys.Auth.subscription)
        do {
            let stored = try keychain.load(for: key, service: nil)
            let previous = defaults.data(forKey: key)
            if stored == nil, let previous {
                try keychain.save(previous, for: key, service: nil)
            }
            defaults.removeObject(forKey: key)
            return stored.map { ($0, false) } ?? previous.map { ($0, true) }
        } catch {
            // The copy older versions kept stays until it can be moved.
            Self.logger.error("Failed to read the signed-in user's details: \(error, privacy: .private)")
            return defaults.data(forKey: key).map { ($0, true) }
        }
    }

    func save(_ data: Data) {
        Self.writes.async { [keychain, key] in
            do {
                try keychain.save(data, for: key, service: nil)
            } catch {
                Self.logger.error("Failed to keep the signed-in user's details: \(error, privacy: .private)")
            }
        }
    }

    func clear() {
        Self.writes.sync {
            if !keychain.delete(for: key, service: nil) {
                Self.logger.error("Failed to remove the signed-in user's details")
            }
        }
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: Constants.StorageKeys.Auth.subscription)
    }
}

struct FeatureAnnouncement {
    enum Action { case showAndSave, retrySave, skip }

    let metadataKey: String

    // A second chat can open before Clerk refreshes the account's metadata.
    private var shown = Set<String>()
    private var unsaved = Set<String>()

    init(metadataKey: String) {
        self.metadataKey = metadataKey
    }

    func willShow(for userId: String, metadata: JSON?) -> Bool {
        metadata?[metadataKey]?.boolValue != true && !shown.contains(userId)
    }

    mutating func begin(for userId: String, metadata: JSON?) -> Action {
        guard metadata?[metadataKey]?.boolValue != true else { return .skip }
        if shown.insert(userId).inserted { return .showAndSave }
        return unsaved.remove(userId) == nil ? .skip : .retrySave
    }

    mutating func saveFailed(for userId: String) {
        unsaved.insert(userId)
    }
}

struct SubscriptionRefreshContext: Equatable {
    let userId: String
    let accountLifecycleGeneration: UInt

    func isCurrent(userId: String?, accountLifecycleGeneration: UInt) -> Bool {
        self.userId == userId && self.accountLifecycleGeneration == accountLifecycleGeneration
    }
}

@MainActor
class AuthManager: ObservableObject {
    private static let userIdKey = "id"

    let safeguards = SafeguardsStore()
    private var connectorsAnnouncement = FeatureAnnouncement(metadataKey: Constants.Connectors.Announcement.metadataKey)
    private var bunkerAnnouncement = FeatureAnnouncement(metadataKey: Constants.Bunker.Announcement.metadataKey)

    @Published var isAuthenticated = false {
        didSet {
            if oldValue != isAuthenticated { chatViewModel?.invalidateAccountPlayback() }
            synchronizeSafeguardsAccount()
        }
    }
    @Published var isLoading = true
    enum CreditRefresh { case ready, pending, failed }
    @Published private(set) var creditRefresh: CreditRefresh = .ready
    @Published var localUserData: [String: Any]? = nil {
        didSet {
            if oldValue?[Self.userIdKey] as? String != localUserId {
                creditRefresh = .ready
                chatViewModel?.invalidateAccountPlayback()
            }
            synchronizeSafeguardsAccount()
        }
    }
    @Published var hasActiveSubscription = false
    @Published private(set) var hasCompletedOnboarding = UserDefaults.standard.bool(
        forKey: Constants.StorageKeys.Settings.hasCompletedOnboarding
    )

    var needsOnboarding: Bool {
        OnboardingEligibility.shouldShow(
            isAuthLoaded: clerk?.isLoaded == true && !isLoading,
            isAuthenticated: isAuthenticated,
            userId: clerk?.user?.id,
            localUserId: localUserId,
            hasCompletedLocally: hasCompletedOnboarding,
            hasCompletedOnAccount: clerk?.user?.unsafeMetadata?[Constants.Onboarding.completionMetadataKey]?.boolValue == true
        )
    }

    func completeOnboarding() {
        guard isAuthenticated,
              let clerk,
              let user = clerk.user,
              user.id == localUserId else { return }

        UserDefaults.standard.set(true, forKey: Constants.StorageKeys.Settings.hasCompletedOnboarding)
        hasCompletedOnboarding = true
        let generation = accountLifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self,
                  self.accountLifecycleGeneration == generation,
                  self.localUserId == user.id,
                  clerk.user?.id == user.id else { return }
            do {
                try await user.updateMetadata(unsafeMetadata: .object([
                    Constants.Onboarding.completionMetadataKey: .bool(true)
                ]))
            } catch {
                SentrySDK.capture(error: error)
            }
        }
    }

    func presentConnectorsAnnouncement(for userId: String) -> Bool {
        presentAnnouncement(\.connectorsAnnouncement, for: userId)
    }

    func presentBunkerAnnouncement(for userId: String) -> Bool {
        presentAnnouncement(\.bunkerAnnouncement, for: userId)
    }

    func retryBunkerAnnouncementSaveIfNeeded(for userId: String) {
        _ = presentAnnouncement(\.bunkerAnnouncement, for: userId)
    }

    func willShowBunkerAnnouncement(for userId: String) -> Bool {
        guard isAuthenticated, localUserId == userId, let clerk,
              let user = clerk.user, user.id == userId, clerk.session != nil else { return false }
        return bunkerAnnouncement.willShow(for: userId, metadata: user.unsafeMetadata)
    }

    private func presentAnnouncement(
        _ announcement: ReferenceWritableKeyPath<AuthManager, FeatureAnnouncement>,
        for userId: String
    ) -> Bool {
        guard isAuthenticated, localUserId == userId, let clerk,
              let user = clerk.user, user.id == userId, let session = clerk.session else { return false }
        let action = self[keyPath: announcement].begin(for: userId, metadata: user.unsafeMetadata)
        guard action != .skip else { return false }
        let metadataKey = self[keyPath: announcement].metadataKey

        let generation = accountLifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard accountLifecycleGeneration == generation, localUserId == userId,
                  clerk.user?.id == userId, clerk.session?.id == session.id else {
                self[keyPath: announcement].saveFailed(for: userId)
                return
            }
            do {
                try await user.updateMetadata(unsafeMetadata: .object([
                    metadataKey: .bool(true)
                ]))
            } catch {
                self[keyPath: announcement].saveFailed(for: userId)
                SentrySDK.capture(error: error)
            }
        }
        return action == .showAndSave
    }

    func creditsEnabled(userId: String?, workspace: String?) -> Bool {
        guard creditRefresh == .ready, isAuthenticated, let userId, localUserId == userId,
              let user = clerk?.user, user.id == userId else { return false }
        return ChatCreditsPreference.enabled(metadata: user.unsafeMetadata, workspace: workspace)
    }

    func enableCredits(userId: String, workspace: String?) async throws {
        guard isAuthenticated, localUserId == userId, let user = clerk?.user, user.id == userId else {
            throw HarnessError.unauthenticated
        }
        let generation = accountLifecycleGeneration
        try await ChatCreditsPreference.save(metadata: user.unsafeMetadata, workspace: workspace, enabled: true) { patch in
            guard self.localUserId == userId, self.clerk?.user?.id == userId,
                  self.accountLifecycleGeneration == generation else { throw CancellationError() }
            return try await user.updateMetadata(unsafeMetadata: patch).unsafeMetadata
        }
        guard !Task.isCancelled, isAuthenticated, localUserId == userId, clerk?.user?.id == userId,
              accountLifecycleGeneration == generation else { throw CancellationError() }
        creditRefresh = .ready
    }

    func requireCreditRefresh() {
        if isAuthenticated { creditRefresh = .pending }
    }

    func refreshCreditPreference() async {
        guard isAuthenticated, let id = localUserId else { return }
        let generation = accountLifecycleGeneration
        creditRefresh = .pending
        guard let user = clerk?.user, user.id == id else {
            creditRefresh = .failed
            return
        }
        do {
            try await user.reload()
            guard !Task.isCancelled, localUserId == id, clerk?.user?.id == id,
                  generation == accountLifecycleGeneration else { return }
            creditRefresh = .ready
        } catch {
            guard !Task.isCancelled, creditRefresh == .pending, localUserId == id,
                  generation == accountLifecycleGeneration else { return }
            creditRefresh = .failed
        }
    }

    var hasCompletedVoiceOnboarding: Bool {
        guard let id = localUserId else { return false }
        if clerk?.user?.id == id, clerk?.user?.unsafeMetadata?[Constants.Voice.onboardingKey]?.boolValue == true { return true }
        return UserDefaults.standard.bool(forKey: "\(Constants.Voice.onboardingKey).\(id)")
    }

    func completeVoiceOnboarding() {
        guard let id = localUserId, isAuthenticated, clerk?.user?.id == id else { return }
        let key = Constants.Voice.onboardingKey
        UserDefaults.standard.set(true, forKey: "\(key).\(id)")
        let generation = accountLifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self, accountLifecycleGeneration == generation, localUserId == id,
                  let user = clerk?.user, user.id == id, user.unsafeMetadata?[key]?.boolValue != true else { return }
            do {
                try await user.updateMetadata(unsafeMetadata: .object([key: .bool(true)]))
            } catch {
                SentrySDK.capture(error: error)
            }
        }
    }

    var localUserId: String? {
        localUserData?[Self.userIdKey] as? String
    }
    
    private var cancellables = Set<AnyCancellable>()
    private var timer: Timer?
    private var clerk: Clerk?
    private var hasTriggeredSignIn = false
    private var accountSwitchTask: Task<Void, Never>?
    private var accountTeardownTask: Task<Void, Never>?
    private var accountTeardownId: UUID?
    private var subscriptionExpiryTask: Task<Void, Never>?
    private var subscriptionExpiryTaskId: UUID?
    private var accountLifecycleGeneration: UInt = 0
    
    // UserDefaults keys
    private let authStateKey = Constants.StorageKeys.Auth.state

    private let userDataStore = CachedUserDataStore(keychain: KeychainHelper.shared, defaults: .standard)
    /// The account's metadata, which no cache may keep.
    private let metadataSession = URLSession.ephemeralRefusingRedirects()

    private func applySubscriptionAccess(_ isActive: Bool) {
        let shouldRefreshCredentials = SubscriptionAccessPolicy.requiresCredentialRefresh(
            previous: hasActiveSubscription,
            current: isActive
        )
        hasActiveSubscription = isActive
        guard shouldRefreshCredentials else { return }
        chatViewModel?.subscriptionChanged()
    }

    private func updateSubscriptionAccess(status: String?, expiresAt: String?) {
        let now = Date()
        applySubscriptionAccess(SubscriptionAccessPolicy.isActive(
            status: status,
            expiresAt: expiresAt,
            now: now
        ))
        scheduleSubscriptionExpiration(status: status, expiresAt: expiresAt, now: now)
    }

    private func scheduleSubscriptionExpiration(status: String?, expiresAt: String?, now: Date) {
        cancelSubscriptionExpiration()
        guard let expirationDate = SubscriptionAccessPolicy.scheduledExpiration(
            status: status,
            expiresAt: expiresAt,
            now: now
        ) else { return }

        let taskId = UUID()
        let delay = expirationDate.timeIntervalSince(now)
        subscriptionExpiryTaskId = taskId
        subscriptionExpiryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, self.subscriptionExpiryTaskId == taskId else { return }
            self.subscriptionExpiryTask = nil
            self.subscriptionExpiryTaskId = nil
            self.applySubscriptionAccess(false)
            self.saveAuthState()
        }
    }

    private func cancelSubscriptionExpiration() {
        subscriptionExpiryTask?.cancel()
        subscriptionExpiryTask = nil
        subscriptionExpiryTaskId = nil
    }

    private func invalidateAccountLifecycle() {
        chatViewModel?.invalidateAccountPlayback()
        accountLifecycleGeneration &+= 1
    }

    private func synchronizeSafeguardsAccount() {
        safeguards.setUserId(isAuthenticated ? localUserId : nil)
    }

    private func isCurrentSubscriptionRefresh(
        _ context: SubscriptionRefreshContext,
        clerk expectedClerk: Clerk
    ) -> Bool {
        clerk === expectedClerk
            && expectedClerk.user?.id == context.userId
            && context.isCurrent(
                userId: localUserId,
                accountLifecycleGeneration: accountLifecycleGeneration
            )
    }
    
    // Reference to ChatViewModel for handling chat state
    private weak var chatViewModel: ChatViewModel?
    
    init() {
        // Try to load cached auth state from UserDefaults
        loadCachedAuthState()
        
    }
    
    func setChatViewModel(_ viewModel: ChatViewModel) {
        self.chatViewModel = viewModel
        
        // If already authenticated and clerk is set, trigger handleSignIn once
        // This handles the case where AuthManager loads before ChatViewModel
        if isAuthenticated, clerk != nil, clerk?.user != nil, !hasTriggeredSignIn {
            hasTriggeredSignIn = true
            viewModel.handleSignIn()
        }
        // Otherwise handleSignIn will be called from setClerk when authentication is confirmed
    }
    
    private func loadCachedAuthState() {
        if let userData = userDataStore.load(),
           let decodedUserData = try? JSONSerialization.jsonObject(with: userData.data) as? [String: Any] {
            localUserData = decodedUserData
            // An older version left this account signed in on this install,
            // so the key it kept without an account is this account's. It is
            // claimed here, before the chat view model can bind the key.
            if userData.isFromOlderVersion, let localUserId {
                EncryptionService.shared.claimUnownedKey(for: localUserId)
            }
        }
        
        isAuthenticated = UserDefaults.standard.bool(forKey: authStateKey)
        updateSubscriptionAccess(
            status: localUserData?["subscription_status"] as? String,
            expiresAt: localUserData?["subscription_expires_at"] as? String
        )
        
    }
    
    private func saveAuthState() {
        UserDefaults.standard.set(isAuthenticated, forKey: authStateKey)
        saveUserData()
    }

    private func saveUserData() {
        guard let userData = localUserData else {
            userDataStore.clear()
            return
        }
        if let encodedData = try? JSONSerialization.data(withJSONObject: userData) {
            userDataStore.save(encodedData)
        }
    }
    
    func setClerk(_ clerk: Clerk) {
        if self.clerk !== clerk {
            invalidateAccountLifecycle()
        }
        self.clerk = clerk
        // Check if clerk is already loaded and has a user
        if let user = clerk.user {
            if let cachedUserId = localUserId,
               cachedUserId != user.id {
                invalidateAccountLifecycle()
                hasTriggeredSignIn = true
                accountSwitchTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.clearAuthState()
                    await RevenueCatManager.shared.logoutUser()
                    // A sign-out may have completed while the cleanup
                    // above was suspended; only restore auth state when
                    // Clerk still reports the captured user.
                    guard self.clerk?.user?.id == user.id else { return }
                    self.updateUserData(from: user)
                    self.isAuthenticated = true
                    self.saveAuthState()
                    await RevenueCatManager.shared.loginUser(user.id)
                    guard self.clerk?.user?.id == user.id else { return }
                    if !self.hasTriggeredSignIn,
                       let chatVM = self.chatViewModel {
                        self.hasTriggeredSignIn = true
                        chatVM.handleSignIn()
                    }
                }
                return
            }
            // Update user data BEFORE setting isAuthenticated
            updateUserData(from: user)
            
            // Now set authenticated, which will trigger observers
            self.isAuthenticated = true
            
            // Handle sign in for chat if not already triggered
            if !hasTriggeredSignIn, let chatVM = chatViewModel {
                hasTriggeredSignIn = true
                chatVM.handleSignIn()
            }
        }
    }
    
    private func updateUserData(from user: ClerkKit.User) {
        let wasAuthenticated = isAuthenticated
        
        // Store relevant user data
        localUserData = [
            Self.userIdKey: user.id,
            "email": user.primaryEmailAddress?.emailAddress ?? "",
            "name": user.firstName ?? "",
            "fullName": "\(user.firstName ?? "") \(user.lastName ?? "")",
            "imageUrl": user.imageUrl,
            "hasImage": user.hasImage
        ]
        
        // Store subscription status if it exists
        if let publicMetadata = user.publicMetadata {
            // Check for subscription status in public metadata
            if let subscriptionStatus = publicMetadata["chat_subscription_status"] {
                let statusString = "\(subscriptionStatus)"
                let cleanedStatus = statusString.replacingOccurrences(of: "\"", with: "")

                var expiresAt: String? = nil
                if let expiresAtValue = publicMetadata["chat_subscription_expires_at"] {
                    let expiresAtString = "\(expiresAtValue)"
                    expiresAt = expiresAtString.replacingOccurrences(of: "\"", with: "")
                }

                updateSubscriptionAccess(
                    status: cleanedStatus,
                    expiresAt: expiresAt
                )

                // Store in localUserData
                localUserData?["subscription_status"] = cleanedStatus
                if let expiresAt {
                    localUserData?["subscription_expires_at"] = expiresAt
                }
            } else {
                updateSubscriptionAccess(status: nil, expiresAt: nil)
            }
        } else {
            updateSubscriptionAccess(status: nil, expiresAt: nil)
        }
        
        // Save updated state to UserDefaults
        saveAuthState()
        
        // Handle chat state changes if authentication or subscription status changed
        if !wasAuthenticated && isAuthenticated {
            if !hasTriggeredSignIn, let chatVM = chatViewModel {
                hasTriggeredSignIn = true
                chatVM.handleSignIn()
            }
        }
    }
    
    func initializeAuthState() async {
        guard let clerk = self.clerk else {
            isLoading = false
            return
        }

        do {
            if !clerk.isLoaded {
                try await clerk.refreshClient()
            }
        } catch {
            // Network or other error loading Clerk - preserve cached auth state
            // User will remain "authenticated" based on cached state until we can verify
            isLoading = false
            return
        }

        if let accountSwitchTask {
            await accountSwitchTask.value
            self.accountSwitchTask = nil
        }

        // Clerk loaded successfully - now we can trust clerk.user state
        let wasAuthenticated = isAuthenticated

        if let user = clerk.user {
            if let cachedUserId = localUserId,
               cachedUserId != user.id {
                await clearAuthState()
                await RevenueCatManager.shared.logoutUser()
            }
            isAuthenticated = true
            updateUserData(from: user)
            await RevenueCatManager.shared.loginUser(user.id)
        } else {
            if wasAuthenticated {
                // User was authenticated but Clerk confirms they're no longer signed in.
                // clearAuthState calls handleSignOut first (while auth is still true)
                // so that local chats can be saved to disk before clearing.
                await clearAuthState()
                await RevenueCatManager.shared.logoutUser()
            } else {
                isAuthenticated = false
            }
            cancelSubscriptionExpiration()
            hasActiveSubscription = false
        }

        isLoading = false
    }
    
    private func clearAuthState() async {
        invalidateAccountLifecycle()
        safeguards.setUserId(nil)
        if let accountTeardownTask {
            await accountTeardownTask.value
            return
        }

        let teardownId = UUID()
        let teardownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performAccountTeardown()
            self.chatViewModel?.completeAccountTeardown()
        }
        accountTeardownId = teardownId
        accountTeardownTask = teardownTask
        await teardownTask.value
        guard accountTeardownId == teardownId else { return }
        accountTeardownTask = nil
        accountTeardownId = nil
    }

    private func performAccountTeardown() async {
        // Every sign-out ends here, also one without a session left, an
        // account switch and an account's deletion: no notification of the
        // account reaches this device any longer.
        ReplyNotifications.shared.revoke()

        // Handle chat state BEFORE clearing auth so the view model can still
        // save the current chat (hasChatAccess depends on isAuthenticated).
        await chatViewModel?.handleSignOut()

        // Sign-out performs a full local wipe so that no content, encryption
        // keys, or personalization bleed into the next account on a shared
        // device. This runs before isAuthenticated is cleared below so the
        // view model can still resolve the signing-out user's id for the wipe.
        SettingsManager.shared.clearAllSettings()
        ProfileManager.shared.clearLocalProfileForAccountRemoval()
        if let chatViewModel {
            await chatViewModel.wipeLocalChatsForSignOut()
        } else if let localUserId {
            // No chat view model is attached (e.g. sign-out resolved before
            // the UI wired one up); wipe the files directly.
            ChatViewModel.wipeDeviceChats(userId: localUserId)
        }
        EncryptionService.shared.clearAllKeys()
        await DeviceEncryptionService.shared.clearKey()
        SharedImportCoordinator.shared.discardPendingImports()
        cancelSubscriptionExpiration()
        localUserData = nil
        isAuthenticated = false
        hasActiveSubscription = false
        hasTriggeredSignIn = false  // Reset the flag on sign out

        // Clear saved auth state
        UserDefaults.standard.removeObject(forKey: authStateKey)
        userDataStore.clear()
    }
    
    /// Signs the account out, unregistering this device for its
    /// notifications first unless the account was deleted: the control
    /// plane removes a deleted account's devices itself.
    func signOut(unregisteringDevice: Bool) async {
        invalidateAccountLifecycle()
        safeguards.setUserId(nil)
        // While the session that registered this device for notifications
        // still works.
        if unregisteringDevice, let localUserId {
            await ReplyNotifications.shared.unregisterDevice(userId: localUserId)
        }
        do {
            // If we have a Clerk instance, use it, otherwise fall back to Clerk.shared
            let clerk = self.clerk ?? Clerk.shared
            try await clerk.auth.signOut()
        } catch {
        }
        await clearAuthState()
    }
    
    /// Fetches subscription status directly from the API
    @discardableResult
    func fetchSubscriptionStatus() async -> Bool {
        guard let expectedClerk = clerk,
              let expectedUserId = expectedClerk.user?.id,
              expectedUserId == localUserId else { return false }
        let refreshContext = SubscriptionRefreshContext(
            userId: expectedUserId,
            accountLifecycleGeneration: accountLifecycleGeneration
        )
        guard let session = expectedClerk.session else { return false }
        guard let token = try? await session.getToken() ?? session.lastActiveToken?.jwt else { return false }
        guard isCurrentSubscriptionRefresh(refreshContext, clerk: expectedClerk) else { return false }
        
        do {
            let apiURL = "\(Constants.API.baseURL)/api/app/user-metadata"
            
            guard let url = URL(string: apiURL) else { return false }
            
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.addValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.addValue("application/json", forHTTPHeaderField: "Content-Type")
            
            let (data, response) = try await metadataSession.data(for: request)
            guard isCurrentSubscriptionRefresh(refreshContext, clerk: expectedClerk) else { return false }
            
            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else { return false }
            
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let publicMetadata = json["public_metadata"] as? [String: Any] ?? [:]
                let chatStatus = publicMetadata["chat_subscription_status"] as? String
                let expiresAt = publicMetadata["chat_subscription_expires_at"] as? String

                guard isCurrentSubscriptionRefresh(refreshContext, clerk: expectedClerk) else { return false }
                updateSubscriptionAccess(
                    status: chatStatus,
                    expiresAt: expiresAt
                )

                // Update local user data
                if localUserData != nil {
                    if let chatStatus {
                        localUserData?["subscription_status"] = chatStatus
                    } else {
                        localUserData?.removeValue(forKey: "subscription_status")
                    }
                    if let expiresAt {
                        localUserData?["subscription_expires_at"] = expiresAt
                    } else {
                        localUserData?.removeValue(forKey: "subscription_expires_at")
                    }
                }

                if localUserData != nil { saveUserData() }

                return true
            }
            return false
        } catch {
            // Handle error silently - subscription status will remain unchanged
            return false
        }
    }
} 
