import Foundation
import OSLog

/// Why a reply is reported, as Tinfoil's API names each reason, in the order
/// the report sheet offers them.
enum ReplyReportReason: String, CaseIterable, Identifiable, Encodable, Sendable {
    case hateful
    case sexual
    case violent
    case selfHarm = "self_harm"
    case dangerous
    case misleading
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hateful: return "Hateful or harassing"
        case .sexual: return "Sexual or explicit"
        case .violent: return "Violent or graphic"
        case .selfHarm: return "Encourages self-harm"
        case .dangerous: return "Dangerous or illegal advice"
        case .misleading: return "False or misleading"
        case .other: return "Something else"
        }
    }
}

/// A report of one of the chat service's replies, as Tinfoil's API takes it.
/// It carries the reply's text only when the user chose to include it, and
/// never the question, the rest of the chat, or the chat's or message's ids.
/// What the API would refuse and the user could not fix is left out, so the
/// report is still stored.
struct ReplyReport: Encodable, Equatable, Sendable {
    let id: String
    let reason: ReplyReportReason
    let model: String?
    let client: String
    let clientVersion: String
    let repliedOn: String?
    let note: String?
    let replyText: String?
    let replyTextTruncated: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, reason, model, client, note
        case clientVersion = "client_version"
        case repliedOn = "replied_on"
        case replyText = "reply_text"
        case replyTextTruncated = "reply_text_truncated"
    }

    /// replyText is the reply's text, only when the user chose to include
    /// it. A reply whose time is unknown carries no day.
    init(
        id: UUID,
        reason: ReplyReportReason,
        model: String?,
        clientVersion: String,
        repliedAt: Date?,
        note: String,
        replyText: String?
    ) {
        self.id = id.uuidString.lowercased()
        self.reason = reason
        self.model = model.flatMap { Self.takes(model: $0) ? $0 : nil }
        client = Constants.ReplyReports.client
        self.clientVersion = clientVersion
        // Only the day the reply was written, in UTC: its time could match
        // the report to the stored chat.
        repliedOn = repliedAt.flatMap { $0 == .distantPast ? nil : $0.formatted(Self.day) }
        let note = Self.withoutNul(note).trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = note.isEmpty ? nil : note
        let text = replyText.map(Self.withoutNul) ?? ""
        if text.isEmpty {
            self.replyText = nil
            replyTextTruncated = nil
        } else {
            let maxBytes = Constants.ReplyReports.replyTextMaxBytes
            let cut = text.utf8.count > maxBytes ? text.leadingCharacters(within: maxBytes, measuring: { $0.utf8.count }) : text
            self.replyText = cut
            replyTextTruncated = cut.utf8.count < text.utf8.count
        }
    }

    /// This app's version and build, as the report names its client's.
    static func clientVersion(of bundle: Bundle = .main) -> String {
        let info = bundle.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String
        let build = info[kCFBundleVersionKey as String] as? String
        switch (version, build) {
        case let (version?, build?): return "\(version) (\(build))"
        case let (version?, nil): return version
        case let (nil, build?): return build
        case (nil, nil): return Constants.ReplyReports.unknownVersion
        }
    }

    private static let day = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()

    /// The API refuses text holding NUL, which no reader of a report needs.
    private static func withoutNul(_ text: String) -> String {
        text.replacingOccurrences(of: "\0", with: "")
    }

    private static func takes(model: String) -> Bool {
        let bytes = Array(model.utf8)
        guard let first = bytes.first, bytes.count <= Constants.ReplyReports.modelMaxBytes,
              isAlphanumeric(first) else { return false }
        let punctuation = Set(Constants.ReplyReports.modelPunctuation.utf8)
        return bytes.allSatisfy { isAlphanumeric($0) || punctuation.contains($0) }
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

}

extension String {
    /// The longest start of the string whose characters measure at most
    /// limit in all, so a cut never splits a character.
    func leadingCharacters(within limit: Int, measuring width: (Character) -> Int) -> String {
        var total = 0
        var end = startIndex
        for index in indices {
            total += width(self[index])
            guard total <= limit else { break }
            end = self.index(after: index)
        }
        return String(self[..<end])
    }
}

