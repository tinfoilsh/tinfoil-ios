import Foundation
import SwiftUI
import Testing
import UIKit
@testable import TinfoilChat

@MainActor
struct DevicePrivacyTests {
    private enum Snapshot {
        static let size = CGSize(width: 390, height: 844)
        static let scale: CGFloat = 2
        static let channelCount = 4
        static let bitsPerComponent = 8
        static let fullChannel = 255.0
        static let cornerInset = 40
        static let paddingSampleRowOffset = 8
        static let minimumButtonRows = 24
        static let minimumLabelColumns = 60
        static let expectedBands = 2
        static let luminanceOffset = 0.05
        static let redLuminanceWeight = 0.2126
        static let greenLuminanceWeight = 0.7152
        static let blueLuminanceWeight = 0.0722
        static let srgbLinearThreshold = 0.04045
        static let srgbLowDivisor = 12.92
        static let srgbOffset = 0.055
        static let srgbDivisor = 1.055
        static let srgbExponent = 2.4
        static let identicalContrast = 1.0
        static let minimumEnabledTextContrast = 4.5
        static let minimumDisabledTextContrast = 1.5
    }

    @Test
    func lockRequiresAuthenticationAcrossLaunchesAndBackgrounds() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var replies: [@MainActor (Bool, Error?) -> Void] = []
        func makeLock() -> AppLock {
            AppLock(defaults: defaults) { _, _, finish in replies.append(finish) }
        }
        let lock = makeLock()
        #expect(!lock.locked && !lock.enabled)
        lock.setEnabled(true)
        replies.removeFirst()(false, nil)
        #expect(!makeLock().enabled)
        lock.setEnabled(true)
        replies.removeFirst()(true, nil)
        #expect(lock.enabled && !lock.locked)
        let restarted = makeLock()
        #expect(restarted.locked && !restarted.hasOpened)
        restarted.activate()
        restarted.activate()
        #expect(replies.count == 1)
        replies.removeFirst()(false, nil)
        restarted.activate()
        #expect(restarted.locked && replies.isEmpty)
        restarted.unlock()
        restarted.background()
        restarted.activate()
        replies.removeFirst()(true, nil)
        #expect(restarted.locked)
        replies.removeFirst()(true, nil)
        #expect(!restarted.locked && restarted.hasOpened)
        restarted.setEnabled(false)
        restarted.background()
        replies.removeFirst()(true, nil)
        #expect(restarted.locked && makeLock().enabled)
        restarted.activate()
        replies.removeFirst()(true, nil)
        restarted.setEnabled(false)
        replies.removeFirst()(true, nil)
        #expect(!makeLock().enabled)
    }

    @Test
    func blockedShortcutsNeverReachTheChatQueue() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: Constants.StorageKeys.Settings.blockAppIntents)
        let before = AppIntentCoordinator.shared.pendingActions
        #expect(throws: ShortcutPrivacyError.blocked) {
            try runShortcut(.askQuestion("Private question"), defaults: defaults)
        }
        #expect(AppIntentCoordinator.shared.pendingActions == before)
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark], [false, true])
    func unlockButtonLabelContrastsWithItsFill(
        style: UIUserInterfaceStyle,
        authenticating: Bool
    ) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: Constants.StorageKeys.Settings.appLock)
        let lock = AppLock(defaults: defaults) { _, _, _ in }
        if authenticating { lock.unlock() }
        #expect(lock.locked && lock.authenticating == authenticating)

        let image = try renderCover(lock: lock, style: style)
        let contrast = try unlockButtonTextContrast(in: image)
        let minimum = authenticating
            ? Snapshot.minimumDisabledTextContrast
            : Snapshot.minimumEnabledTextContrast
        #expect(contrast >= minimum, "style=\(style.rawValue) authenticating=\(authenticating) contrast=\(contrast)")
    }

    private func renderCover(lock: AppLock, style: UIUserInterfaceStyle) throws -> CGImage {
        let host = UIHostingController(rootView: PrivacyCoverView(lock: lock))
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousKey = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Snapshot.size)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.isHidden = false
        window.makeKey()
        defer {
            window.isHidden = true
            previousKey?.makeKey()
        }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = Snapshot.scale
        let rendered = UIGraphicsImageRenderer(size: Snapshot.size, format: format).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        return try #require(rendered.cgImage)
    }

    private func unlockButtonTextContrast(in image: CGImage) throws -> Double {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * Snapshot.channelCount)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: Snapshot.bitsPerComponent,
                bytesPerRow: width * Snapshot.channelCount,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        func rgb(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
            let offset = (y * width + x) * Snapshot.channelCount
            return (pixels[offset], pixels[offset + 1], pixels[offset + 2])
        }

        let background = rgb(0, 0)
        var bands: [ClosedRange<Int>] = []
        var bandStart: Int?
        for y in 0..<height {
            let hasForeground = (0..<width).contains { rgb($0, y) != background }
            if hasForeground {
                if bandStart == nil { bandStart = y }
            } else if let start = bandStart {
                bands.append(start...(y - 1))
                bandStart = nil
            }
        }
        if let start = bandStart { bands.append(start...(height - 1)) }

        let buttonRows = try #require(bands.last { $0.count >= Snapshot.minimumButtonRows })
        try #require(bands.count >= Snapshot.expectedBands)

        var minX = width
        var maxX = 0
        for y in buttonRows {
            for x in 0..<width where rgb(x, y) != background {
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
        }
        try #require(minX + Snapshot.cornerInset <= maxX - Snapshot.cornerInset)
        try #require(
            buttonRows.lowerBound + Snapshot.paddingSampleRowOffset
                <= buttonRows.upperBound - Snapshot.paddingSampleRowOffset
        )
        let innerColumns = (minX + Snapshot.cornerInset)...(maxX - Snapshot.cornerInset)
        let innerRows = (buttonRows.lowerBound + Snapshot.paddingSampleRowOffset)...(buttonRows.upperBound - Snapshot.paddingSampleRowOffset)
        let fillLuminance = luminance(rgb((minX + maxX) / 2, innerRows.lowerBound))

        // Each glyph column's core stroke pixel avoids anti-aliased edge
        // blending; requiring minimumLabelColumns contrasting columns ensures
        // the full label renders rather than a stray pixel.
        let columnContrasts = innerColumns.map { x in
            innerRows.reduce(Snapshot.identicalContrast) { best, y in
                let pixelLuminance = luminance(rgb(x, y))
                let lighter = max(fillLuminance, pixelLuminance)
                let darker = min(fillLuminance, pixelLuminance)
                let ratio = (lighter + Snapshot.luminanceOffset) / (darker + Snapshot.luminanceOffset)
                return max(best, ratio)
            }
        }.sorted(by: >)
        try #require(columnContrasts.count >= Snapshot.minimumLabelColumns)
        return columnContrasts[Snapshot.minimumLabelColumns - 1]
    }

    private func luminance(_ pixel: (UInt8, UInt8, UInt8)) -> Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / Snapshot.fullChannel
            if value <= Snapshot.srgbLinearThreshold {
                return value / Snapshot.srgbLowDivisor
            }
            return pow((value + Snapshot.srgbOffset) / Snapshot.srgbDivisor, Snapshot.srgbExponent)
        }
        return Snapshot.redLuminanceWeight * linear(pixel.0)
            + Snapshot.greenLuminanceWeight * linear(pixel.1)
            + Snapshot.blueLuminanceWeight * linear(pixel.2)
    }
}
