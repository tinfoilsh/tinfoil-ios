//
//  MessageAttachmentIndicator.swift
//  TinfoilChat
//
//  Copyright © 2025 Tinfoil. All rights reserved.

import ImageIO
import SwiftUI
import TinfoilIcons

final class DecodedImage: Sendable {
    let poster: UIImage
    let animation: Data?
    let cacheCost: Int

    init?(data: Data) {
        guard let poster = UIImage(data: data) else { return nil }
        self.poster = poster
        animation = data.starts(with: Constants.Metadata.gifHeader) ? data : nil
        let pixels = poster.cgImage.map { $0.bytesPerRow * $0.height } ?? data.count
        cacheCost = pixels + (animation?.count ?? 0)
    }

    /// A thumbnail of a GIF: its first frame no larger than thumbnails show,
    /// and the GIF itself only when it is small enough to stay cached.
    init?(thumbnailOf data: Data, animationMaxBytes: Int = Constants.Metadata.gifThumbnailAnimationMaxBytes) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Constants.Attachments.thumbnailMaxDimension,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        poster = UIImage(cgImage: frame)
        animation = data.starts(with: Constants.Metadata.gifHeader) && data.count <= animationMaxBytes ? data : nil
        cacheCost = frame.bytesPerRow * frame.height + (animation?.count ?? 0)
    }
}

private enum Base64ImageDecoder {
    static let cache: NSCache<NSString, DecodedImage> = {
        let cache = NSCache<NSString, DecodedImage>()
        cache.totalCostLimit = Constants.Metadata.imageCacheBytes
        return cache
    }()

    static func cachedImage(for cacheKey: String) -> DecodedImage? {
        cache.object(forKey: cacheKey as NSString)
    }

    static func decode(base64: String, cacheKey: String) async -> DecodedImage? {
        if let cached = cachedImage(for: cacheKey) {
            return cached
        }

        let image = await Task.detached(priority: .utility) { () -> DecodedImage? in
            guard let data = Data(base64Encoded: base64) else { return nil }
            return DecodedImage(data: data)
        }.value

        if let image {
            cache.setObject(image, forKey: cacheKey as NSString, cost: image.cacheCost)
        }

        return image
    }

    static func decode(data: Data, cacheKey: String, asThumbnail: Bool = false) async -> DecodedImage? {
        if let cached = cachedImage(for: cacheKey) {
            return cached
        }
        let image = await Task.detached(priority: .utility) {
            asThumbnail ? DecodedImage(thumbnailOf: data) : DecodedImage(data: data)
        }.value
        if let image {
            cache.setObject(image, forKey: cacheKey as NSString, cost: image.cacheCost)
        }
        return image
    }
}

struct DecodedBase64ImageView<Placeholder: View>: View {
    let base64: String?
    let cacheKey: String
    let contentMode: ContentMode
    let placeholder: Placeholder

    @State private var image: DecodedImage?

    init(
        base64: String?,
        cacheKey: String,
        contentMode: ContentMode = .fill,
        @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.base64 = base64
        self.cacheKey = cacheKey
        self.contentMode = contentMode
        self.placeholder = placeholder()
        _image = State(initialValue: Base64ImageDecoder.cachedImage(for: cacheKey))
    }

    var body: some View {
        Group {
            if let image {
                ChatImage(poster: image.poster, data: image.animation, contentMode: contentMode)
            } else {
                placeholder
            }
        }
        .task(id: cacheKey) {
            guard let base64 else {
                image = nil
                return
            }

            if let cached = Base64ImageDecoder.cachedImage(for: cacheKey) {
                image = cached
                return
            }

            guard !Task.isCancelled else { return }
            image = await Base64ImageDecoder.decode(base64: base64, cacheKey: cacheKey)
        }
    }
}

struct MessageAttachmentIndicator: View {
    let attachments: [Attachment]
    let isDarkMode: Bool
    var alignment: HorizontalAlignment = .trailing
    var allowPromoteToProject: Bool = false
    @EnvironmentObject private var viewModel: TinfoilChat.ChatViewModel
    @State private var promotingAttachmentId: String?
    @State private var promotedAttachmentIds: Set<String> = []
    @State private var promoteError: String?

    private var canPromoteAttachments: Bool {
        allowPromoteToProject && viewModel.canPromoteCurrentChatToActiveProject
    }

    private var imageAttachments: [Attachment] {
        attachments.filter { $0.type == .image }
    }

