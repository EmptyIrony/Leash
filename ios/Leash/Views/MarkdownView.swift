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

/// Drives the reveal cursor of one message: seeds it to what is on screen, then eases it to the end of each chunk.
/// Static (every block settled) when the message isn't live, with Reduce Motion, and with VoiceOver.
private struct MarkdownStream: View {
    let pieces: [MarkdownView.Piece]
    let total: Double
    let live: Bool
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// Reveal progress through the whole message, in units (see `MarkdownView.units(_:)`); only read while `revealing`.
    @State private var cursor: Double = 0
    @State private var revealing = false
    @State private var settleTask: Task<Void, Never>?

    private var canReveal: Bool { live && !reduceMotion && !voiceOver }

    var body: some View {
        MarkdownReveal(pieces: pieces, cursor: cursor, full: !revealing, size: size)
            // what is on screen when the view appears (history, replay, a lazy row scrolled back in) shows at once
            .onAppear { if canReveal { seed(total) } }
            .onDisappear { settleTask?.cancel(); settleTask = nil }
            .onChange(of: live) { _, now in
                if now && canReveal && !revealing { seed(total) }
                // done streaming (a tool call came after it, the turn ended): the plain, selectable text, even if a
                // reveal frame was left behind
                else if !now && revealing {
                    settleTask?.cancel(); settleTask = nil
                    snap { revealing = false }
                }
            }
            .onChange(of: reduceMotion || voiceOver) { _, off in if off && revealing { settleTask?.cancel(); settleTask = nil; snap { revealing = false } } }
            .onChange(of: total) { _, newTotal in advance(to: newTotal) }
    }

    private func snap(_ change: () -> Void) {
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t, change)
    }

    /// Starts revealing from what is already shown (never seed and animate in one update: the animation would
    /// start from the unseeded value).
    private func seed(_ total: Double) {
        snap {
            cursor = total + StreamReveal.tail
            revealing = true
        }
    }

    /// A new chunk: ease the cursor to the end of everything received (plus the fading tail, so the last characters
    /// settle fully at a pause), linearly, faster for bigger chunks.
    private func advance(to total: Double) {
        guard canReveal else {
            if revealing { snap { revealing = false } }
            return
        }
        guard revealing else { seed(total); return }
        let target = total + StreamReveal.tail
        let delta = target - cursor
        guard delta > 0 else { return }   // never backwards: closing "**" shortens the count
        if delta > StreamReveal.snapUnits {
            settleTask?.cancel(); settleTask = nil
            snap { cursor = target }   // a catch-up burst: show it, don't type it out
            return
        }
        let duration = min(0.35, max(0.10, delta / 120))
        withAnimation(.linear(duration: duration)) { cursor = target }
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration + 0.15))
            guard !Task.isCancelled, revealing, cursor == target else { return }
            snap { cursor = target + 0.001 }
        }
    }
}

/// Constants for the streaming reveal, shared by the views and the renderer.
enum StreamReveal {
    /// Characters across which the newest text fades (and un-blurs) in.
    static let tail: Double = 8
    /// What a table, image, embed or rule counts as; it fades in as a whole across this many units.
    static let blockUnits: Double = 12
    /// Chunks bigger than this appear at once.
    static let snapUnits: Double = 1500
}

/// The message's blocks, each shown as far as the cursor has reached. Animatable: SwiftUI interpolates `cursor`
/// frame by frame, and blocks the cursor is not passing through compare equal and are skipped.
private struct MarkdownReveal: View, Animatable {
    let pieces: [MarkdownView.Piece]
    var cursor: Double
    let full: Bool
    let size: CGFloat
    #if os(macOS)
    /// Settled text runs drawn by TextKit (MacMarkdownText) so a selection crosses blocks; false: one SwiftUI `Text`
    /// per block, as before.
    @AppStorage("macTextKitMarkdown") private var textKit = true
    #endif

    var animatableData: Double {
        get { cursor }
        set { cursor = newValue }
    }

    private func shown(_ p: MarkdownView.Piece) -> Double {
        let end = p.units + StreamReveal.tail
        if full { return end }
        return min(max(cursor - p.start, 0), end)
    }

