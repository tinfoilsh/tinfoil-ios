import SwiftUI
import TinfoilIcons

struct BunkerAnnouncementView: View {
    private typealias Announcement = Constants.Bunker.Announcement

    private struct Highlight: Identifiable {
        let icon: TinfoilIcon
        let title: String
        var id: String { title }
    }

    private static let highlights: [Highlight] = [
        Highlight(icon: .bunker, title: Announcement.workspaceHighlight),
        Highlight(icon: .globeX, title: Announcement.isolatedHighlight),
        Highlight(icon: .shieldCheck, title: Announcement.verifiedHighlight),
    ]

    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent
    @State private var banner: DecodedImage? = Self.loadBanner()

    static func loadBanner(in bundle: Bundle = .main) -> DecodedImage? {
        guard let url = bundle.url(
            forResource: Announcement.bannerResource,
            withExtension: Announcement.bannerExtension
        ),
        let data = try? Data(contentsOf: url) else { return nil }
        return DecodedImage(data: data)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                headerBanner
                VStack(alignment: .leading, spacing: Announcement.sectionSpacing) {
                    VStack(alignment: .leading, spacing: Announcement.headerSpacing) {
                        HStack(spacing: Announcement.eyebrowSpacing) {
                            Image(tinfoil: .bunker)
                                .resizable()
                                .scaledToFit()
                                .frame(width: Announcement.eyebrowIconSize, height: Announcement.eyebrowIconSize)
                                .accessibilityHidden(true)
                            Text(Announcement.eyebrow)
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(accent.highlight)

                        Text(Announcement.title)
                            .font(.title2.bold())
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(Announcement.body)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: Announcement.highlightSpacing) {
                        ForEach(Self.highlights) { item in
                            HStack(spacing: Announcement.highlightIconSpacing) {
                                Image(tinfoil: item.icon)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: Announcement.highlightIconSize, height: Announcement.highlightIconSize)
                                    .foregroundStyle(accent.highlight)
                                    .accessibilityHidden(true)
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    VStack(spacing: Announcement.footerSpacing) {
                        Button(action: onDismiss) {
                            Text(Announcement.primaryButton)
                                .font(.headline)
                                .foregroundStyle(accent.primaryForeground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, Announcement.primaryButtonVerticalPadding)
                                .background(
                                    accent.primary,
                                    in: RoundedRectangle(cornerRadius: Constants.UI.actionButtonCornerRadius)
                                )
                        }
                        .buttonStyle(.plain)

                        Link(destination: Constants.Bunker.securityURL) {
                            HStack(spacing: Announcement.linkIconSpacing) {
                                Text(Announcement.learnMore)
                                Image(tinfoil: .externalLink)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: Announcement.linkIconSize, height: Announcement.linkIconSize)
                                    .accessibilityHidden(true)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, Announcement.headerSpacing)
                }
                .padding(Announcement.contentPadding)
            }
            .frame(maxWidth: Announcement.maxContentWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.cardSurface(for: colorScheme).ignoresSafeArea())
    }

    private var headerBanner: some View {
        ZStack(alignment: .topTrailing) {
            Color.bone
                .aspectRatio(Announcement.bannerAspectRatio, contentMode: .fit)
                .overlay {
                    if let banner {
                        ChatImage(poster: banner.poster, data: banner.animation, contentMode: .fit)
                            .accessibilityLabel(Announcement.bannerAccessibilityLabel)
                    }
                }
                .clipped()

            Button(action: onDismiss) {
                Image(tinfoil: .boxX)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(width: Announcement.closeButtonSize, height: Announcement.closeButtonSize)
                    .background(
                        Color.cardSurface(for: colorScheme).opacity(Announcement.closeButtonOpacity),
                        in: RoundedRectangle(cornerRadius: Announcement.closeButtonCornerRadius)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: Announcement.closeButtonCornerRadius)
                            .strokeBorder(
                                Color.primary.opacity(Announcement.closeButtonBorderOpacity),
                                lineWidth: Announcement.closeButtonBorderWidth
                            )
                    }
                    .frame(width: Announcement.closeButtonHitTarget, height: Announcement.closeButtonHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Announcement.closeLabel)
            .padding(Announcement.closeButtonInset)
        }
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