    private var documentAttachments: [Attachment] {
        attachments.filter { $0.type == .document }
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            if !imageAttachments.isEmpty {
                imageGrid
            }

            ForEach(documentAttachments) { attachment in
                if attachment.hasOriginalFile || canPromoteAttachments {
                    Menu {
                        if attachment.hasOriginalFile {
                            Button {
                                viewModel.downloadOriginalFile(of: attachment)
                            } label: {
                                Label("Download original", tinfoil: .download)
                            }
                            .disabled(viewModel.downloadingAttachmentId != nil)
                        }
                        if canPromoteAttachments {
                            Button {
                                promote(attachment)
                            } label: {
                                Label(
                                    promotedAttachmentIds.contains(attachment.id) ? "Added to Project Files" : "Add to Project Files",
                                    tinfoil: promotedAttachmentIds.contains(attachment.id) ? .checkmark : .documentPlus
                                )
                            }
                            .disabled(promotingAttachmentId != nil || promotedAttachmentIds.contains(attachment.id))
                        }
                    } label: {
                        AttachmentChip(
                            attachment: attachment,
                            isDarkMode: isDarkMode,
                            download: (viewModel.downloadingAttachmentId == attachment.id || promotingAttachmentId == attachment.id)
                                ? .running
                                : (attachment.hasOriginalFile ? .offered : nil)
                        )
                    }
                    .accessibilityHint("Shows file options")
                } else {
                    AttachmentChip(attachment: attachment, isDarkMode: isDarkMode)
                }
            }
        }
        .padding(.bottom, 4)
        .alert("Couldn't Add to Project Files", isPresented: Binding(
            get: { promoteError != nil },
            set: { if !$0 { promoteError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(promoteError ?? "An error occurred")
        }
    }

    private func promote(_ attachment: Attachment) {
        guard promotingAttachmentId == nil,
              !promotedAttachmentIds.contains(attachment.id),
              let account = viewModel.account,
              let chatId = viewModel.currentChat?.id,
              !chatId.isEmpty else { return }
        promotingAttachmentId = attachment.id
        Task {
            defer {
                if promotingAttachmentId == attachment.id {
                    promotingAttachmentId = nil
                }
            }
            do {
                _ = try await viewModel.promoteToProjectDocuments(
                    source: .attachment(threadId: chatId, attachmentId: attachment.id)
                )
                guard viewModel.account === account,
                      !account.disposed,
                      viewModel.currentChat?.id == chatId else { return }
                promotedAttachmentIds.insert(attachment.id)
            } catch is CancellationError {
            } catch {
                if viewModel.account === account,
                   !account.disposed,
                   viewModel.currentChat?.id == chatId {
                    promoteError = error.localizedDescription
                }
            }
        }
    }

    /// Opens the chat's images at the one tapped. An image without a preview
    /// is opened too, and loads in full.
    private func openImageViewer(for attachment: Attachment) {
        let messages: [Message] = viewModel.currentChat?.messages ?? []
        let allImages = messages.flatMap(\.attachments).filter { $0.type == .image }
        if let index = allImages.firstIndex(where: { $0.id == attachment.id }) {
            viewModel.imageViewerImages = allImages
            viewModel.imageViewerIndex = index
            viewModel.showImageViewer = true
        }
    }

    @ViewBuilder
    private var imageGrid: some View {
        let size = Constants.Attachments.messageThumbnailSize
        let columns = Constants.Attachments.messageThumbnailColumns
        let rows = imageAttachments.chunked(into: columns)
        VStack(alignment: alignment, spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    ForEach(row) { attachment in
                        ImageThumbnail(attachment: attachment, size: size)
                            .onTapGesture { openImageViewer(for: attachment) }
                            .contextMenu {
                                if attachment.hasOriginalFile {
                                    Button { viewModel.downloadOriginalFile(of: attachment) } label: {
                                        Label("Download original", tinfoil: .download)
                                    }
                                }
                                if canPromoteAttachments {
                                    Button { promote(attachment) } label: {
                                        Label(
                                            promotedAttachmentIds.contains(attachment.id) ? "Added to Project Files" : "Add to Project Files",
                                            tinfoil: promotedAttachmentIds.contains(attachment.id) ? .checkmark : .documentPlus
                                        )
                                    }
                                    .disabled(promotingAttachmentId != nil || promotedAttachmentIds.contains(attachment.id))
                                }
                            }
                            .accessibilityElement()
                            .accessibilityLabel("Image attachment")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint("Opens full screen")
                            .accessibilityAction { openImageViewer(for: attachment) }
                    }
                }
            }
        }
    }
}

