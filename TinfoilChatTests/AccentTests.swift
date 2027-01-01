import Combine
import SwiftUI
import Testing
@testable import TinfoilChat

/// A control plane that issues one free key.
private struct FreeKeyControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

@Suite("Accent")
@MainActor
struct AccentTests {
    private static let maximumYields = 1_000
    /// The contrast WCAG AA asks of body text.
    private static let minimumTextContrast = 4.5
    /// The least contrast at which a switch's white knob still shows on its
    /// track. iOS's own green switch has about 2:1; Neutral's near-white
    /// fill in dark mode had 1.05:1, which hid the knob.
    private static let minimumKnobContrast = 1.5

    // MARK: - The profile

    /// A signed-out account, which keeps its settings in the given storage.
    static func account(_ settings: MemoryProfileStorage) -> HarnessAccount {
        let controlPlane = FreeKeyControlPlane()
        let credentials = HarnessCredentialProvider(
            identity: { _ in nil },
            chatAccess: ChatAccessCache(controlPlane: controlPlane) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: controlPlane)
        )
        return HarnessAccount(
            userId: nil,
            client: HarnessClient(credentials: credentials, transport: ScriptedTransport([]), languages: { ["en"] }),
            credentials: credentials,
            keyBytes: { nil },
            settings: settings,
            cloudSync: false
        )
    }

    /// Lets the tasks a change started run, until what they do shows.
    private static func settle(until done: () -> Bool) async {
        for _ in 0..<maximumYields where !done() { await Task.yield() }
    }

    @Test(.timeLimit(.minutes(1)))
    func anAccentThisAppDoesNotKnowShowsAsTheDefaultAndStaysInTheProfile() async throws {
        let settings = MemoryProfileStorage()
        settings.local = ["accent": "oak"]
        let account = Self.account(settings)
        let manager = ProfileManager()
        manager.bind(account)
        for await accent in manager.$accent.values where accent == .oak { break }

        // Another device, running a later app, picks an accent this one lacks.
        try await account.updateProfile(["accent": "magenta"])
        for await accent in manager.$accent.values where accent == ProfileDefaults.accent { break }
        #expect(settings.local["accent"] as? String == "magenta")

        // Picking the accent that shows, and changing another setting, leave it.
        manager.setAccent(ProfileDefaults.accent)
        manager.setLanguage("French")
        await Self.settle { settings.local["language"] != nil }
        #expect(settings.local["language"] as? String == "French")
        #expect(settings.local["accent"] as? String == "magenta")
        #expect(settings.changes == ["accent", "language"])
        account.dispose()
    }

    @Test(.timeLimit(.minutes(1)), arguments: Accent.choices.filter { $0 != ProfileDefaults.accent })
    func choosingAnAccentSavesTheValueTheProfileNamesItBy(accent: Accent) async throws {
        let settings = MemoryProfileStorage()
        let account = Self.account(settings)
        let manager = ProfileManager()
        manager.bind(account)
        #expect(manager.accent == ProfileDefaults.accent)

        manager.setAccent(accent)
        #expect(manager.accent == accent)

        await Self.settle { settings.local["accent"] != nil }
        #expect(settings.local as NSDictionary == ["accent": accent.rawValue] as NSDictionary)
        #expect(settings.changes == ["accent"])
        // The saved profile shows the accent again, as when the app next opens.
        #expect(Accent.shown(account.effectiveProfile.accent) == accent)
        account.dispose()
    }

    @Test func settingsOffersEveryAccentTheProfileCanName() {
        #expect(Set(Accent.choices) == Set(Accent.allCases))
        #expect(Accent.choices.count == Accent.allCases.count)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func onlyTheTintedWelcomeGridFollowsTheChosenAccent(_ scheme: ColorScheme) throws {
        let side = Constants.UI.TextureGrid.spacing * 2
        func render(_ accent: Accent, tinted: Bool) throws -> Data {
            let grid = GridTexture(isDarkMode: scheme == .dark, tinted: tinted)
                .environment(\.accent, accent)
                .environment(\.colorScheme, scheme)
                .frame(width: side, height: side)
            return try #require(ImageRenderer(content: grid).uiImage?.pngData())
        }
        let regular = try render(.teal, tinted: false)
        let temporary = try render(.teal, tinted: true)
        #expect(try render(.twilight, tinted: false) == regular)
        #expect(try render(.twilight, tinted: true) != temporary)
        #expect(temporary != regular)
    }

    // MARK: - Contrast

    @Test(arguments: Accent.allCases, [ColorScheme.light, .dark])
    func textOnAFilledControlPassesAA(accent: Accent, colorScheme: ColorScheme) {
        let ratio = Self.contrast(accent.primaryForeground, accent.primary, in: colorScheme)

        #expect(ratio >= Self.minimumTextContrast, "\(accent) \(colorScheme): \(ratio)")
    }

    @Test(arguments: Accent.allCases, [ColorScheme.light, .dark])
    func aSwitchsWhiteKnobShowsOnItsTrack(accent: Accent, colorScheme: ColorScheme) {
        let ratio = Self.contrast(.white, accent.controlTrack, in: colorScheme)

        #expect(ratio >= Self.minimumKnobContrast, "\(accent) \(colorScheme): \(ratio)")
    }

    @Test(arguments: Accent.allCases, [ColorScheme.light, .dark])
    func highlightsPassAAOnEverySurfaceTheyAreDrawnOn(accent: Accent, colorScheme: ColorScheme) {
        let isDarkMode = colorScheme == .dark
        let surfaces: [Color] = [
            .chatBackground(isDarkMode: isDarkMode),
            .chatBackground(isDarkMode: isDarkMode, isTemporary: true),
            .chatSurface(isDarkMode: isDarkMode),
            .cardSurface(for: colorScheme),
            .settingsBackground(for: colorScheme),
            .sheetBackground(isDarkMode: isDarkMode),
        ]

        for surface in surfaces {
            let ratio = Self.contrast(accent.highlight, surface, in: colorScheme)
            #expect(ratio >= Self.minimumTextContrast, "\(accent) \(colorScheme) on \(surface): \(ratio)")
        }
    }

    /// The WCAG contrast ratio of two colors as SwiftUI draws them in the
    /// given appearance.
    private static func contrast(_ first: Color, _ second: Color, in colorScheme: ColorScheme) -> Double {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let luminances = [first, second]
            .map { luminance($0.resolve(in: environment)) }
            .sorted(by: >)
        return (luminances[0] + 0.05) / (luminances[1] + 0.05)
    }

    private static func luminance(_ color: Color.Resolved) -> Double {
        0.2126 * Double(color.linearRed) + 0.7152 * Double(color.linearGreen) + 0.0722 * Double(color.linearBlue)
    }
}
