import SwiftUI
import TinfoilIcons

struct ConnectorsAnnouncementCard: View {
    private typealias Announcement = Constants.Connectors.Announcement
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    let onExplore: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Constants.WelcomePrivacy.cornerRadius)
        HStack(spacing: 0) {
            Button(action: onExplore) {
                HStack(spacing: Announcement.spacing) {
                    Image(tinfoil: Constants.Connectors.icon)
                        .font(.title3)
                        .foregroundStyle(accent.highlight)
                        .accessibilityHidden(true)
                    Text(Announcement.title)
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Image(tinfoil: .chevronRight)
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, Constants.WelcomePrivacy.horizontalPadding)
                .padding(.vertical, Constants.WelcomePrivacy.verticalPadding)
                .frame(minHeight: Announcement.hitTarget)
                .contentShape(Rectangle())
            }
            .accessibilityHint(Announcement.explore)
            Divider().frame(height: Announcement.dividerHeight)
            Button(action: onDismiss) {
                Image(tinfoil: .boxX)
                    .font(.subheadline)
                    .frame(width: Announcement.hitTarget, height: Announcement.hitTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Announcement.dismiss)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .background(Color.chatBackground(isDarkMode: colorScheme == .dark), in: shape)
        .overlay {
            shape.strokeBorder(Color.secondary.opacity(Constants.WelcomePrivacy.borderOpacity), lineWidth: Constants.WelcomePrivacy.borderWidth)
        }
        .padding(.horizontal, Constants.WelcomePrivacy.horizontalPadding)
        .padding(.bottom, Announcement.spacing)
    }
}
