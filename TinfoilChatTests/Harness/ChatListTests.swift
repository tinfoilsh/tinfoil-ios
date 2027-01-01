import Foundation
import Testing
@testable import TinfoilChat

private func summary(_ id: String, title: String = "Chat", pinned: Bool = false, projectId: String? = nil, at: String = "2026-01-01T00:00:00Z", created: String? = nil) -> ThreadSummary {
    ThreadSummary(
        id: id, title: title, titleState: .named(.generated), createdAt: created ?? at, updatedAt: at, activityAt: at, projectId: projectId,
        model: "auto", webSearchEnabled: true, pinned: pinned, contextUsage: nil, activeRun: nil, messageCount: 1, flagged: nil
    )
}

/// The session a harness opens, offering the features named.
private func sessionAnswer(features: [String: Bool]) -> ScriptedTransport.Answer {
    Answers.json([
        "protocol": ["version": 1, "minimum": 1], "user": ["id": "u", "anonymous": false], "rateLimit": ["kind": NSNull()],
        "models": [], "auto": ["default": "", "levels": []], "defaultModel": "gpt-oss-120b", "widgets": [], "profileDefaults": [:],
        "composer": ["attachments": [], "projectDocuments": [], "pasteAsFileChars": 1000, "dictationMaxSeconds": 60, "dictationSegmentSeconds": 30],
        "presets": [], "features": features,
    ])
}

/// A harness that lists stored chats in the order a list asks for.
private let sortingFeatures = ["threadSort": true]

private struct ListPage {
    static func json(_ threads: [ThreadSummary], pinned: [ThreadSummary]? = nil, next: String? = nil) -> ScriptedTransport.Answer {
        let encoder = JSONEncoder()
        var object: [String: Any] = [
            "threads": try! JSONSerialization.jsonObject(with: encoder.encode(threads)),
            "nextCursor": next.map { $0 as Any } ?? NSNull(),
        ]
        if let pinned { object["pinned"] = try! JSONSerialization.jsonObject(with: encoder.encode(pinned)) }
        return Answers.json(object)
    }
}

@Suite("Chat list")
@MainActor
struct ChatListTests {
    /// A list of an account with cloud sync, whose profile has loaded so its
    /// key is ready.
    private func makeList() async -> (ChatList, ScriptedTransport) {
        let (list, transport, _) = await makeListAndAccount()
        return (list, transport)
    }

    private func makeListAndAccount(order: ChatListOrder = .activity, cache: ChatListCache = ChatListCache(directory: nil)) async -> (ChatList, ScriptedTransport, HarnessAccount) {
        let transport = ScriptedTransport([Answers.json([:])])
        let credentials = ScriptedCredentials(identities: Array(repeating: "jwt", count: 10), access: Array(repeating: .success("k"), count: 10))
        let client = HarnessClient(credentials: credentials, transport: transport, languages: { [] })
        let account = HarnessAccount(
            userId: "u", client: client, credentials: HarnessCredentialProvider(
                identity: { _ in "jwt" },
                chatAccess: ChatAccessCache(controlPlane: NoControlPlane()) { _ in },
                anonymousAccess: AnonymousAccessCache(controlPlane: NoControlPlane())
            ),
            keyBytes: { Data(repeating: 1, count: 32) }, settings: MemoryProfileStorage(), cloudSync: true
        )
        let list = ChatList(account: account, device: DeviceThreadStore(directory: nil), cache: cache, order: order)
        await account.refreshProfile()
        #expect(account.keyReady)
        return (list, transport, account)
    }

    /// Opens the account's session on a harness offering `features`.
    private func open(_ account: HarnessAccount, _ transport: ScriptedTransport, features: [String: Bool]) async throws {
        await transport.push(sessionAnswer(features: features))
        _ = try await account.loadedSession()
    }

    /// Waits for what a listing started in the background shows.
    private func until(_ shown: () -> Bool) async throws {
        var waited = 0
        while !shown(), waited < 500 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
    }

    private func listRequests(_ transport: ScriptedTransport) async -> [HarnessRequest] {
        await transport.requests.filter { $0.route == .list }
    }

    /// Chats as the harness lists them by creation, which their latest
    /// activity would order the other way round.
    private let byCreation = [
        summary("c", at: "2026-01-03T00:00:00Z", created: "2026-01-03T00:00:00Z"),
        summary("b", at: "2026-01-09T00:00:00Z", created: "2026-01-02T00:00:00Z"),
        summary("a", at: "2026-01-10T00:00:00Z", created: "2026-01-01T00:00:00Z"),
    ]

