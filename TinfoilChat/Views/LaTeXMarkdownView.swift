//
//  LaTeXMarkdownView.swift
//  TinfoilChat
//
//  Created on 09/01/25.
//  Copyright © 2025 Tinfoil. All rights reserved.
//

import SwiftUI
import Textual
import SwiftMath
import UIKit
import TinfoilIcons

/// Resolves a citation's favicon bytes from the attested metadata enclave so citation chips never
/// reach an external icon host directly.
private let citationFaviconData: @Sendable (URL) async -> Data? = { url in
    try? await LinkMetadataService.shared.favicon(for: url.absoluteString)
}

/// Fades in the text a streaming reply adds at each redraw.
private let streamingTextReveal = TextReveal(
    duration: Constants.Streaming.textFadeDuration,
    spread: Constants.Streaming.uiUpdateInterval
)

/// Renders markdown through `StructuredText` with the shared Tinfoil citation treatment, used by
/// both the parsed-segment and fallback render paths.
private func citationStructuredText(
    _ markdown: String,
    isStreaming: Bool,
    citationUrls: Set<String>?,
    textSelectionEnabled: Bool
) -> some View {
    StructuredText(markdown: markdown, syntaxExtensions: [.colorSwatches])
        .textual.highlighterTheme(isStreaming ? .plain : .default)
        .textual.citations(isStreaming ? [] : (citationUrls ?? []))
        .textual.citationFaviconProvider(citationFaviconData)
        .textual.imageAttachmentLoader(HarnessImageAttachmentLoader())
        .textual.textReveal(isStreaming ? streamingTextReveal : nil)
        .if(textSelectionEnabled) { view in
            view.textual.textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true)
}

enum SegmentKind: Sendable {
    case markdown(String)
    case latex(String, isDisplay: Bool)
    case table(ParsedTable)
    case svgCodeBlock(SVGCodeBlock)
}



struct ContentSegment: Sendable {
    let id: String
    let kind: SegmentKind
    /// Set on each piece of a code block that was split across segments.
    var codeBlockPiece: CodeBlockPiece? = nil
}

private struct SegmentView: View {
    let segment: ContentSegment
    let isDarkMode: Bool
    let isStreaming: Bool
    let textSelectionEnabled: Bool
    let citationUrls: Set<String>?

    var body: some View {
        switch segment.kind {
        case .markdown(let text):
            // Strip citation markers from text - sources shown separately at message level
            // Skip during streaming to avoid catastrophic regex backtracking on incomplete citations
            let strippedText = isStreaming
                ? text
                : LaTeXMarkdownView.rewriteAnnotatedLinks(
                    in: LaTeXMarkdownView.stripCitations(from: text),
                    citationUrls: citationUrls
                )
            citationStructuredText(
                strippedText,
                isStreaming: isStreaming,
                citationUrls: citationUrls,
                textSelectionEnabled: textSelectionEnabled
            )
            .codeBlockPiece(segment.codeBlockPiece)
        case .latex(let latex, let isDisplay):
            LaTeXView(
                latex: latex,
                isDisplay: isDisplay,
                isDarkMode: isDarkMode
            )
        case .table(let table):
            MarkdownTableView(
                table: table,
                isDarkMode: isDarkMode,
                textSelectionEnabled: textSelectionEnabled
            )
        case .svgCodeBlock(let block):
            SVGCodeBlockView(
                block: block,
                isDarkMode: isDarkMode,
                textSelectionEnabled: textSelectionEnabled,
                citationUrls: citationUrls
            )
        }
    }
}

/// A code block of SVG code, which shows its picture until asked for its
/// code. The picture takes the place of the code of the block's first
/// piece, whose header copies all of it.
private struct SVGCodeBlockView: View {
    let block: SVGCodeBlock
    let isDarkMode: Bool
    let textSelectionEnabled: Bool
    let citationUrls: Set<String>?

    @State private var showsCode = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(showsCode ? block.pieces : Array(block.pieces.prefix(1)), id: \.id) { piece in
                SegmentView(
                    segment: piece,
                    isDarkMode: isDarkMode,
                    isStreaming: false,
                    textSelectionEnabled: textSelectionEnabled,
                    citationUrls: citationUrls
                )
            }
        }
        .environment(\.codeBlockPreview, CodeBlockPreview(block: block, showsPreview: !showsCode) {
            showsCode.toggle()
        })
    }
}

/// Simple cache for parsed markdown segments
private class MarkdownRenderCache: @unchecked Sendable {
    static let shared = MarkdownRenderCache()

    private final class Entry: NSObject {
        let segments: [ContentSegment]

        init(segments: [ContentSegment]) {
            self.segments = segments
        }
    }

    private let cache = NSCache<NSString, Entry>()

    init() {
        cache.countLimit = Constants.Rendering.markdownCacheEntryLimit
        cache.totalCostLimit = Constants.Rendering.markdownCacheCostLimitBytes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleMemoryWarning() {
        clear()
    }

    func get(for content: String) -> [ContentSegment]? {
        cache.object(forKey: content as NSString)?.segments
    }

    func set(_ segments: [ContentSegment], for content: String, cost: Int) {
        cache.setObject(Entry(segments: segments), forKey: content as NSString, cost: cost)
    }

    func clear() {
        cache.removeAllObjects()
    }
}

/// A view that renders mixed Markdown and LaTeX content
struct LaTeXMarkdownView: View, Equatable {
    let content: String
    let isDarkMode: Bool
    let horizontalPadding: CGFloat
    let maxWidthAlignment: Alignment
    let isStreaming: Bool
    let textSelectionEnabled: Bool
    // URLs the router annotated as web-search citations for the current message.
    // Any standard markdown link whose href matches one of these URLs is rewritten
    // to [domain](url) so it matches the visual style of legacy #cite- citations.
    let citationUrls: Set<String>?
    @Environment(\.chatFont) private var chatFont

