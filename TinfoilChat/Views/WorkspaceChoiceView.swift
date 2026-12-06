import SwiftUI
import TinfoilIcons

/// Asks the user which workspace to work in, on their first sign-in with a
/// seat in an organization's workspace: each organization's they hold an
/// active seat in, and their personal one.
struct WorkspaceChoiceView: View {
    @ObservedObject var viewModel: ChatViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    private var organizations: [ChatWorkspace] {
        viewModel.workspaces.filter(\.active)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Constants.Workspaces.Choice.sectionSpacing) {
                VStack(spacing: Constants.Workspaces.Choice.headerSpacing) {
                    Text(Constants.Workspaces.Choice.title)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(Constants.Workspaces.Choice.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                VStack(spacing: 0) {
                    ForEach(organizations) { organization in
                        row(
                            organization.name,
                            subtitle: Constants.Workspaces.Choice.organizationSubtitle,
                            icon: .building,
                            workspace: organization
                        )
                        Divider()
                    }
                    row(
                        Constants.Workspaces.personalName,
                        subtitle: Constants.Workspaces.Choice.personalSubtitle,
                        icon: .person,
                        workspace: nil
                    )
                }
                .background(
                    RoundedRectangle(cornerRadius: Constants.Workspaces.Choice.cardCornerRadius)
                        .fill(Color.cardSurface(for: colorScheme))
                )
                .clipShape(RoundedRectangle(cornerRadius: Constants.Workspaces.Choice.cardCornerRadius))
            }
            .padding()
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.settingsBackground(for: colorScheme).ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }

    private func row(_ name: String, subtitle: String, icon: TinfoilIcon, workspace: ChatWorkspace?) -> some View {
        Button {
            Task { await viewModel.chooseWorkspace(workspace) }
        } label: {
            HStack(spacing: Constants.Workspaces.Choice.rowSpacing) {
                Image(tinfoil: icon)
                    .font(.title3)
                    .foregroundColor(workspace == nil ? .primary : accent.primaryForeground)
                    .frame(width: Constants.Workspaces.Choice.iconSize, height: Constants.Workspaces.Choice.iconSize)
                    .background(
                        RoundedRectangle(cornerRadius: Constants.Workspaces.Choice.iconCornerRadius)
                            .fill(workspace == nil ? Color.secondary.opacity(Constants.Workspaces.Choice.personalIconOpacity) : accent.primary)
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.body.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isSwitchingWorkspace)
        .accessibilityElement(children: .combine)
    }
}
