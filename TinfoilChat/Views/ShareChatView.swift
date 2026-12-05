//
//  ShareChatView.swift
//  TinfoilChat
//
//  Share conversation sheet.
//

import SwiftUI
import TinfoilIcons

struct ShareChatView: View {
    let chatTitle: String?
    let chatId: String?

    @EnvironmentObject private var chatViewModel: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    @State private var isShareEnabled = false
    @State private var shareUrl: String?
    @State private var isUploading = false
    @State private var isRevoking = false
    @State private var isCheckingShare = true
    @State private var hasShare: Bool?
    @State private var isLinkCopied = false
    @State private var errorMessage: String?

    private var isDark: Bool { colorScheme == .dark }
    private var isBusy: Bool { isUploading || isRevoking }
    private var canChangeSharing: Bool { !isBusy && !isCheckingShare && hasShare != nil }

    private var sheetBackground: Color {
        Color.sheetBackground(isDarkMode: isDark)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    titleCard
                    accessCard
                    errorText
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(sheetBackground)
            .navigationTitle("Share snapshot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(tinfoil: .xmark)
                            .font(.system(size: 18, weight: .medium))
                    }
                    .accessibilityLabel("Close")
                    .disabled(isBusy)
                }
            }
        }
        .presentationBackground(sheetBackground)
        .interactiveDismissDisabled(isBusy)
        .task(id: chatId) {
            await loadShareStatus()
        }
    }

    // MARK: - Title card

    private var titleCard: some View {
        HStack {
            Text(chatTitle ?? "Untitled")
                .font(.system(.callout, weight: .semibold))
                .lineLimit(2)
            Spacer()
            Image(tinfoil: .chat)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(14)
        .background(cardColor)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Access card

    private var accessCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Who has access")
                .font(.system(.footnote))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)

            accessOptions
            if isCheckingShare {
                ProgressView("Checking share status...")
            } else if hasShare == nil {
                Button("Retry share status") {
                    Task { await loadShareStatus() }
                }
            }
            if isRevoking {
                ProgressView("Revoking share link...")
            }
            if hasShare == true && shareUrl == nil {
                Text("An existing link is active. Creating a new link will replace it and invalidate the previous link.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            actionButton
            linkRow
        }
    }

    private var accessOptions: some View {
        VStack(spacing: 0) {
            accessRow(icon: .lock, label: "Only you have access", selected: hasShare == false && !isShareEnabled) {
                selectPrivate()
            }

            Divider().padding(.leading, 48)

            accessRow(icon: .globe, label: "Anyone with the link", selected: hasShare != nil && isShareEnabled) {
                isShareEnabled = true
            }
        }
        .background(cardColor)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .disabled(!canChangeSharing)
    }

    private func accessRow(icon: TinfoilIcon, label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(tinfoil: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)

                Text(label)
                    .font(.system(size: 15))

                Spacer()

                if selected {
                    Image(tinfoil: .checkmark)
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var actionButton: some View {
        Button(action: handleShareLink) {
            Group {
                if isUploading {
                    HStack(spacing: 8) {
                        ProgressView().tint(accent.primaryForeground).scaleEffect(0.8)
                        Text("Uploading...")
                    }
                } else {
                    HStack(spacing: 8) {
                        Image(tinfoil: .share)
                        Text(hasShare == true ? "Replace Share Link" : "Share Link")
                    }
                }
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(canCreateLink ? accent.primaryForeground : .secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(canCreateLink ? accent.primary : Color.secondary.opacity(Constants.UI.disabledButtonFillOpacity))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .disabled(!canCreateLink)
    }

    /// Whether the button can create a link: sharing is on, the chat can be
    /// shared, and it has no link yet.
    private var canCreateLink: Bool {
        isShareEnabled && canChangeSharing && chatId != nil && shareUrl == nil
    }

    private func selectPrivate() {
        guard canChangeSharing else { return }
        guard let chatId, hasShare == true else {
            isShareEnabled = false
            shareUrl = nil
            isLinkCopied = false
            errorMessage = nil
            return
        }
        isRevoking = true
        errorMessage = nil
        Task {
            defer { isRevoking = false }
            do {
                guard let account = chatViewModel.account else { throw HarnessError.unauthenticated }
                try await HarnessShares.revoke(account, threadId: chatId)
                isShareEnabled = false
                hasShare = false
                shareUrl = nil
                isLinkCopied = false
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func loadShareStatus() async {
        isCheckingShare = true
        hasShare = nil
        shareUrl = nil
        errorMessage = nil
        defer {
            if !Task.isCancelled { isCheckingShare = false }
        }
        guard let chatId else {
            hasShare = false
            return
        }
        do {
            guard let account = chatViewModel.account else { throw HarnessError.unauthenticated }
            let shared = try await HarnessShares.status(account, threadId: chatId)
            guard !Task.isCancelled else { return }
            hasShare = shared
            isShareEnabled = shared
            if !shared { shareUrl = nil }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "Could not check whether this chat is shared. \(error.localizedDescription)"
        }
    }

    // MARK: - Error

    @ViewBuilder
    private var errorText: some View {
        if let error = errorMessage {
            Text(error)
                .font(.system(size: 13))
                .foregroundColor(.red)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: - Link row (shown after upload)

    @ViewBuilder
    private var linkRow: some View {
        if isShareEnabled, hasShare == true, let url = shareUrl {
            HStack(spacing: 8) {
                Text(url)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(isDark ? .white.opacity(0.6) : .black.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                Button(action: copyShareUrl) {
                    HStack(spacing: 4) {
                        Image(tinfoil: isLinkCopied ? .checkmark : .copy)
                        Text(isLinkCopied ? "Copied!" : "Copy")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(accent.primaryForeground)
                    .frame(height: 44)
                    .padding(.horizontal, 14)
                    .background(accent.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .disabled(!canChangeSharing)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        Text("Only messages up to this point are shared. Anyone with the link can download any originals kept with those messages, including photo or document metadata. Disabling sharing deactivates the link. Copies already saved by recipients cannot be removed.")
            .font(.system(size: 13))
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    // MARK: - Helpers

    private var cardColor: Color {
        isDark ? Color.white.opacity(0.05) : Color(UIColor.secondarySystemGroupedBackground)
    }

    // MARK: - Actions

    private func handleShareLink() {
        guard canChangeSharing else { return }
        guard let chatId = chatId else {
            errorMessage = "Chat must be saved before sharing"
            return
        }

        isUploading = true
        errorMessage = nil
        Task {
            defer { isUploading = false }
            do {
                guard let session = chatViewModel.session else { throw HarnessError.unauthenticated }
                shareUrl = try await session.share(chatId)
                hasShare = true
            } catch {
                await loadShareStatus()
                errorMessage = HarnessShares.isTooLarge(error) ? HarnessShares.tooLargeMessage : error.localizedDescription
            }
        }
    }

    private func copyShareUrl() {
        guard let url = shareUrl else { return }
        UIPasteboard.general.string = url
        isLinkCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.Share.copyFeedbackDurationSeconds) {
            isLinkCopied = false
        }
    }

}
