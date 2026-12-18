import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import TinfoilChat

@Suite("Harness uploads")
struct HarnessUploadsTests {
    private static let images = Components.Schemas.FileGroup(accept: [".png"], maxBytes: 10_000_000, imageMaxSide: 100)

    private static func png(side: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { context in
            UIColor.red.withAlphaComponent(0.5).setFill()
            context.fill(CGRect(x: 0, y: 0, width: side / 2, height: side / 2))
        }
    }

    @Test func anImageThatFitsUploadsAsItIs() async throws {
        let original = Self.png(side: 50)
        let prepared = try await HarnessUploads.prepare(original, fileName: "a.png", mimeType: "image/png", groups: [Self.images])
        #expect(prepared.data == original)
        #expect(prepared.mimeType == "image/png")
    }

    @Test func anImageLargerThanItsGroupTakesIsScaledDown() async throws {
        let prepared = try await HarnessUploads.prepare(Self.png(side: 400), fileName: "a.png", mimeType: "image/png", groups: [Self.images])
        #expect(prepared.mimeType == "image/jpeg")
        let image = try #require(UIImage(data: prepared.data))
        #expect(max(image.size.width * image.scale, image.size.height * image.scale) == 100)
    }

    @Test func aDeviceChatLooksUpTheGIFEvenWhenTheUploadWasResized() async throws {
        let gif = try Self.encoded(.gif, side: 200)
        let prepared = try await HarnessUploads.prepare(gif, fileName: "Photo.GIF", mimeType: "image/gif", groups: Self.harnessGroups)
        #expect(prepared.mimeType == "image/jpeg")
        let image = ChatViewMapping.attachment(Components.Schemas.AttachmentView(
            id: "att_resized", kind: .init(value1: .image), fileName: prepared.fileName, mimeType: prepared.mimeType
        ))
        #expect(image.shouldLoadGIF)
    }

