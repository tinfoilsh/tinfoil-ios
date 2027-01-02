import Foundation
import OSLog

/// Where this device keeps the chats the harness does not store: a chat is
/// a thread in the harness's format, sent with each turn, and replaced by
/// the thread the run's final event returns.
protocol LocalThreadStore: AnyObject, Sendable {
    func list(order: ChatListOrder) async throws -> [ThreadSummary]
    func get(_ id: String) async throws -> StoredThread?
    func withVoiceThread(_ id: String, operation: @MainActor @Sendable () async throws -> Void) async throws
    /// Reads, changes, and writes one thread at a time, so concurrent runs
    /// of the same chat cannot lose each other's messages. Returning nil
    /// skips the write, as does a chat deleted in the meantime. Originals of
    /// the written thread's attachments are kept with it.
    @discardableResult
    func update(_ id: String, originals: Originals, _ change: @Sendable (StoredThread?) -> StoredThread?) async throws -> StoredThread?
    /// Stores a chat that arrives from elsewhere, such as the cloud, under
    /// its own id, even one deleted from this device before. A chat already
    /// stored under the id is kept, and nil is returned.
    func add(_ thread: StoredThread, originals: Originals) async throws -> StoredThread?
    func originals(_ id: String, attachmentIds: [String]) async throws -> Originals
    func delete(_ id: String) async throws
    @discardableResult
    func deleteAll() async throws -> Int
}

