//
//  ChatTextSize.swift
//  TinfoilChat
//
//  The size a conversation's text is set in, against the system text size:
//  its messages, the thinking behind a reply and the message field. The
//  device keeps it, not the profile: the size that suits a phone does not
//  suit a monitor.
//

import SwiftUI

enum ChatTextSize: String, CaseIterable {
    case small
    case `default`
    case large
    case extraLarge = "x-large"
    case largest = "xx-large"

    /// What Settings calls the size.
    var displayName: String {
        switch self {
        case .small: return "Small"
        case .default: return "Default"
        case .large: return "Large"
        case .extraLarge: return "Extra large"
        case .largest: return "Largest"
        }
    }

    /// How many of the system's text sizes the size sets text above the
    /// system's, or below it when negative.
    private var steps: Int {
        switch self {
        case .small: return -2
        case .default: return 0
        case .large: return 1
        case .extraLarge: return 2
        case .largest: return 3
        }
    }

    /// The text size the conversation is set in when the system's is
    /// `systemTextSize`, within the sizes the system has.
    func textSize(from systemTextSize: DynamicTypeSize) -> DynamicTypeSize {
        let sizes = DynamicTypeSize.allCases
        guard let index = sizes.firstIndex(of: systemTextSize) else { return systemTextSize }
        let shifted = min(max(index + steps, sizes.startIndex), sizes.index(before: sizes.endIndex))
        return sizes[shifted]
    }
}

extension EnvironmentValues {
    /// The size the conversation a view belongs to is set in.
    @Entry var chatTextSize: ChatTextSize = .default
}

extension View {
    /// Sets the view's text at a size against the system text size it would
    /// otherwise have. Inside it the system text size is the conversation's,
    /// so it is applied once, where the conversation's text starts.
    func chatTextSize(_ size: ChatTextSize) -> some View {
        modifier(ChatTextSizing(size: size))
    }
}

private struct ChatTextSizing: ViewModifier {
    let size: ChatTextSize
    @Environment(\.dynamicTypeSize) private var systemTextSize

    func body(content: Content) -> some View {
        content.dynamicTypeSize(size.textSize(from: systemTextSize))
    }
}
