import Foundation
import Testing
@testable import TinfoilChat

struct FilePreviewClassifierTests {
    @Test func thumbnailTakesPrecedenceOverText() {
        let kind = FilePreviewClassifier.kind(
            filename: "notes.txt",
            hasThumbnail: true,
            textContent: "some text"
        )
        #expect(kind == .image)
    }

    @Test func plainTextDocumentsRenderAsText() {
        #expect(FilePreviewClassifier.kind(filename: "notes.md", hasThumbnail: false, textContent: "# Title") == .text)
        #expect(FilePreviewClassifier.kind(filename: "main.swift", hasThumbnail: false, textContent: "let x = 1") == .text)
    }

    @Test func binaryOrEmptyDocumentsFallBackToIcon() {
        #expect(FilePreviewClassifier.kind(filename: "report.pdf", hasThumbnail: false, textContent: "Extracted") == .icon)
        #expect(FilePreviewClassifier.kind(filename: "notes.txt", hasThumbnail: false, textContent: "   \n") == .icon)
        #expect(FilePreviewClassifier.kind(filename: "photo.png", hasThumbnail: false, textContent: "A description") == .icon)
    }

    @Test func filesDrawnFromTheirOwnBytesOpenInTheApp() {
        for name in ["report.pdf", "REPORT.PDF", "data.csv", "notes.txt", "result.json", "run.log", "chart.png", "scan.tiff"] {
            #expect(FilePreviewClassifier.opensInApp(name), "\(name)")
        }
    }

    @Test func filesThatCanNameOtherHostsOnlyDownload() {
        for name in ["page.html", "notes.md", "logo.svg", "letter.docx", "sheet.xlsx", "slides.pptx", "feed.xml", "archive.zip", "report", "pdf"] {
            #expect(!FilePreviewClassifier.opensInApp(name), "\(name)")
        }
    }

    @Test func anAttachmentOpensInTheAppOnlyWithTheFileTheChatServiceKeeps() {
        var attachment = Attachment(type: .document, fileName: "report.pdf")
        #expect(!attachment.opensInApp)

        attachment.hasOriginalFile = true
        #expect(attachment.opensInApp)

        attachment.originalFileName = "report.docx"
        #expect(!attachment.opensInApp)
    }

    @Test func excerptNormalizesLineEndingsAndTruncates() {
        #expect(FilePreviewClassifier.excerpt("a\r\nb\rc") == "a\nb\nc")

        let manyLines = (0..<100).map { "line \($0)" }.joined(separator: "\n")
        let excerptLines = FilePreviewClassifier.excerpt(manyLines).split(separator: "\n")
        #expect(excerptLines.count == Constants.FilePreview.textMaxLines)

        let longLine = String(repeating: "x", count: 5_000)
        #expect(FilePreviewClassifier.excerpt(longLine).count == Constants.FilePreview.textMaxCharacters)
    }
}