private struct AttachmentChip: View {
    /// What a chip shows of downloading the file its attachment was
    /// uploaded as.
    enum Download {
        case offered
        case running
    }

    let attachment: Attachment
    let isDarkMode: Bool
    var download: Download?

    var body: some View {
        HStack(spacing: 6) {
            Image(tinfoil: icon)
                .font(.system(size: 14))
                .foregroundColor(isDarkMode ? .white.opacity(0.7) : .black.opacity(0.6))

            Text(attachment.fileName)
                .font(.system(size: 12))
                .lineLimit(1)
                .foregroundColor(isDarkMode ? .white.opacity(0.8) : .black.opacity(0.7))

            switch download {
            case .offered:
                Image(tinfoil: .download)
                    .font(.system(size: 12))
                    .foregroundColor(isDarkMode ? .white.opacity(0.7) : .black.opacity(0.6))
                    .accessibilityHidden(true)
            case .running:
                ProgressView()
                    .scaleEffect(0.6)
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isDarkMode ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Attachment, \(attachment.fileName)")
    }

    private var icon: TinfoilIcon {
        FilePreviewClassifier.icon(for: attachment.fileName)
    }
}

private struct ImageThumbnail: View {
    let attachment: Attachment
    let size: CGFloat
    @EnvironmentObject private var viewModel: ChatViewModel
    @State private var animation: DecodedImage?

    private var thumbnailBase64: String? {
        attachment.thumbnailBase64 ?? attachment.base64
    }

    private var cacheKey: String {
        "attachment-thumbnail-\(attachment.id)-\(thumbnailBase64?.utf8.count ?? 0)"
    }

    var body: some View {
        Group {
            if let animation {
                ChatImage(poster: animation.poster, data: animation.animation, contentMode: .fill)
            } else {
                DecodedBase64ImageView(base64: thumbnailBase64, cacheKey: cacheKey) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.gray.opacity(0.3))
                        .overlay {
                            Image(tinfoil: .image)
                                .foregroundColor(.gray)
                        }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: attachment.id) {
            animation = nil
            guard viewModel.holdsGIF(attachment) else { return }
            let key = "attachment-gif-thumbnail-\(attachment.id)"
            if let cached = Base64ImageDecoder.cachedImage(for: key) {
                animation = cached
            } else if let data = await viewModel.fullImageData(for: attachment), !Task.isCancelled {
                animation = await Base64ImageDecoder.decode(data: data, cacheKey: key, asThumbnail: true)
            }
        }
    }
}

struct ImageViewerOverlay: View {
    let images: [Attachment]
    let initialIndex: Int
    let onDismiss: () -> Void
    /// Loads an image the chat keeps apart from its thumbnail.
    let loadFullImage: ((Attachment) async -> Data?)?
    @State private var currentIndex: Int
    @State private var dragOffset: CGFloat = 0
    @State private var isDraggingVertically = false
    @State private var isImageZoomed = false

    init(images: [Attachment], initialIndex: Int, onDismiss: @escaping () -> Void, loadFullImage: ((Attachment) async -> Data?)? = nil) {
        self.images = images
        self.initialIndex = initialIndex
        self.onDismiss = onDismiss
        self.loadFullImage = loadFullImage
        _currentIndex = State(initialValue: initialIndex)
    }

    private var backgroundOpacity: Double {
        1.0 - min(abs(dragOffset) / 300.0, 0.5)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backgroundOpacity).ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(images.enumerated()), id: \.element.id) { index, attachment in
                    ZoomableImagePage(
                        attachment: attachment,
                        isZoomed: $isImageZoomed,
                        isActive: index == currentIndex,
                        loadFullImage: loadFullImage
                    )
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: images.count > 1 ? .automatic : .never))
            .ignoresSafeArea()
            .onChange(of: currentIndex) { _, _ in
                isImageZoomed = false
            }
            .offset(y: dragOffset)
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        guard !isImageZoomed else { return }
                        if !isDraggingVertically {
                            isDraggingVertically = abs(value.translation.height) > abs(value.translation.width)
                        }
                        if isDraggingVertically {
                            dragOffset = value.translation.height
                        }
                    }
                    .onEnded { value in
                        if isDraggingVertically && abs(value.translation.height) > 100 {
                            onDismiss()
                        } else {
                            withAnimation(.interactiveSpring()) {
                                dragOffset = 0
                            }
                        }
                        isDraggingVertically = false
                    }
            )

            // Close button + counter
            VStack {
                HStack {
                    if images.count > 1 {
                        Text("\(currentIndex + 1) / \(images.count)")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .accessibilityLabel("Image \(currentIndex + 1) of \(images.count)")
                    }

                    Spacer()

                    Button {
                        onDismiss()
                    } label: {
                        Image(tinfoil: .xmarkCircle)
                            .font(.system(size: 30))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .accessibilityLabel("Close image viewer")
                }
                .padding()

                Spacer()

                // Left/right arrow buttons
                if images.count > 1 {
                    HStack {
                        Button {
                            withAnimation {
                                currentIndex = max(0, currentIndex - 1)
                            }
                        } label: {
                            Image(tinfoil: .chevronLeftCircle)
                                .font(.system(size: 36))
                                .foregroundStyle(.white.opacity(currentIndex > 0 ? 0.7 : 0.2))
                        }
                        .disabled(currentIndex == 0)
                        .accessibilityLabel("Previous image")

                        Spacer()

                        Button {
                            withAnimation {
                                currentIndex = min(images.count - 1, currentIndex + 1)
                            }
                        } label: {
                            Image(tinfoil: .chevronRightCircle)
                                .font(.system(size: 36))
                                .foregroundStyle(.white.opacity(currentIndex < images.count - 1 ? 0.7 : 0.2))
                        }
                        .disabled(currentIndex == images.count - 1)
                        .accessibilityLabel("Next image")
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
                }
            }
        }
        .persistentSystemOverlays(.hidden)
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}

