import EHBP
import Foundation
import OSLog
import Tinfoil

/// A request to the harness, as the transport sends it: its route, the
/// headers beyond who is asking, and its body, sealed to the enclave.
struct HarnessRequest: Sendable {
    let route: HarnessRoute
    let headers: [String: String]
    let body: Data
}

/// The harness's answer, with its body as it arrives. Header names are
/// lowercased.
struct HarnessResponse: Sendable {
    let status: Int
    let headers: [String: String]
    /// Whether the enclave sealed the answer. Every answer the harness
    /// gives is; one that is not came from whatever stands in front of the
    /// enclave.
    let sealed: Bool
    let body: AsyncThrowingStream<Data, Error>

    var isSuccess: Bool { (200..<300).contains(status) }

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// The whole body, read to its end.
    func collect() async throws -> Data {
        var data = Data()
        for try await chunk in body { data.append(chunk) }
        return data
    }

    static func collected(status: Int, headers: [String: String], sealed: Bool, body: Data) -> HarnessResponse {
        HarnessResponse(status: status, headers: headers, sealed: sealed, body: AsyncThrowingStream { continuation in
            continuation.yield(body)
            continuation.finish()
        })
    }
}

/// The result of a verification of the enclave.
typealias EnclaveVerificationResult = Result<VerificationReport, TinfoilError>

/// Carries requests to the harness through an attested, sealed channel.
protocol HarnessTransport: Sendable {
    func send(_ request: HarnessRequest) async throws -> HarnessResponse
    func voiceEndpoint(sessionId: String) async throws -> VoiceEndpoint
    /// The result of each verification of the enclave as it finishes. Of
    /// those not read yet, only the latest is kept.
    var verifications: AsyncStream<EnclaveVerificationResult> { get }
}

struct VoiceEndpoint: Sendable {
    let url: URL
    let publicKey: String

    init(origin: URL, sessionId: String, facts: VerifiedFacts?) throws {
        guard let key = facts?.cryptoMaterial.first(where: {
            $0.id == Constants.Voice.keyID && $0.format == Constants.Voice.keyFormat
        }), !key.data.isEmpty else { throw HarnessError(HarnessErrorBody.unverified) }
        guard !sessionId.isEmpty, var address = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              address.scheme == "https", address.host != nil, address.user == nil, address.password == nil else {
            throw HarnessError.invalidResponse
        }
        address.scheme = "wss"
        address.path = Constants.Voice.realtimePath
        address.queryItems = [URLQueryItem(name: Constants.Voice.sessionParameter, value: sessionId)]
        guard let url = address.url else { throw HarnessError.invalidResponse }
        self.url = url
        publicKey = key.data
    }
}

