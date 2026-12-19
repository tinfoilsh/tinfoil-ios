import ImageIO
import SwiftUI

/// Bounds the GIF canvas pixels that animate at once. ImageIO keeps several
/// canvas-sized buffers for each GIF it plays, so its memory and CPU grow
/// with the canvases playing rather than with the files' sizes.
final class GIFPlaybackBudget: @unchecked Sendable {
    static let shared = GIFPlaybackBudget(pixels: Constants.Metadata.gifPlaybackPixelBudget)

    /// Pixels held for one animation until the reservation is released.
    final class Reservation: @unchecked Sendable {
        let pixels: Int
        private let budget: GIFPlaybackBudget

        fileprivate init(pixels: Int, budget: GIFPlaybackBudget) {
            self.pixels = pixels
            self.budget = budget
        }

        deinit { budget.release(pixels) }
    }

    private struct Waiter {
        let id: UInt64
        let pixels: Int
        let continuation: CheckedContinuation<Reservation?, Never>
    }

    let capacity: Int
    private let lock = NSLock()
    private var unreserved: Int
    private var waiters: [Waiter] = []
    private var lastWaiterId: UInt64 = 0

    init(pixels: Int) {
        capacity = pixels
        unreserved = pixels
    }

    var available: Int { lock.withLock { unreserved } }
    var waiting: Int { lock.withLock { waiters.count } }

    /// Holds `pixels` once they fit beside the animations playing. A canvas
    /// larger than the whole budget never fits, and a canceled wait holds
    /// nothing: both return nil.
    func reserve(_ pixels: Int) async -> Reservation? {
        guard pixels > 0, pixels <= capacity else { return nil }
        let id = lock.withLock {
            lastWaiterId += 1
            return lastWaiterId
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let granted: Bool? = lock.withLock {
                    if Task.isCancelled { return nil }
                    if pixels <= unreserved {
                        unreserved -= pixels
                        return true
                    }
                    waiters.append(Waiter(id: id, pixels: pixels, continuation: continuation))
                    return false
                }
                switch granted {
                case true?: continuation.resume(returning: Reservation(pixels: pixels, budget: self))
                case nil: continuation.resume(returning: nil)
                case false?: break
                }
            }
        } onCancel: {
            let canceled: Waiter? = lock.withLock {
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index)
            }
            canceled?.continuation.resume(returning: nil)
        }
    }

    /// Returns pixels and starts, in the order they asked, the waiting
    /// animations that now fit.
    private func release(_ pixels: Int) {
        let granted: [Waiter] = lock.withLock {
            unreserved += pixels
            var granted: [Waiter] = []
            var remaining: [Waiter] = []
            for waiter in waiters {
                if waiter.pixels <= unreserved {
                    unreserved -= waiter.pixels
                    granted.append(waiter)
                } else {
                    remaining.append(waiter)
                }
            }
            waiters = remaining
            return granted
        }
        for waiter in granted {
            waiter.continuation.resume(returning: Reservation(pixels: waiter.pixels, budget: self))
        }
    }
}

enum GIFPlayback {
    /// The frames of an animated GIF as ImageIO plays them, once its canvas
    /// fits the budget. Data that is not an animated GIF, or whose canvas
    /// alone exceeds the budget, has none.
    static func frames(in data: Data, budget: GIFPlaybackBudget = .shared) -> AsyncStream<CGImage> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let start = Task {
                guard let pixels = canvasPixels(of: data),
                      let reservation = await budget.reserve(pixels),
                      !Task.isCancelled else {
                    continuation.finish()
                    return
                }
                // ImageIO schedules frames using the file's delays and loop count.
                // Canceling the view task terminates the stream, which stops
                // decoding at the next frame. The block holds the reservation,
                // so the pixels free only once ImageIO lets go of it.
                let status = CGAnimateImageDataWithBlock(data as CFData, nil) { _, frame, stop in
                    withExtendedLifetime(reservation) {
                        if case .terminated = continuation.yield(frame) {
                            stop.pointee = true
                        }
                    }
                }
                if status != noErr { continuation.finish() }
            }
            continuation.onTermination = { _ in start.cancel() }
        }
    }

    /// The pixels of the canvas a GIF animates on, or nil for data that is
    /// not a GIF of several frames.
    static func canvasPixels(of data: Data) -> Int? {
        guard data.starts(with: Constants.Metadata.gifHeader),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 1,
              let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
              let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any],
              let width = gif[kCGImagePropertyGIFCanvasPixelWidth] as? Int,
              let height = gif[kCGImagePropertyGIFCanvasPixelHeight] as? Int else { return nil }
        return width * height
    }
}

struct ChatImage: View {
    let poster: UIImage
    let data: Data?
    let contentMode: ContentMode
    @Environment(\.accessibilityPlayAnimatedImages) private var playsAnimatedImages
    @State private var frame: UIImage?

    var body: some View {
        Image(uiImage: frame ?? poster)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .task(id: playsAnimatedImages ? data : nil) {
                frame = nil
                guard playsAnimatedImages, let data else { return }
                for await next in GIFPlayback.frames(in: data) {
                    guard !Task.isCancelled else { return }
                    frame = UIImage(cgImage: next)
                }
            }
    }
}
