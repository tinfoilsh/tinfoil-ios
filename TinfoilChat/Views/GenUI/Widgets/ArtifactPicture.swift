//
//  ArtifactPicture.swift
//  TinfoilChat
//
//  Draws the pictures of SVG and Mermaid artifacts with WebKit, as the web
//  app's browser draws them, and shows them in the artifact's card and in
//  its full view.

import SwiftUI
import UIKit
import WebKit

/// A picture artifact as WebKit draws it.
struct ArtifactPicture {
    /// The picture as well-formed SVG of its own size, which the full view
    /// shows as an image.
    let svg: String
    /// The picture at the card's size, or nil when WebKit does not hand its
    /// pixels over, as for an SVG that holds HTML.
    let image: UIImage?
}

enum ArtifactPictureError: Error {
    case notDrawable
}

/// Draws pictures in one hidden web view, one at a time, keeping those it
/// drew recently. A diagram's Mermaid source and an SVG are read as text and
/// shown only as images, which run no script and load nothing, and the page
/// runs no script but Mermaid and the drawing code, in a script world of
/// their own:
/// - the page's own scripts are off;
/// - the artifact sandbox's content rules keep it off the network;
/// - WebKit's Lockdown Mode is on, as for HTML artifacts.
@MainActor
final class ArtifactPictureRenderer: NSObject, WKNavigationDelegate {
    static let shared = ArtifactPictureRenderer()

    /// A picture drawn, or a source that draws none, which is kept too so
    /// its card does not wait for it each time it shows.
    private final class Drawing {
        let result: Result<ArtifactPicture, ArtifactPictureError>
        init(_ result: Result<ArtifactPicture, ArtifactPictureError>) { self.result = result }
    }

    private let world = WKContentWorld.world(name: Constants.Artifacts.pictureWorldName)
    private let drawings = NSCache<NSString, Drawing>()
    private var webView: WKWebView?
    private var pageLoad: CheckedContinuation<Void, Error>?
    private var drawingNow: [String: Task<ArtifactPicture, Error>] = [:]
    /// Each drawing waits for the one before it, so a diagram is never drawn
    /// under another's theme.
    private var lastDrawing: Task<Void, Never>?
    private var drawingCount = 0

    private override init() {
        super.init()
        drawings.totalCostLimit = Constants.Artifacts.pictureCacheCostLimitBytes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(releasePage),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
    }

    /// The page holds Mermaid in memory while the app runs, unless memory
    /// runs low, and the next drawing loads it again.
    @objc private func releasePage() {
        guard pageLoad == nil, drawingNow.isEmpty else { return }
        webView = nil
    }

    private static func key(kind: ArtifactPreviewWidget.SourceKind, source: String, isDarkMode: Bool) -> String {
        // An SVG is drawn on white in either theme.
        "\(kind.rawValue)|\(kind == .mermaid && isDarkMode)|\(source)"
    }

    /// The picture as last drawn, or that the source draws none, if it was
    /// drawn recently.
    func cached(kind: ArtifactPreviewWidget.SourceKind, source: String, isDarkMode: Bool) -> Result<ArtifactPicture, ArtifactPictureError>? {
        drawings.object(forKey: Self.key(kind: kind, source: source, isDarkMode: isDarkMode) as NSString)?.result
    }

    func picture(kind: ArtifactPreviewWidget.SourceKind, source: String, isDarkMode: Bool) async throws -> ArtifactPicture {
        guard kind.isPicture else { throw ArtifactPictureError.notDrawable }
        let key = Self.key(kind: kind, source: source, isDarkMode: isDarkMode)
        if let drawn = drawings.object(forKey: key as NSString) {
            return try drawn.result.get()
        }
        if let drawing = drawingNow[key] {
            return try await drawing.value
        }
        let previous = lastDrawing
        let drawing = Task { @MainActor in
            await previous?.value
            return try await self.draw(kind: kind, source: source, isDarkMode: isDarkMode)
        }
        drawingNow[key] = drawing
        lastDrawing = Task { _ = try? await drawing.value }
        defer { drawingNow[key] = nil }
        let picture: ArtifactPicture
        do {
            picture = try await drawing.value
        } catch ArtifactPictureError.notDrawable {
            drawings.setObject(Drawing(.failure(.notDrawable)), forKey: key as NSString, cost: source.utf8.count)
            throw ArtifactPictureError.notDrawable
        }
        let pixels = picture.image.map { $0.size.width * $0.size.height * $0.scale * $0.scale } ?? 0
        drawings.setObject(
            Drawing(.success(picture)),
            forKey: key as NSString,
            cost: Int(pixels) * Constants.Artifacts.pictureBytesPerPixel + picture.svg.utf8.count
        )
        return picture
    }

