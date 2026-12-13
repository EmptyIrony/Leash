import SwiftUI

/// Lightweight block markdown renderer: headings, lists, quotes, fenced code, paragraphs.
/// Inline styling (bold, italic, code, links) uses Foundation's markdown parser.
struct MarkdownView: View {
    let text: String

    enum Block: Hashable {
        case heading(Int, String)
        case paragraph(String)
        case bullet(String, indent: Int)
        case numbered(String, String, indent: Int)
        case quote(String)
        case code(String, lang: String)
        case table(header: [String], rows: [[String]], align: [Int])   // align: 0 unspecified, 1 center, 2 trailing, 3 explicit leading
        case rule
        case embed(String)   // <agent-embed src="…"> (Antigravity generative-UI widget)
        case image(String, alt: String)   // ![alt](src) / <img src>
        case mentionedImages([String])    // image paths the text above lists: shown only when they load
    }

    /// "| a | b |" -> ["a", "b"]; honours \| escapes.
    static func tableCells(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        var cells: [String] = []
        var cur = ""
        var prev: Character = " "
        var inCode = false
        for ch in s {
            if ch == "`" { inCode.toggle() }
            if ch == "|" && prev != "\\" && !inCode { cells.append(cur); cur = "" } else { cur.append(ch) }
            prev = ch
        }
        cells.append(cur)
        return cells.map { $0.replacingOccurrences(of: "\\|", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    static func isTableSeparator(_ line: String) -> Bool {
        let cells = tableCells(line)
        guard !cells.isEmpty, line.contains("-") else { return false }
        return cells.allSatisfy { c in
            let t = c.trimmingCharacters(in: .whitespaces)
            return t.count >= 1 && t.allSatisfy { $0 == "-" || $0 == ":" } && t.contains("-")
        }
    }

    /// `streaming`: the text is an answer still arriving. Table lines then show only once they are whole: a header
    /// waiting for its separator would show as a "| a | b |" paragraph and then turn into a table, and a half-typed
    /// row would re-measure every column on each chunk (the table twitched as it streamed in).
    static func parse(_ text: String, streaming: Bool = false) -> [Block] {
        MarkdownImages.addMentions(parseBlocksWithoutMentions(text, streaming: streaming))
    }

    /// Inline markdown with quiet inline code: smaller mono, tinted ink, faint background. Memoized: a streaming
    /// answer re-renders on every chunk (and its newest block on every reveal frame), tables measure every cell.
    static func inline(_ s: String, size: CGFloat = Theme.readingSize) -> AttributedString {
        inlineEntry(s, size: size).attributed
    }

    private final class InlineEntry: NSObject {
        let attributed: AttributedString
        let units: Int   // characters as drawn (markdown markers removed): the reveal's unit of progress
        init(attributed: AttributedString, units: Int) {
            self.attributed = attributed
            self.units = units
        }
    }

    private final class PlanEntry: NSObject {
        let pieces: [Piece]
        let total: Double
        init(pieces: [Piece], total: Double) {
            self.pieces = pieces
            self.total = total
        }
    }

    #if os(iOS)
    @MainActor static func trimCaches() {
        inlineCache.removeAllObjects()
        settledPlanCache.removeAllObjects()
        streamingCache = StreamingCache()
    }
    #endif

    private static let inlineCache: NSCache<NSString, InlineEntry> = {
        let c = NSCache<NSString, InlineEntry>()
        #if os(iOS)
        c.countLimit = 1800
        #else
        c.countLimit = 4000
        #endif
        return c
    }()

    private static let settledPlanCache: NSCache<NSString, PlanEntry> = {
        let c = NSCache<NSString, PlanEntry>()
        #if os(iOS)
        c.countLimit = 256
        #else
        c.countLimit = 512
        #endif
        return c
    }()

    private static func inlineEntry(_ s: String, size: CGFloat = Theme.readingSize) -> InlineEntry {
        let key = "\(Int((size * 2).rounded()))|\(s)" as NSString
        if let hit = inlineCache.object(forKey: key) { return hit }
        let a = makeInline(s, size: size)
        let entry = InlineEntry(attributed: a, units: a.characters.count)
        inlineCache.setObject(entry, forKey: key)
        return entry
    }

    /// Incremental streaming cache: while an answer streams token-by-token, completed blocks before the last
    /// safe blank-line boundary (outside any open code fence) stay frozen so each chunk only parses the short tail.
    private struct StreamingCache {
        var prefix: String = ""
        var prefixPieces: [Piece] = []
        var prefixTotal: Double = 0
        var seenImages: Set<String> = []
        var shownMentions: Int = 0
        var lastFullText: String = ""
        var lastResult: (pieces: [Piece], total: Double) = ([], 0)
    }

    @MainActor private static var streamingCache = StreamingCache()

    /// Finds the byte-safe split index right after the last `\n\n` outside any open fenced code block and not
    /// immediately before a GFM table row, keeping at least the tail block mutable while streaming.
    private static func safeStreamSplitIndex(in text: String) -> String.Index? {
        guard text.utf8.count >= 600 else { return nil }
        var inFence = false
        var lineStart = text.startIndex
        var lastSafeSplit: String.Index? = nil
        var prevWasBlank = false

        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[lineStart..<lineEnd]
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                prevWasBlank = false
            } else if !inFence {
                let isBlank = trimmed.isEmpty
                if isBlank && !prevWasBlank {
                    // Only split if there is content after this newline and next line isn't starting a table separator
                    if lineEnd < text.endIndex {
                        let nextStart = text.index(after: lineEnd)
                        if nextStart < text.endIndex {
                            lastSafeSplit = nextStart
                        }
                    }
                }
                prevWasBlank = isBlank
            }
            if lineEnd == text.endIndex { break }
            lineStart = text.index(after: lineEnd)
        }
        return lastSafeSplit
    }

    @MainActor static func cachedPlan(_ text: String, streaming: Bool) -> (pieces: [Piece], total: Double) {
        if !streaming {
            let key = text as NSString
            if let hit = settledPlanCache.object(forKey: key) {
                return (hit.pieces, hit.total)
            }
            let built = pieces(parse(text, streaming: false))
            settledPlanCache.setObject(PlanEntry(pieces: built.pieces, total: built.total), forKey: key)
            return built
        }

        // Fast hit if exact same streaming text is queried again on the same frame
        if text == streamingCache.lastFullText {
            return streamingCache.lastResult
        }

        // Incremental path: append-only stream matching our frozen prefix -> parse ONLY the short tail!
        if !streamingCache.prefix.isEmpty, text.hasPrefix(streamingCache.prefix) {
            let tailStart = text.index(text.startIndex, offsetBy: streamingCache.prefix.count)
            let tail = String(text[tailStart...])

            // If the tail itself now contains another safe split boundary, advance the frozen prefix
            if let relSplit = safeStreamSplitIndex(in: tail) {
                let newlyFrozen = String(tail[..<relSplit])
                let remainder = String(tail[relSplit...])
                let frozenRawBlocks = parseBlocksWithoutMentions(newlyFrozen, streaming: false)
                // Copy into locals so we never pass two overlapping `inout` projections of the same static struct.
                var seen = streamingCache.seenImages
                var shown = streamingCache.shownMentions
                let frozenWithMentions = MarkdownImages.addMentions(
                    frozenRawBlocks,
                    seen: &seen,
                    shown: &shown
                )
                let added = pieces(frozenWithMentions, startingAt: streamingCache.prefixTotal)
                streamingCache.seenImages = seen
                streamingCache.shownMentions = shown
                streamingCache.prefix += newlyFrozen
                streamingCache.prefixPieces.append(contentsOf: added.pieces)
                streamingCache.prefixTotal = added.total

                var tailSeen = seen
                var tailShown = shown
                let tailRaw = parseBlocksWithoutMentions(remainder, streaming: true)
                let tailBlocks = MarkdownImages.addMentions(tailRaw, seen: &tailSeen, shown: &tailShown)
                let tailBuilt = pieces(tailBlocks, startingAt: streamingCache.prefixTotal)
                let combined = (pieces: streamingCache.prefixPieces + tailBuilt.pieces, total: tailBuilt.total)
                streamingCache.lastFullText = text
                streamingCache.lastResult = combined
                return combined
            } else {
                var tailSeen = streamingCache.seenImages
                var tailShown = streamingCache.shownMentions
                let tailRaw = parseBlocksWithoutMentions(tail, streaming: true)
                let tailBlocks = MarkdownImages.addMentions(tailRaw, seen: &tailSeen, shown: &tailShown)
                let tailBuilt = pieces(tailBlocks, startingAt: streamingCache.prefixTotal)
                let combined = (pieces: streamingCache.prefixPieces + tailBuilt.pieces, total: tailBuilt.total)
                streamingCache.lastFullText = text
                streamingCache.lastResult = combined
                return combined
            }
        }

        // Seed incremental cache when streaming text crosses the threshold
        if let split = safeStreamSplitIndex(in: text) {
            let prefix = String(text[..<split])
            let tail = String(text[split...])
            var seen = Set<String>()
            var shown = 0
            let prefixRaw = parseBlocksWithoutMentions(prefix, streaming: false)
            let prefixBlocks = MarkdownImages.addMentions(prefixRaw, seen: &seen, shown: &shown)
            let prefixBuilt = pieces(prefixBlocks, startingAt: 0)

            var tailSeen = seen
            var tailShown = shown
            let tailRaw = parseBlocksWithoutMentions(tail, streaming: true)
            let tailBlocks = MarkdownImages.addMentions(tailRaw, seen: &tailSeen, shown: &tailShown)
            let tailBuilt = pieces(tailBlocks, startingAt: prefixBuilt.total)
            let combined = (pieces: prefixBuilt.pieces + tailBuilt.pieces, total: tailBuilt.total)

            streamingCache = StreamingCache(
                prefix: prefix,
                prefixPieces: prefixBuilt.pieces,
                prefixTotal: prefixBuilt.total,
                seenImages: seen,
                shownMentions: shown,
                lastFullText: text,
                lastResult: combined
            )
            return combined
        }

        let built = pieces(parse(text, streaming: true))
        streamingCache.lastFullText = text
        streamingCache.lastResult = built
        return built
    }

    static func parseBlocksWithoutMentions(_ text: String, streaming: Bool = false) -> [Block] {
        var blocks: [Block] = []
        var para: [String] = []
        var code: [String]? = nil
        var lang = ""
        func flush() { if !para.isEmpty { blocks.append(.paragraph(para.joined(separator: "\n"))); para = [] } }
        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            i += 1
            let line = raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let separatorDone = streaming ? i < lines.count - 1 : i < lines.count
            if code == nil, trimmed.hasPrefix("|"), separatorDone, isTableSeparator(lines[i]) {
                flush()
                let header = tableCells(trimmed)
                let align = tableCells(lines[i]).map { c -> Int in
                    let t = c.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(":") && t.hasSuffix(":") { return 1 }
                    if t.hasPrefix(":") { return 3 }
                    return t.hasSuffix(":") ? 2 : 0
                }
                i += 1
                var rows: [[String]] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    if streaming && i == lines.count - 1 {
                        let t = lines[i].trimmingCharacters(in: .whitespaces)
                        let closed = t.count > 1 && t.hasSuffix("|") && !t.hasSuffix("\\|") && tableCells(t).count >= header.count
                        if !closed { i += 1; break }
                    }
                    rows.append(tableCells(lines[i]))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows, align: align))
                continue
            }
            if streaming, code == nil, trimmed.hasPrefix("|") {
                let next = i < lines.count ? lines[i].trimmingCharacters(in: .whitespaces) : nil
                if i == lines.count || (i == lines.count - 1 && (next!.isEmpty || next!.hasPrefix("|"))) { break }
            }
            if code != nil {
                if trimmed.hasPrefix("```") { blocks.append(.code(code!.joined(separator: "\n"), lang: lang)); code = nil }
                else { code!.append(line) }
                continue
            }
            if trimmed.hasPrefix("```") { flush(); code = []; lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces); continue }
            if let pieces = MarkdownImages.pieces(line) {
                for p in pieces {
                    switch p {
                    case .text(let t): para.append(t)
                    case .image(let src, let alt): flush(); blocks.append(.image(src, alt: alt))
                    }
                }
                continue
            }
            if let pieces = AgentEmbed.pieces(line) {
                for p in pieces {
                    switch p {
                    case .text(let t): para.append(t)
                    case .embed(let src): flush(); blocks.append(.embed(src))
                    }
                }
                continue
            }
            if trimmed.isEmpty { flush(); continue }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" { flush(); blocks.append(.rule); continue }
            if trimmed.hasPrefix("#") {
                let level = trimmed.prefix(while: { $0 == "#" }).count
                if level <= 6, trimmed.dropFirst(level).first == " " {
                    flush(); blocks.append(.heading(level, String(trimmed.dropFirst(level + 1)))); continue
                }
            }
            let indent = line.prefix(while: { $0 == " " }).count / 2
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flush(); blocks.append(.bullet(String(trimmed.dropFirst(2)), indent: indent)); continue
            }
            if let dot = trimmed.firstIndex(where: { $0 == "." || $0 == ")" }), dot > trimmed.startIndex,
               trimmed[trimmed.startIndex..<dot].allSatisfy(\.isNumber), trimmed[trimmed.index(after: dot)...].hasPrefix(" ") {
                flush()
                blocks.append(.numbered(String(trimmed[trimmed.startIndex..<dot]), String(trimmed[trimmed.index(dot, offsetBy: 2)...]), indent: indent))
                continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                let q = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if case .quote(let prev)? = blocks.last { blocks[blocks.count - 1] = .quote(prev + "\n" + q) } else { blocks.append(.quote(q)) }
                continue
            }
            para.append(line)
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"), lang: lang)) }
        flush()
        return blocks
    }

    private static func makeInline(_ s: String, size: CGFloat) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        var codeRanges: [Range<AttributedString.Index>] = []
        var linkRanges: [Range<AttributedString.Index>] = []
        for run in a.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) { codeRanges.append(run.range) }
            if run.link != nil { linkRanges.append(run.range) }
        }
        for r in codeRanges {
            #if os(macOS)
            a[r].font = .system(size: Theme.MacFont.inlineCodeSize(reading: size), weight: .regular, design: .monospaced)
            #else
            a[r].font = .system(size: size - 2.5, weight: .regular, design: .monospaced)
            #endif
            a[r].foregroundColor = Theme.codeInk
            a[r].backgroundColor = Theme.codeBg
            // `out/report.pdf`, `src/App.swift:42`: tap opens the file (MarkdownView's openURL handler)
            if a[r].link == nil, let url = MarkdownImages.fileLink(String(a[r].characters)) { a[r].link = url }
        }
        for r in linkRanges { a[r].foregroundColor = Theme.accent }
        return a
    }

    /// A block placed on the message's reveal cursor: it starts where the blocks above it end.
    struct Piece: Equatable {
        let block: Block
        let start: Double
        let units: Double
    }

    /// Text and code count their drawn characters; tables, images, embeds and rules count as one short word.
    static func units(_ b: Block) -> Double {
        switch b {
        case .heading(_, let t), .paragraph(let t), .quote(let t): return Double(inlineEntry(t).units)
        case .bullet(let t, _), .numbered(_, let t, _): return Double(inlineEntry(t).units)
        case .code(let c, _): return Double(c.count)
        case .table, .rule, .embed, .image, .mentionedImages: return StreamReveal.blockUnits
        }
    }

    static func pieces(_ blocks: [Block], startingAt initial: Double = 0) -> (pieces: [Piece], total: Double) {
        var out: [Piece] = []
        out.reserveCapacity(blocks.count)
        var start: Double = initial
        for b in blocks {
            let u = units(b)
            out.append(Piece(block: b, start: start, units: u))
            start += u
        }
        return (out, start)
    }

    /// The answer streaming right now: what has arrived is laid out at once, and its newest characters fade in at
    /// a steady pace instead of jumping in network-sized chunks. Off by default (history, thoughts, plans).
    var live = false

    @Environment(\.embedAgent) private var agent
    @Environment(\.transcriptSession) private var session
    @State private var linkedFile: FileRef?

    var body: some View {
        // parsed once per settled message (LRU cached across scrolls and conversation switches); live streams parse incrementally
        let plan = MarkdownView.cachedPlan(text, streaming: live)
        // read here (the Mac's text zoom changes it) and handed down: the blocks are Equatable and skip redraws
        let size = Theme.readingSize
        MarkdownStream(pieces: plan.pieces, total: plan.total, live: live, size: size)
            .font(.system(size: size))
            .foregroundStyle(Theme.textPrimary)
            .textSelection(.enabled)
            // links to files on the agent's host ([report](out/report.pdf), file:///…) open in the file viewer
            .environment(\.openURL, OpenURLAction { url in
                guard let path = MarkdownImages.localPath(of: url) else { return .systemAction }
                linkedFile = FileRef(path: path)
                return .handled
            })
            .sheet(item: $linkedFile) { f in FileViewer(path: f.path, agent: agent, sessionId: session) }
    }
}
