import Foundation
import Testing
@testable import TinfoilChat

/// The pages a test's chat service lists, by the cursor that asks for each,
/// and the cursors it was asked for. The first page's cursor is empty.
@MainActor
private final class ScriptedArtifactPages {
    var pages: [String: Result<ArtifactPage, HarnessError>]
    private(set) var asked: [String?] = []

    init(_ pages: [String: Result<ArtifactPage, HarnessError>]) {
        self.pages = pages
    }

    func load(_ cursor: String?) throws -> ArtifactPage {
        asked.append(cursor)
        guard let page = pages[cursor ?? ""] else {
            Issue.record("unscripted page \(cursor ?? "")")
            throw HarnessError(code: HarnessErrorCode.connection, message: "unscripted", action: .stop)
        }
        return try page.get()
    }
}

@Suite("Artifact list")
@MainActor
struct ArtifactListControllerTests {
    private static func artifact(_ id: String, thread: String = "thread-1", message: String = "msg-1", call: String = "call-1") -> ListedArtifact {
        ListedArtifact(
            artifactId: id,
            threadId: thread,
            threadTitle: "Chat \(thread)",
            messageId: message,
            toolCallId: call,
            title: "",
            sourceType: .named(.html),
            createdAt: "2026-01-01T00:00:00Z"
        )
    }

    private static func page(_ artifacts: [ListedArtifact], next: String = "", indexing: Bool = false) -> Result<ArtifactPage, HarnessError> {
        .success(ArtifactPage(artifacts: artifacts, nextCursor: next, indexing: indexing))
    }

    private static let refusal = HarnessError(code: "UPSTREAM_UNAVAILABLE", message: "The chats could not be read.", action: .retry)

    @Test func aFileIsSavedAsTheAttachmentItIsAndADrawnArtifactAsItsCall() {
        var file = Self.artifact("art-2")
        file.sourceType = .named(.file)
        file.attachmentId = "att-1"
        #expect(file.kind == nil)
        #expect(file.fileAttachmentId == "att-1")
        #expect(file.drawing == ProjectDocumentPromoteSource(threadId: "thread-1", attachmentId: "att-1"))

        var drawn = Self.artifact("art-1")
        drawn.attachmentId = "att-1"
        #expect(drawn.fileAttachmentId == nil)
        #expect(drawn.drawing == ProjectDocumentPromoteSource(threadId: "thread-1", messageId: "msg-1", toolCallId: "call-1"))
    }

    @Test func previewKeepsTheDrawingItLoadedAndRejectsUnreadableArguments() throws {
        let listed = Self.artifact("art-1")
        let latest = Self.artifact("art-1", thread: "other", message: "msg-2")
        let opened = OpenedArtifact(artifact: latest, arguments: #"{"source":{"type":"html","html":"<p>Latest</p>"}}"#)
        let loaded = try ArtifactPreviewWidget.Loaded(opened)
        #expect(loaded.id != listed.drawing)
        #expect(loaded.id == latest.drawing)
        #expect(loaded.args.source.html == "<p>Latest</p>")
        #expect(throws: DecodingError.self) {
            try ArtifactPreviewWidget.Loaded(OpenedArtifact(artifact: latest, arguments: "{}"))
        }
    }

    @Test func anArtifactListedAgainOnALaterPageShowsOnce() async throws {
        let first = Self.artifact("art-1")
        // A model may name calls in different replies alike, and each call
        // that revises nothing draws an artifact of its own.
        let sameCall = Self.artifact("art-2", message: "msg-2")
        let third = Self.artifact("art-3", thread: "thread-2")
        // The first artifact, listed again by a version another chat drew.
        let revised = Self.artifact("art-1", thread: "thread-3", message: "msg-9", call: "call-9")
        let pages = ScriptedArtifactPages([
            "": Self.page([first, sameCall], next: "c1"),
            "c1": Self.page([sameCall, revised, third]),
        ])
        let list = ArtifactListController()

        await list.load { try pages.load($0) }.value

        #expect(list.artifacts == [first, sameCall])
        #expect(list.hasMore)
        #expect(!list.isLoading)

        await list.loadMore()?.value

        #expect(list.artifacts == [first, sameCall, third])
        #expect(!list.hasMore)
        #expect(!list.isLoadingMore)
        #expect(list.loadMore() == nil)
        #expect(pages.asked == [nil, "c1"])
    }

    @Test func pagesAreReadUntilOneAddsAnArtifact() async throws {
        let first = Self.artifact("art-1")
        let second = Self.artifact("art-2")
        let pages = ScriptedArtifactPages([
            "": Self.page([], next: "c1"),
            "c1": Self.page([first], next: "c2"),
            "c2": Self.page([first], next: "c3"),
            "c3": Self.page([], next: "c4"),
            "c4": Self.page([second]),
        ])
        let list = ArtifactListController()

        await list.load { try pages.load($0) }.value

        #expect(list.artifacts == [first])
        #expect(list.hasMore)
        #expect(pages.asked == [nil, "c1"])

        await list.loadMore()?.value

        #expect(list.artifacts == [first, second])
        #expect(!list.hasMore)
        #expect(pages.asked == [nil, "c1", "c2", "c3", "c4"])
    }