    private func draw(kind: ArtifactPreviewWidget.SourceKind, source: String, isDarkMode: Bool) async throws -> ArtifactPicture {
        let page = try await loadedPage()
        drawingCount += 1
        let drawn: Any?
        do {
            drawn = try await page.callAsyncJavaScript(
                "return await tinfoilDrawPicture(kind, source, isDarkMode, maxWidth, maxHeight, scale, id)",
                arguments: [
                    "kind": kind.rawValue,
                    "source": source,
                    "isDarkMode": isDarkMode,
                    "maxWidth": Double(Constants.Artifacts.pictureMaxWidth),
                    "maxHeight": Double(Constants.Artifacts.pictureMaxHeight),
                    "scale": Double(Constants.Artifacts.pictureScale),
                    "id": drawingCount,
                ],
                in: nil,
                contentWorld: world
            )
        } catch let error as WKError where error.code == .javaScriptExceptionOccurred {
            // Mermaid could not read the diagram, or the source is no SVG.
            throw ArtifactPictureError.notDrawable
        }
        guard let drawn = drawn as? [String: Any], let svg = drawn["svg"] as? String else {
            throw ArtifactPictureError.notDrawable
        }
        let image = (drawn["png"] as? String)
            .flatMap(Self.pngData)
            .flatMap { UIImage(data: $0, scale: Constants.Artifacts.pictureScale) }
        return ArtifactPicture(svg: svg, image: image)
    }

    private static let pngDataURLPrefix = "data:image/png;base64,"

    private static func pngData(of dataURL: String) -> Data? {
        guard dataURL.hasPrefix(pngDataURLPrefix) else { return nil }
        return Data(base64Encoded: String(dataURL.dropFirst(pngDataURLPrefix.count)))
    }

