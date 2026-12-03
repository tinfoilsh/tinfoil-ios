import Testing
@testable import TinfoilChat

struct PremiumProjectPolicyTests {
    @Test
    func projectAccessRequiresAuthenticationAndPremium() {
        #expect(PremiumProjectPolicy.hasAccess(isAuthenticated: true, hasActiveSubscription: true))
        #expect(!PremiumProjectPolicy.hasAccess(isAuthenticated: true, hasActiveSubscription: false))
        #expect(!PremiumProjectPolicy.hasAccess(isAuthenticated: false, hasActiveSubscription: true))
    }

    /// A workspace's Premium is its seat: the user's own subscription
    /// neither grants it nor is needed for it.
    @Test
    func aWorkspacesPremiumFollowsItsSeat() {
        let seated = ChatWorkspace(orgId: "org_acme", name: "Acme", slug: "acme", active: true)
        let lapsed = ChatWorkspace(orgId: "org_acme", name: "Acme", slug: "acme", active: false)
        #expect(PremiumProjectPolicy.hasAccess(isAuthenticated: true, hasActiveSubscription: false, workspace: seated))
        #expect(!PremiumProjectPolicy.hasAccess(isAuthenticated: true, hasActiveSubscription: true, workspace: lapsed))
        #expect(!PremiumProjectPolicy.hasAccess(isAuthenticated: false, hasActiveSubscription: true, workspace: seated))
        #expect(PremiumProjectPolicy.hasAccess(isAuthenticated: true, hasActiveSubscription: true, workspace: nil))
        #expect(!PremiumProjectPolicy.hasAccess(isAuthenticated: true, hasActiveSubscription: false, workspace: nil))
    }

    @Test
    func premiumIsOfferedOnlyInThePersonalWorkspace() {
        #expect(PremiumProjectPolicy.offersUpgrade(workspace: nil))
        #expect(!PremiumProjectPolicy.offersUpgrade(workspace: ChatWorkspace(orgId: "org_acme", name: "Acme", slug: "acme", active: true)))
        #expect(!PremiumProjectPolicy.offersUpgrade(workspace: ChatWorkspace(orgId: "org_acme", name: "Acme", slug: "acme", active: false)))
    }

    @Test
    func projectNavigationRequiresPremium() {
        #expect(PremiumProjectPolicy.allowsNavigation(to: .projects, hasPremiumAccess: true))
        #expect(!PremiumProjectPolicy.allowsNavigation(to: .projects, hasPremiumAccess: false))
        #expect(PremiumProjectPolicy.allowsNavigation(to: .chat, hasPremiumAccess: false))
        #expect(PremiumProjectPolicy.allowsNavigation(to: .favorites, hasPremiumAccess: false))
    }

    @Test
    func projectChatsRequirePremium() {
        #expect(PremiumProjectPolicy.includesChat(projectId: "project-1", hasPremiumAccess: true))
        #expect(!PremiumProjectPolicy.includesChat(projectId: "project-1", hasPremiumAccess: false))
        #expect(PremiumProjectPolicy.includesChat(projectId: nil, hasPremiumAccess: false))
    }

    @Test(arguments: [
        PremiumProjectPolicy.Mutation.createProject,
        .editProject,
        .manageDocuments,
        .moveChat,
        .deleteProject,
        .createProjectChat,
        .sendProjectChat,
    ])
    func projectMutationsRequirePremium(_ mutation: PremiumProjectPolicy.Mutation) {
        #expect(PremiumProjectPolicy.allowsMutation(mutation, hasPremiumAccess: true))
        #expect(!PremiumProjectPolicy.allowsMutation(mutation, hasPremiumAccess: false))
    }

    @Test
    func bulkProjectDeletionRemainsAvailableWithoutPremium() {
        #expect(PremiumProjectPolicy.allowsMutation(.deleteAllProjects, hasPremiumAccess: true))
        #expect(PremiumProjectPolicy.allowsMutation(.deleteAllProjects, hasPremiumAccess: false))
    }
}
