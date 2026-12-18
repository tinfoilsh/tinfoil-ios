import ImageIO
import SwiftUI

enum GIFPlayback {
    static func frames(in data: Data) -> AsyncStream<CGImage> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard data.starts(with: Constants.Metadata.gifHeader) else {
                continuation.finish()
                return
            }
            // ImageIO schedules frames using the file's delays and loop count.
            // Canceling the view task terminates the stream and stops decoding.
            let status = CGAnimateImageDataWithBlock(data as CFData, nil) { _, frame, stop in
                if case .terminated = continuation.yield(frame) {
                    stop.pointee = true
                }
            }
            if status != noErr { continuation.finish() }
        }
    }
}

struct ChatImage: View {
    let poster: UIImage
    let data: Data?
    let contentMode: ContentMode
    @State private var frame: UIImage?

    var body: some View {
        Image(uiImage: frame ?? poster)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .task(id: data) {
                frame = nil
                guard let data else { return }
                for await next in GIFPlayback.frames(in: data) {
                    guard !Task.isCancelled else { return }
                    frame = UIImage(cgImage: next)
                }
            }
    }
}