    /// The groups the harness offers: text, and the image types it decodes.
    private static let harnessGroups = [
        Components.Schemas.FileGroup(accept: [".txt", ".md"], maxBytes: 10_000),
        Components.Schemas.FileGroup(accept: [".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".tiff", ".tif"], maxBytes: 10_000_000, imageMaxSide: 100),
    ]

    private static func encoded(_ type: UTType, side: CGFloat) throws -> Data {
        try encoded(type, width: side, height: side)
    }

    private static func encoded(_ type: UTType, width: CGFloat, height: CGFloat) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = try #require(UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        }.cgImage)
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func aPhotoOfATypeTheHarnessCannotDecodeUploadsAsAJPEG() async throws {
        let heic = try Self.encoded(.heic, side: 50)
        #expect(HarnessUploads.imageType(of: heic) == .heic)
        // The photo picker names every photo a JPEG, and another app may
        // share one under any name.
        for (name, uploaded) in [("IMG_0001.HEIC", "IMG_0001.jpg"), ("Photo.jpg", "Photo.jpg"), ("shared image", "shared image.jpg")] {
            let prepared = try await HarnessUploads.prepare(heic, fileName: name, mimeType: "image/heic", groups: Self.harnessGroups)
            #expect(prepared.fileName == uploaded)
            #expect(prepared.mimeType == "image/jpeg")
            let original = try #require(try HarnessUploads.originalPhoto(heic, named: name, prepared: prepared, groups: Self.harnessGroups, enabled: true))
            #expect(original.data == heic && original.fileName == name)
            let form = MultipartForm(fields: [:], file: prepared.data, fileName: prepared.fileName, mimeType: prepared.mimeType, original: original)
            let preview = try #require(form.body.range(of: prepared.data))
            let source = try #require(form.body.range(of: heic))
            #expect(preview.upperBound < source.lowerBound)
            #expect(HarnessUploads.imageType(of: prepared.data) == .jpeg)
            let image = try #require(UIImage(data: prepared.data))
            #expect(image.size == CGSize(width: 50, height: 50))
        }
    }

    private static let imageTypes = [".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".tiff", ".tif"]
    /// The image group a harness that keeps long images legible offers: it
    /// bounds an image's shorter and longer sides apart.
    private static let longImages = Components.Schemas.FileGroup(accept: imageTypes, maxBytes: 10_000_000, imageMaxSide: 1536, imageMaxLongSide: 11616)
    /// The image group an older harness offers: it bounds an image's longest
    /// side.
    private static let olderImages = Components.Schemas.FileGroup(accept: imageTypes, maxBytes: 10_000_000, imageMaxSide: 1536)

    private static func pixelSize(of data: Data) throws -> CGSize {
        let image = try #require(UIImage(data: data))
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    @Test func aLongScreenshotThatFitsItsGroupUploadsAsItIs() async throws {
        let screenshot = try Self.encoded(.png, width: 1000, height: 8000)
        let prepared = try await HarnessUploads.prepare(screenshot, fileName: "Screenshot.png", mimeType: "image/png", groups: [Self.longImages])
        #expect(prepared.data == screenshot)
        #expect(prepared.mimeType == "image/png")
    }

    @Test func aLongImageWiderThanItsGroupTakesIsScaledToItsShorterSideBound() async throws {
        // 2500 wide scales to 1535.99... in floating point, not the bound.
        for (width, height) in [(3000, 12000), (2500, 10000)] {
            let page = try Self.encoded(.png, width: CGFloat(width), height: CGFloat(height))
            let prepared = try await HarnessUploads.prepare(page, fileName: "Page.png", mimeType: "image/png", groups: [Self.longImages])
            #expect(prepared.mimeType == "image/jpeg")
            #expect(try Self.pixelSize(of: prepared.data) == CGSize(width: 1536, height: 6144))
        }
    }

    @Test func aThinImageLongerThanItsGroupTakesIsScaledToItsLongerSideBound() async throws {
        for (width, uploadedWidth) in [(20, 9), (1, 1)] {
            let strip = try Self.encoded(.png, width: CGFloat(width), height: 24000)
            let prepared = try await HarnessUploads.prepare(strip, fileName: "Strip.png", mimeType: "image/png", groups: [Self.longImages])
            #expect(try Self.pixelSize(of: prepared.data) == CGSize(width: uploadedWidth, height: 11616))
        }
    }

    @Test func aPhotoIsScaledToItsShorterSideBound() async throws {
        let photo = try Self.encoded(.png, width: 4032, height: 3024)
        let prepared = try await HarnessUploads.prepare(photo, fileName: "Photo.png", mimeType: "image/png", groups: [Self.longImages])
        #expect(try Self.pixelSize(of: prepared.data) == CGSize(width: 2048, height: 1536))
    }

    @Test func anOlderHarnessGroupBoundsAnImagesLongestSide() async throws {
        let photo = try Self.encoded(.png, width: 4032, height: 3024)
        let prepared = try await HarnessUploads.prepare(photo, fileName: "Photo.png", mimeType: "image/png", groups: [Self.olderImages])
        #expect(try Self.pixelSize(of: prepared.data) == CGSize(width: 1536, height: 1152))
    }

    @Test func aPhotoOfATypeTheHarnessCannotDecodeConvertsAtTheSizeItsGroupTakes() async throws {
        for (width, height, uploaded) in [(4032, 3024, CGSize(width: 2048, height: 1536)), (1000, 3000, CGSize(width: 1000, height: 3000))] {
            let heic = try Self.encoded(.heic, width: CGFloat(width), height: CGFloat(height))
            let prepared = try await HarnessUploads.prepare(heic, fileName: "IMG_0001.HEIC", mimeType: "image/heic", groups: [Self.longImages])
            #expect(prepared.fileName == "IMG_0001.jpg")
            #expect(HarnessUploads.imageType(of: prepared.data) == .jpeg)
            #expect(try Self.pixelSize(of: prepared.data) == uploaded)
        }
    }

    @Test func anImageTheHarnessDecodesKeepsItsBytesUnderANameForItsType() async throws {
        let png = Self.png(side: 50)
        let misnamed = try await HarnessUploads.prepare(png, fileName: "Photo.jpg", mimeType: "image/jpeg", groups: Self.harnessGroups)
        #expect(misnamed.data == png)
        #expect(misnamed.fileName == "Photo.jpg")
        #expect(misnamed.mimeType == "image/png")
        let unnamed = try await HarnessUploads.prepare(png, fileName: "image", mimeType: "application/octet-stream", groups: Self.harnessGroups)
        #expect(unnamed.data == png)
        #expect(unnamed.fileName == "image.png")
    }

    @Test func aFileUploadsAsAnImageByItsBytesOrByANameTheHarnessReadsOneFrom() {
        let notes = Data("# Notes".utf8)
        #expect(HarnessUploads.isImage(Self.png(side: 10), fileName: "scan", groups: Self.harnessGroups))
        #expect(HarnessUploads.isImage(notes, fileName: "Photo.PNG", groups: Self.harnessGroups))
        #expect(!HarnessUploads.isImage(notes, fileName: "notes.md", groups: Self.harnessGroups))
        #expect(!HarnessUploads.isImage(notes, fileName: "report.pdf", groups: Self.harnessGroups))
    }

    @Test func aFileThatIsNoImageUploadsAsItIs() async throws {
        let notes = Data("# Notes".utf8)
        let prepared = try await HarnessUploads.prepare(notes, fileName: "notes.md", mimeType: "text/markdown", groups: Self.harnessGroups)
        #expect(prepared.data == notes)
        #expect(prepared.fileName == "notes.md")
        #expect(prepared.mimeType == "text/markdown")
    }
}
