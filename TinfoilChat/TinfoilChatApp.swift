//
//  TinfoilChatApp.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.
//

import SwiftUI
import Sentry
import RevenueCat

import UIKit
import ClerkKit
import FirebaseCore
import FirebaseMessaging
import UserNotifications

@main
struct TinfoilChatApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var clerk: Clerk
    @StateObject private var appConfig = AppConfig.shared
    @StateObject private var authManager = AuthManager()
    @ObservedObject private var appLock = AppLock.shared
    @ObservedObject private var profileManager = ProfileManager.shared
    @State private var isReplayingOnboarding = false

    init() {
        StorageKeysMigration.migrateIfNeeded()
        LegacyStoragePurge.purgeIfNeeded()
        #if DEBUG
        _isReplayingOnboarding = State(initialValue: ProcessInfo.processInfo.arguments.contains(
            Constants.Onboarding.replayLaunchArgument
        ))
        #endif
        Clerk.configure(
            publishableKey: AppConfig.shared.clerkPublishableKey,
            options: Clerk.Options(telemetryEnabled: false)
        )
        _clerk = State(initialValue: Clerk.shared)
    }
    
    var body: some Scene {
        WindowGroup {
            Group {
                if !appLock.hasOpened {
                    LoadingScreen()
                } else if appConfig.isInitialized {
                    if !appConfig.isAppVersionSupported {
                        UpdateRequiredView()
                    } else if isReplayingOnboarding {
                        OnboardingView {
                            isReplayingOnboarding = false
                        }
                    } else {
                        ContentView()
                            .environment(clerk)
                            .environmentObject(authManager)
                            .task {
                                // Pass the clerk instance to auth manager
                                authManager.setClerk(clerk)

                                do {
                                    try await clerk.refreshClient()
                                    
                                    // Initialize authentication state
                                    await authManager.initializeAuthState()

                                    // Add observer for Clerk auth state changes
                                    NotificationCenter.default.addObserver(
                                        forName: NSNotification.Name("ClerkUserChanged"),
                                        object: nil,
                                        queue: .main
                                    ) { _ in
                                        Task {
                                            await authManager.initializeAuthState()
                                        }
                                    }
                                } catch {
                                }
                        }
                    }
                } else if let error = appConfig.initializationError {
                    if !appConfig.networkMonitor.isConnected {
                        NoInternetView {
                            Task {
                                await appConfig.loadRemoteConfig()
                            }
                        }
                    } else {
                        InitializationFailedView(
                            errorMessage: error.localizedDescription
                        ) {
                            Task {
                                await appConfig.loadRemoteConfig()
                            }
                        }
                    }
                } else {
                    LoadingScreen()
                }
            }
            .onOpenURL { url in
                if let action = AppIntentCoordinator.action(for: url) {
                    AppIntentCoordinator.shared.enqueue(action)
                    return
                }
                // Handle URL redirects from authentication
                // Immediately check auth state when app reopens from OAuth
                Task {
                    do {
                        try await clerk.refreshClient()
                        if clerk.user != nil {
                            await authManager.initializeAuthState()
                            // Post immediate completion notification
                            NotificationCenter.default.post(name: NSNotification.Name("AuthenticationCompleted"), object: nil)
                            NotificationCenter.default.post(name: NSNotification.Name("CheckAuthState"), object: nil)
                        }
                    } catch {
                        // Fallback to the slower checking method
                        NotificationCenter.default.post(name: NSNotification.Name("CheckAuthState"), object: nil)
                    }
                }
            }
            .environment(\.accent, profileManager.accent)
        }
    }
}

