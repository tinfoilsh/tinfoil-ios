import Foundation

/// Who is asking the harness, and the chat access they hold.
protocol HarnessCredentials: Sendable {
    /// The caller's identity: a Clerk session token, or nil when signed out.
    /// Refreshing asks the identity provider again rather than its cache.
    func identity(refresh: Bool) async throws -> String?
    /// A free_ key for a signed-out caller. Refreshing drops the key the
    /// harness refused and issues another.
    func anonymousKey(refresh: Bool) async throws -> String
    /// The chat access a signed-in account minted from the control plane, or
    /// its refusal, as a HarnessError. The access held is minted again once
    /// it enters its renewal window; refreshing mints again at once.
    func chatAccess(identity: String, refresh: Bool) async throws -> String
    /// In an organization's workspace, the chat access last minted for it,
    /// expired or not, which a request carries while new access is refused;
    /// nil before any was minted, and in the personal workspace.
    func workspaceGate() async -> String?
    /// The workspace's seat was refused, which takes away the chat access
    /// minted for it.
    func forgetWorkspaceGate() async
}

/// The one client of the harness: it verifies the enclave, says who is
/// asking, mints and renews their chat access, sends requests, reads
/// refusals and streams runs.
actor HarnessClient {
    private let credentials: HarnessCredentials
    private let transport: HarnessTransport
    /// The organization whose workspace every request acts in, or nil for
    /// the personal workspace.
    private let workspace: String?
    private let app: String?
    private let languages: @Sendable () -> [String]
    /// The instance holding each chat's latest run, by chat, which requests
    /// about the chat's runs are routed to.
    private var instances: [String: String] = [:]
    private var disposed = false

    private struct ErrorEnvelope: Decodable {
        let error: HarnessErrorBody
    }

    init(
        credentials: HarnessCredentials,
        transport: HarnessTransport,
        workspace: String? = nil,
        app: String? = Constants.Harness.app,
        languages: @escaping @Sendable () -> [String] = { Locale.preferredLanguages }
    ) {
        self.credentials = credentials
        self.transport = transport
        self.workspace = workspace
        self.app = app
        self.languages = languages
    }

    func dispose() {
        disposed = true
    }

    /// The result of each verification of the enclave as it finishes. Of
    /// those not read yet, only the latest is kept.
    nonisolated var verifications: AsyncStream<EnclaveVerificationResult> {
        transport.verifications
    }

    /// Routes requests about a chat's run to the instance a hint names, for
    /// a run this client did not see start.
    func locate(threadId: String, instance: String) {
        instances[threadId] = instance
    }

    func voiceEndpoint(for session: VoiceSession) async throws -> VoiceEndpoint {
        guard !disposed else { throw CancellationError() }
        let endpoint = try await transport.voiceEndpoint(sessionId: session.sessionId)
        guard !disposed else { throw CancellationError() }
        return endpoint
    }

    func nextVoiceRun(in session: VoiceSession, after: String?) async throws -> String? {
        var fields = ["ticket": session.ticket]
        if let after { fields["after"] = after }
        let response = try await request(.voiceRuns, json: fields, instance: session.instance)
        let result: JSONValue = try await decode(response)
        switch result.objectValue?["runId"] {
        case .null: return nil
        case .string(let id) where !id.isEmpty: return id
        default: throw HarnessError.invalidResponse
        }
    }

    /// Sends a request and reads its JSON answer. A request about a chat's
    /// run names the chat, so it goes to the instance holding the run.
    func post<T: Decodable>(
        _ route: HarnessRoute,
        _ body: some Encodable,
        threadId: String? = nil
    ) async throws -> T {
        let response = try await request(route, json: body, instance: instanceFor(route, threadId))
        return try await decode(response)
    }

    /// Sends a file with its fields as a multipart form and reads the JSON
    /// answer.
    func upload<T: Decodable>(
        _ route: HarnessRoute,
        file: Data,
        fileName: String,
        mimeType: String,
        fields: [String: String] = [:],
        original: MultipartForm.Original? = nil
    ) async throws -> T {
        let form = MultipartForm(fields: fields, file: file, fileName: fileName, mimeType: mimeType, original: original)
        let response = try await request(route, body: form.body, contentType: form.contentType)
        return try await decode(response)
    }

    /// Sends a request and reads its whole answer as bytes, such as an
    /// attachment.
    func download(_ route: HarnessRoute, _ body: some Encodable) async throws -> Data {
        try await request(route, json: body).collect()
    }

    /// Sends a multipart form whose answer the caller reads with its headers,
    /// such as an exported archive.
    func download(_ route: HarnessRoute, form: MultipartForm) async throws -> HarnessResponse {
        try await request(route, body: form.body, contentType: form.contentType)
    }

    /// Sends a request whose answer the caller reads as it arrives, such as
    /// read-aloud audio.
    func stream(_ route: HarnessRoute, _ body: some Encodable) async throws -> HarnessResponse {
        try await request(route, json: body)
    }

    /// A run's events. Following a run replays it from its first frame, or
    /// from after the last one this client applied when it names it.
    func events(
        _ route: HarnessRoute,
        _ body: some Encodable,
        threadId: String? = nil,
        lastEventId: Int? = nil
    ) async throws -> AsyncThrowingStream<Frame, Error> {
        precondition(route.startsStream, "\(route.rawValue) starts no run stream")
        let response = try await request(
            route,
            json: body,
            instance: instanceFor(route, threadId),
            lastEventId: lastEventId
        )
        guard response.header("content-type")?.lowercased().hasPrefix("text/event-stream") == true else {
            throw HarnessError.invalidStream("The chat service did not return an event stream.")
        }
        let frames = HarnessEventStream.frames(from: response.body)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await frame in frames {
                        if case .runStarted(let started) = frame.event {
                            self.locate(threadId: started.threadId, instance: started.instance)
                        }
                        continuation.yield(frame)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Requests

    private func request(
        _ route: HarnessRoute,
        json body: some Encodable,
        instance: String? = nil,
        lastEventId: Int? = nil
    ) async throws -> HarnessResponse {
        try await request(
            route,
            body: try JSONEncoder().encode(body),
            contentType: "application/json",
            instance: instance,
            lastEventId: lastEventId
        )
    }

    /// Sends one request as the caller, minting their chat access first, and
    /// once more with a refreshed identity when the harness asks for one.
    private func request(
        _ route: HarnessRoute,
        body: Data,
        contentType: String,
        instance: String? = nil,
        lastEventId: Int? = nil
    ) async throws -> HarnessResponse {
        try Task.checkCancellation()
        if let workspace, !ChatWorkspace.isOrganizationId(workspace) { throw HarnessError.invalidWorkspace }
        var token = try await credentials.identity(refresh: false)
        let anonymous = token == nil
        // An organization's workspace is only ever a signed-in account's.
        if anonymous, workspace != nil { throw HarnessError.unauthenticated }
        if anonymous { token = try await credentials.anonymousKey(refresh: false) }
        // A signed-in request carries the account's chat access. A request
        // that needs none still goes when the control plane refused it, as at
        // an hourly cap; one that needs it fails with that refusal.
        var credential: String?
        var refusal: Error?
        // The request carries the chat access last minted for its
        // workspace, as new access was refused.
        var gated = false
        func mint(refresh: Bool) async throws {
            credential = nil
            refusal = nil
            gated = false
            guard let token else { return }
            do {
                credential = try await credentials.chatAccess(identity: token, refresh: refresh)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                refusal = error
            }
        }
        if !anonymous { try await mint(refresh: false) }
        for attempt in 0..<2 {
            try Task.checkCancellation()
            guard !disposed else { throw CancellationError() }
            // A workspace's request goes only with chat access minted for the
            // workspace, never as the signed-in account alone. While new access
            // is refused for another reason than the seat, as at the
            // workspace's hourly cap, the access last minted still reads it.
            if workspace != nil, credential == nil {
                let seatRefused = (refusal as? HarnessError)?.code == HarnessErrorCode.seatRequired
                guard !seatRefused, let gate = await credentials.workspaceGate() else {
                    throw await seatNoted(refusal ?? HarnessError.unauthenticated)
                }
                credential = gate
                gated = true
            }
            var headers = ["Content-Type": contentType]
            let languages = languages()
            if !languages.isEmpty { headers["Accept-Language"] = languages.joined(separator: ",") }
            if let token { headers["Authorization"] = "Bearer \(token)" }
            if let workspace { headers[HarnessHeader.workspace] = workspace }
            if route == .session, let app { headers[HarnessHeader.app] = app }
            if let credential { headers[HarnessHeader.inferenceKey] = credential }
            if let instance { headers[HarnessHeader.instance] = instance }
            if let lastEventId { headers[HarnessHeader.lastEventId] = String(lastEventId) }
            let response = try await send(HarnessRequest(route: route, headers: headers, body: body))
            guard response.sealed else { throw HarnessError(HarnessErrorBody.unsealedAnswer, status: nil) }
            if response.isSuccess { return response }
            // A refusal without the harness's error envelope, or one that
            // names no action, is not one the protocol allows.
            let answer = try await response.collect()
            let detail = (try? JSONDecoder().decode(ErrorEnvelope.self, from: answer))?.error
                ?? HarnessErrorBody.invalidResponse
            let needsCredential = detail.code == HarnessErrorCode.credentialRequired
            // A request that needs fresh chat access fails with the refusal
            // of new access.
            if needsCredential, gated, let refusal { throw await seatNoted(refusal) }
            if detail.action == .reauthenticate, attempt == 0 {
                if anonymous {
                    token = try await credentials.anonymousKey(refresh: true)
                } else {
                    token = try await credentials.identity(refresh: true)
                    // Access the harness refused is minted again; a refusal
                    // the control plane gave is kept until it says to retry.
                    if token != nil { try await mint(refresh: credential != nil && needsCredential) }
                }
                if token == nil { throw HarnessError.unauthenticated }
                continue
            }
            if needsCredential, let refusal { throw await seatNoted(refusal) }
            // Refused again with what the account just renewed: it is signed
            // in.
            if detail.action == .reauthenticate, !anonymous { throw HarnessError(HarnessErrorBody.signInUnconfirmed) }
            throw await seatNoted(HarnessError(detail, status: response.status))
        }
        throw HarnessError.unauthenticated
    }

    /// A run that ended refused, as when the workspace's seat was, is noted
    /// as a refused request is.
    func noteRunRefusal(_ error: HarnessErrorBody) async {
        _ = await seatNoted(HarnessError(error))
    }

    /// An error refusing the workspace's seat takes away the chat access
    /// minted for the workspace, and is announced, so the app leaves the
    /// workspace.
    private func seatNoted(_ error: Error) async -> Error {
        if let workspace, (error as? HarnessError)?.code == HarnessErrorCode.seatRequired {
            await credentials.forgetWorkspaceGate()
            NotificationCenter.default.post(name: .chatSeatRequired, object: workspace)
        }
        return error
    }

    /// Sends a request, and once more when one that only reads lost its
    /// connection. The system can hand a request a kept-open connection the
    /// chat service closed meanwhile, as while the app was in the background,
    /// and it does not send a POST again on its own.
    private func send(_ request: HarnessRequest) async throws -> HarnessResponse {
        do {
            return try await transport.send(request)
        } catch let error as HarnessError where error.urlErrorCode == .networkConnectionLost && request.route.onlyReads {
            try Task.checkCancellation()
            guard !disposed else { throw CancellationError() }
            return try await transport.send(request)
        }
    }

    /// An answer that is not the JSON the protocol describes is not one the
    /// protocol allows.
    private func decode<T: Decodable>(_ response: HarnessResponse) async throws -> T {
        let data = try await response.collect()
        do {
            let decoder = JSONDecoder()
            if T.self == VoiceSession.self {
                decoder.dateDecodingStrategy = .custom { decoder in
                    let value = try decoder.singleValueContainer()
                    guard let date = ChatAccessCache.date(of: try value.decode(String.self)) else {
                        throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid voice session expiration")
                    }
                    return date
                }
            }
            return try decoder.decode(T.self, from: data)
        } catch is DecodingError {
            throw HarnessError(HarnessErrorBody.invalidResponse, status: response.status)
        }
    }

    /// The instance a request about a chat's run goes to, once the chat's run
    /// named it.
    private func instanceFor(_ route: HarnessRoute, _ threadId: String?) -> String? {
        guard route.aboutRun, let threadId else { return nil }
        return instances[threadId]
    }
}

/// A request with no members.
struct EmptyBody: Encodable, Sendable {}

/// A multipart form with one file, as an upload sends it.
struct MultipartForm {
    struct Original: Sendable {
        let data: Data
        let fileName: String
        let mimeType: String
    }

    let body: Data
    let contentType: String

    init(fields: [String: String]) {
        let boundary = "tinfoil-" + UUID().uuidString
        var body = Data()
        func line(_ text: String) { body.append(Data(text.utf8)) }
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            line("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"\r\n\r\n\(value)\r\n")
        }
        line("--\(boundary)--\r\n")
        self.body = body
        contentType = "multipart/form-data; boundary=\(boundary)"
    }

    init(fields: [String: String], file: Data, fileName: String, mimeType: String, fileField: String = "file", original: Original? = nil) {
        let boundary = "tinfoil-" + UUID().uuidString
        var body = Data()
        func line(_ text: String) { body.append(Data(text.utf8)) }
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            line("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"\r\n\r\n\(value)\r\n")
        }
        line("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(fileField))\"; filename=\"\(Self.quoted(fileName))\"\r\nContent-Type: \(mimeType)\r\n\r\n")
        body.append(file)
        if let original {
            line("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"original\"; filename=\"\(Self.quoted(original.fileName))\"\r\nContent-Type: \(original.mimeType)\r\n\r\n")
            body.append(original.data)
        }
        line("\r\n--\(boundary)--\r\n")
        self.body = body
        contentType = "multipart/form-data; boundary=\(boundary)"
    }

    /// A name or file name as a form field quotes it.
    private static func quoted(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}