    private func shown(_ list: ChatList) -> [String] {
        list.order.newestFirst(list.cloudListed.map { ChatViewMapping.chat($0, local: false) }).map(\.id)
    }

    @Test func readsThePagesOfStoredChatsAndTheirFavorites() async throws {
        let (list, transport) = await makeList()
        await transport.push(ListPage.json([summary("a"), summary("b")], pinned: [summary("b", pinned: true)], next: "c2"))
        await transport.push(ListPage.json([summary("c")], next: nil))
        try await list.refresh()
        #expect(list.cloudListed.map(\.id) == ["a", "b", "c"])
        #expect(list.pinnedListed.map(\.id) == ["b"])
        #expect(list.nextCursor == nil)
        #expect(!list.loading)
        let requests = await transport.requests.filter { $0.route == .list }
        #expect(requests.map { $0.json["cursor"] as? String } == [nil, "c2"])
        #expect(requests.first?.json["key"] as? String == Data(repeating: 1, count: 32).base64EncodedString())
    }

    @Test func aChangeTheHarnessReportsListsTheStoredChatsAgain() async throws {
        let (list, transport, account) = await makeListAndAccount()
        await transport.push(ListPage.json([summary("a")], pinned: []))
        try await list.refresh()
        await transport.push(Answers.json(["chats": "c2", "profile": "p2", "projects": "j2"]))
        await transport.push(Answers.json([:]))
        await transport.push(ListPage.json([summary("b"), summary("a")], pinned: []))
        await account.checkChanges()
        var waited = 0
        while list.cloudListed.count < 2, waited < 100 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(list.cloudListed.map(\.id) == ["b", "a"])
        let routes = await transport.requests.map(\.route)
        #expect(Array(routes.suffix(3)) == [.changes, .profileGet, .list])
    }

    @Test func aPreviewShowsAChangeUntilItsStoreRefuses() async throws {
        let (list, transport) = await makeList()
        await transport.push(ListPage.json([summary("a", title: "Old")], pinned: []))
        try await list.refresh()
        let undo = list.preview("a", ThreadPatch(title: "New", pinned: true))
        #expect(list.cloudListed.first?.title == "New")
        #expect(list.cloudListed.first?.titleState.value1 == .manual)
        #expect(list.pinnedListed.map(\.id) == ["a"])
        undo()
        #expect(list.cloudListed.first?.title == "Old")
        #expect(list.pinnedListed.isEmpty)
    }

    @Test func aRemovalPreviewPutsTheChatBackWhereItWas() async throws {
        let (list, transport) = await makeList()
        await transport.push(ListPage.json([summary("a"), summary("b"), summary("c")], pinned: [summary("b", pinned: true)]))
        try await list.refresh()
        let undo = list.previewRemoval("b")
        #expect(list.cloudListed.map(\.id) == ["a", "c"])
        #expect(list.pinnedListed.isEmpty)
        undo()
        #expect(list.cloudListed.map(\.id) == ["a", "b", "c"])
        #expect(list.pinnedListed.map(\.id) == ["b"])
    }

    @Test func aRunsReportJoinsTheListAndKeepsTheListedFavorite() async throws {
        let (list, transport) = await makeList()
        await transport.push(ListPage.json([summary("a")], pinned: [summary("a", pinned: true)]))
        try await list.refresh()
        // The report comes without the pinned state the list holds.
        list.cloud.reported(summary("a", title: "Titled", pinned: false))
        #expect(list.cloudListed.first?.title == "Titled")
        #expect(list.cloudListed.first?.pinned == true)
        #expect(list.pinnedListed.first?.title == "Titled")
        list.cloud.reported(summary("new", title: "Fresh"))
        #expect(list.cloudListed.map(\.id) == ["new", "a"])
        list.cloud.remove("a")
        #expect(list.cloudListed.map(\.id) == ["new"])
        #expect(list.pinnedListed.isEmpty)
    }