// MARK: - AppDelegate
class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        PrivacyCover.shared.install()

        // Configure RevenueCat
        RevenueCatManager.shared.configure(apiKey: "appl_NsqQinGVxyvuivFgGKjKcIqHlsk")

        // Configure Sentry
        if Constants.Observability.sendsReports {
            SentrySDK.start(configureOptions: Self.configureSentry)
        }

        // Before any scene shows, so it cannot remove a key file being shared.
        do {
            try EncryptionKeyFile.removeExports()
        } catch {
            SentrySDK.capture(error: error)
        }
        do {
            try ExportedFile.removeAll()
        } catch {
            SentrySDK.capture(error: error)
        }

        Task.detached(priority: .utility) {
            for error in ManagedFileStore.shared.sweepOnStartup() {
                SentrySDK.capture(error: error)
            }
        }

        // Ignore SIGPIPE so broken streaming connections surface as errors instead of crashes.
        // Must be set after SentrySDK.start which installs its own signal handlers.
        signal(SIGPIPE, SIG_IGN)

        FirebasePush.shared.resumeRevocation()
        // Set before launching ends, so a notification tapped to launch the
        // app reaches it.
        UNUserNotificationCenter.current().delegate = self

        return true
    }

    /// Sentry's setup for the crash and performance reports a release build sends.
    static func configureSentry(_ options: Options) {
        options.dsn = "https://6f1fb6f77a16359e4d05acd52bbb2b93@o4509288836694016.ingest.us.sentry.io/4509290148069376"
        options.tracesSampleRate = NSNumber(value: Constants.Observability.traceSampleRate)
        // A session carries the installation's ID, which identifies the device.
        options.enableAutoSessionTracking = false
        // A metric would carry it too, as its user.
        options.enableMetrics = false
        // Disable PII collection for privacy
        // For more information, visit: https://docs.sentry.io/platforms/apple/data-management/data-collected/
        options.sendDefaultPii = false
        // A failed request's event carries its headers, which include the
        // chat access token; breadcrumbs carry the URLs of images a reply
        // names; trace headers would tag requests to the chat service
        // with an id Sentry's events share.
        options.enableCaptureFailedRequests = false
        options.enableNetworkBreadcrumbs = false
        options.tracePropagationTargets = []
        // Navigation titles, tapped controls, file paths and URLs can all name private content.
        options.enableAutoBreadcrumbTracking = false
        options.enableUserInteractionTracing = false
        options.enableUIViewControllerTracing = false
        options.enableFileIOTracing = false
        options.enableNetworkTracking = false
        options.enableCoreDataTracing = false
        options.beforeBreadcrumb = PasskeyDiagnostics.reportingBreadcrumb
        // Sentry gives an event without a user the installation's ID as one,
        // and its app context a hash of the device's identifier for this
        // vendor: either would identify the device. Sentry 9 runs this for
        // performance transactions too; Sentry 10 needs beforeSendTransaction.
        options.beforeSend = { event in
            event.user = nil
            event.context?[Constants.Observability.appContextKey]?[Constants.Observability.deviceAppHashKey] = nil
            event.context?[Constants.Observability.errorUserInfoContextKey] = nil
            event.request = nil
            event.extra = nil
            event.error = nil
            event.fingerprint = PasskeyDiagnostics.reportingFingerprint(event.fingerprint)
            event.message = event.fingerprint.map { SentryMessage(formatted: $0.joined(separator: ": ")) }
            event.breadcrumbs = event.breadcrumbs?.compactMap(PasskeyDiagnostics.reportingBreadcrumb)
            for exception in event.exceptions ?? [] {
                exception.value = nil
                exception.mechanism?.desc = nil
                exception.mechanism?.data = nil
            }
            return event
        }

        // Configure profiling. Visit https://docs.sentry.io/platforms/apple/profiling/ to learn more.
        options.configureProfiling = { profileOptions in
            profileOptions.sessionSampleRate = Constants.Observability.profileSessionSampleRate
            profileOptions.lifecycle = .trace
        }

        // We only enable stack traces (anonymized) for privacy
        // Uncomment the following lines to add more data to your events
        // options.attachScreenshot = true // This adds a screenshot to the error events
        // options.attachViewHierarchy = true // This adds the view hierarchy to the error events
    }

    // MARK: Remote notifications

    // Firebase does not swizzle the app delegate, so it is given the
    // device's APNs token here.
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        if FirebaseApp.app() != nil {
            Messaging.messaging().apnsToken = deviceToken
        }
        FirebasePush.shared.apnsRegistered()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        FirebasePush.shared.apnsRegistrationFailed(error)
    }

    // MARK: UISceneSession Lifecycle
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = HomeScreenQuickActionSceneDelegate.self
        }
        return configuration
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // Called when the user discards a scene session
    }
}

// MARK: - Notifications
// UIKit calls these on the main thread and requires its completion handlers
// to be called there too, which the async forms of these methods do not do.
extension AppDelegate: @preconcurrency UNUserNotificationCenterDelegate {
    // A reply's notification is not shown while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let push = notification.request.content.userInfo
        let isReply = push[Constants.ReplyNotifications.typeKey] as? String == Constants.ReplyNotifications.replyReadyType
        completionHandler(isReply ? [] : [.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        let push = response.notification.request.content.userInfo
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              push[Constants.ReplyNotifications.typeKey] as? String == Constants.ReplyNotifications.replyReadyType,
              let tag = push[Constants.ReplyNotifications.tagKey] as? String else { return }
        AppIntentCoordinator.shared.openReplyChat(tag: tag)
    }
}

// MARK: - Loading Screen
/// The launch screen's logo, drawn where the launch screen draws it, with a
/// spinner below. The logo stays put as the launch screen gives way to this
/// and as the spinner appears.
struct LoadingScreen: View {
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        ZStack {
            Color("LaunchColor")
            // At its own size, centered in the whole window, as the launch
            // screen shows it.
            Image("LaunchLogo")
                .accessibilityLabel("Tinfoil")
                .overlay(alignment: .bottom) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: colorScheme == .dark ? .white : .gray))
                        .scaleEffect(Constants.UI.loadingSpinnerScale)
                        .alignmentGuide(.bottom) { $0[.top] - Constants.UI.loadingSpinnerSpacing }
                }
        }
        .ignoresSafeArea()
    }
}
