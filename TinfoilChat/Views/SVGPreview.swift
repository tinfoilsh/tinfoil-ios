//
//  SVGPreview.swift
//  TinfoilChat
//
//  Copyright © 2026 Tinfoil. All rights reserved.

import SwiftDraw
import SwiftSoup
import SwiftUI
import UIKit

/// A fenced code block of SVG code that can be drawn. It shows the picture
/// in place of its code until asked for the code, as the web app does.
struct SVGCodeBlock: Sendable {
    let id: String
    let svg: SVG
    /// The code block as it shows when asked for its code: one segment, or
    /// several pieces for code too long for one.
    let pieces: [ContentSegment]

    /// The picture's own size, from its width and height or its view box.
    var size: CGSize { svg.size }

    /// SwiftDraw writes what it cannot read in SVG code to the console,
    /// where it is noise: such code simply shows as code.
    private static let silencesLibraryLog: Void = { Log.handler = Log.silent }()

    /// The picture SVG code draws, or nil for code that is too long, holds
    /// no SVG element, or cannot be read. SwiftDraw draws without scripts and
    /// loads nothing from outside the code.
    static func picture(of code: String) -> SVG? {
        _ = silencesLibraryLog
        guard code.utf8.count <= Constants.UI.SVGPreview.maxSourceBytes,
              let opening = code.range(of: "<svg", options: .caseInsensitive),
              let closing = code.range(of: "</svg>", options: [.caseInsensitive, .backwards]),
              opening.upperBound <= closing.lowerBound,
              let svg = SVG(data: Data(code.utf8)) ?? recoveredPicture(of: code),
              svg.size.width.isFinite, svg.size.height.isFinite,
              svg.size.width > 0, svg.size.height > 0 else { return nil }
        return svg
    }

    private static func recoveredPicture(of code: String) -> SVG? {
        // Browsers keep the first occurrence of a repeated attribute. Parse
        // in XML mode so mixed-case SVG names such as viewBox survive.
        guard let document = try? SwiftSoup.parse(code, "", .xmlParser()),
              let root = document.children().first(),
              root.tagName() == Constants.UI.SVGPreview.language else { return nil }
        // XML escaping also makes SwiftSoup serialize the parsed attributes
        // rather than reuse the malformed source verbatim.
        document.outputSettings().prettyPrint(pretty: false).escapeMode(.xhtml)
        guard let xml = try? root.outerHtml(),
              xml.utf8.count <= Constants.UI.SVGPreview.maxSourceBytes else { return nil }
        return SVG(xml: xml)
    }

    /// The size of a picture shown as wide as the width allows, keeping its
    /// shape, and no taller than the height allows.
    static func fittedSize(of size: CGSize, width: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard size.width > 0, size.height > 0, width > 0, maxHeight > 0 else { return .zero }
        let scale = min(width / size.width, maxHeight / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

/// The picture a code block shows in place of its code, and the button in
/// its header that switches between the two.
struct CodeBlockPreview {
    let block: SVGCodeBlock
    let showsPreview: Bool
    let toggle: () -> Void
}

extension EnvironmentValues {
    /// Set on the code block of SVG code that can show its picture.
    @Entry var codeBlockPreview: CodeBlockPreview? = nil
}

/// An SVG code block's picture. Its size is known as soon as its width is,
/// so the reply does not move when the drawing arrives.
struct SVGPreviewImage: View {
    let block: SVGCodeBlock

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var drawnSize: CGSize = .zero

    private struct Drawing: Equatable {
        let size: CGSize
        let scale: CGFloat
    }

    var body: some View {
        SVGPreviewLayout(pictureSize: block.size) {
            Color.clear
                .overlay {
                    if let image {
                        Image(uiImage: image).resizable()
                    }
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { drawnSize = $0 }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel(Constants.UI.SVGPreview.accessibilityLabel)
        .accessibilityAddTraits(.isImage)
        .task(id: Drawing(size: drawnSize, scale: displayScale)) {
            guard drawnSize.width > 0, drawnSize.height > 0 else { return }
            let drawn = await SVGPreviewRenderer.shared.image(of: block, size: drawnSize, scale: displayScale)
            // A drawing for a size the picture no longer has arrives after it.
            guard !Task.isCancelled else { return }
            image = drawn
        }
    }
}

/// Sizes an SVG's picture to the width it is offered, up to the preview's
/// height limit.
private struct SVGPreviewLayout: Layout {
    let pictureSize: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        SVGCodeBlock.fittedSize(
            of: pictureSize,
            width: proposal.width ?? pictureSize.width,
            maxHeight: Constants.UI.SVGPreview.maxHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// Draws SVG pictures away from the main thread, keeping recent drawings so
/// a reply scrolled back into view shows its picture at once.
@MainActor
final class SVGPreviewRenderer {
    static let shared = SVGPreviewRenderer()

    private let drawings = NSCache<NSString, UIImage>()

    private init() {
        drawings.totalCostLimit = Constants.UI.SVGPreview.imageCacheCostLimitBytes
    }

    func image(of block: SVGCodeBlock, size: CGSize, scale: CGFloat) async -> UIImage {
        let size = CGSize(width: size.width.rounded(), height: size.height.rounded())
        let key = "\(block.id)|\(size.width)x\(size.height)@\(scale)" as NSString
        if let drawn = drawings.object(forKey: key) {
            return drawn
        }
        let svg = block.svg
        let image = await Task.detached(priority: .userInitiated) {
            svg.rasterize(size: size, scale: scale)
        }.value
        let pixels = size.width * size.height * scale * scale
        drawings.setObject(image, forKey: key, cost: Int(pixels) * Constants.UI.SVGPreview.bytesPerPixel)
        return image
    }
}
