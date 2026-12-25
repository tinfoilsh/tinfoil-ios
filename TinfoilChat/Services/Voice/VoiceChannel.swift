import Foundation
import JavaScriptCore
import Security

/// A WebSocket connection used by `VoiceChannel`'s bundled voice client.
protocol VoiceSocket: AnyObject {
    var bufferedAmount: Int { get }
    func send(_ data: Data)
    func close()
}

struct VoiceSocketCallbacks: Sendable {
    let onOpen: @Sendable () -> Void
    let onData: @Sendable (Data) -> Void
    let onText: @Sendable (String) -> Void
    let onClose: @Sendable (Int) -> Void
}

typealias VoiceSocketOpener = @Sendable (
    _ url: URL,
    _ subprotocol: String,
    _ queue: DispatchQueue,
    _ callbacks: VoiceSocketCallbacks
) -> VoiceSocket

/// Native in-process WebSocket backed by `URLSessionWebSocketTask`. Refuses
/// redirects and runs on the caller's serial queue so it stays alive with
/// `UIBackgroundModes: audio` when the phone locks.
private final class URLSessionVoiceSocket: NSObject, VoiceSocket, URLSessionWebSocketDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let queue: DispatchQueue
    private let callbacks: VoiceSocketCallbacks
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var closed = false
    private(set) var bufferedAmount = 0

    init(url: URL, subprotocol: String, queue: DispatchQueue, callbacks: VoiceSocketCallbacks) {
        self.queue = queue
        self.callbacks = callbacks
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.waitsForConnectivity = false
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        self.session = session
        let task = session.webSocketTask(with: url, protocols: subprotocol.isEmpty ? [] : [subprotocol])
        self.task = task
        task.resume()
    }

    func send(_ data: Data) {
        guard !closed, let task else { return }
        bufferedAmount += data.count
        task.send(.data(data)) { [weak self] error in
            guard let self else { return }
            queue.async {
                self.bufferedAmount = max(0, self.bufferedAmount - data.count)
                if error != nil {
                    self.finish(code: Constants.Voice.abnormalCloseCode)
                }
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func receiveNext() {
        guard !closed, let task else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            queue.async {
                guard !self.closed else { return }
                switch result {
                case .success(.data(let data)):
                    self.callbacks.onData(data)
                    self.receiveNext()
                case .success(.string(let text)):
                    self.callbacks.onText(text)
                    self.receiveNext()
                case .success:
                    self.finish(code: Constants.Voice.abnormalCloseCode)
                case .failure:
                    self.finish(code: Constants.Voice.abnormalCloseCode)
                }
            }
        }
    }

    private func finish(code: Int) {
        guard !closed else { return }
        closed = true
        task = nil
        session?.invalidateAndCancel()
        session = nil
        callbacks.onClose(code)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard !closed else { return }
        callbacks.onOpen()
        receiveNext()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish(code: closeCode.rawValue)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(code: Constants.Voice.abnormalCloseCode)
    }
}

/// Hosts the bundled `tinfoil-voice.js` client inside an in-process `JSContext`
/// on a dedicated serial queue. Unlike `WKWebView`, this runs inside the app
/// process and is not suspended by WebKit when the screen locks during an
/// active audio session.
private final class VoiceRuntime: @unchecked Sendable {
    private static let bootstrap = """
        globalThis.crypto = {
            getRandomValues: (array) => __voiceRandom(array),
        };
        globalThis.TextEncoder = class {
            encode(text = "") { return __voiceEncodeUTF8(String(text)); }
        };
        globalThis.TextDecoder = class {
            decode(bytes) { return bytes ? __voiceDecodeUTF8(bytes) : ""; }
        };
        globalThis.atob = (encoded) => __voiceBase64Decode(String(encoded));
        globalThis.setTimeout = (fn, delay = 0) => __voiceSetTimer(fn, delay, false);
        globalThis.clearTimeout = (id) => __voiceClearTimer(id);
        globalThis.setInterval = (fn, delay = 0) => __voiceSetTimer(fn, delay, true);
        globalThis.clearInterval = (id) => __voiceClearTimer(id);
        globalThis.webkit = {
            messageHandlers: {
                \(Constants.Voice.messageHandler): {
                    postMessage: (message) => __voicePostMessage(message),
                },
            },
        };
        globalThis.WebSocket = class {
            constructor(url, protocol = "") {
                this.binaryType = "arraybuffer";
                this.readyState = 0;
                this.onopen = null;
                this.onmessage = null;
                this.onclose = null;
                this._id = __voiceSocketOpen(String(url), String(protocol), this);
            }
            get bufferedAmount() {
                return __voiceSocketBufferedAmount(this._id);
            }
            send(bytes) {
                __voiceSocketSend(this._id, bytes);
            }
            close() {
                this.readyState = \(Constants.Voice.socketClosedState);
                __voiceSocketClose(this._id);
            }
        };
        """

    private static let hostFunctions = [
        "__voiceRandom",
        "__voiceEncodeUTF8",
        "__voiceDecodeUTF8",
        "__voiceBase64Decode",
        "__voiceSetTimer",
        "__voiceClearTimer",
        "__voicePostMessage",
        "__voiceOpenDone",
        "__voiceSocketOpen",
        "__voiceSocketSend",
        "__voiceSocketClose",
        "__voiceSocketBufferedAmount",
    ]

    private let queue: DispatchQueue
    private let allowedURL: URL
    private let socketOpener: VoiceSocketOpener
    private let emit: @Sendable (VoiceChannel.Signal, Any?, String?) -> Void
    private var context: JSContext?
    private var nativeSockets: [Int: VoiceSocket] = [:]
    private var jsSockets: [Int: JSValue] = [:]
    private var nextSocketID = 0
    private var timers: [Int: (source: DispatchSourceTimer, callback: JSValue)] = [:]
    private var nextTimerID = 0
    private var closed = false

    init(
        queue: DispatchQueue,
        allowedURL: URL,
        socketOpener: @escaping VoiceSocketOpener,
        emit: @escaping @Sendable (VoiceChannel.Signal, Any?, String?) -> Void
    ) {
        self.queue = queue
        self.allowedURL = allowedURL
        self.socketOpener = socketOpener
        self.emit = emit
    }

    func start(source: String, url: String, key: String, ticket: String, output: [String: Any], speakers: Bool) {
        guard !closed else { return }
        guard let vm = JSVirtualMachine(), let context = JSContext(virtualMachine: vm) else {
            emit(.failure, nil, nil)
            return
        }
        self.context = context
        context.exceptionHandler = { [weak self] _, _ in
            guard let self, !self.closed else { return }
            self.emit(.failure, nil, nil)
        }
        installBridge(in: context)
        context.evaluateScript(Self.bootstrap)
        guard context.exception == nil else {
            emit(.failure, nil, nil)
            return
        }
        context.evaluateScript(source)
        guard context.exception == nil,
              let voice = context.objectForKeyedSubscript("TinfoilVoice"),
              !voice.isUndefined else {
            emit(.failure, nil, nil)
            return
        }
        guard let promise = voice.invokeMethod("open", withArguments: [url, key, ticket, output, speakers]),
              !promise.isUndefined else {
            emit(.failure, nil, nil)
            return
        }
        let onResolve = context.evaluateScript("() => __voiceOpenDone(true)")
        let onReject = context.evaluateScript("() => __voiceOpenDone(false)")
        promise.invokeMethod("then", withArguments: [onResolve as Any, onReject as Any])
    }

    func input(_ base64Audio: String) {
        guard !closed, let voice = context?.objectForKeyedSubscript("TinfoilVoice") else { return }
        voice.invokeMethod("input", withArguments: [base64Audio])
    }

    func choose(_ output: [String: Any]) {
        guard !closed, let voice = context?.objectForKeyedSubscript("TinfoilVoice") else { return }
        voice.invokeMethod("choose", withArguments: [output])
    }

    func answerWhenAddressed() {
        guard !closed, let voice = context?.objectForKeyedSubscript("TinfoilVoice") else { return }
        voice.invokeMethod("answerWhenAddressed", withArguments: [])
    }

    func playback(id: String, action: String, milliseconds: Int) {
        guard !closed, let voice = context?.objectForKeyedSubscript("TinfoilVoice") else { return }
        voice.invokeMethod("playback", withArguments: [id, action, milliseconds])
    }

    func close() {
        guard !closed else { return }
        closed = true
        for (_, entry) in timers {
            entry.source.cancel()
        }
        timers.removeAll()
        if let voice = context?.objectForKeyedSubscript("TinfoilVoice"), !voice.isUndefined {
            voice.invokeMethod("close", withArguments: [])
        }
        for (_, socket) in nativeSockets {
            socket.close()
        }
        nativeSockets.removeAll()
        jsSockets.removeAll()
        if let context {
            context.exceptionHandler = nil
            for name in Self.hostFunctions {
                context.setObject(nil, forKeyedSubscript: name as NSString)
            }
        }
        context = nil
    }

    private func installBridge(in context: JSContext) {
        let random: @convention(block) (JSValue) -> JSValue = { value in
            guard let ctx = JSContext.current() else { return value }
            let ref = ctx.jsGlobalContextRef
            var exc: JSValueRef?
            let kind = JSValueGetTypedArrayType(ref, value.jsValueRef, &exc)
            guard exc == nil, kind != kJSTypedArrayTypeNone, kind != kJSTypedArrayTypeArrayBuffer,
                  let objectRef = JSValueToObject(ref, value.jsValueRef, &exc), exc == nil else {
                Self.throwError("Expected a typed array", in: ctx)
                return JSValue(undefinedIn: ctx)
            }
            let length = JSObjectGetTypedArrayByteLength(ref, objectRef, &exc)
            if length > 0 {
                let offset = JSObjectGetTypedArrayByteOffset(ref, objectRef, &exc)
                guard exc == nil, let ptr = JSObjectGetTypedArrayBytesPtr(ref, objectRef, &exc), exc == nil,
                      SecRandomCopyBytes(kSecRandomDefault, length, ptr.advanced(by: offset)) == errSecSuccess else {
                    Self.throwError("Random bytes unavailable", in: ctx)
                    return JSValue(undefinedIn: ctx)
                }
            }
            return value
        }
        context.setObject(random, forKeyedSubscript: "__voiceRandom" as NSString)

        let encodeUTF8: @convention(block) (String) -> JSValue = { text in
            guard let ctx = JSContext.current() else { return JSValue() }
            return Self.uint8Array(from: Data(text.utf8), in: ctx)
        }
        context.setObject(encodeUTF8, forKeyedSubscript: "__voiceEncodeUTF8" as NSString)

        let decodeUTF8: @convention(block) (JSValue) -> String = { value in
            guard let ctx = JSContext.current(), let data = Self.data(from: value, in: ctx) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        context.setObject(decodeUTF8, forKeyedSubscript: "__voiceDecodeUTF8" as NSString)

        let base64Decode: @convention(block) (String) -> String = { encoded in
            guard let ctx = JSContext.current() else { return "" }
            let stripped = encoded.filter { !$0.isWhitespace }
            let remainder = stripped.count % 4
            guard remainder != 1 else {
                Self.throwError("Invalid base64", in: ctx)
                return ""
            }
            let padded = remainder == 0 ? stripped : stripped + String(repeating: "=", count: 4 - remainder)
            guard let data = Data(base64Encoded: padded), let text = String(bytes: data, encoding: .isoLatin1) else {
                Self.throwError("Invalid base64", in: ctx)
                return ""
            }
            return text
        }
        context.setObject(base64Decode, forKeyedSubscript: "__voiceBase64Decode" as NSString)

        let setTimer: @convention(block) (JSValue, Double, Bool) -> Int = { [weak self] callback, delayMs, repeats in
            guard let self, !self.closed else { return 0 }
            self.nextTimerID += 1
            let id = self.nextTimerID
            let source = DispatchSource.makeTimerSource(queue: self.queue)
            let intervalMs = max(0, Int(delayMs.rounded()))
            let deadline = DispatchTime.now() + .milliseconds(intervalMs)
            if repeats {
                source.schedule(deadline: deadline, repeating: .milliseconds(max(1, intervalMs)))
            } else {
                source.schedule(deadline: deadline)
            }
            source.setEventHandler { [weak self] in
                guard let self, !self.closed, let entry = self.timers[id] else { return }
                if !repeats {
                    entry.source.cancel()
                    self.timers.removeValue(forKey: id)
                }
                entry.callback.call(withArguments: [])
            }
            self.timers[id] = (source, callback)
            source.resume()
            return id
        }
        context.setObject(setTimer, forKeyedSubscript: "__voiceSetTimer" as NSString)

        let clearTimer: @convention(block) (Int) -> Void = { [weak self] id in
            guard let self, let entry = self.timers.removeValue(forKey: id) else { return }
            entry.source.cancel()
        }
        context.setObject(clearTimer, forKeyedSubscript: "__voiceClearTimer" as NSString)

        let postMessage: @convention(block) (JSValue) -> Void = { [weak self] value in
            guard let self, !self.closed,
                  let fields = value.toDictionary() as? [String: Any],
                  let name = fields["kind"] as? String,
                  let kind = VoiceChannel.Signal(rawValue: name) else { return }
            let raw = fields["value"]
            let payload: Any? = raw is NSNull ? nil : raw
            let replyId = fields["reply"] as? String
            self.emit(kind, payload, replyId)
        }
        context.setObject(postMessage, forKeyedSubscript: "__voicePostMessage" as NSString)

        let openDone: @convention(block) (Bool) -> Void = { [weak self] succeeded in
            guard let self, !self.closed else { return }
            self.emit(succeeded ? .ready : .failure, nil, nil)
        }
        context.setObject(openDone, forKeyedSubscript: "__voiceOpenDone" as NSString)

        let socketOpen: @convention(block) (String, String, JSValue) -> Int = { [weak self] urlString, subprotocol, jsSocket in
            guard let self, !self.closed, let ctx = JSContext.current() else { return 0 }
            guard let url = URL(string: urlString), url == self.allowedURL else {
                Self.throwError("Refused connection to an unexpected voice endpoint", in: ctx)
                return 0
            }
            self.nextSocketID += 1
            let id = self.nextSocketID
            self.jsSockets[id] = jsSocket
            let callbacks = VoiceSocketCallbacks(
                onOpen: { [weak self] in
                    guard let self, !self.closed, let js = self.jsSockets[id] else { return }
                    js.setObject(Constants.Voice.socketOpenState, forKeyedSubscript: "readyState" as NSString)
                    if let handler = js.objectForKeyedSubscript("onopen"), !handler.isNull, !handler.isUndefined {
                        handler.call(withArguments: [[:]])
                    }
                },
                onData: { [weak self] data in
                    guard let self, !self.closed, let context = self.context, let js = self.jsSockets[id] else { return }
                    if let handler = js.objectForKeyedSubscript("onmessage"), !handler.isNull, !handler.isUndefined {
                        let event = JSValue(newObjectIn: context)
                        event?.setObject(Self.arrayBuffer(from: data, in: context), forKeyedSubscript: "data" as NSString)
                        handler.call(withArguments: [event as Any])
                    }
                },
                onText: { [weak self] text in
                    guard let self, !self.closed, let js = self.jsSockets[id] else { return }
                    if let handler = js.objectForKeyedSubscript("onmessage"), !handler.isNull, !handler.isUndefined {
                        handler.call(withArguments: [["data": text]])
                    }
                },
                onClose: { [weak self] code in
                    guard let self, !self.closed else { return }
                    self.nativeSockets.removeValue(forKey: id)
                    guard let js = self.jsSockets.removeValue(forKey: id) else { return }
                    js.setObject(Constants.Voice.socketClosedState, forKeyedSubscript: "readyState" as NSString)
                    if let handler = js.objectForKeyedSubscript("onclose"), !handler.isNull, !handler.isUndefined {
                        handler.call(withArguments: [["code": code]])
                    }
                }
            )
            let native = self.socketOpener(url, subprotocol, self.queue, callbacks)
            self.nativeSockets[id] = native
            return id
        }
        context.setObject(socketOpen, forKeyedSubscript: "__voiceSocketOpen" as NSString)

        let socketSend: @convention(block) (Int, JSValue) -> Void = { [weak self] id, bytes in
            guard let self, !self.closed, let ctx = JSContext.current(),
                  let socket = self.nativeSockets[id],
                  let data = Self.data(from: bytes, in: ctx) else { return }
            socket.send(data)
        }
        context.setObject(socketSend, forKeyedSubscript: "__voiceSocketSend" as NSString)

        let socketClose: @convention(block) (Int) -> Void = { [weak self] id in
            guard let self else { return }
            self.jsSockets.removeValue(forKey: id)
            self.nativeSockets.removeValue(forKey: id)?.close()
        }
        context.setObject(socketClose, forKeyedSubscript: "__voiceSocketClose" as NSString)

        let socketBufferedAmount: @convention(block) (Int) -> Int = { [weak self] id in
            self?.nativeSockets[id]?.bufferedAmount ?? 0
        }
        context.setObject(socketBufferedAmount, forKeyedSubscript: "__voiceSocketBufferedAmount" as NSString)
    }

    private static func throwError(_ message: String, in context: JSContext) {
        context.exception = JSValue(newErrorFromMessage: message, in: context)
    }

    private static func data(from value: JSValue, in context: JSContext) -> Data? {
        let ref = context.jsGlobalContextRef
        var exc: JSValueRef?
        let kind = JSValueGetTypedArrayType(ref, value.jsValueRef, &exc)
        guard exc == nil, kind != kJSTypedArrayTypeNone,
              let objectRef = JSValueToObject(ref, value.jsValueRef, &exc), exc == nil else { return nil }
        if kind == kJSTypedArrayTypeArrayBuffer {
            let length = JSObjectGetArrayBufferByteLength(ref, objectRef, &exc)
            guard exc == nil else { return nil }
            if length == 0 { return Data() }
            guard let ptr = JSObjectGetArrayBufferBytesPtr(ref, objectRef, &exc), exc == nil else { return nil }
            return Data(bytes: ptr, count: length)
        }
        let length = JSObjectGetTypedArrayByteLength(ref, objectRef, &exc)
        guard exc == nil else { return nil }
        if length == 0 { return Data() }
        let offset = JSObjectGetTypedArrayByteOffset(ref, objectRef, &exc)
        guard exc == nil, let ptr = JSObjectGetTypedArrayBytesPtr(ref, objectRef, &exc), exc == nil else { return nil }
        return Data(bytes: ptr.advanced(by: offset), count: length)
    }

    private static func uint8Array(from data: Data, in context: JSContext) -> JSValue {
        let ref = context.jsGlobalContextRef
        var exc: JSValueRef?
        guard let objectRef = JSObjectMakeTypedArray(ref, kJSTypedArrayTypeUint8Array, data.count, &exc), exc == nil else {
            return JSValue(undefinedIn: context)
        }
        if !data.isEmpty {
            let offset = JSObjectGetTypedArrayByteOffset(ref, objectRef, &exc)
            if exc == nil, let ptr = JSObjectGetTypedArrayBytesPtr(ref, objectRef, &exc), exc == nil {
                data.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(ptr.advanced(by: offset), base, data.count)
                    }
                }
            }
        }
        return JSValue(jsValueRef: objectRef, in: context)
    }

    private static func arrayBuffer(from data: Data, in context: JSContext) -> JSValue {
        let array = uint8Array(from: data, in: context)
        let ref = context.jsGlobalContextRef
        var exc: JSValueRef?
        guard let objectRef = JSValueToObject(ref, array.jsValueRef, &exc), exc == nil,
              let bufferRef = JSObjectGetTypedArrayBuffer(ref, objectRef, &exc), exc == nil else {
            return JSValue(undefinedIn: context)
        }
        return JSValue(jsValueRef: bufferRef, in: context)
    }
}

