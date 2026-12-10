//
//  Accent.swift
//  TinfoilChat
//
//  The color of the app's actions, selections and highlights. The profile
//  keeps it, so an account that syncs has the same accent on every device
//  and on the web, whose presets these match.
//

import SwiftUI
import UIKit

extension Accent {
    /// The accents Settings offers, in the order it shows them.
    static let choices: [Accent] = [.blue, .oak, .teal, .twilight, .neutral]

    /// The accent a profile's value shows as: the default for none, and for
    /// one this app does not know.
    static func shown(_ value: Components.Schemas.Profile.AccentPayload?) -> Accent {
        value?.value1 ?? ProfileDefaults.accent
    }

    /// What assistive technology calls the accent's swatch, which shows no
    /// name.
    var accessibilityName: String {
        switch self {
        case .blue: return "Blue"
        case .oak: return "Pale oak"
        case .teal: return "Teal"
        case .twilight: return "Twilight"
        case .neutral: return "Neutral"
        }
    }

    /// The fill of buttons, selected tabs, toggles and other filled controls.
    var primary: Color {
        switch self {
        case .blue: return .steelMist
        case .oak: return .paleOak
        case .teal: return Self.adaptive(light: .tinfoilAccentDark, dark: .lightTeal)
        case .twilight: return Self.adaptive(light: .twilight, dark: .twilightLight)
        case .neutral: return Self.adaptive(light: .midnightPetrol, dark: .bone)
        }
    }

    /// The text and icons drawn on `primary`.
    var primaryForeground: Color {
        switch self {
        case .blue, .oak: return .midnightPetrol
        case .teal, .twilight, .neutral: return Self.adaptive(light: .bone, dark: .midnightPetrol)
        }
    }

    /// The track of a switch or slider that is on, under its white knob.
    /// Neutral's fill is near white in dark mode, so its track there is a
    /// mid tone that both the knob and the dark surfaces around it show on.
    var controlTrack: Color {
        switch self {
        case .blue, .oak, .teal, .twilight: return primary
        case .neutral: return Self.adaptive(light: .midnightPetrol, dark: .petrolSlate)
        }
    }

    /// Accent text, icons, borders and indicators drawn on the app's
    /// surfaces, readable on each of them.
    var highlight: Color {
        switch self {
        case .blue: return Self.adaptive(light: .tinfoilAccentDark, dark: .steelMist)
        case .oak: return Self.adaptive(light: .darkOak, dark: .paleOak)
        case .teal: return Self.adaptive(light: .tinfoilAccentDark, dark: .lightTeal)
        case .twilight: return Self.adaptive(light: .twilight, dark: .twilightLight)
        case .neutral: return Self.adaptive(light: .midnightPetrol, dark: .bone)
        }
    }

    private static func adaptive(light: Color, dark: Color) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }
}

extension EnvironmentValues {
    /// The accent the account chose.
    @Entry var accent: Accent = ProfileDefaults.accent
}
