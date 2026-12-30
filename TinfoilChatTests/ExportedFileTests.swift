import Combine
import Foundation
import QuickLook
import SwiftUI
import Testing
import UIKit
@testable import TinfoilChat

@MainActor
private final class ShownFile: ObservableObject {
    @Published var file: ExportedFile?
}

private struct QuickLookHost: View {
    @ObservedObject var shown: ShownFile

    var body: some View {
        Color.clear.quickLook(for: $shown.file)
    }
}

@Suite("Exported file")
struct ExportedFileTests {
    private static func exportsDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportedFileTests-\(UUID().uuidString)", isDirectory: true)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1)))
    func macDownloadPresentsDocumentPickerAndCleansUpOnDismissal() async throws {
        let exports = Self.exportsDirectory()
        defer { try? FileManager.default.removeItem(at: exports) }
        let data = Data("# Summary".utf8)
        let file = try ExportedFile.write(data, named: "Report.md", in: exports)
        var pending: ExportedFile? = file
        let binding = Binding(get: { pending }, set: { pending = $0 })
        let host = UIHostingController(rootView: Color.clear.downloadSheet(for: binding, isOnMac: true))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        while host.presentedViewController?.viewIfLoaded?.window == nil {
            try Task.checkCancellation()
            await Task.yield()
        }
        let sheet = try #require(host.presentedViewController)
        #expect(sheet is UIDocumentPickerViewController || sheet.children.contains { $0 is UIDocumentPickerViewController })
        #expect(try Data(contentsOf: file.url) == data)

        host.dismiss(animated: false)
        while FileManager.default.fileExists(atPath: file.url.path) {
            try Task.checkCancellation()
            await Task.yield()
        }
        #expect(pending == nil)
        #expect(!FileManager.default.fileExists(atPath: file.url.deletingLastPathComponent().path))
    }

    @MainActor
    @Test(.timeLimit(.minutes(1)))
    func quickLookShowsTheFileAndRemovesItOnceItIsNoLongerShown() async throws {
        let exports = Self.exportsDirectory()
        defer { try? FileManager.default.removeItem(at: exports) }
        let file = try ExportedFile.write(Data("name,total\nrent,1200".utf8), named: "budget.csv", in: exports)
        let shown = ShownFile()
        let host = UIHostingController(rootView: QuickLookHost(shown: shown))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        shown.file = file
        while host.presentedViewController?.viewIfLoaded?.window == nil {
            try Task.checkCancellation()
            await Task.yield()
        }
        let preview = try #require(host.presentedViewController)
        #expect(Self.holdsQuickLook(preview))
        #expect(FileManager.default.fileExists(atPath: file.url.path))

        // As closing the preview, or leaving the chat it was opened from, does.
        shown.file = nil
        while FileManager.default.fileExists(atPath: file.url.path) {
            try Task.checkCancellation()
            await Task.yield()
        }
        #expect(!FileManager.default.fileExists(atPath: file.url.deletingLastPathComponent().path))
    }

    @MainActor
    private static func holdsQuickLook(_ controller: UIViewController) -> Bool {
        controller is QLPreviewController || controller.children.contains { holdsQuickLook($0) }
    }

    @Test func writesEachFileUnderItsNameInADirectoryOfItsOwn() throws {
        let exports = Self.exportsDirectory()
        defer { try? FileManager.default.removeItem(at: exports) }
        let data = Data([1, 2, 3])

        let first = try ExportedFile.write(data, named: "Report (final).pdf", in: exports)
        let second = try ExportedFile.write(data, named: "Report (final).pdf", in: exports)

        #expect(first.url.lastPathComponent == "Report (final).pdf")
        #expect(try Data(contentsOf: first.url) == data)
        #expect(first.url.deletingLastPathComponent() != second.url.deletingLastPathComponent())

        first.remove()
        #expect(!FileManager.default.fileExists(atPath: first.url.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: second.url.path))

        try ExportedFile.removeAll(in: exports)
        #expect(!FileManager.default.fileExists(atPath: exports.path))
        try ExportedFile.removeAll(in: exports)
    }

    @Test func aNameCannotPlaceItsFileOutsideItsDirectory() throws {
        #expect(ExportedFile.fileName("../../secrets.txt") == "secrets.txt")
        #expect(ExportedFile.fileName("folder/notes.md") == "notes.md")
        for name in ["", ".", "..", "/", "folder/.."] {
            #expect(ExportedFile.fileName(name) == "Untitled")
        }

        let exports = Self.exportsDirectory()
        defer { try? FileManager.default.removeItem(at: exports) }
        let file = try ExportedFile.write(Data([1]), named: "../escaped.txt", in: exports)
        #expect(file.url.lastPathComponent == "escaped.txt")
        #expect(file.url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == exports.standardizedFileURL)
    }
}
