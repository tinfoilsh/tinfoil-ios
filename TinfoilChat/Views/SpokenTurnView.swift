//
//  SpokenTurnView.swift
//  TinfoilChat
//

import SwiftUI

private enum SpokenTurnLayout {
    static let cornerRadius: CGFloat = 16
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 8
    static let spacing: CGFloat = 6
    static let lineSpacing: CGFloat = 2
    static let overheardOpacity = 0.5
    static let overheardFadeSeconds = 0.5
}

/// A spoken question in which a voice other than the conversation's first
/// is heard: each speaker's words in a bubble of their own. The first
/// speaker's look as typed words do, and a shade sets every other speaker's
/// apart. Nobody is named on screen: who spoke is said to VoiceOver alone.
/// Words the voice session took as not said to the assistant are dimmed.
struct SpokenTurnView: View {
    let parts: [SpokenPart]
    let isDarkMode: Bool

    @Environment(\.chatFont) private var chatFont

    var body: some View {
        VStack(alignment: .trailing, spacing: SpokenTurnLayout.spacing) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                bubble(part)
            }
        }
    }

    private func bubble(_ part: SpokenPart) -> some View {
        let shade = VoiceSpeakers.shade(of: part.speaker)
        return Text(part.text)
            .font(chatFont.font(.body))
            .lineSpacing(SpokenTurnLayout.lineSpacing)
            .foregroundColor(shade == nil ? Color.userMessageForeground(isDarkMode: isDarkMode) : Color.speakerShadeForeground)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SpokenTurnLayout.horizontalPadding)
            .padding(.vertical, SpokenTurnLayout.verticalPadding)
            .background {
                if let shade {
                    RoundedRectangle(cornerRadius: SpokenTurnLayout.cornerRadius)
                        .fill(Color.speakerShade(shade))
                } else {
                    firstSpeakerFill
                }
            }
            .opacity(part.overheard ? SpokenTurnLayout.overheardOpacity : 1)
            .animation(.easeInOut(duration: SpokenTurnLayout.overheardFadeSeconds), value: part.overheard)
            .accessibilityLabel(Self.spokenLabel(part))
    }

    @ViewBuilder
    private var firstSpeakerFill: some View {
        if #available(iOS 26, *) {
            RoundedRectangle(cornerRadius: SpokenTurnLayout.cornerRadius)
                .fill(.thickMaterial)
        } else {
            RoundedRectangle(cornerRadius: SpokenTurnLayout.cornerRadius)
                .fill(Color.userMessageBackground(isDarkMode: isDarkMode))
        }
    }

    /// What VoiceOver reads of a part: who said it, that it was not said to
    /// the assistant when it was overheard, then the words.
    static func spokenLabel(_ part: SpokenPart) -> String {
        "Speaker \(part.speaker)\(part.overheard ? ", not to the assistant" : ""): \(part.text)"
    }
}
