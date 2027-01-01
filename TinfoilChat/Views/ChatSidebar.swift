//
//  ChatSidebar.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.

import SwiftUI
import ClerkKit
import SafariServices
import TinfoilIcons

/// Search results, unlike the root list, surface project chats for Premium
/// users; temporary chats are always excluded.
func isSearchResultSidebarChat(_ chat: ChatListSummary, hasPremiumAccess: Bool) -> Bool {
    !chat.isTemporary
        && PremiumProjectPolicy.includesChat(
            projectId: chat.projectId,
            hasPremiumAccess: hasPremiumAccess
        )
}

func isRootSidebarChat(_ chat: ChatListSummary) -> Bool {
    !chat.isTemporary && chat.projectId == nil
}

func resolveSidebarSearchChat(
    id: String,
    remoteResults: [Chat],
    loadedChats: [Chat]
) -> Chat? {
    remoteResults.first(where: { $0.id == id })
        ?? loadedChats.first(where: { $0.id == id })
}

func isSidebarChatSearchEnabled(
    isAuthenticated: Bool,
    isCloudSyncEnabled: Bool,
    activeTab: ChatStorageTab
) -> Bool {
    isAuthenticated && isCloudSyncEnabled && activeTab == .cloud
}

struct ChatSidebar: View, Equatable {
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accent) private var accent
    @Environment(Clerk.self) private var clerk
    /// A vertical bar beside the sidebar holds its settings and search
    /// buttons, which the sidebar then leaves out.
    @Environment(\.verticalBarEdge) private var verticalBarEdge
    let onClose: () -> Void
    @Binding var navigationRequest: ChatNavigationRequest?
    /// Whether the vertical bar's search button shows the search field,
    /// which a sidebar without the bar always shows.
    @Binding var isSearchShown: Bool
    /// Whether the sidebar slides over the chat rather than sitting beside it.
    let overlaysChat: Bool
    /// Read as the sidebar draws, which it does as the chat changes while
    /// the sidebar is open.
    let viewModel: TinfoilChat.ChatViewModel
    @ObservedObject var changes: ChangesWhileShown
    @ObservedObject var authManager: AuthManager
    @ObservedObject private var safeguards: SafeguardsStore
    let onSubscribe: () -> Void
    let onRequestSignIn: () -> Void
    let onSectionSelected: (ChatNavigationDestination) -> Void

    init(
        onClose: @escaping () -> Void,
        onSectionSelected: @escaping (ChatNavigationDestination) -> Void,
        navigationRequest: Binding<ChatNavigationRequest?>,
        isSearchShown: Binding<Bool>,
        overlaysChat: Bool,
        viewModel: TinfoilChat.ChatViewModel,
        changes: ChangesWhileShown,
        authManager: AuthManager,
        onSubscribe: @escaping () -> Void,
        onRequestSignIn: @escaping () -> Void
    ) {
        self.onClose = onClose
        self.onSectionSelected = onSectionSelected
        self._navigationRequest = navigationRequest
        self._isSearchShown = isSearchShown
        self.overlaysChat = overlaysChat
        self.viewModel = viewModel
        self.changes = changes
        self.authManager = authManager
        self._safeguards = ObservedObject(wrappedValue: authManager.safeguards)
        self.onSubscribe = onSubscribe
        self.onRequestSignIn = onRequestSignIn
    }
    @State private var editingChatId: String? = nil
    @State private var editingTitle: String = ""
    @State private var editingSessionId = UUID()
    @State private var deletingChatId: String? = nil
    @State private var showDeleteAlert: Bool = false

    @State private var isTabSwitching: Bool = false
    @State private var isFavoritesExpanded: Bool = false
    @State private var isProjectsExpanded: Bool = false
    @State private var isChatsExpanded: Bool = true
    @State private var showArtifacts: Bool = false
    @State private var showWorkspaceSwitcher: Bool = false
    @State private var chatSearchTerm: String = ""
    @FocusState private var isSearchFieldFocused: Bool
    /// The search field the vertical bar's search button shows takes focus
    /// once it is on screen.
    @State private var focusesSearchFieldOnAppear = false
    @StateObject private var chatSearch = ChatSearchController()
    @ObservedObject private var settings = SettingsManager.shared

    /// The sidebar draws as what it observes changes, or as it is asked to
    /// show a section, not each time the view around it draws.
    static func == (lhs: ChatSidebar, rhs: ChatSidebar) -> Bool {
        lhs.viewModel === rhs.viewModel && lhs.changes === rhs.changes && lhs.authManager === rhs.authManager
            && lhs.navigationRequest == rhs.navigationRequest
            && lhs.isSearchShown == rhs.isSearchShown
            && lhs.overlaysChat == rhs.overlaysChat
    }

    /// Where the list scrolls to show the search field, which sits under
    /// the chats' header.
    private static let chatsSectionId = "chats"

    private var activeTab: ChatStorageTab {
        viewModel.activeStorageTab
    }

    private var filteredChats: [ChatListSummary] {
        let source: [ChatListSummary]
        if authManager.isAuthenticated && settings.isCloudSyncEnabled {
            switch activeTab {
            case .cloud:
                source = viewModel.cloudSidebarSummaries
            case .local:
                source = viewModel.localSidebarSummaries
            }
        } else {
            // When cloud sync is off, all chats are local
            source = viewModel.localSidebarSummaries
        }
        // Temporary and project chats are never listed in the root chat
        // sidebar.
        return source.filter(isRootSidebarChat)
    }

    // Encrypted server-side search over synced chats. Only offered on
    // the cloud tab: local-only chats never reach the enclave, so the
    // index cannot know about them.
    private var isChatSearchEnabled: Bool {
        isSidebarChatSearchEnabled(
            isAuthenticated: authManager.isAuthenticated,
            isCloudSyncEnabled: settings.isCloudSyncEnabled,
            activeTab: activeTab
        )
    }

    private var isChatSearchActive: Bool {
        isChatSearchEnabled
            && !chatSearchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Beside a vertical bar, the search field shows once the bar's search
    /// button shows it, and while it holds a search.
    private var showsChatSearchField: Bool {
        isChatSearchEnabled && (!usesVerticalBar || isSearchShown || !chatSearchTerm.isEmpty)
    }

    private var usesVerticalBar: Bool {
        verticalBarEdge != nil
    }

    private var searchResultChats: [ChatListSummary] {
        guard isChatSearchActive else { return [] }
        // Enclave unavailable (older deploy, no eligible key): degrade
        // to filtering the locally loaded titles so the box still does
        // something useful. Draw from the loaded cloud chats with the
        // search-result predicate so project chats stay findable here
        // too, matching the server-backed results.
        guard chatSearch.available else {
            let needle = chatSearchTerm
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return viewModel.cloudSidebarSummaries.filter {
                isSearchResultSidebarChat($0, hasPremiumAccess: viewModel.hasPremiumAccess)
                    && !$0.isBlankChat
                    && $0.title.lowercased().contains(needle)
            }
        }
        return chatSearch.results
            .map { ChatListSummary(from: $0) }
            .filter { isSearchResultSidebarChat($0, hasPremiumAccess: viewModel.hasPremiumAccess) }
    }

    private var displayedChats: [ChatListSummary] {
        isChatSearchActive ? searchResultChats : filteredChats
    }

    private var searchUserId: String? {
        viewModel.workspaceOwnerId
    }

    // Timer to update relative time strings
    @State private var timeUpdateTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
    @State private var currentTime = Date()
    
    // Helper function to format relative time
    private func relativeTimeString(from date: Date) -> String {
        let now = currentTime  // Use currentTime instead of Date() to trigger updates
        let difference = now.timeIntervalSince(date)
        
        if difference < 60 { // Less than 1 minute
            return "Just now"
        } else if difference < 3600 { // Less than 1 hour
            let minutes = Int(difference / 60)
            return "\(minutes)m ago"
        } else if difference < 86400 { // Less than 1 day
            let hours = Int(difference / 3600)
            return "\(hours)h ago"
        } else if difference < 604800 { // Less than 1 week
            let days = Int(difference / 86400)
            return "\(days)d ago"
        } else if difference < 2592000 { // Less than 30 days
            let weeks = Int(difference / 604800)
            return "\(weeks)w ago"
        } else {
            let months = Int(difference / 2592000)
            return "\(months)mo ago"
        }
    }

    /// The last activity time, which the list is ordered by. Empty when it
    /// would read the same as the created time, so rows don't repeat
    /// "14m ago · Updated 14m ago".
    private func updatedTimeString(for chat: ChatListSummary) -> String {
        let created = relativeTimeString(from: chat.createdAt)
        let updated = relativeTimeString(from: chat.activityAt)
        guard updated != created else { return "" }
        return "Updated \(updated.lowercased())"
    }
    
    var body: some View {
        sidebarContent
            .background(colorScheme == .dark ? Color.sidebarBackground(for: colorScheme) : Color.white)
            .ignoresSafeArea(edges: .bottom)
            .onReceive(timeUpdateTimer) { _ in
                currentTime = Date()
            }
            .alert("Delete Chat", isPresented: $showDeleteAlert) {
            Button("Cancel", role: .cancel) {
                deletingChatId = nil
            }
            Button("Delete", role: .destructive) {
                if let id = deletingChatId {
                    viewModel.deleteChat(id)
                    if filteredChats.isEmpty {
                        viewModel.createNewChat(isLocalOnly: activeTab == .local || !settings.isCloudSyncEnabled)
                    }
                }
                deletingChatId = nil
            }
        }
        .onChange(of: authManager.isAuthenticated) { _, isAuthenticated in
        }
        // Kept off the search field, which leaves as the bar's search
        // button clears the term.
        .onChange(of: chatSearchTerm) { _, term in
            chatSearch.updateTerm(term, account: viewModel.account)
        }
        // Covers sign-out (id -> nil) and account switches: search
        // results hold decrypted titles, so they must never survive
        // into another account's session.
        .onChange(of: searchUserId) { _, _ in
            chatSearchTerm = ""
            isSearchShown = false
            chatSearch.reset()
            showArtifacts = false
        }
        .onChange(of: viewModel.clearedCloudDataCount) { _, _ in
            chatSearchTerm = ""
            chatSearch.reset()
            showArtifacts = false
        }
        .onChange(of: viewModel.listsArtifacts) { _, available in
            if !available { showArtifacts = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("CheckAuthState"))) { _ in
            Task {
                if clerk.user != nil && !authManager.isAuthenticated {
                    await authManager.initializeAuthState()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AuthenticationCompleted"))) { _ in
            // Close sidebar to take user to main chat view after successful authentication
            onClose()
        }
        .task {
            await viewModel.loadProjects()
        }
        .onChange(of: viewModel.shouldExpandProjectsInSidebar) { _, shouldExpand in
            if shouldExpand {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isProjectsExpanded = true
                }
                viewModel.shouldExpandProjectsInSidebar = false
            }
        }
        .onChange(of: viewModel.hasPremiumAccess) { _, hasPremiumAccess in
            if !hasPremiumAccess {
                isProjectsExpanded = false
            }
        }
        .sheet(isPresented: $showArtifacts) {
            NavigationStack {
                ArtifactsListView(viewModel: viewModel, projectId: nil)
                    .id(viewModel.account.map(ObjectIdentifier.init))
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { showArtifacts = false } label: {
                                Label("Close", tinfoil: .xmark)
                            }
                        }
                    }
            }
            .environmentObject(viewModel)
        }
    }

    private func applyNavigationRequest(
        _ request: ChatNavigationRequest?,
        scrollProxy: ScrollViewProxy
    ) {
        guard let request else { return }
        guard request.destination != .chat else {
            withAnimation(.easeInOut(duration: 0.2)) {
                isChatsExpanded = true
                isFavoritesExpanded = false
                isProjectsExpanded = false
                scrollProxy.scrollTo(Self.chatsSectionId, anchor: .top)
            }
            navigationRequest = nil
            return
        }

        withAnimation(.easeInOut(duration: 0.2)) {
            if request.destination == .projects {
                isFavoritesExpanded = false
                isProjectsExpanded = true
            } else {
                isFavoritesExpanded = true
                isProjectsExpanded = false
            }
            scrollProxy.scrollTo(request.destination, anchor: .top)
        }

        navigationRequest = nil
    }
    
    @ViewBuilder
    private var recoveryBanner: some View {
        if authManager.isAuthenticated && settings.isCloudSyncEnabled && viewModel.isPasskeyRecoverySkipped {
            Button {
                onClose()
                Task { await viewModel.reattemptPasskeyRecovery() }
            } label: {
                HStack(spacing: 10) {
                    Image(tinfoil: .keySlash)
                        .font(.subheadline)
                        .foregroundColor(accent.highlight)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cloud sync is paused")
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                        Text("Tap to unlock with your passkey")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Image(tinfoil: .chevronRight)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.highlight.opacity(0.12))
            }
            .buttonStyle(.plain)
        }
    }

    private var sidebarContent: some View {
        let projectColors = viewModel.projects.reduce(into: [String: String]()) {
            $0[$1.id] = $1.color
        }
        return VStack(spacing: 0) {
            recoveryBanner
            ScrollViewReader { scrollProxy in
                // A List rather than a ScrollView so chat rows get the system
                // swipe actions; the row chrome is stripped so the sidebar
                // keeps its own look.
                List {
                    if let upsellVariant {
                        upsellCard(upsellVariant)
                            .sidebarRow(top: 8)
                    }

                    if authManager.isAuthenticated && settings.isCloudSyncEnabled {
                        if viewModel.listsArtifacts {
                            artifactsRow
                            Rectangle()
                                .fill(Color.gray.opacity(0.25))
                                .frame(maxWidth: .infinity)
                                .frame(height: 1)
                                .sidebarRow(top: 4, bottom: 4)
                                .accessibilityHidden(true)
                        }

                        favoritesSection(projectColors: projectColors)

                        if viewModel.hasPremiumAccess {
                            projectsSection
                        }
                    }

                    chatsSectionHeader
                        .sidebarRow(top: 8)
                        .id(Self.chatsSectionId)

                    if isTabSwitching {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                            .sidebarRow()
                    } else if isChatsExpanded {
                        if authManager.isAuthenticated && settings.isCloudSyncEnabled && settings.isLocalOnlyModeEnabled {
                            cloudLocalTabSwitcher
                                .sidebarRow(top: 8)
                        }

                        chatsDescription
                            .sidebarRow(top: 8)

                        if showsChatSearchField {
                            chatSearchField
                                .sidebarRow(top: 8)
                        }

                        if let shownChatListError {
                            chatListErrorRow(shownChatListError)
                                .sidebarRow(top: 8)
                        }

                        chatList(projectColors: projectColors)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
                .applyAlwaysBounceIfAvailable()
                .refreshable {
                    await authManager.initializeAuthState()
                    // The premium entitlement comes from the Tinfoil API, not
                    // from the auth session, and it gates the project list. A
                    // refresh must re-fetch it or a subscription started on
                    // another device never shows up here.
                    await authManager.fetchSubscriptionStatus()
                    await authManager.safeguards.refresh()
                    // The lists are read again even when nothing changed, as
                    // after a read that failed.
                    viewModel.session?.list.reloadDevice()
                    let listed = viewModel.session?.list.reload()
                    await viewModel.account?.checkChanges()
                    await listed?.value
                }
                .frame(maxHeight: .infinity)
                .onAppear {
                    applyNavigationRequest(navigationRequest, scrollProxy: scrollProxy)
                }
                .onChange(of: navigationRequest) { _, request in
                    applyNavigationRequest(request, scrollProxy: scrollProxy)
                }
                .onChange(of: isSearchShown) { _, shown in
                    applySearchShown(shown, scrollProxy: scrollProxy)
                }
            }

            if viewModel.showsWorkspaceSwitcher || !usesVerticalBar {
                Divider()
                    .background(Color.gray.opacity(0.3))

                VStack(spacing: 8) {
                    if viewModel.showsWorkspaceSwitcher {
                        workspaceButton
                    }

                    if !usesVerticalBar {
                        settingsButton
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .safeAreaPadding(.bottom)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Shows the search field under the chats' header, where it takes
    /// focus as it appears, or hides it and ends the search.
    private func applySearchShown(_ shown: Bool, scrollProxy: ScrollViewProxy) {
        guard shown else {
            focusesSearchFieldOnAppear = false
            isSearchFieldFocused = false
            chatSearchTerm = ""
            return
        }
        focusesSearchFieldOnAppear = true
        withAnimation(.easeInOut(duration: 0.2)) {
            isChatsExpanded = true
            scrollProxy.scrollTo(Self.chatsSectionId, anchor: .top)
        }
    }

    /// The workspace open, which opens the list of the user's workspaces.
    private var workspaceButton: some View {
        let name = viewModel.workspace?.name ?? Constants.Workspaces.personalName
        return Button {
            showWorkspaceSwitcher = true
        } label: {
            HStack(spacing: Constants.Workspaces.switcherSpacing) {
                Image(tinfoil: viewModel.workspace == nil ? .person : .building)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text(name)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer()
                Image(tinfoil: .chevronUpDown)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Workspace: \(name)")
        .accessibilityHint("Opens your workspaces")
        .accessibilityAddTraits(.isButton)
        .sheet(isPresented: $showWorkspaceSwitcher) {
            NavigationStack {
                WorkspaceSwitcherView(viewModel: viewModel) {
                    showWorkspaceSwitcher = false
                    onClose()
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            showWorkspaceSwitcher = false
                        } label: {
                            Image(tinfoil: .xmark)
                        }
                        .accessibilityLabel("Close")
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var chatSearchField: some View {
        HStack(spacing: 8) {
            Image(tinfoil: .magnifyingGlass)
                .font(.caption)
                .foregroundColor(.secondary)
            TextField("Search chats...", text: $chatSearchTerm)
                .font(.subheadline)
                .textFieldStyle(PlainTextFieldStyle())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel("Search chats")
                .focused($isSearchFieldFocused)
                .onAppear {
                    guard focusesSearchFieldOnAppear else { return }
                    focusesSearchFieldOnAppear = false
                    isSearchFieldFocused = true
                }
            if !chatSearchTerm.isEmpty {
                Button {
                    chatSearchTerm = ""
                } label: {
                    Image(tinfoil: .xmarkCircle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(UIColor.secondarySystemBackground).opacity(0.3))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.gray.opacity(0.1), lineWidth: 1)
        )
    }

    /// Why the stored chats could not be listed, shown above the cloud
    /// list with a retry.
    private var shownChatListError: String? {
        guard authManager.isAuthenticated,
              settings.isCloudSyncEnabled,
              activeTab == .cloud,
              !isChatSearchActive else { return nil }
        return viewModel.chatListError
    }

    private func chatListErrorRow(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Could not load chats.")
                .font(.caption)
                .fontWeight(.medium)
            Text(error)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again") {
                viewModel.retryChatList()
            }
            .buttonStyle(StatusActionButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var chatSearchStatusRow: some View {
        if let failure = chatSearch.failure {
            VStack(spacing: 8) {
                Text(failure.message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                if failure.canRetry {
                    Button("Try again") { chatSearch.retry(account: viewModel.account) }
                        .font(.caption.weight(.medium))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .padding(.horizontal, 16)
        } else if chatSearch.unreadable > 0 && !chatSearch.isSearching && !chatSearch.isIndexing {
            Text(chatSearch.unreadable == 1 ? "1 matching chat couldn't be opened." : "\(chatSearch.unreadable) matching chats couldn't be opened.")
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else if chatSearch.isIndexing {
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                    .scaleEffect(0.8)
                Text("Building search index...")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else if chatSearch.isSearching && searchResultChats.isEmpty {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else if searchResultChats.isEmpty {
            Text("No matching chats")
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }

    /// Whether a row may be renamed or deleted, matching the inline
    /// edit/trash controls and the accessibility actions on the row.
    private func canManageChat(_ chat: ChatListSummary) -> Bool {
        ChatManagementPolicy.canManage(isAuthenticated: authManager.isAuthenticated, isBlankChat: chat.isBlankChat)
    }

    /// Swipe right to pin, swipe left to delete or rename, mirroring the
    /// project page's chat rows.
    private func chatRowSwipeActions<Content: View>(
        _ chat: ChatListSummary,
        content: Content
    ) -> some View {
        let pinned = viewModel.isChatPinned(chat.id)
        let pinnable = pinned || viewModel.canPinChat(chat)
        let manageable = canManageChat(chat)
        return content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if pinnable {
                    Button {
                        viewModel.toggleChatPin(chat)
                    } label: {
                        Label(
                            pinned ? "Unpin" : "Pin",
                            tinfoil: pinned ? .thumbtackSlash : .thumbtack
                        )
                    }
                    .tint(.blue)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if manageable {
                    Button(role: .destructive) {
                        confirmDelete(chat)
                    } label: {
                        Label("Delete", tinfoil: .trash)
                    }
                    .tint(.red)
                    Button {
                        startEditing(chat)
                    } label: {
                        Label("Rename", tinfoil: .writing)
                    }
                    .tint(.gray)
                }
            }
    }

    @ViewBuilder
    private func chatList(projectColors: [String: String]) -> some View {
        let canMoveToProjects = viewModel.hasPremiumAccess && settings.isCloudSyncEnabled
        let allProjects = canMoveToProjects ? viewModel.projects : []
        ForEach(displayedChats) { chat in
            let pinned = viewModel.isChatPinned(chat.id)
            chatRowSwipeActions(chat, content: ChatListItem(
                chat: chat,
                isFlagged: safeguards.isFlagged(chat.id),
                isSelected: viewModel.selectedChatId == chat.id,
                isEditing: editingChatId == chat.id,
                editingTitle: $editingTitle,
                createdTimeString: chat.isBlankChat ? "" : relativeTimeString(from: chat.createdAt),
                updatedTimeString: chat.isBlankChat ? "" : updatedTimeString(for: chat),
                isGenerating: viewModel.isChatStreaming(chat.id),
                isPinned: pinned,
                projectColor: chat.projectId.flatMap { projectColors[$0] },
                onSelect: {
                    if isChatSearchActive {
                        if !chatSearch.available {
                            viewModel.openSummaryChat(
                                id: chat.id,
                                projectId: chat.projectId,
                                isLocalOnly: chat.isLocalOnly
                            )
                            closeAfterOpeningChat()
                            return
                        }
                        guard let fullChat = resolveSidebarSearchChat(
                            id: chat.id,
                            remoteResults: chatSearch.results,
                            loadedChats: viewModel.chats
                        ) else { return }
                        viewModel.openSearchResult(fullChat)
                    } else {
                        guard viewModel.selectChat(id: chat.id, isLocalOnly: chat.isLocalOnly) else { return }
                    }
                    closeAfterOpeningChat()
                },
                onEdit: {
                    if editingChatId == chat.id {
                        let editedChatId = chat.id
                        let editedTitle = editingTitle
                        let editedSessionId = editingSessionId
                        Task {
                            await viewModel.updateChatTitle(editedChatId, newTitle: editedTitle)
                            if editingChatId == editedChatId && editingSessionId == editedSessionId {
                                editingChatId = nil
                            }
                        }
                    } else {
                        startEditing(chat)
                    }
                },
                onDelete: { confirmDelete(chat) },
                onCancel: cancelEditing,
                showEditDelete: authManager.isAuthenticated
            ).equatable())
            .contextMenu {
                if pinned || viewModel.canPinChat(chat) {
                    Button {
                        viewModel.toggleChatPin(chat)
                    } label: {
                        Label(
                            pinned ? "Unpin" : "Pin",
                            tinfoil: pinned ? .thumbtackSlash : .thumbtack
                        )
                    }
                }
                if canMoveToProjects && !chat.isBlankChat {
                    MoveToProjectMenu(
                        title: chat.projectId == nil ? "Add to Project" : "Move to Project",
                        projects: allProjects.filter {
                            $0.id != chat.projectId
                        }
                    ) { project in
                        Task {
                            await viewModel.moveChatToProject(chatId: chat.id, projectId: project.id)
                        }
                    }
                }
                if canManageChat(chat) {
                    Divider()
                    Button {
                        startEditing(chat)
                    } label: {
                        Label("Rename", tinfoil: .writing)
                    }
                    Button(role: .destructive) {
                        confirmDelete(chat)
                    } label: {
                        Label("Delete", tinfoil: .trash)
                    }
                }
            }
            .sidebarRow(top: 6, bottom: 6)
        }

        if isChatSearchActive {
            chatSearchStatusRow
                .sidebarRow(top: 6, bottom: 8)
        } else if viewModel.hasMoreChats && activeTab != .local {
            if viewModel.isLoadingMore {
                HStack {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .scaleEffect(0.8)
                    Text("Loading...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .sidebarRow(top: 6, bottom: 8)
            } else {
                loadMoreButton
                    .sidebarRow(top: 6, bottom: 8)
            }
        }
    }

    /// Emits the header and each favorite as separate list rows so the
    /// rows pick up swipe actions.
    @ViewBuilder
    private func favoritesSection(projectColors: [String: String]) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isFavoritesExpanded.toggle()
                onSectionSelected(.favorites)
            }
        } label: {
            HStack {
                Label("Favorites", tinfoil: .thumbtack)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                Image(tinfoil: .chevronDown)
                    .font(.caption)
                    .rotationEffect(.degrees(isFavoritesExpanded ? 0 : -90))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Favorites")
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isFavoritesExpanded ? "Expanded" : "Collapsed")
        .sidebarRow(top: 16)
        .id(ChatNavigationDestination.favorites)

        if isFavoritesExpanded {
            if visibleFavoriteChats.isEmpty {
                Text("Pin cloud chats for quick access.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 14)
                    .sidebarRow(top: 10)
            } else {
                ForEach(visibleFavoriteChats) { chat in
                    favoriteChatRow(chat, projectColors: projectColors)
                        .sidebarRow(top: 10)
                }
            }
        }
    }

    private var visibleFavoriteChats: [Chat] {
        viewModel.favoriteChats.filter {
            PremiumProjectPolicy.includesChat(
                projectId: $0.projectId,
                hasPremiumAccess: viewModel.hasPremiumAccess
            )
        }
    }

    private func favoriteChatRow(_ chat: Chat, projectColors: [String: String]) -> some View {
        let summary = ChatListSummary(from: chat)
        return chatRowSwipeActions(summary, content: ChatListItem(
            chat: summary,
            isFlagged: safeguards.isFlagged(chat.id),
            isSelected: viewModel.currentChat?.id == chat.id,
            isEditing: editingChatId == chat.id,
            editingTitle: $editingTitle,
            createdTimeString: relativeTimeString(from: chat.createdAt),
            updatedTimeString: updatedTimeString(for: summary),
            isGenerating: viewModel.isChatStreaming(chat.id),
            isPinned: true,
            showPinnedIndicator: false,
            projectColor: chat.projectId.flatMap { projectColors[$0] },
            onSelect: {
                viewModel.openSearchResult(chat)
                closeAfterOpeningChat()
            },
            onEdit: {
                if editingChatId == chat.id {
                    let editedChatId = chat.id
                    let editedTitle = editingTitle
                    let editedSessionId = editingSessionId
                    Task {
                        await viewModel.updateChatTitle(editedChatId, newTitle: editedTitle)
                        if editingChatId == editedChatId && editingSessionId == editedSessionId {
                            editingChatId = nil
                        }
                    }
                } else {
                    startEditing(summary)
                }
            },
            onDelete: { confirmDelete(summary) },
            onCancel: cancelEditing,
            showEditDelete: true
        ).equatable())
        .contextMenu {
            Button {
                viewModel.toggleChatPin(chat)
            } label: {
                Label("Unpin", tinfoil: .thumbtackSlash)
            }

            if viewModel.hasPremiumAccess && chat.projectId != nil {
                Button {
                    Task {
                        await viewModel.removeChatFromProject(chatId: chat.id)
                    }
                } label: {
                    Label("Remove from Project", tinfoil: .detach)
                }
            }

            if viewModel.hasPremiumAccess {
                MoveToProjectMenu(
                    title: chat.projectId == nil ? "Add to Project" : "Move to Project",
                    projects: viewModel.projects.filter {
                        $0.id != chat.projectId
                    }
                ) { project in
                    Task {
                        await viewModel.moveChatToProject(chatId: chat.id, projectId: project.id)
                    }
                }
            }

            Divider()
            Button {
                startEditing(summary)
            } label: {
                Label("Rename", tinfoil: .writing)
            }
            Button(role: .destructive) {
                confirmDelete(summary)
            } label: {
                Label("Delete", tinfoil: .trash)
            }
        }
    }

    @ViewBuilder
    private var loadMoreButton: some View {
        if #available(iOS 26, *) {
            Button {
                Task { await viewModel.loadMoreChats() }
            } label: {
                Text("Load More")
                    .font(.system(.callout, weight: .regular))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.glass)
            .clipShape(RoundedRectangle(cornerRadius: 20))
        } else {
            Button {
                Task { await viewModel.loadMoreChats() }
            } label: {
                Text("Load More")
                    .foregroundColor(.primary)
                    .font(.system(.callout, weight: .regular))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 20)
                            .fill(Color(UIColor.secondarySystemBackground).opacity(0.3))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20)
                            .strokeBorder(Color.gray.opacity(0.1), lineWidth: 1)
                    )
            }
            .buttonStyle(PlainButtonStyle())
        }
    }

    private var settingsGearIcon: some View {
        Image(tinfoil: .setting)
            .overlay(alignment: .topTrailing) {
                if authManager.isAuthenticated && settings.isCloudSyncEnabled && viewModel.account?.keyLocked == true {
                    Circle()
                        .fill(accent.highlight)
                        .frame(
                            width: Constants.CloudSync.attentionBadgeSize,
                            height: Constants.CloudSync.attentionBadgeSize
                        )
                        .offset(x: 4, y: -4)
                        .accessibilityLabel(Constants.CloudSync.attentionAccessibilityLabel)
                }
            }
    }

    private enum UpsellVariant {
        case account
        case premium
    }

    /// Mirrors the webapp's sidebar upsell: hidden while auth is still
    /// resolving, once the user has Premium, or in an organization's
    /// workspace; signed-out users are asked
    /// to create an account, signed-in free users to subscribe.
    private var upsellVariant: UpsellVariant? {
        if authManager.isLoading || authManager.hasActiveSubscription || !viewModel.offersUpgrade { return nil }
        return authManager.isAuthenticated ? .premium : .account
    }

    private struct UpsellFeature: Identifiable {
        let icon: TinfoilIcon
        let text: String
        var id: String { text }
    }

    private func upsellFeatures(for variant: UpsellVariant) -> [UpsellFeature] {
        switch variant {
        case .premium:
            return [
                UpsellFeature(icon: .microphone, text: "Speech-to-text voice input"),
                UpsellFeature(icon: .sparkle, text: "No daily request limits"),
                UpsellFeature(icon: .folder, text: "Create projects to chat with files"),
            ]
        case .account:
            return [
                UpsellFeature(icon: .chat2, text: "Keep your chat history"),
                UpsellFeature(icon: .cloudPlain, text: "Encrypted sync across devices"),
                UpsellFeature(icon: .thumbtack, text: "Save your favorite chats"),
            ]
        }
    }

    private func upsellCard(_ variant: UpsellVariant) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Get more out of Tinfoil Chat")
                .font(.subheadline)
                .fontWeight(.semibold)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(upsellFeatures(for: variant)) { feature in
                    HStack(spacing: 12) {
                        Image(tinfoil: feature.icon)
                            .font(.caption)
                            .foregroundColor(Color(UIColor.tertiaryLabel))
                            .frame(width: 16)
                        Text(feature.text)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            switch variant {
            case .premium:
                upsellCTAButton("Subscribe to Premium", action: onSubscribe)
                    .accessibilityHint("Opens subscription options")
            case .account:
                upsellCTAButton("Create account", action: onRequestSignIn)
                    .accessibilityHint("Opens sign in")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(UIColor.secondarySystemBackground).opacity(0.3))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.gray.opacity(0.1), lineWidth: 1)
        )
    }

    private func upsellCTAButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundColor(accent.primaryForeground)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(accent.primary)
                .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var settingsButton: some View {
        if #available(iOS 26, *) {
            Button {
                viewModel.showSidebarSettings = true
            } label: {
                HStack {
                    settingsGearIcon
                    Text("Settings")
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .buttonStyle(.glass)
        } else {
            Button {
                viewModel.showSidebarSettings = true
            } label: {
                HStack {
                    settingsGearIcon
                    Text("Settings")
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(Color.sidebarButtonBackground(for: colorScheme))
                .foregroundColor(colorScheme == .dark ? .white : .black)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(colorScheme == .dark ? Color.clear : Color.gray.opacity(0.2), lineWidth: 1)
                )
                .cornerRadius(8)
            }
        }
    }

    /// Emits the header and each project as separate list rows, like the
    /// Favorites section. Wrapping them in one VStack row would make the
    /// List animate the whole row's height change, which drags the header
    /// off screen while the list expands or collapses.
    @ViewBuilder
    private var projectsSection: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isProjectsExpanded.toggle()
                onSectionSelected(.projects)
            }
        } label: {
            HStack {
                Label("Projects", tinfoil: .folder)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                if viewModel.isLoadingProjects {
                    ProgressView()
                        .scaleEffect(0.7)
                }
                Image(tinfoil: .chevronDown)
                    .font(.caption)
                    .rotationEffect(.degrees(isProjectsExpanded ? 0 : -90))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Projects")
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isProjectsExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint(isProjectsExpanded ? "Collapses the projects list" : "Expands the projects list")
        .sidebarRow(top: 8)
        .id(ChatNavigationDestination.projects)

        if isProjectsExpanded {
            Button {
                Task {
                    // A project created but not opened stays listed here.
                    guard let created = await viewModel.createProject(),
                          viewModel.activeProject?.id == created.id else { return }
                    onClose()
                }
            } label: {
                Label("New project", tinfoil: .folderPlus)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .background(Color(UIColor.secondarySystemBackground).opacity(0.3))
                    .cornerRadius(10)
            }
            .buttonStyle(.plain)
            .sidebarRow(top: 10)

            ForEach(viewModel.projectsByActivity) { project in
                Button {
                    Task {
                        await viewModel.enterProject(projectId: project.id)
                        onClose()
                    }
                } label: {
                    HStack(spacing: 12) {
                        ProjectFolderIcon(color: project.color)
                        Text(project.name)
                            .lineLimit(1)
                        Spacer()
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .background(Color(UIColor.secondarySystemBackground).opacity(0.3))
                    .cornerRadius(10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(project.name)
                .accessibilityHint("Opens the project")
                .sidebarRow(top: 10)
            }
        }
    }

    /// Opens the artifacts of every stored chat. A row like the section
    /// headers around it, which opens a list instead of expanding one.
    private var artifactsRow: some View {
        Button {
            showArtifacts = true
        } label: {
            HStack {
                Label("Artifacts", tinfoil: .documentWithCode)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                Image(tinfoil: .chevronRight)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Artifacts")
        .accessibilityHint("Opens the artifacts of your chats")
        .sidebarRow(top: 8)
    }

    @ViewBuilder
    private var chatsDescription: some View {
        if authManager.isAuthenticated && settings.isCloudSyncEnabled && settings.isLocalOnlyModeEnabled {
            Group {
                if activeTab == .local {
                    Text("Local chats are stored only on this device and won't sync across devices.")
                } else {
                    Text("Your chats are synced to the cloud, encrypted with a key stored only on this device. Tinfoil cannot decrypt them.")
                }
            }
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var chatsSectionHeader: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isChatsExpanded.toggle()
                onSectionSelected(.chat)
            }
        } label: {
            HStack {
                Label("Chats", tinfoil: .chat2)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                Image(tinfoil: .chevronDown)
                    .font(.caption)
                    .rotationEffect(.degrees(isChatsExpanded ? 0 : -90))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Chats")
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isChatsExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint(isChatsExpanded ? "Collapses the chat list" : "Expands the chat list")
        // The sort button sits before the header's chevron, whose hidden
        // copy keeps its place.
        .overlay(alignment: .trailing) {
            if viewModel.canChooseChatListOrder {
                HStack {
                    ChatListOrderMenu(order: Binding(get: { viewModel.chatListOrder }, set: viewModel.setChatListOrder))
                    Image(tinfoil: .chevronDown)
                        .font(.caption)
                        .hidden()
                }
            }
        }
    }
    
    private var cloudLocalTabSwitcher: some View {
        HStack(spacing: 0) {
            Button(action: { switchTab(to: .cloud) }) {
                HStack(spacing: 4) {
                    Image(tinfoil: .cloudPlain)
                        .font(.caption)
                    Text("Cloud")
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(activeTab == .cloud
                              ? (colorScheme == .dark ? Color(UIColor.systemBackground) : Color.white)
                              : Color.clear)
                        .shadow(color: activeTab == .cloud ? Color.black.opacity(0.08) : .clear, radius: 1, y: 1)
                )
                .foregroundColor(activeTab == .cloud ? .primary : .secondary)
            }
            .buttonStyle(PlainButtonStyle())
            .accessibilityLabel("Cloud chats")
            .accessibilityAddTraits(activeTab == .cloud ? .isSelected : [])

            Button(action: { switchTab(to: .local) }) {
                HStack(spacing: 4) {
                    Image(tinfoil: .hardDrive)
                        .font(.caption)
                    Text("Local")
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(activeTab == .local
                              ? (colorScheme == .dark ? Color(UIColor.systemBackground) : Color.white)
                              : Color.clear)
                        .shadow(color: activeTab == .local ? Color.black.opacity(0.08) : .clear, radius: 1, y: 1)
                )
                .foregroundColor(activeTab == .local ? .primary : .secondary)
            }
            .buttonStyle(PlainButtonStyle())
            .accessibilityLabel("Local chats")
            .accessibilityAddTraits(activeTab == .local ? .isSelected : [])
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    private func switchTab(to tab: ChatStorageTab) {
        guard activeTab != tab else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        isTabSwitching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            viewModel.switchStorageTab(to: tab)
            withAnimation(.easeInOut(duration: 0.2)) {
                isTabSwitching = false
            }
        }
    }

    /// A sidebar that slides over the conversation covers it, so opening a
    /// chat closes it, as opening a project already does. One that sits
    /// beside the conversation stays open.
    private func closeAfterOpeningChat() {
        guard overlaysChat else { return }
        onClose()
    }

    private func startEditing(_ chat: ChatListSummary) {
        editingSessionId = UUID()
        editingChatId = chat.id
        editingTitle = chat.title
    }

    private func cancelEditing() {
        editingChatId = nil
        editingTitle = ""
    }
    
    private func confirmDelete(_ chat: ChatListSummary) {
        deletingChatId = chat.id
        showDeleteAlert = true
    }
}

// MARK: - Helpers

private extension View {
    @ViewBuilder
    func applyAlwaysBounceIfAvailable() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollBounceBehavior(.always)
        } else {
            self
        }
    }

    /// Strips the system list row chrome so sidebar content lays out as it
    /// would in a plain stack, with the sidebar's own horizontal margin.
    func sidebarRow(top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        self
            .listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

struct ChatListItem: View, Equatable {
    let chat: ChatListSummary
    @Environment(\.accent) private var accent
    let isFlagged: Bool
    let isSelected: Bool
    let isEditing: Bool
    @Binding var editingTitle: String
    let createdTimeString: String
    let updatedTimeString: String
    var isGenerating: Bool = false
    var isPinned: Bool = false
    var showPinnedIndicator: Bool = true
    var projectColor: String? = nil
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void
    let showEditDelete: Bool

    static func == (lhs: ChatListItem, rhs: ChatListItem) -> Bool {
        lhs.chat == rhs.chat
            && lhs.isFlagged == rhs.isFlagged
            && lhs.isSelected == rhs.isSelected
            && lhs.isEditing == rhs.isEditing
            && (!lhs.isEditing || lhs.editingTitle == rhs.editingTitle)
            && lhs.createdTimeString == rhs.createdTimeString
            && lhs.updatedTimeString == rhs.updatedTimeString
            && lhs.isGenerating == rhs.isGenerating
            && lhs.isPinned == rhs.isPinned
            && lhs.showPinnedIndicator == rhs.showPinnedIndicator
            && lhs.projectColor == rhs.projectColor
            && lhs.showEditDelete == rhs.showEditDelete
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if isEditing {
                    TextField("Chat Title", text: $editingTitle)
                        .textFieldStyle(PlainTextFieldStyle())
                        .foregroundColor(.primary)
                        .onSubmit {
                            onEdit()
                        }
                        .accessibilityLabel("Chat title")
                    
                    // Save and Cancel buttons for editing mode
                    HStack(spacing: 12) {
                        Button(action: onEdit) {
                            Image(tinfoil: .checkmark)
                                .foregroundColor(.primary)
                                .frame(
                                    width: Constants.UI.chatTitleActionHitTargetSize,
                                    height: Constants.UI.chatTitleActionHitTargetSize
                                )
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Save title")
                        Button(action: onCancel) {
                            Image(tinfoil: .xmark)
                                .foregroundColor(.primary)
                                .frame(
                                    width: Constants.UI.chatTitleActionHitTargetSize,
                                    height: Constants.UI.chatTitleActionHitTargetSize
                                )
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Cancel editing")
                    }
                } else {
                    HStack(spacing: 4) {
                        if chat.projectId != nil {
                            ProjectFolderIcon(color: projectColor, size: 18)
                                .accessibilityHidden(true)
                        }
                        if isPinned && showPinnedIndicator {
                            Image(tinfoil: .thumbtack)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(chat.title)
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        if isFlagged {
                            Image(tinfoil: .flagFilled)
                                .font(.caption)
                                .foregroundColor(.red)
                                .accessibilityHidden(true)
                        }

                        if chat.pendingSave {
                            ProgressView()
                                .controlSize(.mini)
                                .accessibilityLabel(Constants.ChatFork.sidebarSpinnerLabel)
                        }
                        
                        if chat.isBlankChat {
                            // Accent dot indicator for new chats
                            Circle()
                                .fill(accent.highlight)
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                        }
                        
                        Spacer()
                    }
                }
            }
            
            // Timestamp inside the cell
            if !isEditing {
                if !createdTimeString.isEmpty {
                    HStack(spacing: 4) {
                        (Text(createdTimeString)
                            .foregroundColor(Color(UIColor.secondaryLabel))
                            + Text(updatedTimeString.isEmpty ? "" : " · \(updatedTimeString)")
                            .foregroundColor(Color(UIColor.tertiaryLabel)))
                            .font(.caption)
                        if isGenerating {
                            ProgressView()
                                .scaleEffect(0.6)
                                .frame(width: 12, height: 12)
                        }
                    }
                } else {
                    // Placeholder for new chats to maintain consistent height
                    Text(" ")
                        .font(.caption)
                        .frame(height: 14) // Same height as timestamp text
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color(UIColor.secondarySystemBackground) : Color(UIColor.secondarySystemBackground).opacity(0.3))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.gray.opacity(0.1), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if !isEditing {
                onSelect()
            }
        }
        // Collapse the row into a single VoiceOver element when not editing so
        // the title, timestamp and state read as one item. Rename and Delete
        // remain available through the custom accessibility actions below.
        .accessibilityElement(children: isEditing ? .contain : .ignore)
        .accessibilityLabel(rowAccessibilityLabel)
        .accessibilityAddTraits(rowAccessibilityTraits)
        .accessibilityHint(rowAccessibilityHint)
        .accessibilityActions {
            if showEditDelete && !chat.isBlankChat && !isEditing {
                Button("Rename", action: onEdit)
                Button("Delete", action: onDelete)
            }
        }
    }

    private var rowAccessibilityLabel: String {
        var components = [chat.title.isEmpty ? "Untitled chat" : chat.title]
        if chat.projectId != nil {
            components.append("Project chat")
        }
        if isPinned {
            components.append("Favorite")
        }
        if isFlagged {
            components.append(Constants.Safeguards.flagLabel)
        }
        if chat.isBlankChat {
            components.append("New chat")
        } else if !createdTimeString.isEmpty {
            components.append("Created \(createdTimeString)")
            if !updatedTimeString.isEmpty {
                components.append(updatedTimeString)
            }
        }
        if chat.pendingSave {
            components.append(Constants.ChatFork.sidebarSpinnerLabel)
        } else if isGenerating {
            components.append("Generating response")
        }
        return components.joined(separator: ", ")
    }

    private var rowAccessibilityTraits: AccessibilityTraits {
        if isEditing {
            return isSelected ? .isSelected : []
        }
        return isSelected ? [.isButton, .isSelected] : .isButton
    }

    private var rowAccessibilityHint: String {
        if isEditing {
            return ""
        }
        return "Opens the conversation"
    }
}