struct ZoomableImagePage: View {
    let attachment: Attachment
    @Binding var isZoomed: Bool
    let isActive: Bool
    let loadFullImage: ((Attachment) async -> Data?)?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var decodedImage: DecodedImage?
    /// The image has no preview to show, and its full copy did not load.
    @State private var failed = false

    private var fullSizeBase64: String? {
        attachment.base64 ?? attachment.thumbnailBase64
    }

    private var cacheKey: String {
        "attachment-full-\(attachment.id)-\(fullSizeBase64?.utf8.count ?? 0)"
    }

    var body: some View {
        Group {
            if let decodedImage {
                ChatImage(poster: decodedImage.poster, data: isActive ? decodedImage.animation : nil, contentMode: .fit)
                    .accessibilityLabel("Image")
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = lastScale * value.magnification
                            }
                            .onEnded { _ in
                                lastScale = max(1.0, scale)
                                scale = lastScale
                                if lastScale == 1.0 {
                                    resetPan()
                                }
                                isZoomed = lastScale > 1.0
                            }
                    )
                    // Pan only while zoomed, so an un-zoomed image never
                    // steals the TabView's horizontal page gesture or the
                    // overlay's swipe-down-to-dismiss.
                    .highPriorityGesture(isZoomed ? panWhenZoomed : nil)
                    .onTapGesture(count: 2) {
                        withAnimation {
                            scale = 1.0
                            lastScale = 1.0
                            resetPan()
                            isZoomed = false
                        }
                    }
            } else if failed {
                VStack(spacing: 12) {
                    Image(tinfoil: .image)
                        .font(.system(size: 40))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("Unable to load image")
                        .foregroundStyle(.white.opacity(0.5))
                        .font(.caption)
                }
            } else {
                ProgressView()
                    .tint(.white)
                    .accessibilityLabel("Loading image")
            }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                scale = 1.0
                lastScale = 1.0
                resetPan()
            }
        }
        .task(id: cacheKey) {
            failed = false
            if let fullSizeBase64 {
                if let cached = Base64ImageDecoder.cachedImage(for: cacheKey) {
                    decodedImage = cached
                } else {
                    guard !Task.isCancelled else { return }
                    decodedImage = await Base64ImageDecoder.decode(base64: fullSizeBase64, cacheKey: cacheKey)
                }
            } else {
                decodedImage = nil
            }

            // An image shown from its thumbnail, or without one, is replaced
            // by the full image once it loads.
            guard attachment.base64 == nil || attachment.shouldLoadGIF, let loadFullImage else {
                failed = decodedImage == nil
                return
            }
            let loadedKey = "attachment-loaded-\(attachment.id)"
            if let cached = Base64ImageDecoder.cachedImage(for: loadedKey) {
                decodedImage = cached
                return
            }
            let data = await loadFullImage(attachment)
            guard !Task.isCancelled else { return }
            if let data, let image = await Base64ImageDecoder.decode(data: data, cacheKey: loadedKey) {
                decodedImage = image
            } else {
                failed = decodedImage == nil
            }
        }
    }

    private var panWhenZoomed: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func resetPan() {
        offset = .zero
        lastOffset = .zero
    }
}