    var body: some View {
        #if os(macOS)
        // spacing by what meets: list items group tight, headings get room above and hug what follows
        VStack(alignment: .leading, spacing: 0) {
            if full && textKit {
                let segments = Self.segments(pieces)
                ForEach(segments.indices, id: \.self) { s in
                    segmentView(segments[s].kind)
                        .padding(.top, segments[s].gap)
                }
            } else {
                ForEach(pieces.indices, id: \.self) { i in
                    MarkdownBlockView(block: pieces[i].block, units: pieces[i].units, shown: shown(pieces[i]), size: size)
                        .equatable()
                        .padding(.top, i == 0 ? 0 : Self.gap(after: pieces[i - 1].block, before: pieces[i].block))
                }
            }
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            if full {
                let segments = Self.iosSegments(pieces)
                ForEach(segments.indices, id: \.self) { s in
                    iosSegmentView(segments[s].kind)
                        .padding(.top, segments[s].gap)
                }
            } else {
                ForEach(pieces.indices, id: \.self) { i in
                    MarkdownBlockView(block: pieces[i].block, units: pieces[i].units, shown: shown(pieces[i]), size: size)
                        .equatable()
                        .padding(.top, i == 0 ? 0 : Self.iosGap(after: pieces[i - 1].block, before: pieces[i].block))
                }
            }
        }
        #endif
    }

    #if os(iOS)
    private enum IOSSegmentKind {
        case text([IOSMarkdownText.Item])
        case block(Int)
    }

    private struct IOSSegment {
        var kind: IOSSegmentKind
        let gap: CGFloat
    }

    private static func isIOSRunText(_ b: MarkdownView.Block) -> Bool {
        switch b {
        case .heading, .paragraph, .bullet, .numbered, .quote: return true
        case .code, .table, .rule, .embed, .image, .mentionedImages: return false
        }
    }

    private static func iosSegments(_ pieces: [MarkdownView.Piece]) -> [IOSSegment] {
        var out: [IOSSegment] = []
        for (i, p) in pieces.enumerated() {
            let g = i == 0 ? 0 : iosGap(after: pieces[i - 1].block, before: p.block)
            if isIOSRunText(p.block) {
                if let last = out.last, case .text(var items) = last.kind {
                    items.append(IOSMarkdownText.Item(block: p.block, spacingBefore: g))
                    out[out.count - 1].kind = .text(items)
                } else {
                    out.append(IOSSegment(kind: .text([IOSMarkdownText.Item(block: p.block, spacingBefore: 0)]), gap: g))
                }
            } else {
                out.append(IOSSegment(kind: .block(i), gap: g))
            }
        }
        return out
    }

    @ViewBuilder private func iosSegmentView(_ kind: IOSSegmentKind) -> some View {
        switch kind {
        case .text(let items):
            IOSMarkdownText(items: items, size: size).equatable()
        case .block(let i):
            MarkdownBlockView(block: pieces[i].block, units: pieces[i].units, shown: shown(pieces[i]), size: size)
                .equatable()
        }
    }

    private static func iosGap(after previous: MarkdownView.Block, before block: MarkdownView.Block) -> CGFloat {
        switch block {
        case .heading: return 16
        default: break
        }
        if case .heading = previous { return 6 }
        switch (previous, block) {
        case (.bullet, .bullet), (.numbered, .numbered), (.bullet, .numbered), (.numbered, .bullet): return 6
        default: break
        }
        switch block {
        case .code, .table: return 12
        default: break
        }
        switch previous {
        case .code, .table: return 12
        default: return 10
        }
    }
    #endif

    #if os(macOS)
    /// Consecutive text blocks as one TextKit run, or one other block (code, table, image, embed, rule).
    enum SegmentKind {
        case text([MacMarkdownText.Item])
        case block(Int)
    }

    struct Segment {
        var kind: SegmentKind
        /// Space above it (the gap before its first block).
        let gap: CGFloat
    }

    static func isRunText(_ b: MarkdownView.Block) -> Bool {
        switch b {
        case .heading, .paragraph, .bullet, .numbered, .quote: return true
        case .code, .table, .rule, .embed, .image, .mentionedImages: return false
        }
    }

    static func segments(_ pieces: [MarkdownView.Piece]) -> [Segment] {
        var out: [Segment] = []
        for (i, p) in pieces.enumerated() {
            let g = i == 0 ? 0 : gap(after: pieces[i - 1].block, before: p.block)
            if isRunText(p.block) {
                if let last = out.last, case .text(var items) = last.kind {
                    items.append(MacMarkdownText.Item(block: p.block, spacingBefore: g))
                    out[out.count - 1].kind = .text(items)
                } else {
                    out.append(Segment(kind: .text([MacMarkdownText.Item(block: p.block, spacingBefore: 0)]), gap: g))
                }
            } else {
                out.append(Segment(kind: .block(i), gap: g))
            }
        }
        return out
    }

    @ViewBuilder private func segmentView(_ kind: SegmentKind) -> some View {
        switch kind {
        case .text(let items):
            MacMarkdownText(items: items, size: size).equatable()
        case .block(let i):
            MarkdownBlockView(block: pieces[i].block, units: pieces[i].units, shown: shown(pieces[i]), size: size)
                .equatable()
        }
    }

