//
//  AttachmentPreviewBar.swift
//  TinfoilChat
//
//  Copyright © 2025 Tinfoil. All rights reserved.

import SwiftUI
import TinfoilIcons

struct AttachmentPreviewBar: View {
    let attachments: [Attachment]
    let thumbnails: [String: String]
    let onRemove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(attachments) { attachment in
                        AttachmentPreviewChip(
                            attachment: attachment,
                            thumbnailBase64: thumbnails[attachment.id],
                            onRemove: { onRemove(attachment.id) }
                        )
                    }
                }
            }
            if !attachmentsCanBeSent(attachments) {
                Text(Constants.Attachments.failedNotice)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.red)
            }
        }
    }
}

private struct AttachmentPreviewChip: View {
    let attachment: Attachment
    let thumbnailBase64: String?
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var isDarkMode: Bool { colorScheme == .dark }

    private var previewBase64: String? {
        thumbnailBase64 ?? attachment.thumbnailBase64 ?? attachment.base64
    }

    private var cacheKey: String {
        "attachment-preview-\(attachment.id)-\(previewBase64?.utf8.count ?? 0)"
    }

    var body: some View {
        HStack(spacing: 8) {
            thumbnailOrIcon
                .frame(width: Constants.Attachments.previewThumbnailSize,
                       height: Constants.Attachments.previewThumbnailSize)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.fileName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .foregroundColor(isDarkMode ? .white : .black)

                HStack(spacing: 4) {
                    if attachment.processingState == .processing {
                        ProgressView()
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                        Text("Processing...")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    } else if attachment.processingState == .failed {
                        Image(tinfoil: .warning)
                            .font(.system(size: 10))
                            .foregroundColor(.red)
                        Text("Failed")
                            .font(.system(size: 10))
                            .foregroundColor(.red)
                    } else {
                        Text(formattedFileSize)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isDarkMode ? Color.white.opacity(0.1) : Color.black.opacity(0.05))
        )
        .frame(maxWidth: Constants.Attachments.previewMaxWidth)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Attachment, \(attachment.fileName), \(accessibilityStatus)")
        .padding(.top, 6)
        .padding(.trailing, 6)
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(tinfoil: .xmarkCircle)
                    .font(.system(size: 16))
                    .foregroundColor(.secondary)
            }
            .accessibilityLabel("Remove attachment")
        }
    }

    private var accessibilityStatus: String {
        if attachment.processingState == .processing { return "Processing" }
        if attachment.processingState == .failed { return "Failed" }
        return formattedFileSize
    }

    @ViewBuilder
    private var thumbnailOrIcon: some View {
        if attachment.type == .image {
            DecodedBase64ImageView(base64: previewBase64, cacheKey: cacheKey) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isDarkMode ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                    Image(tinfoil: icon)
                        .font(.system(size: 22))
                        .foregroundColor(.secondary)
                }
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(isDarkMode ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                Image(tinfoil: icon)
                    .font(.system(size: 22))
                    .foregroundColor(.secondary)
            }
        }
    }

    private var icon: TinfoilIcon {
        FilePreviewClassifier.icon(for: attachment.fileName)
    }

    private var formattedFileSize: String {
        let bytes = attachment.fileSize
        if bytes < 1024 {
            return "\(bytes) B"
        } else if bytes < 1_048_576 {
            return String(format: "%.0f KB", Double(bytes) / 1024)
        } else {
            return String(format: "%.1f MB", Double(bytes) / 1_048_576)
        }
    }
}
