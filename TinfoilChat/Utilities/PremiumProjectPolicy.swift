enum PremiumProjectPolicy {
    enum Mutation: Equatable, Sendable {
        case createProject
        case editProject
        case manageDocuments
        case moveChat
        case deleteProject
        case createProjectChat
        case sendProjectChat
        case deleteAllProjects
    }

    static func hasAccess(isAuthenticated: Bool, hasActiveSubscription: Bool) -> Bool {
        isAuthenticated && hasActiveSubscription
    }

    /// Premium in an organization's workspace is the seat the organization
    /// gave the user, whatever the user's own subscription; in the personal
    /// workspace it is that subscription.
    static func hasAccess(isAuthenticated: Bool, hasActiveSubscription: Bool, workspace: ChatWorkspace?) -> Bool {
        guard let workspace else {
            return hasAccess(isAuthenticated: isAuthenticated, hasActiveSubscription: hasActiveSubscription)
        }
        return isAuthenticated && workspace.active
    }

    /// Premium is offered only in the personal workspace: an organization's
    /// admins manage its seats, which the app never sells.
    static func offersUpgrade(workspace: ChatWorkspace?) -> Bool {
        workspace == nil
    }

    static func allowsNavigation(
        to destination: ChatNavigationDestination,
        hasPremiumAccess: Bool
    ) -> Bool {
        destination != .projects || hasPremiumAccess
    }

    static func includesChat(projectId: String?, hasPremiumAccess: Bool) -> Bool {
        projectId == nil || hasPremiumAccess
    }

    static func allowsMutation(_ mutation: Mutation, hasPremiumAccess: Bool) -> Bool {
        mutation == .deleteAllProjects || hasPremiumAccess
    }
}