    /// The space between two blocks of an answer on the Mac.
    static func gap(after previous: MarkdownView.Block, before block: MarkdownView.Block) -> CGFloat {
        switch block {
        case .heading(let level, _): return level == 1 ? 22 : (level == 2 ? 20 : 16)
        default: break
        }
        if case .heading = previous { return 6 }
        switch (previous, block) {
        case (.bullet, .bullet), (.numbered, .numbered), (.bullet, .numbered), (.numbered, .bullet): return 6
        default: break
        }
        switch block {
        case .code, .table: return 16
        default: break
        }
        switch previous {
        case .code, .table: return 16
        default: return 11
        }
    }
    #endif
}

/// One markdown block. `shown` runs from 0 to `units + tail`; at the end the block is settled and draws exactly as
/// a static message does (plain text, selectable).
private struct MarkdownBlockView: View, Equatable {
    let block: MarkdownView.Block
    let units: Double
    let shown: Double
    /// Reading size (the Mac's text zoom): part of equality, so a zoom redraws every block.
    let size: CGFloat

    private var settled: Bool { shown >= units + StreamReveal.tail }
    /// List markers, quote bars and the code card arrive with their first characters.
    private var chrome: Double { settled ? 1 : min(1, shown / StreamReveal.tail) }
    /// Tables, images, embeds and rules fade in as a whole.
    private var whole: Double { settled ? 1 : min(1, shown / StreamReveal.blockUnits) }

    /// While revealing, the text draws through the renderer (selection would bypass it, and the block is still
    /// changing anyway); once settled it is the plain, selectable text.
    @ViewBuilder private func reveal(_ text: Text) -> some View {
        if settled {
            text
        } else {
            text
                .textRenderer(RevealRenderer(shown: shown, total: units))
                .textSelection(.disabled)
        }
    }

    #if os(macOS)
    var body: some View {
        let spacing = Theme.MacFont.readingLineSpacing
        switch block {
        case .heading(let l, let t):
            reveal(Text(MarkdownView.inline(t, size: size)).font(.system(size: size + (l == 1 ? 4 : (l == 2 ? 2 : 0.5)), weight: .semibold)))
                .lineSpacing(4)
        case .paragraph(let t):
            reveal(Text(MarkdownView.inline(t, size: size))).lineSpacing(spacing).fixedSize(horizontal: false, vertical: true)
        case .bullet(let t, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(Theme.textSecondary).frame(width: 4.5, height: 4.5).opacity(chrome)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + size * 0.25 }
                reveal(Text(MarkdownView.inline(t, size: size))).lineSpacing(spacing).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, 6 + CGFloat(indent) * 18)
        case .numbered(let n, let t, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(n + ".").foregroundStyle(Theme.textSecondary).monospacedDigit().opacity(chrome)
                reveal(Text(MarkdownView.inline(t, size: size))).lineSpacing(spacing).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, 2 + CGFloat(indent) * 18)
        case .quote(let t):
            HStack(spacing: 10) {
                Capsule().fill(Theme.accent.opacity(0.35)).frame(width: 2.5).opacity(chrome)
                reveal(Text(MarkdownView.inline(t, size: size))).lineSpacing(spacing).foregroundStyle(Theme.textSecondary)
            }
            .padding(.vertical, 2)
        case .code(let c, let lang):
            CodeBlockView(code: c, lang: lang) {
                reveal(Text(c).font(.system(size: size - 1.5, design: .monospaced)))
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(12)
            }
            .opacity(chrome)
        case .rule:
            Rectangle().fill(Theme.macHairline).frame(height: 1).padding(.vertical, 4).opacity(whole)
        case .table(let header, let rows, let align):
            MarkdownTable(header: header, rows: rows, align: align).opacity(whole)
        case .embed(let src):
            AgentEmbedView(src: src).padding(.vertical, 2).opacity(whole)
        case .image(let src, let alt):
            MarkdownImage(src: src, alt: alt).padding(.vertical, 2).opacity(whole)
        case .mentionedImages(let srcs):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(srcs, id: \.self) { MarkdownImage(src: $0, quiet: true) }
            }
            .opacity(whole)
        }
    }
    #else
    var body: some View {
        switch block {
        case .heading(let l, let t):
            reveal(Text(MarkdownView.inline(t)).font(.system(size: l == 1 ? 19 : (l == 2 ? 17 : 16), weight: .semibold))).padding(.top, 6)
        case .paragraph(let t):
            reveal(Text(MarkdownView.inline(t))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        case .bullet(let t, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Theme.textTertiary).frame(width: 4, height: 4).opacity(chrome)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 5 }
                reveal(Text(MarkdownView.inline(t))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, 4 + CGFloat(indent) * 16)
        case .numbered(let n, let t, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(n + ".").foregroundStyle(Theme.textTertiary).monospacedDigit().opacity(chrome)
                reveal(Text(MarkdownView.inline(t))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, CGFloat(indent) * 16)
        case .quote(let t):
            HStack(spacing: 10) {
                Capsule().fill(Theme.accent.opacity(0.35)).frame(width: 2).opacity(chrome)
                reveal(Text(MarkdownView.inline(t))).lineSpacing(4).foregroundStyle(Theme.textSecondary)
            }
            .padding(.vertical, 2)
        case .code(let c, let lang):
            CodeBlockView(code: c, lang: lang) {
                reveal(Text(c).font(.system(size: 13, design: .monospaced)))
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
            .opacity(chrome)
        case .rule:
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 4).opacity(whole)
        case .table(let header, let rows, let align):
            MarkdownTable(header: header, rows: rows, align: align).opacity(whole)
        case .embed(let src):
            AgentEmbedView(src: src).padding(.vertical, 2).opacity(whole)
        case .image(let src, let alt):
            MarkdownImage(src: src, alt: alt).padding(.vertical, 2).opacity(whole)
        case .mentionedImages(let srcs):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(srcs, id: \.self) { MarkdownImage(src: $0, quiet: true) }
            }
            .opacity(whole)
        }
    }
    #endif
}