/// The chats of an account kept in encrypted files under the device's key,
/// or a signed-out caller's kept in memory for the app's lifetime. Writes
/// run one at a time, each reading the chat it changes under the same turn.
actor DeviceThreadStore: LocalThreadStore {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TinfoilChat", category: "Harness")

    private struct Entry: Codable {
        var thread: Data
        var originals: Originals
    }

    private let directory: URL?
    private let encryptor = DeviceEncryptionService.shared
    private var memory: [String: Entry] = [:]
    private var voiceFiles: [String: (leases: Set<UUID>, sealed: Data?)] = [:]
    private var summaries: [String: ThreadSummary]?
    /// Writes take turns: one runs while the others wait their turn.
    private var writing = false
    private var waitingWrites: [CheckedContinuation<Void, Never>] = []

    /// A store on disk under the account's directory, or in memory when
    /// there is none.
    init(directory: URL?) {
        self.directory = directory
    }

    static func directory(userId: String) throws -> URL {
        let safe = userId.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
        let url = try DeviceDataDirectory.url(create: true)
            .appendingPathComponent("harness", isDirectory: true)
            .appendingPathComponent(safe, isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        }
        return url
    }

    /// The chats newest first in the order asked for. A chat without a
    /// creation time lists as created at its latest activity, as the view
    /// dates it, and chats as new list by id, the later first.
    func list(order: ChatListOrder = .activity) async throws -> [ThreadSummary] {
        let listed = try await loadSummaries().values
        switch order {
        case .activity:
            return listed.sorted { $0.activityAt > $1.activityAt || ($0.activityAt == $1.activityAt && $0.id > $1.id) }
        case .created:
            let created = { (summary: ThreadSummary) in
                summary.createdAt.flatMap(ChatAccessCache.date(of:)) ?? ChatAccessCache.date(of: summary.activityAt) ?? .distantPast
            }
            return listed.sorted { created($0) > created($1) || (created($0) == created($1) && $0.id > $1.id) }
        }
    }

    func get(_ id: String) async throws -> StoredThread? {
        try await entry(id).flatMap { StoredThread(data: $0.thread) }
    }

    /// A locked phone can write a protected file but cannot reopen it for
    /// the next turn. Keep only active voice conversations' encrypted bytes
    /// in use and preload summaries while unlocked.
    func withVoiceThread(_ id: String, operation: @MainActor @Sendable () async throws -> Void) async throws {
        guard let directory else { return try await operation() }
        let call = UUID()
        try await encryptor.prepareForWriting()
        await takeTurn()
        do {
            defer { endTurn() }
            try Task.checkCancellation()
            let sealed = voiceFiles[id] != nil ? voiceFiles[id]?.sealed : try sealedThread(directory, id)
            _ = try await loadSummaries()
            try Task.checkCancellation()
            if var existing = voiceFiles[id] {
                existing.leases.insert(call)
                voiceFiles[id] = existing
            } else {
                voiceFiles[id] = ([call], sealed)
            }
        }
        defer {
            if var existing = voiceFiles[id] {
                existing.leases.remove(call)
                voiceFiles[id] = existing.leases.isEmpty ? nil : existing
            }
        }
        try await operation()
    }

    @discardableResult
    func update(_ id: String, originals: Originals = [:], _ change: @Sendable (StoredThread?) -> StoredThread?) async throws -> StoredThread? {
        await takeTurn()
        defer { endTurn() }
        let current = try await entry(id)
        guard var next = change(current.flatMap { StoredThread(data: $0.thread) }) else { return nil }
        next.id = id
        var kept = current?.originals ?? [:]
        kept.merge(originals) { $1 }
        let ids = Set(next.attachments.map(\.id))
        kept = kept.filter { ids.contains($0.key) }
        try await write(id, Entry(thread: try next.data(), originals: kept))
        var listed = try await loadSummaries()
        listed[id] = next.summary
        summaries = listed
        return next
    }

    func add(_ thread: StoredThread, originals: Originals = [:]) async throws -> StoredThread? {
        await takeTurn()
        defer { endTurn() }
        if try await entry(thread.id) != nil { return nil }
        let ids = Set(thread.attachments.map(\.id))
        let kept = originals.filter { ids.contains($0.key) }
        try await write(thread.id, Entry(thread: try thread.data(), originals: kept))
        var listed = try await loadSummaries()
        listed[thread.id] = thread.summary
        summaries = listed
        return thread
    }

    func originals(_ id: String, attachmentIds: [String]) async throws -> Originals {
        guard let kept = try await entry(id)?.originals else { return [:] }
        return kept.filter { attachmentIds.contains($0.key) }
    }

    func delete(_ id: String) async throws {
        await takeTurn()
        defer { endTurn() }
        if let directory {
            try Self.remove(file(directory, id))
        }
        memory[id] = nil
        voiceFiles[id] = nil
        var listed = try await loadSummaries()
        listed[id] = nil
        summaries = listed
    }

    @discardableResult
    func deleteAll() async throws -> Int {
        await takeTurn()
        defer { endTurn() }
        let count = try await loadSummaries().count
        if let directory {
            for url in try Self.files(in: directory) {
                try Self.remove(url)
            }
        }
        memory = [:]
        voiceFiles.removeAll()
        summaries = [:]
        return count
    }

    /// Waits for the write in progress, if any, then takes the turn.
    private func takeTurn() async {
        guard writing else {
            writing = true
            return
        }
        await withCheckedContinuation { waitingWrites.append($0) }
    }

    /// Passes the turn to the next write waiting, or ends it.
    private func endTurn() {
        guard !waitingWrites.isEmpty else {
            writing = false
            return
        }
        waitingWrites.removeFirst().resume()
    }

    // MARK: - Files

    private static let threadExtension = "thread"

    private func file(_ directory: URL, _ id: String) -> URL {
        directory.appendingPathComponent(id.replacingOccurrences(of: "/", with: "_"), isDirectory: false)
            .appendingPathExtension(Self.threadExtension)
    }

    private func sealedThread(_ directory: URL, _ id: String) throws -> Data? {
        let url = file(directory, id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    /// The files of the store's directory; none once the directory is gone.
    private static func files(in directory: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    /// Removes a file; one already gone is no failure.
    private static func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
        }
    }

    /// The chat's entry, or nil when none is stored. A file that cannot be
    /// read or opened is a failure, not a missing chat.
    private func entry(_ id: String) async throws -> Entry? {
        guard let directory else { return memory[id] }
        guard let sealed = (voiceFiles[id] != nil ? voiceFiles[id]?.sealed : try sealedThread(directory, id)) else { return nil }
        let envelope = try JSONDecoder().decode(EncryptedData.self, from: sealed)
        return try JSONDecoder().decode(Entry.self, from: try await encryptor.decryptData(envelope))
    }

    /// A chat's file opens only while the device is unlocked; a write begun
    /// before it locks still finishes.
    private func write(_ id: String, _ entry: Entry) async throws {
        guard let directory else {
            memory[id] = entry
            return
        }
        let sealed = try JSONEncoder().encode(try await encryptor.encryptData(try JSONEncoder().encode(entry)))
        try sealed.write(to: file(directory, id), options: [.atomic, .completeFileProtectionUnlessOpen])
        if var existing = voiceFiles[id] {
            existing.sealed = sealed
            voiceFiles[id] = existing
        }
    }

    /// The summaries of every chat, read from the files once. A chat whose
    /// file cannot be read is left out of the list, and logged. A write
    /// that filled the cache while the files were read is the newer one,
    /// and wins.
    private func loadSummaries() async throws -> [String: ThreadSummary] {
        if let summaries { return summaries }
        var listed: [String: ThreadSummary] = [:]
        if let directory {
            for url in try Self.files(in: directory) where url.pathExtension == Self.threadExtension {
                let id = url.deletingPathExtension().lastPathComponent
                do {
                    if let thread = try await entry(id).flatMap({ StoredThread(data: $0.thread) }) { listed[thread.id] = thread.summary }
                } catch {
                    Self.logger.error("Failed to read a chat kept on this device: \(error, privacy: .private)")
                }
            }
        } else {
            for (id, entry) in memory {
                if let thread = StoredThread(data: entry.thread) { listed[id] = thread.summary }
            }
        }
        if let summaries { return summaries }
        summaries = listed
        return listed
    }
}