/// Only the bundled Tinfoil client runs here, in-process via `JavaScriptCore`
/// over a native `URLSessionWebSocketTask` pinned to the verified endpoint so
/// it continues running in the background while the screen is locked.
@MainActor
final class VoiceChannel {
    enum Signal: String, Sendable {
        case ready, choice, hearing, turnPending, partial, parts, heard, reply, audio, drain, clear, spoken, finished, failure, closed
    }

    private let socketOpener: VoiceSocketOpener
    private var queue: DispatchQueue?
    private var runtime: VoiceRuntime?
    private var reply: String?
    private var received: ((Signal, Any?) -> Void)?
    private var generation: UInt64 = 0

    init(socketOpener: @escaping VoiceSocketOpener = { url, subprotocol, queue, callbacks in
        URLSessionVoiceSocket(url: url, subprotocol: subprotocol, queue: queue, callbacks: callbacks)
    }) {
        self.socketOpener = socketOpener
    }

    func open(_ endpoint: VoiceEndpoint, ticket: String, choice: VoiceChoice, speakers: Bool, receive: @escaping (Signal, Any?) -> Void) throws {
        guard let resource = Bundle.main.url(forResource: Constants.Voice.clientResource, withExtension: "js"),
              endpoint.url.scheme == "wss", endpoint.url.host != nil else { throw SpeechError.unavailable }
        let source = try String(contentsOf: resource, encoding: .utf8)
        let output = try choice.jsonObject()
        close()
        generation &+= 1
        let current = generation
        let queue = DispatchQueue(label: Constants.Voice.channelQueueLabel, qos: .userInitiated)
        let runtime = VoiceRuntime(queue: queue, allowedURL: endpoint.url, socketOpener: socketOpener) { [weak self] kind, value, replyId in
            nonisolated(unsafe) let payload = value
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                if kind == .reply { self.reply = replyId }
                self.received?(kind, payload)
            }
        }
        self.queue = queue
        self.runtime = runtime
        self.received = receive
        let urlString = endpoint.url.absoluteString
        let publicKey = endpoint.publicKey
        nonisolated(unsafe) let initialOutput = output
        queue.async {
            runtime.start(source: source, url: urlString, key: publicKey, ticket: ticket, output: initialOutput, speakers: speakers)
        }
    }

    func input(_ audio: Data) {
        guard let queue, let runtime else { return }
        let encoded = audio.base64EncodedString()
        queue.async {
            runtime.input(encoded)
        }
    }

    func choose(_ output: VoiceChoice) {
        guard let queue, let runtime, let fields = try? output.jsonObject() else { return }
        nonisolated(unsafe) let payload = fields
        queue.async {
            runtime.choose(payload)
        }
    }

    func answerWhenAddressed() {
        guard let queue, let runtime else { return }
        queue.async {
            runtime.answerWhenAddressed()
        }
    }

    func playback(_ action: String, milliseconds: Int) {
        guard let queue, let runtime, let reply else { return }
        queue.async {
            runtime.playback(id: reply, action: action, milliseconds: milliseconds)
        }
    }

    func close() {
        generation &+= 1
        received = nil
        reply = nil
        let queue = self.queue
        let runtime = self.runtime
        self.queue = nil
        self.runtime = nil
        if let queue, let runtime {
            queue.async {
                runtime.close()
            }
        }
    }
}
