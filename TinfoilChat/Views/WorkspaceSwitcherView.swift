import SwiftUI
import TinfoilIcons

/// The user's personal workspace and the organizations' workspaces they
/// hold a seat in, read again as the list shows, of which the one picked
/// opens.
struct WorkspaceSwitcherView: View {
    @ObservedObject var viewModel: ChatViewModel
    /// Called as the workspace picked opens.
    let onSwitch: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    /// The workspaces listed, with the one open while a list that could not
    /// be read again leaves it out.
    private var listed: [ChatWorkspace] {
        guard let open = viewModel.workspace, !viewModel.workspaces.contains(where: { $0.orgId == open.orgId }) else {
            return viewModel.workspaces
        }
        return [open] + viewModel.workspaces
    }

    var body: some View {
        List {
            Section {
                row(Constants.Workspaces.personalName, icon: .person, workspace: nil)
                ForEach(listed) { workspace in
                    row(workspace.name, icon: .building, workspace: workspace)
                }
            } footer: {
                Text("Each workspace keeps its own chats, projects, settings and encryption key.")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle("Workspaces")
        .navigationBarTitleDisplayMode(.inline)
        .task { await viewModel.refreshWorkspaces() }
    }

    private func row(_ name: String, icon: TinfoilIcon, workspace: ChatWorkspace?) -> some View {
        let isOpen = viewModel.workspace?.orgId == workspace?.orgId
        let isAvailable = workspace?.active ?? true
        return Button {
            onSwitch()
            guard !isOpen else { return }
            Task { await viewModel.switchWorkspace(to: workspace) }
        } label: {
            HStack(spacing: Constants.Workspaces.switcherSpacing) {
                Image(tinfoil: icon)
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .foregroundColor(isAvailable ? .primary : .secondary)
                        .lineLimit(1)
                    if !isAvailable {
                        Text("Seat inactive")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if isOpen {
                    Image(tinfoil: .checkmark)
                        .font(.body.weight(.semibold))
                        .foregroundColor(accent.highlight)
                        .accessibilityLabel("Selected")
                }
            }
        }
        .disabled(!isAvailable || viewModel.isSwitchingWorkspace)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}