    // Pre-compiled regex patterns (compiled once, reused across all renders)
    private nonisolated static let codeBlockRegex = try? NSRegularExpression(pattern: "```[\\s\\S]*?```", options: [])
    private nonisolated static let inlineCodeRegex = try? NSRegularExpression(pattern: "`[^`]+`", options: [])
    private nonisolated static let displayLatexRegex = try? NSRegularExpression(pattern: #"\\\[(.+?)\\\]|\$\$(.+?)\$\$"#, options: [.dotMatchesLineSeparators])
    private nonisolated static let inlineLatexRegex = try? NSRegularExpression(pattern: "\\\\\\((.+?)\\\\\\)", options: [])
    static func == (lhs: LaTeXMarkdownView, rhs: LaTeXMarkdownView) -> Bool {
        lhs.content == rhs.content &&
        lhs.isDarkMode == rhs.isDarkMode &&
        lhs.horizontalPadding == rhs.horizontalPadding &&
        lhs.maxWidthAlignment == rhs.maxWidthAlignment &&
        lhs.isStreaming == rhs.isStreaming &&
        lhs.textSelectionEnabled == rhs.textSelectionEnabled &&
        lhs.citationUrls == rhs.citationUrls
    }

    init(content: String, isDarkMode: Bool, horizontalPadding: CGFloat = 0, maxWidthAlignment: Alignment = .leading, isStreaming: Bool = false, textSelectionEnabled: Bool = true, citationUrls: Set<String>? = nil) {
        self.content = content
        self.isDarkMode = isDarkMode
        self.horizontalPadding = horizontalPadding
        self.maxWidthAlignment = maxWidthAlignment
        self.isStreaming = isStreaming
        self.textSelectionEnabled = textSelectionEnabled
        self.citationUrls = citationUrls
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isStreaming {
                streamingText(content: content)
            } else {
                ForEach(Self.segments(of: content), id: \.id) { segment in
                    SegmentView(
                        segment: segment,
                        isDarkMode: isDarkMode,
                        isStreaming: false,
                        textSelectionEnabled: textSelectionEnabled,
                        citationUrls: citationUrls
                    )
                        .id(segment.id)
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .frame(maxWidth: horizontalPadding > 0 ? .infinity : nil, alignment: maxWidthAlignment)
        // The system font is left as Textual's own default, which it sizes
        // text from without resolving a font.
        .if(chatFont.faceName != nil) { view in
            view.font(chatFont.font(.body))
        }
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    /// Finished content shows parsed from its first draw. Parsing takes a
    /// fraction of a millisecond, while drawing the content unparsed first
    /// and parsed after would lay a long reply out twice as it finishes.
    private static func segments(of content: String) -> [ContentSegment] {
        if let cached = MarkdownRenderCache.shared.get(for: content) { return cached }
        let parsed = parseContent(content)
        MarkdownRenderCache.shared.set(parsed, for: content, cost: content.utf8.count)
        return parsed
    }

    private func streamingText(content: String) -> some View {
        citationStructuredText(
            LaTeXMarkdownView.stripCitations(from: content),
            isStreaming: true,
            citationUrls: citationUrls,
            textSelectionEnabled: textSelectionEnabled
        )
    }

    /// Rewrite standard markdown links whose URL matches an annotated web-search
    /// citation so the link text becomes the host domain. Mirrors the visual
    /// treatment legacy `#cite-` citations get via `stripCitations`, keeping
    /// inline citations consistent when the backend emits citations as plain
    /// markdown links.
    static func rewriteAnnotatedLinks(in text: String, citationUrls: Set<String>?) -> String {
        guard let citationUrls, !citationUrls.isEmpty, !text.isEmpty else { return text }
        let chars = Array(text.unicodeScalars)
        let count = chars.count
        var result = String.UnicodeScalarView()
        result.reserveCapacity(count)
        var i = 0

        while i < count {
            guard chars[i] == "[" else {
                result.append(chars[i])
                i += 1
                continue
            }

            // Scan link text up to a matching `]` (allowing nested `[`/`]`).
            var j = i + 1
            var textDepth = 1
            while j < count && textDepth > 0 {
                let c = chars[j]
                if c == "\\" && j + 1 < count {
                    j += 2
                    continue
                }
                if c == "[" { textDepth += 1 }
                else if c == "]" { textDepth -= 1; if textDepth == 0 { break } }
                else if c == "\n" { break }
                j += 1
            }
            guard j < count, chars[j] == "]", j + 1 < count, chars[j + 1] == "(" else {
                result.append(chars[i])
                i += 1
                continue
            }

            // Scan href up to a matching `)` (allowing one level of nested parens).
            var k = j + 2
            var hrefDepth = 1
            while k < count && hrefDepth > 0 {
                let c = chars[k]
                if c == "\\" && k + 1 < count {
                    k += 2
                    continue
                }
                if c == "(" { hrefDepth += 1 }
                else if c == ")" { hrefDepth -= 1; if hrefDepth == 0 { break } }
                else if c == "\n" { break }
                k += 1
            }
            guard k < count, chars[k] == ")" else {
                result.append(chars[i])
                i += 1
                continue
            }

            var hrefView = String.UnicodeScalarView()
            for idx in (j + 2)..<k { hrefView.append(chars[idx]) }
            let href = String(hrefView).trimmingCharacters(in: .whitespacesAndNewlines)

            // Skip angle-bracketed autolinks: <https://...>
            let bareHref: String
            if href.hasPrefix("<") && href.hasSuffix(">") && href.count >= 2 {
                bareHref = String(href.dropFirst().dropLast())
            } else {
                bareHref = href
            }

            if citationUrls.contains(bareHref) {
                let domain: String
                if let parsed = URL(string: bareHref), let host = parsed.host {
                    domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                } else {
                    domain = bareHref
                }
                for c in "[\(domain)](\(bareHref))".unicodeScalars {
                    result.append(c)
                }
                i = k + 1
            } else {
                for idx in i...k { result.append(chars[idx]) }
                i = k + 1
            }
        }

        return String(result)
    }

    /// Strip citation markers from markdown text.
    /// Uses a linear-time scanner instead of regex to avoid catastrophic backtracking
    /// on incomplete citations during streaming.
    /// Matches: ` ?[N](#cite-N~...)`  where parens in URLs are balanced one level deep.
    nonisolated static func stripCitations(from text: String) -> String {
        let chars = Array(text.unicodeScalars)
        let count = chars.count
        var result = String.UnicodeScalarView()
        result.reserveCapacity(count)
        var i = 0
        let citePrefix: [UnicodeScalar] = Array("#cite-".unicodeScalars)

        while i < count {
            // Check for optional leading space before `[`
            var start = i
            if chars[start] == " " && start + 1 < count && chars[start + 1] == "[" {
                start += 1
            }
            guard start < count, chars[start] == "[" else {
                result.append(chars[i])
                i += 1
                continue
            }

            // Match `[digits]`
            var j = start + 1
            guard j < count, chars[j] >= "0", chars[j] <= "9" else {
                result.append(chars[i])
                i += 1
                continue
            }
            while j < count, chars[j] >= "0", chars[j] <= "9" { j += 1 }
            guard j < count, chars[j] == "]" else {
                result.append(chars[i])
                i += 1
                continue
            }
            j += 1

            // Match `(#cite-digits~`
            guard j < count, chars[j] == "(" else {
                result.append(chars[i])
                i += 1
                continue
            }
            j += 1
            var matches = true
            for c in citePrefix {
                guard j < count, chars[j] == c else { matches = false; break }
                j += 1
            }
            guard matches else {
                result.append(chars[i])
                i += 1
                continue
            }
            guard j < count, chars[j] >= "0", chars[j] <= "9" else {
                result.append(chars[i])
                i += 1
                continue
            }
            while j < count, chars[j] >= "0", chars[j] <= "9" { j += 1 }
            guard j < count, chars[j] == "~" else {
                result.append(chars[i])
                i += 1
                continue
            }
            j += 1

            var foundTilde = false
            while j < count {
                if chars[j] == "~" {
                    foundTilde = true
                    break
                }
                j += 1
            }

            guard foundTilde else {
                for k in i..<j {
                    result.append(chars[k])
                }
                i = j
                continue
            }
            j += 1

            // Scan past the title with balanced parens until closing `)`
            var depth = 1
            var found = false
            while j < count {
                if chars[j] == "(" {
                    depth += 1
                } else if chars[j] == ")" {
                    depth -= 1
                    if depth == 0 {
                        j += 1
                        found = true
                        break
                    }
                }
                j += 1
            }

            if found {
                i = j
            } else {
                for k in i..<j {
                    result.append(chars[k])
                }
                i = j
            }
        }

        return String(result)
    }

    /// Parse content into segments of markdown and LaTeX
    nonisolated static func parseContent(_ content: String) -> [ContentSegment] {
        guard !Task.isCancelled else { return [] }
        if content.count > Constants.Rendering.maxFullParsingCharacters {
            return splitLargeContent(content)
        }

        let nsContent = content as NSString
        let fullRange = NSRange(location: 0, length: nsContent.length)

        var excludedRanges: [NSRange] = []

        let codeBlockMatches = Self.codeBlockRegex?.matches(in: content, options: [], range: fullRange) ?? []
        excludedRanges.append(contentsOf: codeBlockMatches.map(\.range))

        if let inlineCodeRegex = Self.inlineCodeRegex {
            let matches = inlineCodeRegex.matches(in: content, options: [], range: fullRange)
            for match in matches where !excludedRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                excludedRanges.append(match.range)
            }
        }

        guard !Task.isCancelled else { return [] }

        let tableSegments = Self.findMarkdownTables(in: content)
        excludedRanges.append(contentsOf: tableSegments.map(\.range))

        func isExcluded(_ range: NSRange) -> Bool {
            excludedRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        let svgCodeBlocks = codeBlockMatches.compactMap { match -> SpecialSegment? in
            guard !tableSegments.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }),
                  let range = Range(match.range, in: content),
                  let segment = Self.svgCodeBlockSegment(
                      String(content[range]),
                      indentation: fenceIndentation(before: range.lowerBound, in: content),
                      baseId: "svg_\(match.range.location)"
                  ) else { return nil }
            return SpecialSegment(range: match.range, kind: .svgCodeBlock(segment))
        }

        guard !Task.isCancelled else { return [] }

        var latexRanges: [(range: NSRange, isDisplay: Bool)] = []

        if let displayRegex = Self.displayLatexRegex {
            let matches = displayRegex.matches(in: content, options: [], range: fullRange)
            for match in matches where !isExcluded(match.range) {
                latexRanges.append((match.range, true))
            }
        }

        if let inlineRegex = Self.inlineLatexRegex {
            let matches = inlineRegex.matches(in: content, options: [], range: fullRange)
            for match in matches where !isExcluded(match.range) {
                let overlaps = latexRanges.contains { existing in
                    NSLocationInRange(match.range.location, existing.range) ||
                    NSLocationInRange(existing.range.location, match.range)
                }
                if !overlaps {
                    latexRanges.append((match.range, false))
                }
            }
        }

        guard !Task.isCancelled else { return [] }

        latexRanges.sort { $0.range.location < $1.range.location }

        var specialSegments: [SpecialSegment] = latexRanges.map { match in
            SpecialSegment(range: match.range, kind: .latex(isDisplay: match.isDisplay))
        }
        specialSegments.append(contentsOf: tableSegments.map { table in
            SpecialSegment(range: table.range, kind: .table(table.table))
        })
        specialSegments.append(contentsOf: svgCodeBlocks)
        specialSegments.sort { $0.range.location < $1.range.location }

        var segments: [ContentSegment] = []
        var lastIndex = content.startIndex

        for special in specialSegments {
            guard let swiftRange = Range(special.range, in: content) else { continue }

            if lastIndex < swiftRange.lowerBound {
                let markdownText = String(content[lastIndex..<swiftRange.lowerBound])
                if !markdownText.isEmpty {
                    segments.append(ContentSegment(
                        id: "md_\(special.range.location)_\(markdownText.hashValue)",
                        kind: .markdown(markdownText)
                    ))
                }
            }

            switch special.kind {
            case let .latex(isDisplay):
                let fullMatch = String(content[swiftRange])
                let latex: String

                if isDisplay {
                    if fullMatch.hasPrefix("\\[") && fullMatch.hasSuffix("\\]") {
                        latex = String(fullMatch.dropFirst(2).dropLast(2))
                    } else if fullMatch.hasPrefix("$$") && fullMatch.hasSuffix("$$") {
                        latex = String(fullMatch.dropFirst(2).dropLast(2))
                    } else {
                        latex = fullMatch
                    }
                } else {
                    if fullMatch.hasPrefix("\\(") && fullMatch.hasSuffix("\\)") {
                        latex = String(fullMatch.dropFirst(2).dropLast(2))
                    } else {
                        latex = fullMatch
                    }
                }

                let sanitizedLatex = Self.sanitizeLatex(latex)

                segments.append(ContentSegment(
                    id: "latex_\(special.range.location)_\(sanitizedLatex.hashValue)",
                    kind: .latex(sanitizedLatex, isDisplay: isDisplay)
                ))
            case let .table(table):
                segments.append(ContentSegment(
                    id: "table_\(special.range.location)",
                    kind: .table(table)
                ))
            case let .svgCodeBlock(segment):
                segments.append(segment)
            }

            lastIndex = swiftRange.upperBound
        }

        if lastIndex < content.endIndex {
            let remainingText = String(content[lastIndex...])
            if !remainingText.isEmpty {
                segments.append(ContentSegment(
                    id: "md_end_\(remainingText.hashValue)",
                    kind: .markdown(remainingText)
                ))
            }
        }

        if segments.isEmpty {
            segments.append(ContentSegment(
                id: "md_full_\(content.hashValue)",
                kind: .markdown(content)
            ))
        }

        segments = segments.flatMap { segment -> [ContentSegment] in
            guard case .markdown(let text) = segment.kind,
                  text.count > Constants.Rendering.maxMarkdownSegmentCharacters else {
                return [segment]
            }
            return splitFencePreservingSegment(text, baseId: segment.id)
        }

        return segments
    }

    /// Segments content that exceeds the full-parsing cap. LaTeX and table
    /// parsing is still skipped, but the text is split at paragraph
    /// boundaries so no single segment forces an unbounded CoreText
    /// measurement pass. Fenced code blocks never have a fence split
    /// open; oversized ones are re-fenced per chunk.
    private nonisolated static func splitLargeContent(_ content: String) -> [ContentSegment] {
        guard !Task.isCancelled else { return [] }
        return splitFencePreservingSegment(content, baseId: "md")
    }

    /// Splits oversized markdown without ever leaving an opening and
    /// closing fence in different `StructuredText` segments (which would
    /// render the surrounding text as malformed Markdown): prose is split
    /// at paragraph boundaries and each fenced code block gets its own
    /// segment, re-fenced per chunk when the block itself exceeds the cap.
    private nonisolated static func splitFencePreservingSegment(
        _ content: String, baseId: String
    ) -> [ContentSegment] {
        var segments: [ContentSegment] = []

        func appendMarkdown(_ text: String, at location: Int) {
            guard !text.isEmpty else { return }
            let segmentId = "\(baseId)_\(location)_\(text.hashValue)"
            if text.count > Constants.Rendering.maxMarkdownSegmentCharacters {
                segments.append(contentsOf: splitMarkdownSegment(text, baseId: segmentId))
            } else {
                segments.append(ContentSegment(id: segmentId, kind: .markdown(text)))
            }
        }

        let nsContent = content as NSString
        let fullRange = NSRange(location: 0, length: nsContent.length)
        let codeMatches = Self.codeBlockRegex?.matches(in: content, options: [], range: fullRange) ?? []
        guard !Task.isCancelled else { return [] }

        var lastIndex = content.startIndex
        for match in codeMatches {
            guard !Task.isCancelled else { return [] }
            guard let swiftRange = Range(match.range, in: content) else { continue }
            if lastIndex < swiftRange.lowerBound {
                appendMarkdown(String(content[lastIndex..<swiftRange.lowerBound]), at: match.range.location)
            }
            let block = String(content[swiftRange])
            let indentation = fenceIndentation(before: swiftRange.lowerBound, in: content)
            let blockId = "\(baseId)_code_\(match.range.location)"
            if let svgCodeBlock = svgCodeBlockSegment(block, indentation: indentation, baseId: blockId) {
                segments.append(svgCodeBlock)
            } else {
                segments.append(contentsOf: splitOversizedCodeBlock(block, indentation: indentation, baseId: blockId))
            }
            lastIndex = swiftRange.upperBound
        }
        if lastIndex < content.endIndex {
            appendMarkdown(String(content[lastIndex...]), at: nsContent.length)
        }

        return segments
    }

    /// Rewrites a fenced code block that exceeds the segment cap into
    /// several smaller fenced blocks, repeating the opening fence (with
    /// its language info) and the closing fence around each chunk. Every
    /// chunk stays valid Markdown while no single segment forces an
    /// unbounded CoreText measurement pass.
    private nonisolated static func splitOversizedCodeBlock(
        _ block: String, indentation: Int, baseId: String
    ) -> [ContentSegment] {
        let cap = Constants.Rendering.maxMarkdownSegmentCharacters
        guard block.count > cap || indentation > 0,
              block.hasSuffix("```"),
              let headerEnd = block.firstIndex(of: "\n") else {
            return [ContentSegment(id: baseId, kind: .markdown(block))]
        }
        let openingFence = String(block[..<headerEnd])
        let bodyStart = block.index(after: headerEnd)
        let bodyEnd = block.index(block.endIndex, offsetBy: -3)
        // The lines of a fence nested in a list are indented as far as the
        // fence. That indentation is no part of the code, but in a segment
        // of its own, out of the list, the block would show and copy it.
        let wholeBody = dedented(block[bodyStart..<bodyEnd], by: indentation)
        guard !wholeBody.isEmpty else {
            return [ContentSegment(id: baseId, kind: .markdown(block))]
        }
        guard block.count > cap else {
            return [ContentSegment(id: baseId, kind: .markdown("\(openingFence)\n\(wholeBody)```"))]
        }

        var pieces: [Substring] = []
        var remainder = wholeBody[...]
        while let capIndex = remainder.index(
            remainder.startIndex, offsetBy: cap, limitedBy: remainder.endIndex
        ), capIndex != remainder.endIndex {
            guard !Task.isCancelled else { return [] }
            // Prefer splitting after the last newline inside the window so
            // chunks break between lines instead of mid-line.
            let window = remainder[..<capIndex]
            let splitIndex = window.lastIndex(of: "\n").map { remainder.index(after: $0) } ?? capIndex
            pieces.append(remainder[..<splitIndex])
            remainder = remainder[splitIndex...]
        }
        if !remainder.isEmpty {
            pieces.append(remainder)
        }

        // The first piece's header copies the whole block: its code without
        // the line break that ends the last line.
        let code = String(wholeBody.last?.isNewline == true ? wholeBody.dropLast() : wholeBody[...])

        return pieces.enumerated().map { index, piece in
            let body = piece.hasSuffix("\n") ? String(piece) : String(piece) + "\n"
            return ContentSegment(
                id: "\(baseId)_part_\(index)",
                kind: .markdown("\(openingFence)\n\(body)```"),
                codeBlockPiece: index == 0 ? .first(code: code) : .continuation
            )
        }
    }

    /// A fenced code block whose fence names SVG and whose code draws a
    /// picture, as a segment of its own that shows the picture in place of
    /// the code. Other code blocks give nil.
    private nonisolated static func svgCodeBlockSegment(
        _ block: String, indentation: Int, baseId: String
    ) -> ContentSegment? {
        guard block.hasSuffix("```"), let headerEnd = block.firstIndex(of: "\n") else { return nil }
        let infoString = String(block[block.index(block.startIndex, offsetBy: 3)..<headerEnd])
        guard CopyableCodeBlockStyle.languageName(from: infoString)?.lowercased() == Constants.UI.SVGPreview.language else {
            return nil
        }
        let code = dedented(block[block.index(after: headerEnd)..<block.index(block.endIndex, offsetBy: -3)], by: indentation)
        guard let svg = SVGCodeBlock.picture(of: code) else { return nil }
        // Pictures are kept by this id, which tells apart the code of
        // replies that place a block at the same offset.
        let id = "\(baseId)_\(code.hashValue)"
        let pieces = splitOversizedCodeBlock(block, indentation: indentation, baseId: id)
        return ContentSegment(id: id, kind: .svgCodeBlock(SVGCodeBlock(id: id, svg: svg, pieces: pieces)))
    }

    /// How far the fence that starts at `index` is indented: the spaces
    /// before it on its line, or none when other text comes before it there.
    private nonisolated static func fenceIndentation(before index: String.Index, in content: String) -> Int {
        let lineStart = content[..<index].lastIndex(where: \.isNewline).map { content.index(after: $0) } ?? content.startIndex
        let leading = content[lineStart..<index]
        return leading.allSatisfy { $0 == " " } ? leading.count : 0
    }

    /// The text with up to `width` spaces taken from the start of each line.
    private nonisolated static func dedented(_ text: Substring, by width: Int) -> String {
        var result = ""
        var spacesToTake = width
        for character in text {
            if character == " ", spacesToTake > 0 {
                spacesToTake -= 1
                continue
            }
            result.append(character)
            spacesToTake = character.isNewline ? width : 0
        }
        return result
    }

    private nonisolated static func splitMarkdownSegment(_ text: String, baseId: String) -> [ContentSegment] {
        let paragraphs = text.components(separatedBy: "\n\n")
        var result: [ContentSegment] = []
        var current = ""
        var subIndex = 0

        for (_, paragraph) in paragraphs.enumerated() {
            guard !Task.isCancelled else { return [] }
            let candidate = current.isEmpty ? paragraph : current + "\n\n" + paragraph
            if candidate.count > Constants.Rendering.maxMarkdownSegmentCharacters && !current.isEmpty {
                result.append(ContentSegment(
                    id: "\(baseId)_split_\(subIndex)",
                    kind: .markdown(current)
                ))
                subIndex += 1
                current = paragraph
            } else {
                current = candidate
            }
        }

        if !current.isEmpty {
            result.append(ContentSegment(
                id: "\(baseId)_split_\(subIndex)",
                kind: .markdown(current)
            ))
        }
        guard !Task.isCancelled else { return [] }

        // A single paragraph with no blank lines can still exceed the cap;
        // hard-split it so no segment stays unbounded.
        return result.flatMap { segment -> [ContentSegment] in
            guard case .markdown(let text) = segment.kind,
                  text.count > Constants.Rendering.maxMarkdownSegmentCharacters else {
                return [segment]
            }
            return hardSplitMarkdown(text, baseId: segment.id)
        }
    }

    /// Splits markdown into pieces no longer than the segment cap, preferring
    /// the last newline before the cap so lines stay intact.
    private nonisolated static func hardSplitMarkdown(_ text: String, baseId: String) -> [ContentSegment] {
        let cap = Constants.Rendering.maxMarkdownSegmentCharacters
        var pieces: [ContentSegment] = []
        var remainder = Substring(text)
        var subIndex = 0

        while remainder.count > cap {
            guard !Task.isCancelled else { return [] }
            let capIndex = remainder.index(remainder.startIndex, offsetBy: cap)
            let window = remainder[..<capIndex]
            let splitIndex = window.lastIndex(of: "\n").map { remainder.index(after: $0) } ?? capIndex
            pieces.append(ContentSegment(
                id: "\(baseId)_hard_\(subIndex)",
                kind: .markdown(String(remainder[..<splitIndex]))
            ))
            subIndex += 1
            remainder = remainder[splitIndex...]
        }
        if !remainder.isEmpty {
            pieces.append(ContentSegment(
                id: "\(baseId)_hard_\(subIndex)",
                kind: .markdown(String(remainder))
            ))
        }
        return pieces
    }

    private nonisolated static func sanitizeLatex(_ latex: String) -> String {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? latex : trimmed

        guard base.contains("\\text{") else { return base }

        return Self.normalizeTextCommands(in: base)
    }

    private nonisolated static func normalizeTextCommands(in latex: String) -> String {
        var result = ""
        var index = latex.startIndex

        while index < latex.endIndex {
            if latex[index...].hasPrefix("\\text{") {
                let contentStart = latex.index(index, offsetBy: 6)
                var cursor = contentStart
                var depth = 1

                while cursor < latex.endIndex && depth > 0 {
                    let character = latex[cursor]
                    if character == "{" {
                        depth += 1
                    } else if character == "}" {
                        depth -= 1
                        if depth == 0 { break }
                    }
                    cursor = latex.index(after: cursor)
                }

                if depth == 0 {
                    let content = String(latex[contentStart..<cursor])
                    result += Self.rewriteTextContent(content)
                    index = latex.index(after: cursor)
                } else {
                    result += String(latex[index...])
                    break
                }
            } else {
                result.append(latex[index])
                index = latex.index(after: index)
            }
        }

        return result
    }

    private nonisolated static func rewriteTextContent(_ content: String) -> String {
        guard content.contains("\\(") else {
            return "\\text{\(content)}"
        }

        var result = ""
        var currentIndex = content.startIndex

        while let openRange = content.range(of: "\\(", range: currentIndex..<content.endIndex) {
            let textSegment = String(content[currentIndex..<openRange.lowerBound])
            if !textSegment.isEmpty {
                result += "\\text{\(textSegment)}"
            }

            let mathStart = openRange.upperBound
            guard let closeRange = content.range(of: "\\)", range: mathStart..<content.endIndex) else {
                let remainder = String(content[openRange.lowerBound..<content.endIndex])
                if !remainder.isEmpty {
                    result += "\\text{\(remainder)}"
                }
                return result
            }

            let mathContent = String(content[mathStart..<closeRange.lowerBound])
            result += mathContent
            currentIndex = closeRange.upperBound
        }

        let trailingText = String(content[currentIndex..<content.endIndex])
        if !trailingText.isEmpty {
            result += "\\text{\(trailingText)}"
        }

        return result
    }

    private struct SpecialSegment {
        let range: NSRange
        let kind: Kind

        enum Kind {
            case latex(isDisplay: Bool)
            case table(ParsedTable)
            case svgCodeBlock(ContentSegment)
        }
    }

    private struct TableMatch {
        let range: NSRange
        let table: ParsedTable
    }

    private struct LineInfo {
        let text: String
        let enclosingRange: Range<String.Index>
    }

    private nonisolated static func findMarkdownTables(in content: String) -> [TableMatch] {
        guard content.contains("|") else { return [] }

        var lines: [LineInfo] = []
        content.enumerateSubstrings(in: content.startIndex..<content.endIndex, options: .byLines) { substring, _, enclosingRange, _ in
            let line = substring ?? ""
            lines.append(LineInfo(text: line, enclosingRange: enclosingRange))
        }

        var matches: [TableMatch] = []
        var index = 0

        while index < lines.count {
            let headerLine = lines[index].text.trimmingCharacters(in: .whitespaces)
            guard headerLine.hasPrefix("|") && headerLine.contains("|") else {
                index += 1
                continue
            }

            let alignmentIndex = index + 1
            guard alignmentIndex < lines.count else {
                index += 1
                continue
            }

            let alignmentLine = lines[alignmentIndex].text
            guard Self.isAlignmentLine(alignmentLine) else {
                index += 1
                continue
            }

            var collected = [lines[index].text, alignmentLine]
            var lastIndex = alignmentIndex
            var rowIndex = alignmentIndex + 1

            while rowIndex < lines.count {
                let candidate = lines[rowIndex].text.trimmingCharacters(in: .whitespaces)
                if candidate.isEmpty { break }
                guard candidate.hasPrefix("|") && candidate.contains("|") else { break }
                collected.append(lines[rowIndex].text)
                lastIndex = rowIndex
                rowIndex += 1
            }

            if let parsed = Self.parseTable(lines: collected) {
                let lowerBound = lines[index].enclosingRange.lowerBound
                let upperBound = lines[lastIndex].enclosingRange.upperBound
                let range = NSRange(lowerBound..<upperBound, in: content)
                matches.append(TableMatch(range: range, table: parsed))
                index = lastIndex + 1
            } else {
                index += 1
            }
        }

        return matches
    }

    private nonisolated static func parseTable(lines: [String]) -> ParsedTable? {
        guard lines.count >= 2 else { return nil }

        let headerCells = parseTableCells(from: lines[0])
        let alignmentCells = parseAlignmentRow(from: lines[1], columnCount: headerCells.count)
        guard !headerCells.isEmpty else { return nil }

        let columnCount = max(headerCells.count, alignmentCells.count)
        let normalizedHeader = normalizeRow(headerCells, targetCount: columnCount)
        let normalizedAlignments = alignmentCells.count == columnCount ? alignmentCells : normalizeAlignments(alignmentCells, targetCount: columnCount)

        var rows: [[String]] = []
        for line in lines.dropFirst(2) {
            let cells = parseTableCells(from: line)
            rows.append(normalizeRow(cells, targetCount: columnCount))
        }

        return ParsedTable(headers: normalizedHeader, alignments: normalizedAlignments, rows: rows)
    }

    private nonisolated static func parseAlignmentRow(from line: String, columnCount: Int) -> [TableAlignment] {
        let cells = parseTableCells(from: line)
        guard !cells.isEmpty else { return Array(repeating: .leading, count: columnCount) }

        let alignments = cells.map { cell -> TableAlignment in
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            let leading = trimmed.hasPrefix(":")
            let trailing = trimmed.hasSuffix(":")

            switch (leading, trailing) {
            case (true, true):
                return .center
            case (false, true):
                return .trailing
            default:
                return .leading
            }
        }

        return normalizeAlignments(alignments, targetCount: max(columnCount, alignments.count))
    }

    private nonisolated static func normalizeAlignments(_ alignments: [TableAlignment], targetCount: Int) -> [TableAlignment] {
        if alignments.count == targetCount {
            return alignments
        } else if alignments.count < targetCount {
            return alignments + Array(repeating: .leading, count: targetCount - alignments.count)
        } else {
            return Array(alignments.prefix(targetCount))
        }
    }

    private nonisolated static func normalizeRow(_ cells: [String], targetCount: Int) -> [String] {
        if cells.count == targetCount {
            return cells
        } else if cells.count < targetCount {
            return cells + Array(repeating: "", count: targetCount - cells.count)
        } else {
            return Array(cells.prefix(targetCount))
        }
    }

    private nonisolated static func parseTableCells(from line: String) -> [String] {
        let placeholder = "__ESCAPED_PIPE__"
        var working = line.trimmingCharacters(in: .whitespaces)

        while working.hasPrefix("|") {
            working.removeFirst()
        }
        while working.hasSuffix("|") {
            working.removeLast()
        }

        working = working.replacingOccurrences(of: "\\|", with: placeholder)

        let parts = working.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        return parts.map { part in
            part.replacingOccurrences(of: placeholder, with: "|").trimmingCharacters(in: .whitespaces)
        }
    }

    private nonisolated static func isAlignmentLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") else { return false }

        let cells = parseTableCells(from: line)
        guard !cells.isEmpty else { return false }

        let allowed = CharacterSet(charactersIn: "-: ")
        return cells.allSatisfy { cell in
            let cellTrimmed = cell.trimmingCharacters(in: .whitespaces)
            guard cellTrimmed.contains("-") else { return false }
            return cellTrimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }
}

struct ParsedTable: Sendable {
    let headers: [String]
    let alignments: [TableAlignment]
    let rows: [[String]]
}

enum TableAlignment: Sendable {
    case leading
    case center
    case trailing

    var viewAlignment: Alignment {
        switch self {
        case .leading:
            return .leading
        case .center:
            return .center
        case .trailing:
            return .trailing
        }
    }
}

enum MarkdownTableLayout {
    /// Less than this much of the table's width is left unassigned.
    private static let roomTolerance: CGFloat = 0.5

    static func columnWidth(
        intrinsicWidth: CGFloat,
        availableWidth: CGFloat?
    ) -> CGFloat {
        guard let availableWidth, availableWidth.isFinite, availableWidth > 0 else {
            return intrinsicWidth
        }
        return min(intrinsicWidth, availableWidth * Constants.UI.tableMaximumColumnWidthRatio)
    }

    /// The width of each column: its widest cell's single-line width, up to
    /// the responsive cap. Room the cap leaves in the table goes to the
    /// columns whose text it wraps, evenly and up to their own widths, so a
    /// table that wraps spans the full width.
    static func columnWidths(intrinsic: [CGFloat], availableWidth: CGFloat?) -> [CGFloat] {
        var widths = intrinsic.map { columnWidth(intrinsicWidth: $0, availableWidth: availableWidth) }
        guard let availableWidth, availableWidth.isFinite, availableWidth > 0 else { return widths }
        var room = availableWidth - widths.reduce(0, +)
        while room > roomTolerance {
            let wrapped = widths.indices.filter { widths[$0] < intrinsic[$0] }
            guard !wrapped.isEmpty else { break }
            let share = room / CGFloat(wrapped.count)
            for index in wrapped {
                let grant = min(share, intrinsic[index] - widths[index])
                widths[index] += grant
                room -= grant
            }
        }
        return widths
    }
}

/// Places table cells, given in row-major order, on a grid. Each column is as
/// wide as its widest cell's rendered single-line width, up to the
/// responsive cap, with the room the cap leaves going to the columns it
/// wraps, and each row is as tall as its tallest cell at those widths.
/// Measuring the rendered cells keeps the columns in step with the text's
/// actual font, Dynamic Type size, and inline markdown.
struct MarkdownTableGrid: Layout {
    typealias Tracks = (columnWidths: [CGFloat], rowHeights: [CGFloat])

    let columnCount: Int
    let availableWidth: CGFloat?

    /// The tracks are measured once for the cells as they are, rather than
    /// each time the table is sized and placed: measuring asks every cell to
    /// lay its text out twice.
    func makeCache(subviews: Subviews) -> Tracks {
        measureTracks(subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache tracks: inout Tracks) -> CGSize {
        CGSize(
            width: tracks.columnWidths.reduce(0, +),
            height: tracks.rowHeights.reduce(0, +)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache tracks: inout Tracks) {
        var y = bounds.minY
        for row in tracks.rowHeights.indices {
            var x = bounds.minX
            for column in tracks.columnWidths.indices {
                let index = row * columnCount + column
                guard index < subviews.count else { return }
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(
                        width: tracks.columnWidths[column],
                        height: tracks.rowHeights[row]
                    )
                )
                x += tracks.columnWidths[column]
            }
            y += tracks.rowHeights[row]
        }
    }

    private func measureTracks(_ subviews: Subviews) -> Tracks {
        guard columnCount > 0 else { return ([], []) }

        var columnWidths = Array(repeating: CGFloat.zero, count: columnCount)
        for (index, subview) in subviews.enumerated() {
            let column = index % columnCount
            columnWidths[column] = max(columnWidths[column], subview.sizeThatFits(.unspecified).width)
        }
        columnWidths = MarkdownTableLayout.columnWidths(intrinsic: columnWidths, availableWidth: availableWidth)

        let rowCount = (subviews.count + columnCount - 1) / columnCount
        var rowHeights = Array(repeating: CGFloat.zero, count: rowCount)
        for (index, subview) in subviews.enumerated() {
            let row = index / columnCount
            let size = subview.sizeThatFits(
                ProposedViewSize(width: columnWidths[index % columnCount], height: nil)
            )
            rowHeights[row] = max(rowHeights[row], size.height)
        }

        return (columnWidths, rowHeights)
    }
}

private struct MarkdownTableView: View {
    let table: ParsedTable
    let isDarkMode: Bool
    let textSelectionEnabled: Bool
    @State private var availableWidth: CGFloat?

    init(table: ParsedTable, isDarkMode: Bool, textSelectionEnabled: Bool = true) {
        self.table = table
        self.isDarkMode = isDarkMode
        self.textSelectionEnabled = textSelectionEnabled
    }

    private var borderColor: SwiftUI.Color {
        isDarkMode ? SwiftUI.Color.white.opacity(0.2) : SwiftUI.Color.black.opacity(0.2)
    }

    private var headerBackground: SwiftUI.Color {
        SwiftUI.Color.clear
    }

    private var alternatingRowBackground: SwiftUI.Color {
        SwiftUI.Color.clear
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tableContainer
            ScrollView(.horizontal, showsIndicators: true) {
                tableContainer
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width > 0 && width.isFinite ? width : nil
        }
        .padding(.vertical, 8)
    }

    private var tableContainer: some View {
        let hasHeader = !table.headers.isEmpty
        let rows = hasHeader ? [table.headers] + table.rows : table.rows
        let columnCount = rows.first?.count ?? 0

        return MarkdownTableGrid(columnCount: columnCount, availableWidth: availableWidth) {
            ForEach(rows.indices, id: \.self) { rowIndex in
                let isHeader = hasHeader && rowIndex == 0
                let bodyRowIndex = hasHeader ? rowIndex - 1 : rowIndex

                ForEach(rows[rowIndex].indices, id: \.self) { columnIndex in
                    MarkdownTableCell(
                        content: rows[rowIndex][columnIndex],
                        alignment: table.alignments.indices.contains(columnIndex) ? table.alignments[columnIndex] : .leading,
                        isHeader: isHeader,
                        isDarkMode: isDarkMode,
                        background: isHeader
                            ? headerBackground
                            : (bodyRowIndex.isMultiple(of: 2) ? alternatingRowBackground : SwiftUI.Color.clear),
                        borderColor: borderColor,
                        showsTrailingDivider: columnIndex < columnCount - 1,
                        showsBottomDivider: rowIndex < rows.count - 1,
                        textSelectionEnabled: textSelectionEnabled
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(borderColor, lineWidth: 1)
        )
    }
}

private struct MarkdownTableCell: View {
    let content: String
    let alignment: TableAlignment
    let isHeader: Bool
    let isDarkMode: Bool
    let background: SwiftUI.Color
    let borderColor: SwiftUI.Color
    let showsTrailingDivider: Bool
    let showsBottomDivider: Bool
    let textSelectionEnabled: Bool

    var body: some View {
        LaTeXMarkdownView(
            content: content.isEmpty ? " " : content,
            isDarkMode: isDarkMode,
            horizontalPadding: 0,
            maxWidthAlignment: alignment.viewAlignment,
            textSelectionEnabled: textSelectionEnabled
        )
        .padding(.vertical, isHeader ? 6 : 5)
        .padding(.horizontal, Constants.UI.tableCellHorizontalPadding)
        .fixedSize(horizontal: false, vertical: true)
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: Alignment(horizontal: alignment.viewAlignment.horizontal, vertical: .top)
        )
        .background(background)
        // Dividers sit inside the cell so they span the full row height and
        // column width the grid assigns; the bottom one stops short of the
        // trailing one so the translucent lines never overlap.
        .overlay(alignment: .trailing) {
            if showsTrailingDivider {
                Rectangle()
                    .fill(borderColor)
                    .frame(width: Constants.UI.tableDividerThickness)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if showsBottomDivider {
                Rectangle()
                    .fill(borderColor)
                    .frame(height: Constants.UI.tableDividerThickness)
                    .padding(.trailing, showsTrailingDivider ? Constants.UI.tableDividerThickness : 0)
            }
        }
    }
}

/// A view that renders LaTeX equations using SwiftMath
struct LaTeXView: View {
    let latex: String
    let isDisplay: Bool
    let isDarkMode: Bool

    private var isUnsupportedEnvironment: Bool {
        latex.contains("\\begin{tabular}") ||
        latex.contains("\\begin{longtable}")
    }

    var body: some View {
        if isUnsupportedEnvironment {
            UnsupportedLaTeXView(isDarkMode: isDarkMode)
        } else if isDisplay {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    MathView(
                        latex: latex,
                        displayMode: true,
                        isDarkMode: isDarkMode
                    )
                    .fixedSize()
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Math equation")
            .accessibilityValue(latex)
        } else {
            MathView(
                latex: latex,
                displayMode: false,
                isDarkMode: isDarkMode
            )
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Math equation")
            .accessibilityValue(latex)
        }
    }
}

private struct UnsupportedLaTeXView: View {
    let isDarkMode: Bool
    @EnvironmentObject var viewModel: TinfoilChat.ChatViewModel
    @Environment(\.openURL) private var openURL

    private var canViewOnWeb: Bool {
        guard let chat = viewModel.currentChat else { return false }
        return !chat.isLocalOnly
    }

    var body: some View {
        VStack(spacing: 8) {
            Text("LaTeX table not supported on iOS")
                .font(.subheadline)
                .foregroundColor(isDarkMode ? .white.opacity(0.7) : .black.opacity(0.6))

            if canViewOnWeb, let chatId = viewModel.currentChat?.id {
                Button(action: {
                    if let url = URL(string: "\(Constants.Share.shareBaseURL)/chat/\(chatId)") {
                        openURL(url)
                    }
                }) {
                    HStack(spacing: 4) {
                        Image(tinfoil: .globe)
                            .font(.subheadline)
                        Text("View on web")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundColor(isDarkMode ? .white : .black)
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isDarkMode ? Color.white.opacity(0.05) : Color.black.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isDarkMode ? Color.white.opacity(0.1) : Color.black.opacity(0.1), lineWidth: 1)
        )
        .padding(.vertical, 8)
    }
}

/// A pulsating rounded square that shows a reply is on its way: in place of
/// the reply while it is awaited, at the bottom of its streaming text, and
/// at the head of a running step.
struct StreamingIndicator: View {
    let isDarkMode: Bool
    /// What VoiceOver says of the indicator. Without it the indicator is
    /// hidden from VoiceOver.
    var spokenText: String? = nil
    @State private var isPulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: Constants.UI.streamingIndicatorCornerRadius, style: .continuous)
            .fill(isDarkMode ? Color.white : Color.black)
            .frame(
                width: Constants.UI.streamingIndicatorSize,
                height: Constants.UI.streamingIndicatorSize
            )
            .scaleEffect(isPulsing || reduceMotion ? 1.0 : 0.6)
            .opacity(isPulsing || reduceMotion ? 1.0 : 0.4)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true),
                value: isPulsing
            )
            .frame(
                width: Constants.UI.streamingIndicatorIconColumnWidth,
                alignment: .center
            )
            .accessibilityElement()
            .accessibilityLabel(spokenText ?? "")
            .accessibilityHidden(spokenText == nil)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    isPulsing = true
                }
            }
    }
}

/// Bridge to SwiftMath's MTMathUILabel
struct MathView: UIViewRepresentable {
    let latex: String
    let displayMode: Bool
    let isDarkMode: Bool
    
    func makeUIView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.latex = latex
        label.labelMode = displayMode ? .display : .text
        label.textColor = isDarkMode ? .white : .black.withAlphaComponent(0.8)
        label.fontSize = displayMode ? 18 : 16
        label.textAlignment = displayMode ? .center : .left
        label.backgroundColor = .clear
        label.isUserInteractionEnabled = true
        label.contentInsets = UIEdgeInsets(top: 6, left: 2, bottom: 6, right: 2)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.setContentHuggingPriority(.required, for: .vertical)
        label.sizeToFit()
        return label
    }
    
    func updateUIView(_ uiView: MTMathUILabel, context: Context) {
        uiView.latex = latex
        uiView.labelMode = displayMode ? .display : .text
        uiView.textColor = isDarkMode ? .white : .black.withAlphaComponent(0.8)
        uiView.fontSize = displayMode ? 18 : 16
        uiView.textAlignment = displayMode ? .center : .left
        uiView.contentInsets = UIEdgeInsets(top: 6, left: 2, bottom: 6, right: 2)
        uiView.setContentCompressionResistancePriority(.required, for: .vertical)
        uiView.setContentHuggingPriority(.required, for: .vertical)
        uiView.sizeToFit()
    }
}
