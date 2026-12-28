//
//  MessageQueueView.swift
//  TinfoilChat
//
//  Copyright © 2025 Tinfoil. All rights reserved.
//
//  Shows messages queued while the assistant is responding, and one waiting
//  for its files to upload, above the input area. Mirrors the webapp's
//  MessageQueue component.

import SwiftUI
import TinfoilIcons

struct MessageQueueView: View {
    let queue: [QueuedMessage]
    var pendingSteers: [PendingResearchSteer] = []
    var steeringQueueIds: Set<String> = []
    var canSteerResearch: Bool = false
    var activeSteerKind: ChatState.SteerKind? = nil
    let isDarkMode: Bool
    var onSteer: ((String) -> Void)? = nil
    let onRemove: (String) -> Void

    var body: some View {
        if !pendingSteers.isEmpty || !queue.isEmpty {
            VStack(spacing: 6) {
                ForEach(pendingSteers) { steer in
                    PendingResearchSteerRow(item: steer, isDarkMode: isDarkMode)
                }
                ForEach(queue) { item in
                    QueuedMessageRow(
                        item: item,
                        canSteer: canSteerResearch && item.canBeSentAsResearchSteer,
                        steerKind: activeSteerKind,
                        isSteering: steeringQueueIds.contains(item.id),
                        isDarkMode: isDarkMode,
                        onSteer: onSteer,
                        onRemove: onRemove
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }
}

private struct PendingResearchSteerRow: View {
    let item: PendingResearchSteer
    let isDarkMode: Bool

    private var previewText: String {
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > Constants.MessageQueue.previewMaxLength {
            return String(trimmed.prefix(Constants.MessageQueue.previewMaxLength)) + "…"
        }
        return trimmed
    }

    private var statusText: String {
        if item.isSending { return Constants.Research.steerSendingStatus }
        return item.steerKind == .bunker
            ? Constants.Bunker.steerPendingStatus
            : Constants.Research.steerPendingStatus
    }

    private var steerIcon: TinfoilIcon {
        item.steerKind == .bunker ? Constants.Bunker.icon : Constants.Research.icon
    }

    private var steerAccessibilityLabel: String {
        item.steerKind == .bunker
            ? Constants.Bunker.steerAccessibilityLabel
            : Constants.Research.steerAccessibilityLabel
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(tinfoil: steerIcon)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 4) {
                Text(previewText)
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .lineLimit(Constants.MessageQueue.previewLineLimit)
                HStack(spacing: 4) {
                    if item.isSending {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(statusText)
                        .font(.system(size: 12))
                }
                .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.chatSurface(isDarkMode: isDarkMode))
        )
        .modifier(MessageBubbleModifier(isUserMessage: true))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(steerAccessibilityLabel): \(previewText), \(statusText)")
    }
}

private struct QueuedMessageRow: View {
    let item: QueuedMessage
    var canSteer: Bool = false
    var steerKind: ChatState.SteerKind? = nil
    var isSteering: Bool = false
    let isDarkMode: Bool
    var onSteer: ((String) -> Void)? = nil
    let onRemove: (String) -> Void

    private var previewText: String {
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > Constants.MessageQueue.previewMaxLength {
            return String(trimmed.prefix(Constants.MessageQueue.previewMaxLength)) + "…"
        }
        return trimmed
    }

    private var fallbackLabel: String {
        let attachmentCount = item.attachments.count
        if attachmentCount > 0 {
            return "\(attachmentCount) attachment\(attachmentCount == 1 ? "" : "s")"
        }
        if item.quote?.isEmpty == false {
            return Constants.Quote.queuedLabel
        }
        return "Queued message"
    }

    /// Single source of truth for whether an attachment renders as a
    /// thumbnail; everything else is listed by name instead.
    private func hasImagePreview(_ attachment: Attachment) -> Bool {
        attachment.type == .image && (attachment.thumbnailBase64 ?? attachment.base64) != nil
    }

    private var imageAttachments: [Attachment] {
        item.attachments.filter(hasImagePreview)
    }

    /// Attachments that can't be shown as a thumbnail (documents, or images
    /// without preview data). Listed by name so the queued payload stays
    /// verifiable even when the row also has preview text.
    private var namedAttachments: [Attachment] {
        item.attachments.filter { !hasImagePreview($0) }
    }

    private var thumbnailStrip: some View {
        HStack(spacing: 6) {
            ForEach(imageAttachments) { attachment in
                QueuedImageThumbnail(attachment: attachment, isDarkMode: isDarkMode)
                    .overlay {
                        if isUploading(attachment) {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(attachmentAccessibilityLabel(attachment))
            }
        }
    }

    /// A file of a message waiting for its files that has not uploaded yet.
    private func isUploading(_ attachment: Attachment) -> Bool {
        item.waitsForUploads && attachment.processingState != .completed
    }

    private func attachmentAccessibilityLabel(_ attachment: Attachment) -> String {
        guard isUploading(attachment) else { return attachment.fileName }
        return "\(attachment.fileName), \(Constants.MessageQueue.uploadingAttachmentLabel)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(tinfoil: .list)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 6) {
                if !imageAttachments.isEmpty {
                    // Hug the thumbnails when they fit; scroll on overflow.
                    ViewThatFits(in: .horizontal) {
                        thumbnailStrip
                        ScrollView(.horizontal, showsIndicators: false) {
                            thumbnailStrip
                        }
                    }
                }
                ForEach(namedAttachments) { attachment in
                    HStack(spacing: 4) {
                        if isUploading(attachment) {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(tinfoil: .document)
                                .font(.system(size: 11))
                        }
                        Text(attachment.fileName)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundColor(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(attachmentAccessibilityLabel(attachment))
                }
                // The quote a message is sent with is listed too, so what
                // was queued stays verifiable.
                if let quote = item.quote, !quote.isEmpty {
                    HStack(spacing: 4) {
                        Image(tinfoil: Constants.Quote.icon)
                            .font(.system(size: 11))
                        Text(quote)
                            .font(.system(size: 12))
                            .italic()
                            .lineLimit(1)
                    }
                    .foregroundColor(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Quote: \(MessageQuote.preview(of: quote))")
                }
                if !previewText.isEmpty || item.attachments.isEmpty {
                    Text(previewText.isEmpty ? fallbackLabel : previewText)
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                        .lineLimit(Constants.MessageQueue.previewLineLimit)
                }
                if item.waitsForUploads {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(Constants.MessageQueue.waitingForUploadsLabel)
                            .font(.system(size: 12))
                    }
                    .foregroundColor(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Constants.MessageQueue.waitingForUploadsLabel)
                }
            }

            if canSteer, let onSteer {
                Button {
                    onSteer(item.id)
                } label: {
                    HStack(spacing: Constants.Research.queueSteerLabelSpacing) {
                        if isSteering {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(tinfoil: .arrowUp)
                                .font(.system(size: Constants.Research.queueSteerIconSize, weight: .semibold))
                        }
                        Text(Constants.Research.steerActionLabel)
                            .font(.system(size: Constants.Research.queueSteerFontSize, weight: .semibold))
                    }
                    .foregroundColor(.primary)
                    .padding(.horizontal, Constants.Research.queueSteerHorizontalPadding)
                    .padding(.vertical, Constants.Research.queueSteerVerticalPadding)
                    .background(
                        RoundedRectangle(cornerRadius: Constants.Research.queueSteerCornerRadius)
                            .fill(Color.secondary.opacity(Constants.Research.queueSteerBackgroundOpacity))
                    )
                    .accessibleHitTarget(minSize: Constants.Research.queueSteerHitTargetSize)
                }
                .buttonStyle(.plain)
                .disabled(isSteering)
                .opacity(isSteering ? Constants.Research.queueSteerDisabledOpacity : 1)
                .accessibilityLabel(
                    steerKind == .bunker
                        ? Constants.Bunker.steerQueuedAccessibilityLabel
                        : Constants.Research.steerQueuedAccessibilityLabel
                )
            }

            Button {
                onRemove(item.id)
            } label: {
                Image(tinfoil: .trash)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    // Lays out at one text line's height so the compact row
                    // isn't inflated; the hit area alone grows to the 44pt
                    // minimum via the inset content shape.
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle().inset(by: -12))
            }
            .disabled(isSteering)
            .accessibilityLabel("Remove queued message")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.chatSurface(isDarkMode: isDarkMode))
        )
        // Sizes like a user bubble: hugs the text and caps at the same
        // adaptive width, trailing-aligned above the input.
        .modifier(MessageBubbleModifier(isUserMessage: true))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Queued message: \(previewText.isEmpty ? fallbackLabel : previewText)")
    }
}

private struct QueuedImageThumbnail: View {
    let attachment: Attachment
    let isDarkMode: Bool

    private var previewBase64: String? {
        attachment.thumbnailBase64 ?? attachment.base64
    }

    var body: some View {
        DecodedBase64ImageView(
            base64: previewBase64,
            cacheKey: "queued-message-\(attachment.id)-\(previewBase64?.utf8.count ?? 0)"
        ) {
            RoundedRectangle(cornerRadius: 8)
                .fill(isDarkMode ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
        }
        .frame(
            width: Constants.MessageQueue.imageThumbnailSize,
            height: Constants.MessageQueue.imageThumbnailSize
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel(attachment.fileName)
    }
}
