import Combine
import CoreText
import SwiftUI
import Testing
import UIKit
@testable import TinfoilChat

extension DynamicTypeSize {
    /// The text size the system sets text in, which the tests run at.
    @MainActor static var system: DynamicTypeSize {
        DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .large
    }
}

/// A control plane that issues one free key.
private struct FreeKeyControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        let body = #"{"key":"free_test","is_free_tier":true,"expires_at":"2999-01-01T00:00:00Z"}"#
        return ControlPlaneAnswer(status: 200, headers: [:], body: Data(body.utf8))
    }
}

/// A font the app bundles: the value a profile names it by, what Settings
/// calls it, and the faces it draws regular, bold, italic and bold italic
/// text in.
struct BundledChatFont: Sendable, CustomTestStringConvertible {
    let value: String
    let name: String
    let regular: String
    let bold: String
    let italic: String
    let boldItalic: String

    var testDescription: String { value }

    static let all = [
        BundledChatFont(value: "serif", name: "Serif", regular: "Lora-Regular", bold: "Lora-Bold", italic: "Lora-Italic", boldItalic: "Lora-BoldItalic"),
        BundledChatFont(value: "book", name: "Book", regular: "Literata-Regular", bold: "Literata-Bold", italic: "Literata-Italic", boldItalic: "Literata-BoldItalic"),
        // Aeonik Fono has no italic faces: italic text stays upright, in the
        // weight asked for.
        BundledChatFont(value: "mono", name: "Mono", regular: "AeonikFono-Regular", bold: "AeonikFono-Bold", italic: "AeonikFono-Regular", boldItalic: "AeonikFono-Bold"),
        BundledChatFont(value: "code", name: "Code", regular: "OpenMono-Regular", bold: "OpenMono-Bold", italic: "OpenMono-Italic", boldItalic: "OpenMono-BoldItalic"),
        BundledChatFont(value: "hyperlegible", name: "High legibility", regular: "AtkinsonHyperlegibleNext-Regular", bold: "AtkinsonHyperlegibleNext-Bold", italic: "AtkinsonHyperlegibleNext-Italic", boldItalic: "AtkinsonHyperlegibleNext-BoldItalic"),
        BundledChatFont(value: "dyslexic", name: "Dyslexic friendly", regular: "OpenDyslexic-Regular", bold: "OpenDyslexic-Bold", italic: "OpenDyslexic-Italic", boldItalic: "OpenDyslexic-BoldItalic"),
    ]
}

@Suite("Chat font")
@MainActor
struct ChatFontTests {
    /// The size the system sets body text in at its default text size.
    private static let defaultBodyPointSize: CGFloat = 17
    private static let maximumYields = 1_000
    private static let fieldWidth: CGFloat = 320
    private static let words = "Plain sample words"

    // MARK: - The bundled fonts

    @Test func theAppRegistersEveryFontFileItBundlesAndBundlesEveryOneItRegisters() throws {
        let registered = try #require(Bundle.main.object(forInfoDictionaryKey: "UIAppFonts") as? [String])
        let bundled = ["ttf", "otf"]
            .flatMap { Bundle.main.urls(forResourcesWithExtension: $0, subdirectory: nil) ?? [] }
            .map(\.lastPathComponent)

        #expect(!bundled.isEmpty)
        #expect(registered.sorted() == bundled.sorted())
        // The fonts are made by the names of their faces, which the files
        // are named after.
        for file in registered {
            let face = (file as NSString).deletingPathExtension
            #expect(UIFont(name: face, size: Self.defaultBodyPointSize)?.fontName == face, "\(file) registers no face of its name")
        }
    }

    @Test func settingsOffersTheSystemFontAndEachBundledFontOnce() {
        let offered = ChatFont.choices.map(\.rawValue)
        #expect(offered.first == "system")
        #expect(offered.sorted() == (["system"] + BundledChatFont.all.map(\.value)).sorted())
        #expect(Set(ChatFont.choices) == Set(ChatFont.allCases))
    }