    @Test func aRunsReportKeepsTheTitleTheUserSet() async throws {
        let (list, transport) = await makeList()
        var renamed = summary("a", title: "Mine", pinned: true)
        renamed.titleState = .named(.manual)
        await transport.push(ListPage.json([renamed], pinned: [renamed]))
        try await list.refresh()
        // A run followed from its start reports the title the chat had then.
        list.cloud.reported(summary("a", title: "Old", at: "2026-01-02T00:00:00Z"))
        #expect(list.cloudListed.first?.title == "Mine")
        #expect(list.cloudListed.first?.titleState.value1 == .manual)
        #expect(list.cloudListed.first?.activityAt == "2026-01-02T00:00:00Z")
        #expect(list.pinnedListed.first?.title == "Mine")
    }

    /// A first page as full as the list reads ahead, so the next waits for
    /// Load More.
    private var fullPage: [ThreadSummary] {
        (0..<ChatList.pageSize).map { summary("p\($0)") }
    }

    @Test func aFailedPageIsReadAgainFromItsCursor() async throws {
        let (list, transport) = await makeList()
        await transport.push(ListPage.json(fullPage, pinned: [], next: "c2"))
        try await list.refresh()
        #expect(list.nextCursor == "c2")
        await transport.push(Answers.refusal(503, code: "UPSTREAM_REFUSED", action: "retry"))
        await list.loadMore()?.value
        #expect(list.error != nil)
        #expect(!list.loading)
        #expect(list.cloudListed.count == ChatList.pageSize)
        // The last page's cursor is empty.
        await transport.push(ListPage.json([summary("b")], next: ""))
        await list.retry().value
        #expect(list.error == nil)
        #expect(list.cloudListed.last?.id == "b")
        #expect(list.cloudListed.count == ChatList.pageSize + 1)
        #expect(list.nextCursor == nil)
        let cursors = await transport.requests.filter { $0.route == .list }.map { $0.json["cursor"] as? String }
        #expect(cursors == [nil, "c2", "c2"])
    }

    @Test func listingTheStoredChatsReportsWhetherTheCloudWasReached() async throws {
        let (list, transport, account) = await makeListAndAccount()
        await transport.push(Answers.refusal(503, code: "UPSTREAM_REFUSED", action: "retry"))
        await #expect(throws: HarnessError.self) { try await list.refresh() }
        #expect(account.syncStatus.failing)
        #expect(account.syncStatus.lastSyncedAt == nil)
        await transport.push(ListPage.json([summary("a")], pinned: []))
        try await list.refresh()
        #expect(!account.syncStatus.failing)
        #expect(account.syncStatus.lastSyncedAt != nil)
    }

    @Test func onlyAPageAfterThoseListedShowsAsLoadingMore() async throws {
        let (list, transport) = await makeList()
        await transport.push(ListPage.json(fullPage, pinned: [], next: "c2"))
        await transport.hold()
        let reload = list.reload()
        await transport.arrived()
        #expect(list.loading)
        #expect(!list.loadingMore)
        await transport.release()
        await reload.value
        #expect(!list.loading)
        await transport.push(ListPage.json([summary("b")], next: ""))
        await transport.hold()
        let load = list.loadMore()
        await transport.arrived()
        #expect(list.loading)
        #expect(list.loadingMore)
        await transport.release()
        await load?.value
        #expect(!list.loading)
        #expect(!list.loadingMore)
        #expect(list.cloudListed.last?.id == "b")
    }

    @Test func aProjectsChatsAreListedApartPageByPage() async throws {
        let (list, transport) = await makeList()
        let firstPage = (0..<ChatList.pageSize).map { summary("p\($0)", projectId: "p") }
        await transport.push(ListPage.json(firstPage, pinned: [], next: "c2"))
        list.listProject("p")
        let project = try #require(list.project)
        var waited = 0
        while project.cloudListed.isEmpty, waited < 100 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(project.cloudListed == firstPage)
        await transport.push(ListPage.json([summary("b", projectId: "p")], next: ""))
        await project.loadMore()?.value
        #expect(project.cloudListed == firstPage + [summary("b", projectId: "p")])
        let requests = await transport.requests.filter { $0.route == .list }
        #expect(requests.map { $0.json["projectId"] as? String } == ["p", "p"])
        #expect(requests.map { $0.json["cursor"] as? String } == [nil, "c2"])
        list.listProject(nil)
        #expect(list.project == nil)
    }

