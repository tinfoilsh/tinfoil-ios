import SwiftMath
import SwiftUI
import Textual
import UIKit

private typealias InlineMath = Constants.Rendering.InlineMath

extension MTMathUILabel {
    convenience init(mode: MTMathUILabelMode, fontSize: CGFloat, inset: CGFloat) {
        self.init(frame: .zero)
        labelMode = mode
        self.fontSize = fontSize
        contentInsets = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        // SwiftUI scales inline math and scrolls wide displays. Wrapping again
        // at the rounded view bounds can clip a line after measuring it.
        preferredMaxLayoutWidth = .greatestFiniteMagnitude
    }
}

extension AttributedStringMarkdownParser.SyntaxExtension {
    static var swiftMathInline: Self {
        .inlineMath(cacheIdentity: "swiftMathInline") { latex, source in
            guard let drawing = InlineMathDrawing.render(latex) else { return nil }
            return InlineMathAttachment(description: source, drawing: drawing)
        }
    }
}

private struct InlineMathAttachment: Textual.Attachment {
    let description: String
    let drawing: InlineMathDrawing

    var selectionStyle: AttachmentSelectionStyle { .text }

    var body: some View {
        Image(uiImage: drawing.image)
            .renderingMode(.template)
            .accessibilityLabel(description)
    }

    private func scale(
        fitting proposal: ProposedViewSize,
        in environment: TextEnvironmentValues
    ) -> CGFloat {
        let fontScale = FontScaled<CGFloat>(1).resolve(in: environment) / InlineMath.drawingFontSize
        guard let maxWidth = proposal.width, maxWidth > 0 else { return fontScale }
        return min(fontScale, maxWidth / drawing.image.size.width)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        in environment: TextEnvironmentValues
    ) -> CGSize {
        drawing.image.size.scaled(by: scale(fitting: proposal, in: environment))
    }

    func baselineOffset(
        fitting proposal: ProposedViewSize,
        in environment: TextEnvironmentValues
    ) -> CGFloat {
        -drawing.descent * scale(fitting: proposal, in: environment)
    }
}

/// Renders inline TeX once into a template image so repeated equations and view
/// updates reuse cached glyph drawings while tinting and scaling with surrounding text.
private final class InlineMathDrawing: NSObject, Sendable {
    let image: UIImage
    let descent: CGFloat

    private init(image: UIImage, descent: CGFloat) {
        self.image = image
        self.descent = descent
    }

    @MainActor private static let cache: NSCache<NSString, InlineMathDrawing> = {
        let cache = NSCache<NSString, InlineMathDrawing>()
        cache.totalCostLimit = InlineMath.cacheCostLimitBytes
        return cache
    }()

    @MainActor private static let invalidCache: NSCache<NSString, NSNull> = {
        let cache = NSCache<NSString, NSNull>()
        cache.countLimit = InlineMath.invalidCacheLimit
        return cache
    }()

    @MainActor private static let scratchLabel: MTMathUILabel = {
        let label = MTMathUILabel(mode: .text, fontSize: InlineMath.drawingFontSize, inset: InlineMath.drawingInset)
        label.displayErrorInline = false
        return label
    }()

    @MainActor static func render(_ latex: String) -> InlineMathDrawing? {
        let key = latex as NSString
        if let cached = cache.object(forKey: key) { return cached }
        if invalidCache.object(forKey: key) != nil { return nil }

        scratchLabel.latex = latex
        guard scratchLabel.error == nil else {
            invalidCache.setObject(NSNull(), forKey: key)
            return nil
        }

        let inset = InlineMath.drawingInset
        let size = scratchLabel.intrinsicContentSize
        let format = UIGraphicsImageRendererFormat.preferred()
        let pixels = size.width * size.height * format.scale * format.scale
        guard size.width > 2 * inset, size.height > 2 * inset,
              pixels <= CGFloat(InlineMath.maximumPixels) else {
            invalidCache.setObject(NSNull(), forKey: key)
            return nil
        }

        scratchLabel.bounds.size = size
        scratchLabel.layoutSubviews()
        guard let display = scratchLabel.displayList else {
            invalidCache.setObject(NSNull(), forKey: key)
            return nil
        }

        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            display.draw(cg)
        }
        let drawing = InlineMathDrawing(image: image, descent: display.descent + inset)
        if let cgImage = image.cgImage {
            cache.setObject(drawing, forKey: key, cost: cgImage.bytesPerRow * cgImage.height)
        }
        return drawing
    }
}
