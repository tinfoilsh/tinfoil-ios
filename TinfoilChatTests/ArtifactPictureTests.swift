import Foundation
import Testing
import UIKit
@testable import TinfoilChat

@Suite("Artifact Kind Tests")
struct ArtifactKindTests {
    private func validationError(_ arguments: String) -> GenUIArgumentValidationError? {
        GenUIArgumentValidator.validationError(rawArgs: Data(arguments.utf8), widget: ArtifactPreviewWidget())
    }

    @Test("Pictures, diagrams and code files draw their cards")
    func newKindsDraw() throws {
        let sources = [
            #"{"type":"svg","svg":"<svg viewBox=\"0 0 1 1\"/>"}"#: ArtifactPreviewWidget.SourceKind.svg,
            #"{"type":"mermaid","mermaid":"flowchart TD\n  A --> B"}"#: .mermaid,
            #"{"type":"code","code":"print(1)","language":"python","filename":"one.py"}"#: .code,
        ]
        for (source, kind) in sources {
            let arguments = #"{"title":"Kind","source":\#(source)}"#
            #expect(validationError(arguments) == nil, "\(source)")
            let args = try JSONDecoder().decode(ArtifactPreviewWidget.Args.self, from: Data(arguments.utf8))
            #expect(args.source.type == kind)
        }
    }

    @Test("An artifact of a kind this version does not know still draws its card")
    func unknownKindDraws() throws {
        let arguments = #"{"title":"Floor plan","source":{"type":"cad","cad":"SOLID"}}"#
        #expect(validationError(arguments) == nil)
        let args = try JSONDecoder().decode(ArtifactPreviewWidget.Args.self, from: Data(arguments.utf8))
        #expect(args.source.type == nil)
    }

    @Test("A code file is fenced so its own fences stay code, in a language a fence can name")
    func fencesCode() {
        let code = "Write:\n```swift\nlet a = 1\n```"
        #expect(ArtifactDetailSheet.fencedCode(code, language: "markdown") == "````markdown\n\(code)\n````")
        #expect(ArtifactDetailSheet.fencedCode("a", language: "c++ ```") == "```\na\n```")
    }

    @Test("Builds downloadable payloads with matching filenames and extensions")
    func downloadablePayloads() throws {
        let cases: [(String, String, String)] = [
            (##"{"title":"Q4 Report","source":{"type":"markdown","markdown":"# Summary"}}"##, "Q4-Report.md", "# Summary"),
            (#"{"title":"notes.md","source":{"type":"markdown","markdown":"hello"}}"#, "notes.md", "hello"),
            (#"{"title":"Dashboard","source":{"type":"html","html":"<h1>Hi</h1>"}}"#, "Dashboard.html", "<h1>Hi</h1>"),
            (#"{"title":"Chart","source":{"type":"svg","svg":"<svg/>"}}"#, "Chart.svg", "<svg/>"),
            (#"{"title":"Flow","source":{"type":"mermaid","mermaid":"graph TD"}}"#, "Flow.mmd", "graph TD"),
            (#"{"title":"Parser","source":{"type":"code","language":"python","filename":"dir/parse.py","code":"print(1)"}}"#, "parse.py", "print(1)"),
            (#"{"title":"Script","source":{"type":"code","language":"swift","code":"let x = 1"}}"#, "Script.swift", "let x = 1"),
            (#"{"title":"Docs","source":{"type":"url","url":"https://docs.tinfoil.sh"}}"#, "Docs.url.txt", "https://docs.tinfoil.sh"),
        ]
        for (raw, expectedName, expectedText) in cases {
            let args = try JSONDecoder().decode(ArtifactPreviewWidget.Args.self, from: Data(raw.utf8))
            let payload = try #require(args.downloadablePayload(), "\(raw)")
            #expect(payload.filename == expectedName)
            #expect(String(decoding: payload.data, as: UTF8.self) == expectedText)
        }
        let unknown = try JSONDecoder().decode(
            ArtifactPreviewWidget.Args.self,
            from: Data(#"{"title":"Model","source":{"type":"cad","cad":"SOLID"}}"#.utf8)
        )
        #expect(unknown.downloadablePayload() == nil)
    }
}

/// The time limits leave room for WebKit's first start in a simulator that
/// has just booted.
@Suite("Artifact Picture Tests", .serialized)
@MainActor
struct ArtifactPictureTests {
    private let renderer = ArtifactPictureRenderer.shared

    private func middleColor(of image: UIImage) throws -> [UInt8] {
        let cgImage = try #require(image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        context.draw(cgImage, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
        return pixel
    }

    @Test("Draws an SVG at its shape, fitted to the card", .timeLimit(.minutes(3)))
    func drawsSVG() async throws {
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100"><rect width="200" height="100" fill="#ff0000"/></svg>"##
        let picture = try await renderer.picture(kind: .svg, source: svg, isDarkMode: false)
        let image = try #require(picture.image)

        #expect(image.size == CGSize(width: Constants.Artifacts.pictureMaxWidth, height: Constants.Artifacts.pictureMaxWidth / 2))
        #expect(try middleColor(of: image) == [255, 0, 0, 255])
    }

    @Test("Draws an SVG written as a page holds it, which XML does not read", .timeLimit(.minutes(3)))
    func drawsLenientSVG() async throws {
        let svg = ##"<svg viewBox="0 0 40 20"><rect width="40" height="20" fill="#0000ff"/><text y="10">a&nbsp;b</text></svg>"##
        let picture = try await renderer.picture(kind: .svg, source: svg, isDarkMode: false)

        #expect(try middleColor(of: try #require(picture.image)) == [0, 0, 255, 255])
    }

    @Test("Draws a Mermaid diagram with its labels", .timeLimit(.minutes(3)))
    func drawsMermaid() async throws {
        let picture = try await renderer.picture(kind: .mermaid, source: "flowchart LR\n  Alpha --> Beta", isDarkMode: true)

        #expect(picture.svg.contains("Alpha"))
        #expect(picture.svg.contains("Beta"))
        #expect(picture.image != nil)
    }

    @Test("Refuses a source that draws no picture, and keeps the refusal", .timeLimit(.minutes(3)))
    func refusesNonPicture() async {
        await #expect(throws: (any Error).self) {
            try await renderer.picture(kind: .svg, source: "Not a picture", isDarkMode: false)
        }
        guard case .failure? = renderer.cached(kind: .svg, source: "Not a picture", isDarkMode: false) else {
            Issue.record("The refusal was not kept, so its card waits for it again")
            return
        }
        await #expect(throws: (any Error).self) {
            try await renderer.picture(kind: .mermaid, source: "not a diagram ->", isDarkMode: false)
        }
    }
}
