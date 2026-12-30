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
    private static let drawingWidth: CGFloat = 240
    private static let channels = 4
    /// The most a color channel may be off, of 255, where two drawings agree.
    private static let channelTolerance = 3.0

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

    /// The bytes of a part's bubble drawn on the chat's page, four to a pixel.
    @MainActor
    private static func drawn(_ part: SpokenPart, isDarkMode: Bool) throws -> [UInt8] {
        let view = SpokenTurnView(parts: [part], isDarkMode: isDarkMode)
            .padding()
            .frame(width: drawingWidth)
            .background(Color.chatBackground(isDarkMode: isDarkMode))
            .environment(\.colorScheme, isDarkMode ? .dark : .light)
        let image = try #require(ImageRenderer(content: view).cgImage)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * channels)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: UInt8.bitWidth,
                bytesPerRow: image.width * channels, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    @Test(arguments: [false, true]) @MainActor
    func anOverheardShadeDimsAsOneWithItsWordsOverThePage(isDarkMode: Bool) throws {
        let part = SpokenPart(speaker: 2, text: "Not this year.")
        let full = try Self.drawn(part, isDarkMode: isDarkMode)
        let dimmed = try Self.drawn(SpokenPart(speaker: part.speaker, text: part.text, overheard: true), isDarkMode: isDarkMode)
        try #require(full.count == dimmed.count)
        // The padding leaves the page alone at the drawing's first pixel.
        let page = full.prefix(Self.channels).map { Double($0) }
        let opacity = Constants.Voice.Speakers.overheardOpacity
        var bubble = 0
        var furthest = 0.0
        for index in full.indices {
            let shown = Double(full[index])
            if shown != page[index % Self.channels] { bubble += 1 }
            let expected = opacity * shown + (1 - opacity) * page[index % Self.channels]
            furthest = max(furthest, abs(Double(dimmed[index]) - expected))
        }
        #expect(bubble > 0)
        #expect(furthest <= Self.channelTolerance, "\(furthest)")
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