    @Test(arguments: BundledChatFont.all)
    func aBundledFontIsNamedAndDrawnInTheFacesOfItsFamily(bundled: BundledChatFont) throws {
        let font = try #require(ChatFont(rawValue: bundled.value))

        #expect(font.displayName == bundled.name)
        #expect(font.uiFont(forTextStyle: .body, at: .large).fontName == bundled.regular)
        #expect(font.uiFont(forTextStyle: .body, traits: .traitBold, at: .large).fontName == bundled.bold)
        #expect(font.uiFont(forTextStyle: .body, traits: .traitItalic, at: .large).fontName == bundled.italic)
        #expect(font.uiFont(forTextStyle: .body, traits: [.traitBold, .traitItalic], at: .large).fontName == bundled.boldItalic)
        #expect(font.font(.body) == Font.custom(bundled.regular, size: Self.defaultBodyPointSize, relativeTo: .body))
    }

    @Test func theSystemFontIsTheOneTextWasSetInBeforeAFontCouldBeChosen() throws {
        let body = UIFont.preferredFont(forTextStyle: .body)
        let boldItalic = try #require(body.fontDescriptor.withSymbolicTraits([.traitBold, .traitItalic]))

        #expect(ChatFont.system.displayName == "System")
        #expect(ChatFont.system.font(.body) == Font.body)
        #expect(ChatFont.system.font(.subheadline) == Font.subheadline)
        #expect(ChatFont.system.uiFont(forTextStyle: .body, at: .system) == body)
        #expect(ChatFont.system.uiFont(forTextStyle: .body, traits: [.traitBold, .traitItalic], at: .system) == UIFont(descriptor: boldItalic, size: body.pointSize))
        #expect(ChatFont.system.bodyTextScale(at: .system) == CGSize(width: 1, height: 1))
    }

    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility3])
    func aBundledFontFollowsTheSystemTextSizeInSwiftUIAndInUIKit(textSize: DynamicTypeSize) throws {
        let category = UIContentSizeCategory(textSize)
        let face = try #require(UIFont(name: "Lora-Regular", size: Self.defaultBodyPointSize))
        let scaled = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: face, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
            .pointSize
        #expect((scaled > Self.defaultBodyPointSize) == (textSize > .large))
        #expect((scaled < Self.defaultBodyPointSize) == (textSize < .large))

        var environment = EnvironmentValues()
        environment.dynamicTypeSize = textSize
        let resolved = ChatFont.serif.font(.body).resolve(in: environment.fontResolutionContext)
        #expect(CTFontCopyPostScriptName(resolved.ctFont) as String == "Lora-Regular")
        #expect(resolved.pointSize == scaled)

        let label = UILabel()
        label.adjustsFontForContentSizeCategory = true
        label.font = ChatFont.serif.uiFont(forTextStyle: .body, traits: .traitBold, at: .large)
        label.traitOverrides.preferredContentSizeCategory = category
        label.updateTraitsIfNeeded()
        #expect(label.font.fontName == "Lora-Bold")
        #expect(label.font.pointSize == scaled)
    }

    @Test func aFontThatRunsWiderAndTallerThanTheSystemFontSaysSo() {
        let scale = ChatFont.dyslexic.bodyTextScale(at: .system)

        #expect(scale.width > 1)
        #expect(scale.height > 1)
    }

    // MARK: - The profile

    /// A signed-out account, which keeps its settings in the given storage.
    private static func account(_ settings: MemoryProfileStorage) -> HarnessAccount {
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
    func aFontThisAppDoesNotKnowShowsAsTheSystemFontAndStaysInTheProfile() async throws {
        let settings = MemoryProfileStorage()
        settings.local = ["chatFont": "book"]
        let account = Self.account(settings)
        let manager = ProfileManager()
        manager.bind(account)
        for await font in manager.$chatFont.values where font == .book { break }

        // Another device, running a later app, picks a font this one lacks.
        try await account.updateProfile(["chatFont": "handwritten"])
        for await font in manager.$chatFont.values where font == .system { break }
        #expect(settings.local["chatFont"] as? String == "handwritten")

        // Picking the font that shows, and changing another setting, leave it.
        manager.setChatFont(.system)
        manager.setLanguage("French")
        await Self.settle { settings.local["language"] != nil }
        #expect(settings.local["language"] as? String == "French")
        #expect(settings.local["chatFont"] as? String == "handwritten")
        #expect(settings.changes == ["chatFont", "language"])
        account.dispose()
    }

    @Test(.timeLimit(.minutes(1)), arguments: BundledChatFont.all)
    func choosingAFontSavesTheValueTheProfileNamesItBy(bundled: BundledChatFont) async throws {
        let font = try #require(ChatFont(rawValue: bundled.value))
        let settings = MemoryProfileStorage()
        let account = Self.account(settings)
        let manager = ProfileManager()
        manager.bind(account)

        manager.setChatFont(font)
        #expect(manager.chatFont == font)

        await Self.settle { settings.local["chatFont"] != nil }
        #expect(settings.local as NSDictionary == ["chatFont": bundled.value] as NSDictionary)
        #expect(settings.changes == ["chatFont"])
        // The saved profile shows the font again, as when the app next opens.
        #expect(ChatFont.shown(account.effectiveProfile.chatFont) == font)
        for await shown in manager.$chatFont.values where shown == font { break }
        account.dispose()
    }

    // MARK: - The conversation

    /// The width a view takes on one line.
    private func width(of view: some View) -> CGFloat {
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return UIHostingController(rootView: view.fixedSize()).sizeThatFits(in: unbounded).width
    }

    /// A reply's text as a message row draws it, in a font.
    private func reply(_ markdown: String, in font: ChatFont, isStreaming: Bool = false) -> some View {
        LaTeXMarkdownView(content: markdown, isDarkMode: false, isStreaming: isStreaming)
            .equatable()
            .markdownStyleHost(isDarkMode: false, chatFont: font)
            .fixedSize()
    }

    private func bundledFont(_ face: String) -> Font {
        .custom(face, size: Self.defaultBodyPointSize, relativeTo: .body)
    }

    @Test(arguments: [false, true])
    func aReplyIsSetInTheFont(isStreaming: Bool) {
        let system = width(of: reply(Self.words, in: .system, isStreaming: isStreaming))
        let serif = width(of: reply(Self.words, in: .serif, isStreaming: isStreaming))

        #expect(system == width(of: Text(Self.words).font(.body)))
        #expect(serif == width(of: Text(Self.words).font(bundledFont("Lora-Regular"))))
        #expect(serif != system)
    }

    @Test(arguments: ["`let sample = 1`", "```\nlet sample = 1\n```"])
    func codeInAReplyKeepsTheSystemsMonospacedFontInEveryFont(code: String) {
        let system = width(of: reply(code, in: .system))
        for font in ChatFont.choices {
            #expect(width(of: reply(code, in: font)) == system, "\(font.rawValue)")
        }
    }

    @Test func strongAndEmphasizedTextInAReplyTakeTheFacesOfTheFontsFamily() {
        let strong = "Strong sample"
        let emphasized = "Emphasized sample"

        // OpenDyslexic's only heavier face is heavier than bold, and Aeonik
        // Fono has a medium one: both draw strong text in bold.
        #expect(width(of: reply("**\(strong)**", in: .dyslexic)) == width(of: Text(strong).font(bundledFont("OpenDyslexic-Bold"))))
        #expect(width(of: reply("**\(strong)**", in: .mono)) == width(of: Text(strong).font(bundledFont("AeonikFono-Bold"))))
        #expect(width(of: reply("*\(emphasized)*", in: .serif)) == width(of: Text(emphasized).font(bundledFont("Lora-Italic"))))
        // Without an italic face, emphasized text stays upright.
        #expect(width(of: reply("*\(emphasized)*", in: .mono)) == width(of: Text(emphasized).font(bundledFont("AeonikFono-Regular"))))
        // The system font keeps the weight it had.
        #expect(width(of: reply("**\(strong)**", in: .system)) == width(of: Text(strong).font(.body.weight(.semibold))))
    }

    @Test func aReplyAlreadyDrawnIsDrawnAgainWhenTheFontChanges() {
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let host = UIHostingController(rootView: reply(Self.words, in: .serif))
        #expect(host.sizeThatFits(in: unbounded).width == width(of: Text(Self.words).font(bundledFont("Lora-Regular"))))

        // The same reply, equal to the one drawn, in another font.
        host.rootView = reply(Self.words, in: .dyslexic)
        #expect(host.sizeThatFits(in: unbounded).width == width(of: Text(Self.words).font(bundledFont("OpenDyslexic-Regular"))))

        host.rootView = reply(Self.words, in: .system)
        #expect(host.sizeThatFits(in: unbounded).width == width(of: Text(Self.words).font(.body)))
    }

    @Test func thinkingTextIsSetInTheFont() {
        let thought = ThinkingChunkView(chunk: ThinkingChunk(id: "thought", content: Self.words, isComplete: true), isDarkMode: false)
            .equatable()

        #expect(width(of: thought) == width(of: Text(Self.words).font(.body)))
        #expect(width(of: thought.environment(\.chatFont, .book)) == width(of: Text(Self.words).font(bundledFont("Literata-Regular"))))
    }

    @Test func aSentMessageIsSetInTheFontWithItsCodeInTheSystemsMonospacedFont() throws {
        let content = "plain **bold** *italic* ***both*** `code`"
        func font(of word: String, in chatFont: ChatFont) throws -> UIFont {
            let text = userMessageAttributedText(content: content, isDarkMode: false, chatFont: chatFont, textSize: .system)
            let range = (text.string as NSString).range(of: word)
            return try #require(text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
        }
        let body = UIFont.preferredFont(forTextStyle: .body)
        let code = UIFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular)

        #expect(try font(of: "plain", in: .mono).fontName == "AeonikFono-Regular")
        #expect(try font(of: "bold", in: .mono).fontName == "AeonikFono-Bold")
        #expect(try font(of: "italic", in: .mono).fontName == "AeonikFono-Regular")
        #expect(try font(of: "both", in: .mono).fontName == "AeonikFono-Bold")
        #expect(try font(of: "both", in: .hyperlegible).fontName == "AtkinsonHyperlegibleNext-BoldItalic")
        #expect(try font(of: "code", in: .mono) == code)

        let bold = try #require(body.fontDescriptor.withSymbolicTraits(.traitBold))
        #expect(try font(of: "plain", in: .system) == body)
        #expect(try font(of: "bold", in: .system) == UIFont(descriptor: bold, size: body.pointSize))
        #expect(try font(of: "code", in: .system) == code)
    }

    static func textView(in view: UIView) -> UITextView? {
        if let textView = view as? UITextView { return textView }
        for subview in view.subviews {
            if let textView = textView(in: subview) { return textView }
        }
        return nil
    }

    @Test func theMessageFieldIsSetInTheFontAndSizedForIt() throws {
        let draft = "One line\nAnother line\nA third line"
        func editor(in font: ChatFont) -> some View {
            CustomTextEditor(
                text: .constant(draft),
                placeholderText: "Message",
                shouldFocusInput: false,
                onFocusHandled: {},
                onSendMessage: { _ in false }
            )
            .environment(\.chatFont, font)
        }
        let proposal = CGSize(width: Self.fieldWidth, height: .greatestFiniteMagnitude)
        let sizing = UIHostingController(rootView: editor(in: .system))
        let systemHeight = sizing.sizeThatFits(in: proposal).height

        // OpenDyslexic sets the same draft, at the same point size, taller.
        sizing.rootView = editor(in: .dyslexic)
        let dyslexicHeight = sizing.sizeThatFits(in: proposal).height
        #expect(dyslexicHeight > systemHeight)
        #expect(dyslexicHeight == UIHostingController(rootView: editor(in: .dyslexic)).sizeThatFits(in: proposal).height)

        sizing.rootView = editor(in: .system)
        #expect(sizing.sizeThatFits(in: proposal).height == systemHeight)

        // The field itself is made once its host is laid out in a window.
        let host = UIHostingController(rootView: editor(in: .system))
        let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: Self.fieldWidth, height: Self.fieldWidth)))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        let field = try #require(Self.textView(in: host.view))
        #expect(field.font == UIFont.preferredFont(forTextStyle: .body))

        host.rootView = editor(in: .dyslexic)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(field.font?.fontName == "OpenDyslexic-Regular")
        #expect(field.font?.pointSize == UIFont.preferredFont(forTextStyle: .body).pointSize)

        host.rootView = editor(in: .system)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(field.font == UIFont.preferredFont(forTextStyle: .body))
    }
}