/// The transport to the harness enclave: each request's body is sealed to
/// the X25519 key the enclave's attestation endorses, which the client
/// verifies again as its freshness ends or as the enclave refuses a key it
/// rotated.
actor SealedTransport: HarnessTransport {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Harness")

    nonisolated let verifications: AsyncStream<EnclaveVerificationResult>
    private let verified: AsyncStream<EnclaveVerificationResult>.Continuation
    private let origin: URL
    private let enclave: String
    private let repo: String
    private let project: String
    /// The enclave's client, made and verified by the first request and
    /// shared by every request after it.
    private var connecting: Task<EnclaveHTTPClient, Error>?

    init(
        url: String = Constants.Harness.url,
        repo: String = Constants.Harness.configRepo,
        project: String = Constants.Harness.configProject
    ) throws {
        guard let parsed = URL(string: url), parsed.scheme == "https", let host = parsed.host,
              parsed.user == nil, parsed.password == nil, parsed.path.isEmpty || parsed.path == "/",
              parsed.query == nil, parsed.fragment == nil,
              let origin = URL(string: "https://\(host)" + (parsed.port.map { ":\($0)" } ?? "")) else {
            throw HarnessError(
                code: HarnessErrorCode.configuration,
                message: "Configure an HTTPS origin for the chat service.",
                action: .stop
            )
        }
        self.origin = origin
        enclave = parsed.port.map { "\(host):\($0)" } ?? host
        self.repo = repo
        self.project = project
        (verifications, verified) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        verified.finish()
    }

    func voiceEndpoint(sessionId: String) async throws -> VoiceEndpoint {
        let facts: VerifiedFacts?
        do {
            facts = try await client().ensureVerified().verifiedFacts
        } catch {
            throw Self.harnessError(for: error, awaitingResponse: false)
        }
        return try VoiceEndpoint(origin: origin, sessionId: sessionId, facts: facts)
    }

    /// Sends a request, failing with a harness error, or with
    /// CancellationError once cancelled. An answer's body fails as the SDK
    /// reads it, so a stream that breaks shows as interrupted.
    func send(_ request: HarnessRequest) async throws -> HarnessResponse {
        var awaitingResponse = false
        do {
            let client = try await client()
            var sent = URLRequest(url: origin.appending(path: request.route.rawValue))
            sent.httpMethod = "POST"
            sent.allHTTPHeaderFields = request.headers
            sent.httpBody = request.body
            sent.timeoutInterval = Constants.Harness.streamIdleTimeoutSeconds
            awaitingResponse = true
            let answer = try await client.recoverableBytes(for: sent)
            let response = answer.response
            let sealed = response.value(forHTTPHeaderField: EHBPProtocol.responseNonceHeader) != nil
            return HarnessResponse(status: response.statusCode, headers: Self.headers(of: response), sealed: sealed, body: answer.body)
        } catch {
            let failure = Self.harnessError(for: error, awaitingResponse: awaitingResponse)
            if !(failure is CancellationError) {
                Self.logger.error("Failed to send a request to the chat service: \(error, privacy: .private)")
            }
            throw failure
        }
    }

    /// The error a request that could not be carried fails with, so the rest
    /// of the app meets only harness errors.
    static func harnessError(for error: Error, awaitingResponse: Bool) -> Error {
        switch error {
        case let failure as HarnessError:
            return failure
        case is CancellationError:
            return CancellationError()
        case let error as URLError:
            return error.code == .cancelled ? CancellationError() : HarnessError(HarnessErrorBody.unreachable, urlErrorCode: error.code)
        case let error as TinfoilError:
            switch error {
            case .networkError(let details): return HarnessError(HarnessErrorBody.unreachable, urlErrorCode: details.urlError?.code)
            case .attestationError(let details):
                // EHBP authentication can fail after the harness received the request.
                if awaitingResponse && details.verificationError == nil {
                    return HarnessError(HarnessErrorBody.unsealedAnswer)
                }
                return HarnessError(HarnessErrorBody.unverified)
            case .configurationError: return misconfigured
            }
        case is EHBPError:
            // The enclave refused even the key verified again, or its answer
            // was not sealed to this request.
            return HarnessError(HarnessErrorBody.unsealedAnswer)
        default:
            return HarnessError(HarnessErrorBody.unreachable)
        }
    }

    private static let misconfigured = HarnessError(
        code: HarnessErrorCode.configuration,
        message: "The chat service is not configured correctly.",
        action: .stop
    )

    /// The enclave's client, verified once it is made. One that has not been
    /// made within the attestation timeout, or failed, fails the requests
    /// waiting on it; the next request makes it again.
    private func client() async throws -> EnclaveHTTPClient {
        let task = connecting ?? connect()
        connecting = task
        do {
            return try await task.value
        } catch {
            if connecting == task { connecting = nil }
            throw error
        }
    }

    private func connect() -> Task<EnclaveHTTPClient, Error> {
        let enclave = enclave
        let repo = repo
        let project = project
        let verified = verified
        return Task {
            try await withThrowingTaskGroup(of: EnclaveHTTPClient.self) { group in
                group.addTask {
                    try await EnclaveHTTPClient(
                        enclave: enclave,
                        // A release of the repository or a revision of the
                        // registry project, whichever the enclave attests.
                        trust: .either(repo: repo, project: project),
                        options: EnclaveOptions(
                            transport: .ehbp(),
                            onVerificationAttempt: { _, result in verified.yield(result) }
                        )
                    )
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(Constants.Harness.attestationTimeoutSeconds))
                    throw URLError(.timedOut)
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
        }
    }

    private static func headers(of response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return headers
    }
}
