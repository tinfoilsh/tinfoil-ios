import Foundation
import Testing
import UIKit
import WebKit
@testable import TinfoilChat

@Suite("Artifact HTML Sandbox Tests")
struct ArtifactHTMLViewTests {
    @Test("Allows the artifact document and jumps to its anchors")
    func allowsArtifactDocument() throws {
        let base = Constants.Artifacts.baseURL
        let anchor = try #require(URL(string: "#exercise-3", relativeTo: base)?.absoluteURL)

        #expect(ArtifactNavigation.isArtifactDocument(base))
        #expect(ArtifactNavigation.isArtifactDocument(anchor))
    }

    @Test("Rejects every other page, including other paths on the artifact origin")
    func rejectsOtherDocuments() throws {
        let others = [
            "https://example.com/",
            "https://artifact.invalid/exercise.html",
            "https://artifact.invalid/?entry=1",
            "http://artifact.invalid/",
            "about:blank",
        ]
        for string in others {
            let url = try #require(URL(string: string))
            #expect(!ArtifactNavigation.isArtifactDocument(url), "\(string)")
        }
    }

    @Test("Allows only frames whose document is inline")
    func allowsOnlyInlineFrames() throws {
        #expect(ArtifactNavigation.isInlineFrameDocument(try #require(URL(string: "about:srcdoc"))))
        #expect(ArtifactNavigation.isInlineFrameDocument(try #require(URL(string: "data:text/html,hello"))))
        #expect(!ArtifactNavigation.isInlineFrameDocument(try #require(URL(string: "https://example.com/embed"))))
    }

    @Test("WebKit accepts the content rules, so the preview can load")
    @MainActor
    func contentRulesCompile() async throws {
        _ = try await ArtifactContentRules.compiled()
    }

    /// A frame the preview refuses to load keeps its first, empty document,
    /// which scripts added to the page never run in.
    ///
    /// The time limit leaves room for WebKit's first start in a simulator that
    /// has just booted, which takes most of a minute on a slow machine.
    @Test("An artifact's scripts cannot open peer connections, in the page or a frame", .timeLimit(.minutes(3)))
    @MainActor
    func removesPeerConnections() async throws {
        let coordinator = ArtifactHTMLView.Coordinator()
        let webView = coordinator.makeWebView()
        let window = try Self.window(showing: webView)
        defer { window.isHidden = true }
        let html = """
            <iframe src="https://example.invalid/"></iframe>
            <script>
            document.title = [typeof RTCPeerConnection, typeof frames[0].RTCPeerConnection].join(' ')
            </script>
            """

        let (titles, continuation) = AsyncStream.makeStream(of: String?.self)
        let observation = webView.observe(\.title, options: [.initial, .new]) { _, change in
            continuation.yield(change.newValue ?? nil)
        }
        coordinator.load(html, into: webView) {
            Issue.record("The preview did not load")
            continuation.finish()
        }
        let report = await titles.first { $0?.isEmpty == false }
        observation.invalidate()

        #expect(report == "undefined undefined")
        // Nothing else holds the coordinator, which SwiftUI owns in the app.
        withExtendedLifetime(coordinator) {}
    }

    /// Shows the preview in a window, as the app does. WebKit runs the page of
    /// a view outside any window at background priority soon after it starts,
    /// which a busy machine can leave waiting for minutes.
    @MainActor
    private static func window(showing webView: WKWebView) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let controller = UIViewController()
        webView.frame = controller.view.bounds
        controller.view.addSubview(webView)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        return window
    }
}
