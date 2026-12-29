//
//  HomeScreenQuickActionSceneDelegate.swift
//  TinfoilChat
//
//  Copyright © 2026 Tinfoil. All rights reserved.
//

import UIKit

@MainActor
final class HomeScreenQuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    static func quickActions(
        hasPremiumAccess: Bool,
        offersVoice: Bool,
        isCloudSyncEnabled: Bool
    ) -> [UIApplicationShortcutItem] {
        var items = [
            UIApplicationShortcutItem(
                type: Constants.HomeScreenQuickActions.newChat,
                localizedTitle: "New Chat",
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "square.and.pencil"),
                userInfo: nil
            ),
        ]
        if offersVoice {
            items.append(
                UIApplicationShortcutItem(
                    type: Constants.HomeScreenQuickActions.voiceMode,
                    localizedTitle: "Voice Mode",
                    localizedSubtitle: nil,
                    icon: UIApplicationShortcutIcon(systemImageName: "waveform"),
                    userInfo: nil
                )
            )
        }
        if hasPremiumAccess && isCloudSyncEnabled {
            items.append(
                UIApplicationShortcutItem(
                    type: Constants.HomeScreenQuickActions.projects,
                    localizedTitle: "Projects",
                    localizedSubtitle: nil,
                    icon: UIApplicationShortcutIcon(systemImageName: "folder"),
                    userInfo: nil
                )
            )
        }
        items.append(
            UIApplicationShortcutItem(
                type: Constants.HomeScreenQuickActions.favorites,
                localizedTitle: "Favorites",
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "pin"),
                userInfo: nil
            )
        )
        return items
    }

    static func refreshQuickActions(
        hasPremiumAccess: Bool,
        offersVoice: Bool,
        isCloudSyncEnabled: Bool
    ) {
        UIApplication.shared.shortcutItems = quickActions(
            hasPremiumAccess: hasPremiumAccess,
            offersVoice: offersVoice,
            isCloudSyncEnabled: isCloudSyncEnabled
        )
    }

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let scene = scene as? UIWindowScene { PrivacyCover.shared.observeCapture(in: scene) }
        guard let shortcutItem = connectionOptions.shortcutItem else { return }
        _ = handle(shortcutItem)
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(handle(shortcutItem))
    }

    private func handle(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        let action: AppIntentCoordinator.Action

        switch shortcutItem.type {
        case Constants.HomeScreenQuickActions.newChat:
            action = .newChat
        case Constants.HomeScreenQuickActions.voiceMode:
            action = .startVoiceConversation(requireConfirmation: false)
        case Constants.HomeScreenQuickActions.projects:
            // Offered only with Premium; the projects open only if the
            // account still has it once the action runs.
            action = .showProjects
        case Constants.HomeScreenQuickActions.favorites:
            action = .showFavorites
        default:
            return false
        }

        AppIntentCoordinator.shared.enqueue(action)
        return true
    }
}