    @Test func aProjectsListShowsTheChangesMadeThroughTheList() async throws {
        let (list, transport) = await makeList()
        await transport.push(ListPage.json([summary("a", projectId: "p"), summary("b", projectId: "p"), summary("r")], pinned: []))
        try await list.refresh()
        await transport.push(ListPage.json([summary("a", projectId: "p"), summary("b", projectId: "p")], pinned: []))
        list.listProject("p")
        let project = try #require(list.project)
        var waited = 0
        while project.cloudListed.isEmpty, waited < 100 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        let undoTitle = list.preview("a", ThreadPatch(title: "Renamed"))
        #expect(project.cloudListed.first { $0.id == "a" }?.title == "Renamed")
        undoTitle()
        #expect(project.cloudListed.first { $0.id == "a" }?.title == "Chat")
        let undoRemoval = list.previewRemoval("b")
        #expect(project.cloudListed.map(\.id) == ["a"])
        undoRemoval()
        #expect(project.cloudListed.map(\.id) == ["a", "b"])
        // A chat moved into the project joins its list, and one moved out
        // leaves it.
        list.cloud.replace(summary("r", projectId: "p"))
        list.cloud.replace(summary("a"))
        #expect(project.cloudListed.map(\.id) == ["r", "b"])
        list.cloud.remove("b")
        #expect(project.cloudListed.map(\.id) == ["r"])
    }

