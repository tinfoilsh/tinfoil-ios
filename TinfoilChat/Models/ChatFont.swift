//
//  ChatFont.swift
//  TinfoilChat
//
//  The font a conversation is set in: its messages, the thinking behind a
//  reply and the message field. The profile keeps it, so an account that
//  syncs has the same font on every device.
//

import SwiftUI
import UIKit

extension ChatFont {
    /// The fonts Settings offers, in the order it lists them.
    static let choices: [ChatFont] = [.system, .serif, .book, .mono, .code, .hyperlegible, .dyslexic]

    /// The font a profile's value shows as: the system font for none, and
    /// for one this app does not know.
    static func shown(_ value: Components.Schemas.Profile.ChatFontPayload?) -> ChatFont {
        value?.value1 ?? ProfileDefaults.chatFont
    }

    /// What Settings calls the font.
    var displayName: String {
        switch self {
        case .system: return "System"
        case .serif: return "Serif"
        case .book: return "Book"
        case .mono: return "Mono"
        case .code: return "Code"
        case .hyperlegible: return "High legibility"
        case .dyslexic: return "Dyslexic friendly"
        }
    }

    /// The PostScript name of the bundled regular face the font is drawn in,
    /// or nil for the system font. The family's bold and italic faces are
    /// found from it by their traits. The faces' files are in Fonts, and
    /// Info.plist lists each for the app to register.
    var faceName: String? {
        switch self {
        case .system: return nil
        case .serif: return "Lora-Regular"
        case .book: return "Literata-Regular"
        case .mono: return "AeonikFono-Regular"
        case .code: return "OpenMono-Regular"
        case .hyperlegible: return "AtkinsonHyperlegibleNext-Regular"
        case .dyslexic: return "OpenDyslexic-Regular"
        }
    }

    /// The font for text of a style, which follows the system text size as
    /// the system's font for that style does.
    func font(_ style: Font.TextStyle) -> Font {
        guard let faceName else { return .system(style) }
        return .custom(faceName, size: Self.defaultPointSize(UIFont.TextStyle(style)), relativeTo: style)
    }

    /// The font for UIKit text of a style, at a text size, in bold or italic
    /// where the text asks for them. A face the bundle lacks is drawn in the
    /// system font.
    func uiFont(forTextStyle style: UIFont.TextStyle, traits: UIFontDescriptor.SymbolicTraits = [], at textSize: DynamicTypeSize) -> UIFont {
        let sizing = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(textSize))
        guard let faceName, let face = UIFont(name: faceName, size: Self.defaultPointSize(style)) else {
            return UIFont.preferredFont(forTextStyle: style, compatibleWith: sizing).withTraits(traits)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: face.withTraits(traits), compatibleWith: sizing)
    }

    /// How much wider and taller than the system font, at the system text
    /// size, the font sets body text at a text size, which sizes estimated
    /// for the system font are scaled by.
    func bodyTextScale(at textSize: DynamicTypeSize) -> CGSize {
        let font = uiFont(forTextStyle: .body, at: textSize)
        let system = UIFont.preferredFont(forTextStyle: .body)
        let sample = Constants.HeightEstimation.widthSample as NSString
        return CGSize(
            width: sample.size(withAttributes: [.font: font]).width / sample.size(withAttributes: [.font: system]).width,
            height: font.lineHeight / system.lineHeight
        )
    }

    /// The size the system sets a text style in at its default text size,
    /// which a bundled face is scaled from.
    private static func defaultPointSize(_ style: UIFont.TextStyle) -> CGFloat {
        UIFontDescriptor.preferredFontDescriptor(
            withTextStyle: style,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
    }
}

extension UIFont {
    /// The font in bold, italic or both, from the faces of its own family. A
    /// family without an italic face stays upright, in the weight asked for.
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard !traits.isEmpty else { return self }
        let descriptor = fontDescriptor.withSymbolicTraits(traits)
            ?? fontDescriptor.withSymbolicTraits(traits.subtracting(.traitItalic))
        return descriptor.map { UIFont(descriptor: $0, size: pointSize) } ?? self
    }
}

private extension UIFont.TextStyle {
    /// UIKit's name for a SwiftUI text style.
    init(_ style: Font.TextStyle) {
        switch style {
        case .largeTitle: self = .largeTitle
        case .title: self = .title1
        case .title2: self = .title2
        case .title3: self = .title3
        case .headline: self = .headline
        case .subheadline: self = .subheadline
        case .body: self = .body
        case .callout: self = .callout
        case .footnote: self = .footnote
        case .caption: self = .caption1
        case .caption2: self = .caption2
        @unknown default: self = .body
        }
    }
}

extension EnvironmentValues {
    /// The font the conversation a view belongs to is set in.
    @Entry var chatFont: ChatFont = ProfileDefaults.chatFont
}