/// Fenced code block with horizontal scroll-edge fades only on edges that actually overflow.
private struct CodeBlockView<Content: View>: View {
    let code: String
    let lang: String
    @ViewBuilder let content: () -> Content

    private struct EdgeOverflow: Equatable {
        var leading = false
        var trailing = false
    }

    @State private var overflow = EdgeOverflow()
    @State private var copied = false

    #if os(macOS)
    /// A 30 pt bar over the code: its language, and Copy in words that turn into "Copied" for a moment.
    private var header: some View {
        HStack(spacing: 8) {
            Text(lang.isEmpty ? "code" : lang).font(Theme.MacFont.codeMeta).foregroundStyle(Theme.textSecondary)
            Spacer()
            Button {
                Platform.copy(code)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                    if copied { Text("Copied") } else { Text("Copy") }
                }
                .font(Theme.MacFont.codeMeta)
                .foregroundStyle(copied ? Theme.success : Theme.textSecondary)
                .padding(.horizontal, 7).frame(height: 22)
                .macHover(cornerRadius: 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .animation(Motion.quick, value: copied)
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.macHairline).frame(height: 1) }
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            header
            #else
            HStack {
                Text(lang.isEmpty ? "code" : lang).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    Platform.copy(code)
                    Haptics.impact(.light, intensity: 0.65)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                        if copied { Text("Copied") }
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(copied ? Theme.success : Theme.textSecondary)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .animation(Motion.quick, value: copied)
            }
            .padding(.horizontal, 10).padding(.top, 6)
            #endif
            ScrollView(.horizontal, showsIndicators: false) {
                content()
            }
            .onScrollGeometryChange(for: EdgeOverflow.self) { g in
                let hasOverflow = g.contentSize.width > g.containerSize.width + 1
                let visibleLeading = g.contentOffset.x + g.contentInsets.leading
                let visibleTrailing = visibleLeading + g.containerSize.width
                return EdgeOverflow(
                    leading: hasOverflow && visibleLeading > 1,
                    trailing: hasOverflow && visibleTrailing < g.contentSize.width - 1
                )
            } action: { _, next in
                if overflow != next { overflow = next }
            }
            .mask {
                HStack(spacing: 0) {
                    if overflow.leading {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 18)
                    }
                    Rectangle().fill(.black)
                    if overflow.trailing {
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 24)
                    }
                }
            }
        }
        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        #if os(macOS)
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
        #else
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
        #endif
    }
}

/// Draws a text up to the reveal cursor: glyphs well behind it as usual, the last `tail` of them fading in from a
/// slight blur, the rest not at all (their space is already laid out, so nothing moves). Glyphs are mapped onto the
/// block's character units proportionally, so ligatures, emoji and line breaks don't throw the pace off.
/// Not animatable itself: `MarkdownReveal` interpolates the cursor and hands each frame its value.
struct RevealRenderer: TextRenderer {
    var shown: Double
    var total: Double