    @Test func theProjectsListedLastAreKeptSealedUntilTheListIsCleared() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChatListCache(directory: directory)
        #expect(await cache.readProjects() == nil)
        var project = Project(Components.Schemas.Project(id: "p1", name: "Taxes", description: "Receipts", systemInstructions: "Be brief", color: "blue"))
        project.activityAt = "2026-01-09T00:00:00Z"
        let projects = [project]
        await cache.writeProjects(projects)
        #expect(await cache.readProjects() == projects)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        #expect(!String(decoding: try Data(contentsOf: try #require(files.first)), as: UTF8.self).contains("Taxes"))
        cache.clear()
        #expect(await cache.readProjects() == nil)
    }

    @Test func anEditDuringAReloadKeepsTheEditAndEndsTheLoad() async throws {
        let (list, transport) = await makeList()
        await transport.push(ListPage.json([summary("a")], pinned: []))
        try await list.refresh()
        await transport.push(ListPage.json([summary("a")], pinned: []))
        await transport.hold()
        let load = list.reload()
        await transport.arrived()
        #expect(list.loading)
        // The run reports a chat while the page is in flight: the page is
        // older than the report, and does not replace it.
        list.cloud.reported(summary("fresh", title: "Fresh"))
        await transport.release()
        await load.value
        #expect(!list.loading)
        #expect(list.cloudListed.map(\.id) == ["fresh", "a"])
    }

    // MARK: - Order

    @Test func choosingTheCreatedOrderListsItFromTheFirstPageAsTheHarnessOrdersIt() async throws {
        let (list, transport, account) = await makeListAndAccount()
        try await open(account, transport, features: sortingFeatures)
        await transport.push(ListPage.json(fullPage, pinned: [], next: "c2"))
        try await list.refresh()
        #expect(list.nextCursor == "c2")

        await transport.push(ListPage.json(byCreation, pinned: []))
        list.setOrder(.created)
        // Until the order's first page arrives, Load More has no cursor of
        // that order to continue.
        #expect(list.nextCursor == nil)
        #expect(list.loadMore() == nil)
        try await until { list.cloudListed == byCreation && !list.loading }

        let requests = await listRequests(transport)
        #expect(requests.map { $0.json["sort"] as? String } == [nil, "created"])
        // The cursor the other order ended at is not sent.
        #expect(requests.map { $0.json["cursor"] as? String } == [nil, nil])
        #expect(list.order == .created)
        #expect(list.nextCursor == nil)
        #expect(shown(list) == ["c", "b", "a"])
    }

    @Test func recentShortcutsReadActivityWithoutChangingTheCreatedOrderOrCursor() async throws {
        let (list, transport, account) = await makeListAndAccount(order: .created)
        try await open(account, transport, features: sortingFeatures)
        await transport.push(ListPage.json(fullPage, next: "created-page-two"))
        try await list.refresh()
        let request = try #require(list.activityPageRequest(wanted: Constants.ChatNavigationBar.shortcutLimit))
        let active = summary("older-active")
        await transport.push(ListPage.json([active]))
        let activity = try await list.activityPage(for: request)
        #expect(activity == [active])
        #expect(list.cloudListed == fullPage)
        #expect(list.order == .created)
        #expect(list.nextCursor == "created-page-two")
        await transport.push(ListPage.json([active]))
        await list.loadMore()?.value
        let requests = await listRequests(transport)
        #expect(requests.map { $0.json["sort"] as? String } == ["created", nil, "created"])
        #expect(requests.map { $0.json["cursor"] as? String } == [nil, nil, "created-page-two"])
        #expect(list.activityPageRequest(wanted: Constants.ChatNavigationBar.shortcutLimit) == nil)
    }

    @Test func recentShortcutsReadPastProjectChatsAndStopAfterEnoughDistinctRootChats() async throws {
        let (list, transport) = await makeList()
        var first = fullPage.map { summary($0.id, projectId: "project") }
        first[0] = summary("first")
        await transport.push(ListPage.json(first, next: "more-projects"))
        try await list.refresh()
        let request = try #require(list.activityPageRequest(wanted: Constants.ChatNavigationBar.shortcutLimit))
        await transport.push(ListPage.json([summary("first"), summary("p", projectId: "project")], next: "older"))
        let rest = ["second", "third", "fourth", "fifth"].map { summary($0) }
        await transport.push(ListPage.json(rest, next: "unused"))
        let activity = try await list.activityPage(for: request)
        #expect(activity.map(\.id) == ["first", "second", "third", "fourth", "fifth"])
        #expect(list.cloudListed == first)
        #expect(list.nextCursor == "more-projects")
        let requests = await listRequests(transport)
        #expect(requests.map { $0.json["cursor"] as? String } == [nil, "more-projects", "older"])
    }

    @Test func loadMoreContinuesTheCreatedOrderFromItsCursor() async throws {
        let (list, transport, account) = await makeListAndAccount(order: .created)
        try await open(account, transport, features: sortingFeatures)
        await transport.push(ListPage.json(fullPage, pinned: [summary("p0", pinned: true)], next: "c2"))
        try await list.refresh()
        // Only the first page carries the favorites.
        let threads = try JSONSerialization.jsonObject(with: JSONEncoder().encode([summary("b")]))
        await transport.push(Answers.json(["threads": threads, "nextCursor": "", "pinned": NSNull()]))
        await list.loadMore()?.value

        let requests = await listRequests(transport)
        #expect(requests.map { $0.json["sort"] as? String } == ["created", "created"])
        #expect(requests.map { $0.json["cursor"] as? String } == [nil, "c2"])
        #expect(list.error == nil)
        #expect(list.cloudListed.last?.id == "b")
        #expect(list.pinnedListed.map(\.id) == ["p0"])
    }

    @Test func switchingBackDropsTheListingInFlightAndAsksForNoOrder() async throws {
        let (list, transport, account) = await makeListAndAccount()
        try await open(account, transport, features: sortingFeatures)
        await transport.push(ListPage.json(fullPage, pinned: [], next: "c2"))
        try await list.refresh()
        let byActivity = [summary("b"), summary("a")]
        let byCreation = self.byCreation
        let answer: ScriptedTransport.Answer = { request in
            try (request.json["sort"] == nil ? ListPage.json(byActivity, pinned: []) : ListPage.json(byCreation, pinned: []))(request)
        }
        await transport.push(answer)
        await transport.push(answer)
        await transport.hold()
        list.setOrder(.created)
        await transport.arrived()
        list.setOrder(.activity)
        await transport.release()
        try await until { list.cloudListed == byActivity && !list.loading }

        let requests = await listRequests(transport)
        #expect(requests.map { $0.json["sort"] as? String } == [nil, "created", nil])
        #expect(requests.map { $0.json["cursor"] as? String } == [nil, nil, nil])
        #expect(list.cloudListed == byActivity)
        #expect(list.order == .activity)
    }

    @Test func inTheCreatedOrderANewChatComesFirstAndActivityMovesNone() async throws {
        let (list, transport, account) = await makeListAndAccount(order: .created)
        try await open(account, transport, features: sortingFeatures)
        await transport.push(ListPage.json(byCreation, pinned: []))
        try await list.refresh()
        #expect(shown(list) == ["c", "b", "a"])
        // A reply in the oldest chat, then a chat started after them all.
        list.cloud.reported(summary("a", at: "2026-01-11T00:00:00Z", created: "2026-01-01T00:00:00Z"))
        list.cloud.add(summary("new", at: "2026-01-04T00:00:00Z"))
        #expect(shown(list) == ["new", "c", "b", "a"])
    }

    @Test func chatsAsNewListByIdTheLaterFirstAsTheHarnessListsThem() {
        // Listed the other way round, as when a run's report moves a chat to
        // the top of the list.
        let chats = [summary("a"), summary("b")].map { ChatViewMapping.chat($0, local: false) }
        for order in ChatListOrder.allCases {
            #expect(order.newestFirst(chats).map(\.id) == ["b", "a"])
        }
    }

    @Test func aHarnessThatListsInNoOtherOrderIsNeverAskedForOne() async throws {
        let (list, transport, _) = await makeListAndAccount(order: .created)
        await transport.push(sessionAnswer(features: [:]))
        await transport.push(ListPage.json(fullPage, pinned: [], next: "c2"))
        try await list.refresh()
        await transport.push(ListPage.json([summary("b")], next: ""))
        await list.loadMore()?.value

        // The session is read first, to learn what the harness offers.
        #expect(Array(await transport.requests.map(\.route).suffix(3)) == [.session, .list, .list])
        let requests = await listRequests(transport)
        #expect(requests.allSatisfy { $0.json["sort"] == nil })
        #expect(!list.sortsStoredChats)
        #expect(list.order == .activity)
    }

    @Test func eachOrderRestoresItsOwnCachedListing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChatListCache(directory: directory)
        let (list, transport, account) = await makeListAndAccount(cache: cache)
        try await open(account, transport, features: sortingFeatures)
        await transport.push(ListPage.json([summary("recent")], pinned: []))
        try await list.refresh()
        await transport.push(ListPage.json(byCreation, pinned: []))
        list.setOrder(.created)
        try await until { list.cloudListed == byCreation && !list.loading }

        for (order, listed) in [(ChatListOrder.activity, ["recent"]), (.created, ["c", "b", "a"])] {
            let reopened = ChatList(account: account, device: DeviceThreadStore(directory: nil), cache: cache, order: order)
            await reopened.restore(projectId: nil)
            #expect(reopened.cloudListed.map(\.id) == listed)
        }
    }

    @Test func aSignedOutListShowsTheChatsOfThisDeviceInTheOrderChosen() async throws {
        let device = DeviceThreadStore(directory: nil)
        // The older chat has the latest message.
        for (id, created, active) in [("older", "2026-01-01T00:00:00Z", "2026-01-05T00:00:00Z"), ("newer", "2026-01-02T00:00:00Z", "2026-01-02T00:00:00Z")] {
            _ = try await device.add(try #require(StoredThread(json: [
                "id": id, "title": id, "titleState": "generated", "createdAt": created, "model": "auto",
                "messages": [["id": "\(id)-m", "role": "user", "createdAt": active, "content": "hi"]],
            ])), originals: [:])
        }
        let transport = ScriptedTransport([])
        let credentials = HarnessCredentialProvider(
            identity: { _ in nil },
            chatAccess: ChatAccessCache(controlPlane: NoControlPlane()) { _ in },
            anonymousAccess: AnonymousAccessCache(controlPlane: NoControlPlane())
        )
        let account = HarnessAccount(
            userId: nil, client: HarnessClient(credentials: credentials, transport: transport, languages: { [] }), credentials: credentials,
            keyBytes: { nil }, settings: MemoryProfileStorage(), cloudSync: false
        )
        let list = ChatList(account: account, device: device, cache: ChatListCache(directory: nil))
        list.reloadDevice()
        try await until { list.deviceListed.count == 2 }
        #expect(list.deviceListed.map(\.id) == ["older", "newer"])

        list.setOrder(.created)
        #expect(list.order == .created)
        try await until { list.deviceListed.first?.id == "newer" }
        #expect(list.deviceListed.map(\.id) == ["newer", "older"])
        #expect(await transport.requests.isEmpty)
    }
}

private struct NoControlPlane: ControlPlaneTransport {
    func get(_ path: String, query: [URLQueryItem], identity: String?) async throws -> ControlPlaneAnswer {
        Issue.record("the control plane was asked for \(path)")
        throw HarnessError(code: HarnessErrorCode.connection, message: "unexpected", action: .stop)
    }
}
