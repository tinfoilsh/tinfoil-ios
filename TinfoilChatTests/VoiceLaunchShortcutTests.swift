//
//  VoiceLaunchShortcutTests.swift
//  TinfoilChatTests
//
//  Copyright © 2026 Tinfoil. All rights reserved.
//

import Foundation
import Testing
import UIKit
@testable import TinfoilChat

@Suite("Voice launch shortcuts and deep links")
struct VoiceLaunchShortcutTests {
    @Test(arguments: [
        "tinfoil://voice",
        "tinfoil://voice/",
        "TINFOIL://VOICE",
        "tinfoil://voice?source=shortcut"
    ])
    func voiceDeepLinksMapToVoiceConversation(_ rawURL: String) throws {
        let url = try #require(URL(string: rawURL))
        #expect(AppIntentCoordinator.action(for: url) == .startVoiceConversation(requireConfirmation: true))
    }

    @Test(arguments: [
        "tinfoil://settings",
        "tinfoil://voice/extra",
        "https://tinfoil.sh/voice",
        "tinfoil://",
        "tinfoil:voice"
    ])
    func unrelatedURLsDoNotMapToVoiceConversation(_ rawURL: String) throws {
        let url = try #require(URL(string: rawURL))
        #expect(AppIntentCoordinator.action(for: url) == nil)
    }

    @Test
    @MainActor
    func quickActionsIncludeVoiceModeOnlyWhenOffered() {
        let withVoice = HomeScreenQuickActionSceneDelegate.quickActions(
            hasPremiumAccess: true,
            offersVoice: true,
            isCloudSyncEnabled: true
        )
        #expect(withVoice.map(\.type) == [
            Constants.HomeScreenQuickActions.newChat,
            Constants.HomeScreenQuickActions.voiceMode,
            Constants.HomeScreenQuickActions.projects,
            Constants.HomeScreenQuickActions.favorites
        ])

        let withoutVoice = HomeScreenQuickActionSceneDelegate.quickActions(
            hasPremiumAccess: true,
            offersVoice: false,
            isCloudSyncEnabled: true
        )
        #expect(withoutVoice.map(\.type) == [
            Constants.HomeScreenQuickActions.newChat,
            Constants.HomeScreenQuickActions.projects,
            Constants.HomeScreenQuickActions.favorites
        ])

        let withoutCloudSync = HomeScreenQuickActionSceneDelegate.quickActions(
            hasPremiumAccess: true,
            offersVoice: true,
            isCloudSyncEnabled: false
        )
        #expect(withoutCloudSync.map(\.type) == [
            Constants.HomeScreenQuickActions.newChat,
            Constants.HomeScreenQuickActions.voiceMode,
            Constants.HomeScreenQuickActions.favorites
        ])

        let freeUser = HomeScreenQuickActionSceneDelegate.quickActions(
            hasPremiumAccess: false,
            offersVoice: false,
            isCloudSyncEnabled: true
        )
        #expect(freeUser.map(\.type) == [
            Constants.HomeScreenQuickActions.newChat,
            Constants.HomeScreenQuickActions.favorites
        ])
    }
}
