import Foundation
import WebKit

/// Only the bundled Tinfoil client runs here. It owns the sealed WebSocket;
/// WebKit never receives microphone permission or loads remote page content.
@MainActor
final class VoiceChannel: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    enum Signal: String {
        case ready, choice, hearing, turnPending, partial, heard, reply, audio, drain, clear, spoken, finished, failure, closed
    }

    private let world = WKContentWorld.defaultClient
    private var page: WKWebView?
    private var start: (() -> Void)?
    private var reply: String?
    private var received: ((Signal, Any?) -> Void)?

    func open(_ endpoint: VoiceEndpoint, ticket: String, choice: VoiceChoice, receive: @escaping (Signal, Any?) -> Void) throws {
        guard let resource = Bundle.main.url(forResource: Constants.Voice.clientResource, withExtension: "js"),
              let host = endpoint.url.host else { throw SpeechError.unavailable }
        let source = try String(contentsOf: resource, encoding: .utf8)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // Native audio owns the microphone, so WebKit sees the voice socket's
        // offscreen page as idle even while the conversation is active.
        config.preferences.inactiveSchedulingPolicy = .none
        config.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        config.userContentController.add(self, contentWorld: world, name: Constants.Voice.messageHandler)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        page = webView
        received = receive
        let output = try choice.jsonObject()
        start = { [weak self] in
            self?.call("return await TinfoilVoice.open(url, key, ticket, output)", arguments: [
                "url": endpoint.url.absoluteString, "key": endpoint.publicKey, "ticket": ticket, "output": output
            ], opening: true)
        }
        let port = endpoint.url.port.map { ":\($0)" } ?? ""
        webView.loadHTMLString("""
            <!DOCTYPE html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src wss://\(host)\(port)">
            """, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let open = start
        start = nil
        open?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        received?(.failure, nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        received?(.failure, nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        received?(.failure, nil)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === page, message.frameInfo.isMainFrame,
              let fields = message.body as? [String: Any], let name = fields["kind"] as? String,
              let kind = Signal(rawValue: name) else { return }
        if kind == .reply { reply = fields["reply"] as? String }
        received?(kind, fields["value"])
    }

    func input(_ audio: Data) {
        call("TinfoilVoice.input(audio)", arguments: ["audio": audio.base64EncodedString()])
    }

    func choose(_ output: VoiceChoice) {
        guard let fields = try? output.jsonObject() else { return }
        call("TinfoilVoice.choose(output)", arguments: ["output": fields])
    }

    func playback(_ action: String, milliseconds: Int) {
        guard let reply else { return }
        call("TinfoilVoice.playback(id, action, ms)", arguments: ["id": reply, "action": action, "ms": milliseconds])
    }

    private func call(_ script: String, arguments: [String: Any], opening: Bool = false) {
        page?.callAsyncJavaScript(script, arguments: arguments, in: nil, in: world) { [weak self] result in
            guard let self, page != nil else { return }
            switch result {
            case .failure: received?(.failure, nil)
            case .success: if opening { received?(.ready, nil) }
            }
        }
    }

    func close() {
        received = nil
        start = nil
        page?.navigationDelegate = nil
        page?.configuration.userContentController.removeScriptMessageHandler(forName: Constants.Voice.messageHandler, contentWorld: world)
        page?.evaluateJavaScript("TinfoilVoice.close()", in: nil, in: world)
        page?.stopLoading()
        page = nil
    }
}