    var displayPadding: EdgeInsets { EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2) }   // room for the blur

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let tail = StreamReveal.tail
        if shown >= total + tail {
            for line in layout { ctx.draw(line) }
            return
        }
        var glyphs = 0
        for line in layout {
            for run in line { glyphs += run.count }
        }
        let scale: Double = glyphs > 0 ? total / Double(glyphs) : 1
        var g = 0
        for line in layout {
            for run in line {
                let first = g
                g += run.count
                if Double(first) * scale >= shown { continue }   // not reached yet
                if Double(g) * scale <= shown - tail {            // fully in
                    ctx.draw(run)
                    continue
                }
                for (i, slice) in run.enumerated() {
                    let alpha = min(1, max(0, (shown - Double(first + i) * scale) / tail))
                    if alpha <= 0 { continue }
                    var c = ctx
                    c.opacity = alpha
                    if alpha < 1 {
                        #if os(iOS)
                        // Micro-vertical rise avoids 8 offscreen Metal Gaussian blur passes per frame on iPhone GPU
                        c.translateBy(x: 0, y: CGFloat(1 - alpha) * 1.4)
                        #else
                        let radius = slice.typographicBounds.rect.height / 14 * CGFloat(1 - alpha)
                        c.addFilter(.blur(radius: radius))
                        #endif
                    }
                    c.draw(slice, options: .disablesSubpixelQuantization)
                }
            }
        }
    }
}