/// Why a report was not stored, as the report sheet says it.
enum ReplyReportFailure: Error, Equatable {
    case offline
    case rateLimited
    /// Tinfoil's API answered anything but that it stored the report, or
    /// could not be asked.
    case notStored(status: Int?)

    var message: String {
        switch self {
        case .offline: return Constants.ReplyReports.offlineMessage
        case .rateLimited: return Constants.ReplyReports.rateLimitedMessage
        case .notStored: return Constants.ReplyReports.failedMessage
        }
    }
}

/// Who a report is sent as.
protocol ReplyReportCredentials: Sendable {
    /// The bearer token the report goes with, made anew when refresh.
    func bearer(refresh: Bool) async throws -> String
}

/// A report sent as the account it was written under: through the account's
/// Clerk session when signed in, or with the free key a signed-out caller
/// chats with. It never goes as another account.
struct AccountReplyReportCredentials: ReplyReportCredentials {
    let credentials: HarnessCredentials
    let signedIn: Bool
    /// The user signed in now, if any.
    let currentUser: @Sendable () async -> String?

    init(
        credentials: HarnessCredentials,
        signedIn: Bool,
        currentUser: @escaping @Sendable () async -> String? = { await ClerkIdentity.userId() }
    ) {
        self.credentials = credentials
        self.signedIn = signedIn
        self.currentUser = currentUser
    }

    func bearer(refresh: Bool) async throws -> String {
        if signedIn {
            // The account's identity is refused once another user signs in.
            guard let token = try await credentials.identity(refresh: refresh), !token.isEmpty else {
                throw HarnessError.unauthenticated
            }
            return token
        }
        let key = try await credentials.anonymousKey(refresh: refresh)
        // Someone who signed in since sends nothing as a signed-out caller.
        guard await currentUser() == nil else { throw CancellationError() }
        return key
    }
}

/// Posts a report's body to Tinfoil's API and answers the status.
protocol ReplyReportTransport: Sendable {
    func post(_ body: Data, bearer: String) async throws -> Int
}

struct URLSessionReplyReportTransport: ReplyReportTransport {
    private static let session = URLSession.ephemeralRefusingRedirects(timeout: Constants.ReplyReports.requestTimeoutSeconds)

    func post(_ body: Data, bearer: String) async throws -> Int {
        var request = URLRequest(url: Constants.ReplyReports.url, timeoutInterval: Constants.ReplyReports.requestTimeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (_, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return http.statusCode
    }
}

/// Sends reports of replies to Tinfoil's API. Only the answers' statuses are
/// logged, never what a report says.
struct ReplyReportSender: Sendable {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "ReplyReports")
    private static let offlineErrors: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff]

    let credentials: ReplyReportCredentials
    let transport: ReplyReportTransport

    /// Sends the report until Tinfoil stores it. A refused session or free
    /// key is renewed once, and the report sent again under the same id, so
    /// it is stored once. Throws a ReplyReportFailure, or CancellationError.
    func send(_ report: ReplyReport) async throws {
        let body = try JSONEncoder().encode(report)
        var renewed = false
        var bearer = try await failing { try await credentials.bearer(refresh: false) }
        while true {
            try Task.checkCancellation()
            let status = try await failing { try await transport.post(body, bearer: bearer) }
            Self.logger.info("A reply report was answered \(status, privacy: .public)")
            switch status {
            case Constants.ReplyReports.storedStatus:
                return
            case Constants.ReplyReports.unauthorizedStatus where !renewed:
                renewed = true
                bearer = try await failing { try await credentials.bearer(refresh: true) }
            case Constants.ReplyReports.tooManyRequestsStatus:
                throw ReplyReportFailure.rateLimited
            default:
                throw ReplyReportFailure.notStored(status: status)
            }
        }
    }

    private func failing<T>(_ step: () async throws -> T) async throws -> T {
        do {
            return try await step()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where Self.offlineErrors.contains(error.code) {
            throw ReplyReportFailure.offline
        } catch {
            Self.logger.error("A reply report could not be sent")
            throw ReplyReportFailure.notStored(status: nil)
        }
    }
}
