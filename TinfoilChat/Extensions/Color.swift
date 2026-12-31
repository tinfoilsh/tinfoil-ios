//
//  ColorExtension.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.

import SwiftUI
import UIKit

extension Color {
    // Brand colors
    static let tinfoilAccentDark = Color(hex: "004444")
    static let tinfoilAccentBlue = Color(hex: "10347D")
    static let tinfoilAccentBlueLight = Color(hex: "60A5FA")
    static let midnightPetrol = Color(hex: "05252E")
    static let bone = Color(hex: "F9F8F6")
    static let steelMist = Color(hex: "A8C7D1")

    // The accent presets' other shades (see Accent.swift)
    static let paleOak = Color(hex: "E6CCA8")
    static let darkOak = Color(hex: "7A5A2E")
    static let lightTeal = Color(hex: "7FB5B4")
    static let twilight = Color(hex: "6B5B95")
    static let twilightLight = Color(hex: "A89ACB")
    static let petrolSlate = Color(hex: "6F8F98")
    
    // App surface colors
    static let backgroundPrimary = Color(hex: "121212")
    static let chatSurfaceDark = Color(hex: "2C2C2E")
    static let chatSurfaceLight = Color(hex: "F2F2F7")
    static let sidebarButtonBackgroundDark = Color(hex: "2C2C2E")
    static let sidebarButtonBackgroundLight = Color.white
    static let cardSurfaceDark = Color(hex: "1C1C1E")
    static let cardSurfaceLight = Color.white
    static let chatBackgroundDark = backgroundPrimary
    static let chatBackgroundLight = Color.white
    static let temporaryChatBackgroundDark = Color(hex: "17191E")
    static let temporaryChatBackgroundLight = Color(hex: "F3F4F6")
    static let sidebarBackgroundDark = backgroundPrimary
    static let sidebarBackgroundLight = Color.white
    static let settingsBackgroundDark = backgroundPrimary
    static let settingsBackgroundLight = Color(UIColor.systemGroupedBackground)
    static let sheetBackgroundDark = Color(hex: "161616")
    static let sheetBackgroundLight = Color(UIColor.systemGroupedBackground)

    // Reasoning and messaging surfaces
    static let userMessageBackgroundDark = chatSurfaceDark
    static let userMessageBackgroundLight = chatSurfaceLight
    static let userMessageForegroundDark = Color.white
    static let userMessageForegroundLight = Color.black
    // The fills that set the speakers of a spoken question apart, and the
    // text they carry. They are the same in light and dark.
    static let speakerShadeBlue = Color(hex: "C0D9E3")
    static let speakerShadeGreen = Color(hex: "B3D6D1")
    static let speakerShadeGray = Color(hex: "C9D0D4")
    static let speakerShadeForeground = midnightPetrol
    // The background Textual's GitHub style gives inline code, which a
    // reply set in a bundled font repeats.
    static let inlineCodeBackgroundDark = Color(hex: "25262A")
    static let inlineCodeBackgroundLight = Color(hex: "F7F7F9")
    static let codeBlockBackgroundDark = Color(hex: "25262A")
    static let codeBlockBackgroundLight = Color(hex: "F7F7F9")


    // Convenience helpers for common surfaces
    static func chatSurface(isDarkMode: Bool) -> Color {
        isDarkMode ? chatSurfaceDark : chatSurfaceLight
    }
    
    static func sidebarButtonBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? sidebarButtonBackgroundDark : sidebarButtonBackgroundLight
    }
    
    static func cardSurface(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? cardSurfaceDark : cardSurfaceLight
    }
    
    static func chatBackground(isDarkMode: Bool, isTemporary: Bool = false) -> Color {
        if isTemporary {
            return isDarkMode ? temporaryChatBackgroundDark : temporaryChatBackgroundLight
        }
        return isDarkMode ? chatBackgroundDark : chatBackgroundLight
    }

    static func sidebarBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? sidebarBackgroundDark : sidebarBackgroundLight
    }

    static func settingsBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? settingsBackgroundDark : settingsBackgroundLight
    }

    static func sheetBackground(isDarkMode: Bool) -> Color {
        isDarkMode ? sheetBackgroundDark : sheetBackgroundLight
    }

    static func userMessageBackground(isDarkMode: Bool) -> Color {
        isDarkMode ? userMessageBackgroundDark : userMessageBackgroundLight
    }

    static func userMessageForeground(isDarkMode: Bool) -> Color {
        isDarkMode ? userMessageForegroundDark : userMessageForegroundLight
    }

    static func speakerShade(_ shade: SpeakerShade) -> Color {
        switch shade {
        case .blue: return speakerShadeBlue
        case .green: return speakerShadeGreen
        case .gray: return speakerShadeGray
        }
    }

    static func codeBlockBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? codeBlockBackgroundDark : codeBlockBackgroundLight
    }
}