/// GFM table as an inset card: measured column widths (fills the width when it fits, wraps long columns, scrolls
/// sideways inside the card only when it must), hairline row separators, quiet header.
struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    let align: [Int]
    @Environment(\.displayScale) private var displayScale
    /// Starts at the width the last table measured (every transcript table gets the same one), so a lazy row
    /// scrolled back in lays out at its real height at once instead of re-wrapping after it's measured.
    @State private var available: CGFloat = MarkdownTable.lastWidth
    @MainActor private static var lastWidth: CGFloat = 0

    // Dynamic Type text styles: body cells .subheadline, header .footnote semibold
    #if os(iOS)
    private static var cellFont: UIFont { .preferredFont(forTextStyle: .subheadline) }
    private static var headerFont: UIFont { UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .semibold) }
    #else
    // the Mac names its sizes (its .subheadline / .footnote are 11 / 10 pt); measured and drawn with the same fonts
    private static var cellFont: NSFont { .systemFont(ofSize: 13.5) }
    private static var headerFont: NSFont { .systemFont(ofSize: 12.5, weight: .semibold) }
    #endif
    @Environment(\.dynamicTypeSize) private var dynamicType   // re-measure when the text size changes
    private static let padH: CGFloat = 12
    private static let padV: CGFloat = 10
    private static let minText: CGFloat = 44
    private static let wrapAt: CGFloat = 240   // text width a column wraps at when the table has to scroll

    #if os(macOS)
    private static let showsScroller = true
    #else
    private static let showsScroller = false
    #endif

    private var columns: Int { max(header.count, rows.map(\.count).max() ?? 0) }

    private func text(_ row: [String], _ c: Int) -> String { row.indices.contains(c) ? row[c] : "" }

    /// Columns of numbers read right-aligned when the markdown doesn't say otherwise.
    private func isNumeric(_ col: Int) -> Bool {
        let vals = rows.map { text($0, col).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "-" && $0 != "—" }
        guard !vals.isEmpty else { return false }
        return vals.allSatisfy { $0.range(of: #"^[-+±~≈]?[$€¥£]?[0-9][0-9,._ ]*(%|[kKmMbB]|ms|s|x|×)?$"#, options: .regularExpression) != nil }
    }

    /// GFM ":---" (3) is explicitly leading; only an unspecified "---" (0) column of numbers becomes trailing.
    private func alignment(_ col: Int) -> (Alignment, TextAlignment) {
        let a = align.indices.contains(col) ? align[col] : 0
        if a == 0 && isNumeric(col) { return (.trailing, .trailing) }
        switch a {
        case 1: return (.center, .center)
        case 2: return (.trailing, .trailing)
        default: return (.leading, .leading)
        }
    }

    /// One-line width of a cell's rendered text (markdown markers removed).
    private static func lineWidth(_ s: String, font: PlatformFont) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let plain = String(MarkdownView.inline(s, size: font.pointSize).characters)
        return plain.components(separatedBy: "\n").map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
    }

    /// Text width per column for the space we have.
    private func widths(natural: [CGFloat]) -> [CGFloat] {
        let n = natural.map { max($0, Self.minText) }
        let room = available - CGFloat(columns) * Self.padH * 2
        guard available > 0 else { return n.map { min($0, Self.wrapAt) } }
        let total = n.reduce(0, +)
        if total <= room {
            // fits on one line each: share the spare width so the card spans the column
            let extra = (room - total) / CGFloat(max(1, columns))
            return n.map { $0 + extra }
        }
        // wrap the long columns first: shrink the widest ones toward a common cap until it fits
        let sorted = n.sorted()
        var cap = sorted.last ?? Self.wrapAt
        var lo = Self.minText, hi = cap
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if n.map({ min($0, mid) }).reduce(0, +) <= room { lo = mid } else { hi = mid }
        }
        cap = lo
        if cap >= 120 {
            let w = n.map { min($0, cap) }
            let spare = room - w.reduce(0, +)
            let wrapped = n.indices.filter { n[$0] > cap }
            return w.indices.map { i in wrapped.contains(i) ? w[i] + spare / CGFloat(max(1, wrapped.count)) : w[i] }
        }
        // too many columns for the screen: wrap at a readable width and scroll sideways
        return n.map { min($0, Self.wrapAt) }
    }

    private final class LayoutKey: NSObject {
        let header: [String]
        let rows: [[String]]
        let align: [Int]
        let width: Int
        let typeHash: Int
        let precomputedHash: Int
        init(header: [String], rows: [[String]], align: [Int], width: CGFloat, dynamicType: DynamicTypeSize) {
            self.header = header
            self.rows = rows
            self.align = align
            self.width = Int((width * 2).rounded())
            self.typeHash = dynamicType.hashValue
            var h = Hasher()
            h.combine(header)
            h.combine(rows)
            h.combine(align)
            h.combine(self.width)
            h.combine(self.typeHash)
            self.precomputedHash = h.finalize()
        }
        override var hash: Int { precomputedHash }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? LayoutKey else { return false }
            return precomputedHash == other.precomputedHash && width == other.width && typeHash == other.typeHash
                && align == other.align && header == other.header && rows == other.rows
        }
    }

    private final class LayoutEntry: NSObject {
        let widths: [CGFloat]
        let aligns: [(Alignment, TextAlignment)]
        init(widths: [CGFloat], aligns: [(Alignment, TextAlignment)]) {
            self.widths = widths
            self.aligns = aligns
        }
    }

    @MainActor private static let layoutCache: NSCache<LayoutKey, LayoutEntry> = {
        let c = NSCache<LayoutKey, LayoutEntry>()
        c.countLimit = 256
        return c
    }()

    @MainActor private func cachedLayout() -> (widths: [CGFloat], aligns: [(Alignment, TextAlignment)]) {
        let key = LayoutKey(header: header, rows: rows, align: align, width: available, dynamicType: dynamicType)
        if let hit = Self.layoutCache.object(forKey: key) {
            return (hit.widths, hit.aligns)
        }
        let natural = (0..<columns).map { c in
            max(Self.lineWidth(text(header, c), font: Self.headerFont),
                rows.map { Self.lineWidth(text($0, c), font: Self.cellFont) }.max() ?? 0)
        }
        let w = widths(natural: natural)
        let aligns = (0..<columns).map(alignment)
        Self.layoutCache.setObject(LayoutEntry(widths: w, aligns: aligns), forKey: key)
        return (w, aligns)
    }

    var body: some View {
        let layout = cachedLayout()
        let w = layout.widths
        let aligns = layout.aligns
        let hairline = 1 / max(displayScale, 1)
        // the Mac shows the sideways scroller of a table too wide for the column: with a mouse there is no other
        // cue (or way, short of shift-scrolling) to reach its right side
        ScrollView(.horizontal, showsIndicators: Self.showsScroller) {
            VStack(alignment: .leading, spacing: 0) {
                #if os(macOS)
                row(header, widths: w, aligns: aligns, isHeader: true)
                    .background(Theme.macSunkenBg)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    Rectangle().fill(Theme.macHairline).frame(height: 1)
                    row(r, widths: w, aligns: aligns, isHeader: false)
                }
                #else
                row(header, widths: w, aligns: aligns, isHeader: true)
                    .background(Theme.textPrimary.opacity(0.045))
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    Rectangle().fill(Theme.hairline).frame(height: hairline)
                    row(r, widths: w, aligns: aligns, isHeader: false)
                }
                #endif
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        #if os(macOS)
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
        #else
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: hairline))
        #endif
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0; Self.lastWidth = $0 }
        .padding(.vertical, 4)
    }

    private func row(_ cells: [String], widths: [CGFloat], aligns: [(Alignment, TextAlignment)], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<columns, id: \.self) { c in
                let (frameAlign, textAlign) = aligns[c]
                let font = isHeader ? Self.headerFont : Self.cellFont
                Text(MarkdownView.inline(text(cells, c), size: font.pointSize))
                    #if os(macOS)
                    .font(isHeader ? .system(size: 12.5, weight: .semibold) : .system(size: 13.5))
                    #else
                    .font(isHeader ? .footnote.weight(.semibold) : .subheadline)
                    #endif
                    .monospacedDigit()
                    .foregroundStyle(isHeader ? Theme.textSecondary : Theme.textPrimary)
                    .lineSpacing(isHeader ? 0 : 3)
                    .multilineTextAlignment(textAlign)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: widths.indices.contains(c) ? widths[c] : Self.minText, alignment: frameAlign)
                    .padding(.horizontal, Self.padH)
                    .padding(.vertical, isHeader ? 8 : Self.padV)
                    .accessibilityAddTraits(isHeader ? .isHeader : [])
                    .accessibilityLabel(isHeader || text(header, c).isEmpty ? Text(text(cells, c)) : Text(verbatim: text(header, c) + ": " + text(cells, c)))
            }
        }
    }
}

