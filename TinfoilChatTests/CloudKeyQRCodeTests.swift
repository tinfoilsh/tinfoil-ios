import CoreImage
import Foundation
import Testing
import UIKit
@testable import TinfoilChat

/// The cloud key's QR code holds the key as Copy gives it and nothing else,
/// which another device's scanner reads back as the same key.
@MainActor
@Suite("The cloud key's QR code")
struct CloudKeyQRCodeTests {
    @Test func theCodeHoldsOnlyTheKeyAndReadsBackAsTheSameKey() throws {
        let bytes = Data((0..<32).map(UInt8.init))
        let key = EncryptionService.shared.encodeKeyFromBytes(bytes)

        let image = try #require(QRCodeImage.makeImage(value: CloudKeyQRCode.text(for: key)))
        let scanned = try #require(read(image))

        #expect(scanned == key)
        #expect(try EncryptionService.shared.getAlternativeKeyBytes(scanned) == bytes)
    }

    /// The text a camera reads from `image`, drawn large enough to be read.
    private func read(_ image: UIImage) -> String? {
        guard let code = CIImage(image: image)?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: code).first as? CIQRCodeFeature)?.messageString
    }
}
