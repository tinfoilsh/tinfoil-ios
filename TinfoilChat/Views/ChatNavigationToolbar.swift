import SwiftUI
import TinfoilIcons

enum ChatNavigationSection: String, CaseIterable, Identifiable {
    case chats = "Chats"
    case favorites = "Favorites"
    case projects = "Projects"
    case artifacts = "Artifacts"

    var id: Self { self }

    var icon: TinfoilIcon {
        switch self {
        case .chats: return .chat
        case .favorites: return .thumbtack
        case .projects: return .folder
        case .artifacts: return .documentWithCode
        }
    }

    static func recentChats(_ chats: [ChatListSummary]) -> [ChatListSummary] {
        Array(chats.filter { isRootSidebarChat($0) && !$0.isBlankChat }
            .sorted {
                if $0.activityAt != $1.activityAt { return $0.activityAt > $1.activityAt }
                return $0.id > $1.id
            }
            .prefix(Constants.ChatNavigationBar.shortcutLimit))
    }
}

struct ChatNavigationToolbar: ToolbarContent {
    private typealias Settings = Constants.ChatNavigationBar
    @Environment(\.accent) private var accent
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    @State private var activityPage: (request: ChatList.ActivityPageRequest, chats: [ChatListSummary]?)?
    let isAuthenticated: Bool
    let cloudSyncEnabled: Bool
    let selected: ChatNavigationSection
    let onSelect: (ChatNavigationSection) -> Void
    let onOpened: () -> Void
    let onNewChat: () -> Void
    let onProjectArtifacts: () -> Void

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            ForEach(ChatNavigationSection.allCases) { section in
                let request = section == .chats ? activityRequest : nil
                Menu {
                    shortcuts(for: section)
                } label: {
                    Label {
                        Text(section.rawValue)
                    } icon: {
                        Image(tinfoil: section.icon)
                            .font(.system(size: Settings.iconSize))
                            .foregroundStyle(selected == section ? accent.highlight : Color.secondary)
                            .frame(width: Settings.selectionDiameter, height: Settings.selectionDiameter)
                            .background {
                                if selected == section {
                                    Circle().fill(accent.highlight.opacity(Settings.selectionOpacity))
                                }
                            }
                    }
                } primaryAction: {
                    onSelect(section)
                }
                .id(viewModel.account.map(ObjectIdentifier.init))
                .task(id: request) {
                    if section == .chats { await loadActivityPage(request) }
                }
                .tint(selected == section ? accent.highlight : Color.secondary)
                .disabled(!isAvailable(section))
                .accessibilityLabel(section.rawValue)
                .accessibilityHint(Settings.longPressHint)
                .accessibilityAddTraits(selected == section ? .isSelected : [])
            }
        }
        .staysVisibleLonger()
    }

    private var showsCloud: Bool {
        isAuthenticated && cloudSyncEnabled && viewModel.activeStorageTab == .cloud
    }

    private var activityRequest: ChatList.ActivityPageRequest? {
        showsCloud ? viewModel.session?.list.activityPageRequest(wanted: Settings.shortcutLimit) : nil
    }

    private func loadActivityPage(_ request: ChatList.ActivityPageRequest?) async {
        guard request == activityRequest else { return }
        activityPage = nil
        guard let request, let session = viewModel.session else { return }
        do {
            let page = try await session.list.activityPage(for: request)
            guard request == activityRequest else { return }
            let chats = viewModel.newestFirst(page.map { ChatViewMapping.chat($0, local: false) }, in: session, by: .activity)
            activityPage = (request, chats.map(ChatListSummary.init))
        } catch is CancellationError {
            return
        } catch {
            if request == activityRequest && !Task.isCancelled { activityPage = (request, nil) }
        }
    }

    @ViewBuilder
    private func recentChatButtons(_ chats: [ChatListSummary]) -> some View {
        ForEach(ChatNavigationSection.recentChats(chats)) { chat in
            Button {
                viewModel.openSummaryChat(id: chat.id, projectId: nil, isLocalOnly: chat.isLocalOnly)
                onOpened()
            } label: {
                Label(chat.title.isEmpty ? Chat.defaultTitle : chat.title, tinfoil: .chat)
            }
        }
    }

    private func isAvailable(_ section: ChatNavigationSection) -> Bool {
        switch section {
        case .chats: return true
        case .favorites: return isAuthenticated && cloudSyncEnabled
        case .projects: return isAuthenticated && cloudSyncEnabled && viewModel.hasPremiumAccess
        case .artifacts: return isAuthenticated && cloudSyncEnabled && viewModel.listsArtifacts
        }
    }

    @ViewBuilder
    private func shortcuts(for section: ChatNavigationSection) -> some View {
        switch section {
        case .chats:
            if let request = activityRequest {
                if let page = activityPage, page.request == request {
                    if let chats = page.chats {
                        recentChatButtons(chats)
                    } else {
                        Button(Settings.retryRecentChats) {
                            Task { await loadActivityPage(request) }
                        }
                    }
                } else {
                    Text(Settings.loadingRecentChats)
                }
            } else {
                recentChatButtons(showsCloud ? viewModel.cloudSidebarSummaries : viewModel.localSidebarSummaries)
            }
            Divider()
            Button(action: onNewChat) {
                Label(Settings.newChatLabel, tinfoil: .chatPlus)
            }
            .disabled(!isAuthenticated || !viewModel.canUseCurrentChatActions)
            Button { onSelect(.chats) } label: {
                Label(Settings.allChatsLabel, tinfoil: .chat)
            }
        case .favorites:
            let favorites = viewModel.favoriteChats.filter {
                PremiumProjectPolicy.includesChat(projectId: $0.projectId, hasPremiumAccess: viewModel.hasPremiumAccess)
            }
            ForEach(Array(favorites.prefix(Settings.shortcutLimit))) { chat in
                Button {
                    viewModel.openSearchResult(chat)
                    onOpened()
                } label: {
                    Label(chat.title.isEmpty ? Chat.defaultTitle : chat.title, tinfoil: .thumbtack)
                }
            }
            Divider()
            Button { onSelect(.favorites) } label: {
                Label(Settings.allFavoritesLabel, tinfoil: .thumbtack)
            }
        case .projects:
            ForEach(Array(viewModel.projectsByActivity.prefix(Settings.shortcutLimit))) { project in
                Button {
                    Task {
                        await viewModel.enterProject(projectId: project.id)
                        if viewModel.activeProject?.id == project.id { onOpened() }
                    }
                } label: {
                    Label(project.name, tinfoil: .folder)
                }
            }
            Divider()
            Button {
                Task {
                    guard let created = await viewModel.createProject(),
                          viewModel.activeProject?.id == created.id else { return }
                    onOpened()
                }
            } label: {
                Label(Settings.newProjectLabel, tinfoil: .folderPlus)
            }
            .disabled(!viewModel.canUseCurrentChatActions)
            Button { onSelect(.projects) } label: {
                Label(Settings.allProjectsLabel, tinfoil: .folder)
            }
        case .artifacts:
            Button { onSelect(.artifacts) } label: {
                Label(Settings.allArtifactsLabel, tinfoil: .documentWithCode)
            }
            if viewModel.activeProject != nil && viewModel.hasPremiumAccess {
                Button(action: onProjectArtifacts) {
                    Label(Settings.projectArtifactsLabel, tinfoil: .folder)
                }
            }
        }
    }
}