/// Images in agent markdown: `![alt](src)` (also linked, `[![alt](src)](href)`, and HTML `<img src>`) become image
/// blocks; image paths an answer only lists (in code spans, links or bare) are shown under their paragraph if they load.
enum MarkdownImages {
    enum Piece: Equatable { case text(String), image(String, alt: String) }

    private static let imageTag = try! NSRegularExpression(
        pattern: #"\[?!\[([^\]\n]*)\]\(\s*<?([^)\s>]+)>?(?:\s+["'][^"'\n]*["'])?\s*\)(?:\]\([^)\n]*\))?|<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["'][^>]*>"#,
        options: [.caseInsensitive])
    private static let altAttr = try! NSRegularExpression(pattern: #"\balt\s*=\s*["']([^"']*)["']"#, options: [.caseInsensitive])
    /// half-streamed "![alt](sr" / "<img src=…" at the end of a line
    private static let partial = try! NSRegularExpression(pattern: #"(?:!\[[^\]\n]*(?:\]\([^)\n]*)?|<img\b[^>]*)$"#, options: [.caseInsensitive])
    private static let listMarker = try! NSRegularExpression(pattern: #"^\s*(?:[-*+]|\d+[.)])?\s*$"#)

    /// Splits one markdown line into text and images; nil when the line has no image syntax.
    static func pieces(_ line: String) -> [Piece]? {
        guard line.contains("![") || line.range(of: "<img", options: .caseInsensitive) != nil else { return nil }
        let ns = line as NSString
        let matches = imageTag.matches(in: line, range: NSRange(location: 0, length: ns.length))
        var out: [Piece] = []
        var cursor = 0
        var used = 0
        func text(_ s: String) {
            let r = NSRange(location: 0, length: (s as NSString).length)
            if listMarker.firstMatch(in: s, range: r) == nil { out.append(.text(s)) }
        }
        for m in matches {
            // inside a code span (odd number of backticks before it) it is an example, not an image
            if ns.substring(to: m.range.location).filter({ $0 == "`" }).count % 2 == 1 { continue }
            used += 1
            text(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
            if m.range(at: 2).location != NSNotFound {
                out.append(.image(ns.substring(with: m.range(at: 2)), alt: ns.substring(with: m.range(at: 1))))
            } else if m.range(at: 3).location != NSNotFound {
                let tag = ns.substring(with: m.range)
                let alt = altAttr.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length))
                    .map { (tag as NSString).substring(with: $0.range(at: 1)) } ?? ""
                out.append(.image(ns.substring(with: m.range(at: 3)), alt: alt))
            }
        }
        var tail = ns.substring(from: cursor)
        let tns = tail as NSString
        if let p = partial.firstMatch(in: tail, range: NSRange(location: 0, length: tns.length)) { tail = tns.substring(to: p.range.location) }
        if used == 0 && tail == line { return nil }
        if !tail.isEmpty { text(tail) }
        return out
    }

    /// `out/shot.png`, [shot](out/shot.png), file:///…/shot.png, /abs/shot.png, ~/shot.png
    private static let mention: NSRegularExpression = {
        let ext = #"\.(?:png|jpe?g|gif|webp|heic|bmp|tiff?)"#
        let code = "`([^`\\n]+?" + ext + ")`"
        let link = #"\]\(\s*<?([^)\s>]+?"# + ext + #")>?\s*\)"#
        let end = #"(?!\w)(?!\.\w)"#   // "a.png." ends a sentence; "a.png.bak" is not an image
        let uri = #"(file://[^\s)<>"'`]+?"# + ext + #")"# + end
        let bare = #"(?:^|(?<=[\s:：，,(（"']))((?:~/|/(?!/))[^\s<>()\[\]"'，。`]+?"# + ext + #")"# + end
        return try! NSRegularExpression(pattern: [code, link, uri, bare].joined(separator: "|"), options: [.caseInsensitive])
    }()

    static func mentions(_ text: String) -> [String] {
        guard text.contains(".") else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for m in mention.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            for g in 1...4 where m.range(at: g).location != NSNotFound {
                let s = ns.substring(with: m.range(at: g)).trimmingCharacters(in: .whitespaces)
                if s.contains("*") || s.contains("{") || s.contains("$") || s.contains(" ") || s.lowercased().hasPrefix("http") { continue }
                out.append(s)
            }
        }
        return out
    }

    /// After each text block, the images its text mentions (each image once per message, at most 8).
    static func addMentions(_ blocks: [MarkdownView.Block]) -> [MarkdownView.Block] {
        var seen = Set<String>()
        var shown = 0
        return addMentions(blocks, seen: &seen, shown: &shown)
    }

    static func addMentions(_ blocks: [MarkdownView.Block], seen: inout Set<String>, shown: inout Int) -> [MarkdownView.Block] {
        for b in blocks { if case .image(let s, _) = b { seen.insert(s) } }
        var out: [MarkdownView.Block] = []
        out.reserveCapacity(blocks.count)
        for b in blocks {
            out.append(b)
            guard shown < 8 else { continue }
            let text: String
            switch b {
            case .paragraph(let t), .quote(let t), .heading(_, let t): text = t
            case .bullet(let t, _), .numbered(_, let t, _): text = t
            case .table(let h, let rows, _): text = (h + rows.flatMap { $0 }).joined(separator: "\n")
            default: continue
            }
            var found: [String] = []
            for s in mentions(text) where !seen.contains(s) && shown + found.count < 8 { seen.insert(s); found.append(s) }
            if !found.isEmpty { shown += found.count; out.append(.mentionedImages(found)) }
        }
        return out
    }

    private static let fileScheme = "leash-file:"
    /// Not a Windows path (`%TEMP%\out.log`) nor one that starts with a shell variable (`$HOME/x.log`): those name no file
    /// the agent's host could hand over.
    private static let pathLike = try! NSRegularExpression(
        pattern: #"^(?!.*(?:\\|%\w+%|\$\{))(?!\$\w+/)(?:~/|/|\./|\.\./)?(?:[^\s/:*?"<>|`]+/)*[^\s/:*?"<>|`]+\.([A-Za-z0-9]{1,8})(?::\d+)?$"#)
    private static let fileExts: Set<String> = [
        "swift", "m", "h", "c", "cc", "cpp", "hpp", "rs", "go", "py", "rb", "js", "mjs", "cjs", "ts", "tsx", "jsx", "java", "kt",
        "cs", "php", "lua", "sh", "zsh", "bash", "ps1", "sql", "md", "txt", "log", "json", "jsonl", "yaml", "yml", "toml", "ini",
        "xml", "plist", "html", "htm", "css", "scss", "csv", "tsv", "pdf", "zip", "gz", "tgz", "tar", "7z", "rar", "dmg", "ipa",
        "apk", "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "ico", "mp3", "m4a", "wav", "mp4", "mov", "webm", "docx",
        "doc", "xlsx", "xls", "pptx", "key", "pages", "numbers", "ipynb", "gd", "tscn", "tres", "godot", "unity", "prefab",
        "xcstrings", "strings", "pbxproj", "lock", "env", "cfg", "conf", "patch", "diff", "wasm", "bin", "dat", "db", "sqlite",
    ]

    /// A tappable link for a code span that names a file: a path with a known extension (optionally ":line").
    static func fileLink(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.count <= 300, !t.contains("://") else { return nil }
        let ns = t as NSString
        guard let m = pathLike.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)),
              fileExts.contains(ns.substring(with: m.range(at: 1)).lowercased()) else { return nil }
        // a bare "name.ext" is a file only with a slash or a typical code/document extension (not "os.path")
        return URL(string: fileScheme + (t.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? t))
    }

    /// A link target that is a file on the agent's host (file://, an absolute / home / relative path); nil for web links.
    static func localPath(of url: URL) -> String? {
        if url.absoluteString.hasPrefix(fileScheme) {
            let rest = String(url.absoluteString.dropFirst(fileScheme.count))
            return rest.removingPercentEncoding ?? rest
        }
        if let scheme = url.scheme?.lowercased() {
            guard scheme == "file" else { return nil }
            return url.path.isEmpty ? nil : url.path
        }
        let raw = url.absoluteString
        guard !raw.isEmpty, !raw.hasPrefix("#") else { return nil }
        let path = raw.split(separator: "#", maxSplits: 1).first.map(String.init) ?? raw
        return path.removingPercentEncoding ?? path
    }
}