    @Test func aPageThatFailsKeepsWhatIsListedAndIsReadAgain() async throws {
        let first = Self.artifact("art-1")
        let second = Self.artifact("art-2")
        let pages = ScriptedArtifactPages([
            "": Self.page([first], next: "c1"),
            "c1": .failure(Self.refusal),
        ])
        let list = ArtifactListController()
        await list.load { try pages.load($0) }.value

        await list.loadMore()?.value

        #expect(list.artifacts == [first])
        #expect(list.error == Self.refusal.localizedDescription)
        #expect(list.hasMore)
        #expect(!list.isLoadingMore)

        pages.pages["c1"] = Self.page([second])
        await list.retry()?.value

        #expect(list.artifacts == [first, second])
        #expect(list.error == nil)
        #expect(!list.hasMore)
        #expect(pages.asked == [nil, "c1", "c1"])
    }

    @Test func aFirstPageThatFailsIsReadAgainFromTheStart() async throws {
        let first = Self.artifact("art-1")
        let pages = ScriptedArtifactPages(["": .failure(Self.refusal)])
        let list = ArtifactListController()

        await list.load { try pages.load($0) }.value

        #expect(list.artifacts.isEmpty)
        #expect(list.error == Self.refusal.localizedDescription)
        #expect(!list.isLoading)
        #expect(!list.hasMore)

        pages.pages[""] = Self.page([first])
        await list.retry()?.value

        #expect(list.artifacts == [first])
        #expect(list.error == nil)
        #expect(pages.asked == [nil, nil])
    }

    @Test func aCursorThatDoesNotAdvanceEndsTheList() async throws {
        let pages = ScriptedArtifactPages([
            "": Self.page([], next: "c1"),
            "c1": Self.page([], next: "c1"),
        ])
        let list = ArtifactListController()

        await list.load { try pages.load($0) }.value

        #expect(list.artifacts.isEmpty)
        #expect(!list.hasMore)
        #expect(!list.isLoading)
        #expect(pages.asked == [nil, "c1"])
    }

    @Test func aFirstPageListedWhileOlderChatsAreIndexedIsReadAgainInItsPlace() async throws {
        let older = Self.artifact("art-1")
        let newer = Self.artifact("art-2")
        let oldest = Self.artifact("art-3")
        let pages = ScriptedArtifactPages(["": Self.page([older], next: "c1", indexing: true)])
        let list = ArtifactListController()

        await list.load { cursor in
            if pages.asked.count == 1 {
                // The first page shows while it is read again, and no page
                // after it is offered.
                #expect(list.artifacts == [older])
                #expect(list.isIndexing)
                #expect(!list.isLoading)
                #expect(!list.hasMore)
                #expect(list.loadMore() == nil)
                pages.pages[""] = Self.page([newer, older, oldest])
            }
            return try pages.load(cursor)
        }.value

        #expect(list.artifacts == [newer, older, oldest])
        #expect(!list.isIndexing)
        #expect(!list.hasMore)
        #expect(pages.asked == [nil, nil])
    }

    @Test func aFirstPageThatFailsWhileOlderChatsAreIndexedKeepsWhatIsListed() async throws {
        let older = Self.artifact("art-1")
        let pages = ScriptedArtifactPages(["": Self.page([older], indexing: true)])
        let list = ArtifactListController()

        await list.load { cursor in
            if pages.asked.count == 1 { pages.pages[""] = .failure(Self.refusal) }
            return try pages.load(cursor)
        }.value

        #expect(list.artifacts == [older])
        #expect(list.error == Self.refusal.localizedDescription)
        #expect(!list.isIndexing)
        #expect(pages.asked == [nil, nil])
    }

    @Test func listingAgainReplacesWhatWasListed() async throws {
        let first = Self.artifact("art-1")
        let second = Self.artifact("art-2")
        let list = ArtifactListController()
        await list.load { _ in ArtifactPage(artifacts: [first], nextCursor: "c1", indexing: false) }.value

        await list.load { _ in ArtifactPage(artifacts: [second], nextCursor: "", indexing: false) }.value

        #expect(list.artifacts == [second])
        #expect(!list.hasMore)
    }

    @Test func leavingTheAccountDropsItsListAndAReplyAlreadyInFlight() async {
        let previous = Self.artifact("prior-account")
        let list = ArtifactListController()
        let (pages, sender) = AsyncStream.makeStream(of: ArtifactPage.self)
        let (requests, started) = AsyncStream.makeStream(of: Bool.self)
        let request = list.load { cursor in
            if cursor == nil { return ArtifactPage(artifacts: [previous], nextCursor: "more", indexing: false) }
            started.yield(true)
            var iterator = pages.makeAsyncIterator()
            guard let page = await iterator.next() else { throw CancellationError() }
            return page
        }
        await request.value
        let continuation = list.loadMore()
        var iterator = requests.makeAsyncIterator()
        _ = await iterator.next()
        list.reset()
        sender.yield(ArtifactPage(artifacts: [previous], nextCursor: "more", indexing: false))
        sender.finish()
        started.finish()
        await continuation?.value
        #expect(list.artifacts.isEmpty)
        #expect(!list.hasMore)
        #expect(list.retry() == nil)
    }
}