    private func loadedPage() async throws -> WKWebView {
        if let webView, pageLoad == nil {
            return webView
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.isLockdownModeEnabled = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.add(try await ArtifactContentRules.compiled())
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.mermaidScript() + "\n" + Self.drawingScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: world
        ))
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: Constants.Artifacts.pictureMaxWidth, height: Constants.Artifacts.pictureMaxHeight),
            configuration: configuration
        )
        webView.navigationDelegate = self
        self.webView = webView
        try await withCheckedThrowingContinuation { continuation in
            pageLoad = continuation
            webView.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: Constants.Artifacts.baseURL)
        }
        return webView
    }

    /// Mermaid's script, or none when the app does not hold it, in which case
    /// diagrams cannot be drawn and SVG still can.
    private static func mermaidScript() -> String {
        guard let url = Bundle.main.url(
            forResource: Constants.Artifacts.mermaidScriptName,
            withExtension: Constants.Artifacts.mermaidScriptExtension
        ) else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func finishLoad(_ result: Result<Void, Error>) {
        guard let pageLoad else { return }
        self.pageLoad = nil
        if case .failure = result { webView = nil }
        pageLoad.resume(with: result)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoad(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoad(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishLoad(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The next drawing loads the page again.
        if webView === self.webView {
            finishLoad(.failure(ArtifactPictureError.notDrawable))
            self.webView = nil
        }
    }

    /// Draws a picture: Mermaid's SVG of a diagram, or an SVG as browsers
    /// read SVG written into a page. Gives the SVG with the size it is drawn
    /// at, and a PNG of it fitted to the card.
    private static let drawingScript = #"""
        (() => {
          const svgNamespace = 'http://www.w3.org/2000/svg';
          function read(source) {
            const xml = new DOMParser().parseFromString(source, 'image/svg+xml');
            const root = xml.documentElement;
            if (!xml.querySelector('parsererror') && root.namespaceURI === svgNamespace && root.localName === 'svg') return root;
            const svg = new DOMParser().parseFromString(source, 'text/html').querySelector('svg');
            if (!svg) return null;
            const document = window.document.implementation.createDocument(svgNamespace, '', null);
            return document.appendChild(document.importNode(svg, true));
          }
          function length(value) {
            return /^\s*\d*\.?\d+(px)?\s*$/.test(value || '') ? parseFloat(value) : null;
          }
          function size(svg) {
            const box = (svg.getAttribute('viewBox') || '').trim().split(/[\s,]+/).map(Number);
            const ratio = box.length === 4 && box[2] > 0 && box[3] > 0 ? box[2] / box[3] : null;
            let width = length(svg.getAttribute('width'));
            let height = length(svg.getAttribute('height'));
            if (width && !height && ratio) height = width / ratio;
            if (height && !width && ratio) width = height * ratio;
            if (!width && !height && ratio) [width, height] = [box[2], box[3]];
            return width > 0 && height > 0 ? { width, height } : null;
          }
          window.tinfoilDrawPicture = async (kind, source, isDarkMode, maxWidth, maxHeight, scale, id) => {
            if (kind === 'mermaid') {
              mermaid.initialize({
                startOnLoad: false,
                theme: isDarkMode ? 'dark' : 'default',
                securityLevel: 'strict',
                htmlLabels: false,
                flowchart: { htmlLabels: false },
                class: { htmlLabels: false },
              });
              source = (await mermaid.render('diagram' + id, source)).svg;
            }
            const svg = read(source);
            const drawn = svg && size(svg);
            if (!drawn) throw new Error('The source is not a picture');
            svg.setAttribute('width', drawn.width);
            svg.setAttribute('height', drawn.height);
            const text = new XMLSerializer().serializeToString(svg);
            const image = new Image();
            image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(text);
            await image.decode();
            const fit = Math.min(maxWidth / drawn.width, maxHeight / drawn.height);
            const canvas = document.createElement('canvas');
            canvas.width = Math.max(1, Math.round(drawn.width * fit * scale));
            canvas.height = Math.max(1, Math.round(drawn.height * fit * scale));
            canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
            let png = null;
            try { png = canvas.toDataURL('image/png'); } catch {}
            return { svg: text, png };
          };
        })();
        """#

    /// The page the full view shows a picture on: the picture as an image,
    /// as wide as the view, which the user can zoom.
    static func page(of picture: ArtifactPicture, kind: ArtifactPreviewWidget.SourceKind, isDarkMode: Bool) -> String {
        let background = kind == .mermaid && isDarkMode
            ? Constants.Artifacts.pictureDarkBackground
            : Constants.Artifacts.pictureLightBackground
        let image = "data:image/svg+xml;base64," + Data(picture.svg.utf8).base64EncodedString()
        return """
            <!doctype html><html><head>
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>
            html, body { margin: 0; background: \(background); }
            body { padding: \(Constants.Artifacts.picturePagePadding)px; }
            img { display: block; width: 100%; height: auto; }
            </style>
            </head><body><img alt="" src="\(image)"></body></html>
            """
    }
}

/// What a view draws a picture of again when it changes.
private struct PictureTaskKey: Equatable {
    let source: String
    let isDarkMode: Bool
}

/// The picture a card shows of an SVG or Mermaid artifact. It keeps a
/// little space while it is drawn, and shows nothing when it cannot be.
struct ArtifactPictureThumbnail: View {
    let kind: ArtifactPreviewWidget.SourceKind
    let source: String
    let isDarkMode: Bool

    private enum Drawn {
        case drawing
        case drawn(UIImage)
        case failed
    }

    @State private var drawn: Drawn

    init(kind: ArtifactPreviewWidget.SourceKind, source: String, isDarkMode: Bool) {
        self.kind = kind
        self.source = source
        self.isDarkMode = isDarkMode
        // A picture drawn recently shows at once, so the reply does not move
        // as a card scrolls back into view.
        switch ArtifactPictureRenderer.shared.cached(kind: kind, source: source, isDarkMode: isDarkMode) {
        case .success(let picture): _drawn = State(initialValue: picture.image.map(Drawn.drawn) ?? .failed)
        case .failure: _drawn = State(initialValue: .failed)
        case nil: _drawn = State(initialValue: .drawing)
        }
    }

    var body: some View {
        Group {
            switch drawn {
            case .drawing:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: Constants.Artifacts.picturePlaceholderHeight)
            case .drawn(let image):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: Constants.Artifacts.pictureMaxHeight)
                    .background(kind == .svg ? Color.white : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: Constants.Artifacts.pictureCornerRadius))
                    .accessibilityHidden(true)
            case .failed:
                EmptyView()
            }
        }
        .task(id: PictureTaskKey(source: source, isDarkMode: isDarkMode)) {
            do {
                let picture = try await ArtifactPictureRenderer.shared.picture(kind: kind, source: source, isDarkMode: isDarkMode)
                drawn = picture.image.map(Drawn.drawn) ?? .failed
            } catch is CancellationError {
            } catch {
                drawn = .failed
            }
        }
    }
}

/// An SVG or Mermaid artifact at full size, which the user can zoom.
struct ArtifactPicturePreview: View {
    let kind: ArtifactPreviewWidget.SourceKind
    let source: String
    let isDarkMode: Bool
    let onUnavailable: @MainActor () -> Void

    @State private var picture: ArtifactPicture?

    var body: some View {
        Group {
            if let picture {
                ArtifactHTMLView(html: ArtifactPictureRenderer.page(of: picture, kind: kind, isDarkMode: isDarkMode), onUnavailable: onUnavailable)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: PictureTaskKey(source: source, isDarkMode: isDarkMode)) {
            do {
                picture = try await ArtifactPictureRenderer.shared.picture(kind: kind, source: source, isDarkMode: isDarkMode)
            } catch is CancellationError {
            } catch {
                onUnavailable()
            }
        }
    }
}
