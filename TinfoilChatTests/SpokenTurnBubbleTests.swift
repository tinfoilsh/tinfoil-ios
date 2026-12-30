import SwiftUI
import Testing
import UIKit
@testable import TinfoilChat

@Suite("Spoken turn bubbles")
struct SpokenTurnBubbleTests {
    /// The contrast WCAG AA asks of body text.
    private static let minimumTextContrast = 4.5
    /// The hues the shades stay between, in degrees: green to blue.
    private static let hues = 150.0...230.0
    private static let degreesInATurn = 360.0

    private static func resolved(_ color: Color, in colorScheme: ColorScheme) -> Color.Resolved {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        return color.resolve(in: environment)
    }

    private static func luminance(_ color: Color.Resolved) -> Double {
        0.2126 * Double(color.linearRed) + 0.7152 * Double(color.linearGreen) + 0.0722 * Double(color.linearBlue)
    }

    @Test(arguments: SpeakerShade.allCases)
    func aShadeIsTheSameInLightAndDarkAndItsTextPassesAA(shade: SpeakerShade) {
        let light = Self.resolved(.speakerShade(shade), in: .light)
        let dark = Self.resolved(.speakerShade(shade), in: .dark)
        #expect(light == dark)
        let text = Self.luminance(Self.resolved(.speakerShadeForeground, in: .light))
        #expect(Self.resolved(.speakerShadeForeground, in: .dark) == Self.resolved(.speakerShadeForeground, in: .light))
        let ratio = (Self.luminance(light) + 0.05) / (text + 0.05)
        #expect(ratio >= Self.minimumTextContrast, "\(shade): \(ratio)")
    }

    @Test func aRowIsDrawnAgainWhenOnlyItsSpeakersChange() {
        var question = Message(id: "u", role: .user, content: "Shall we go? Not this year.")
        let row = ObservableMessageWrapper(message: question, isDarkMode: false, isLastMessage: true, isLoading: false)
        row.cachedHeight = 1
        row.update(message: question, isDarkMode: false, isLastMessage: true, isLoading: false, messageIndex: 0)
        #expect(row.cachedHeight == 1)
        question.spoken = [SpokenPart(speaker: 1, text: "Shall we go?"), SpokenPart(speaker: 2, text: "Not this year.")]
        row.update(message: question, isDarkMode: false, isLastMessage: true, isLoading: false, messageIndex: 0)
        #expect(row.cachedHeight == nil)
        row.cachedHeight = 1
        question.spoken[0].overheard = true
        row.update(message: question, isDarkMode: false, isLastMessage: true, isLoading: false, messageIndex: 0)
        #expect(row.cachedHeight == nil)
    }

    @Test func voiceOverIsToldWhichWordsWereNotSaidToTheAssistant() {
        let part = SpokenPart(speaker: 2, text: "Not this year.")
        #expect(SpokenTurnView.spokenLabel(part) == "Speaker 2: Not this year.")
        let overheard = SpokenPart(speaker: 2, text: "Not this year.", overheard: true)
        #expect(SpokenTurnView.spokenLabel(overheard) == "Speaker 2, not to the assistant: Not this year.")
    }

    @Test func theShadesStayBetweenGreenAndBlueAndNoTwoAreAlike() {
        let shades = SpeakerShade.allCases.map { Self.resolved(.speakerShade($0), in: .light) }
        #expect(Set(shades).count == SpeakerShade.allCases.count)
        for shade in SpeakerShade.allCases {
            var hue: CGFloat = 0
            #expect(UIColor(Color.speakerShade(shade)).getHue(&hue, saturation: nil, brightness: nil, alpha: nil))
            #expect(Self.hues.contains(Double(hue) * Self.degreesInATurn), "\(shade): \(hue)")
        }
    }
}
