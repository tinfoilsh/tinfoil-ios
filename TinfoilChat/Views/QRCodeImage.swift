import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// `value` drawn as a QR code on white, which a screen reader calls
/// `label`, and `loadingLabel` while the code is drawn.
struct QRCodeImage: View {
    let value: String
    let label: String
    let loadingLabel: String
    @State private var image: UIImage?

    private static let context = CIContext()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 180, height: 180)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel(label)
            } else {
                ProgressView()
                    .accessibilityLabel(loadingLabel)
            }
        }
        .task(id: value) {
            image = Self.makeImage(value: value)
        }
    }

    static func makeImage(value: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = Constants.Security.qrCodeCorrectionLevel
        guard let outputImage = filter.outputImage else { return nil }
        guard let cgImage = context.createCGImage(outputImage, from: outputImage.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
