import SwiftUI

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

    static func mentions(_ text: String, streamingTail: Bool = false) -> [String] {
        guard text.contains(".") else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for m in mention.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let matchEnd = m.range.location + m.range.length
            if streamingTail {
                // While streaming the active tail block, hold back any match that still reaches the end of the text
                // (or is followed only by a lone trailing dot), because the next token could extend it (.bak, .tiff, …).
                let isClosedLink = m.range(at: 2).location != NSNotFound
                if !isClosedLink {
                    if matchEnd >= ns.length { continue }
                    if matchEnd == ns.length - 1 && ns.character(at: matchEnd) == 0x2E /* '.' */ { continue }
                }
            }
            for g in 1...4 where m.range(at: g).location != NSNotFound {
                let s = ns.substring(with: m.range(at: g)).trimmingCharacters(in: .whitespaces)
                if s.contains("*") || s.contains("{") || s.contains("$") || s.contains(" ") || s.lowercased().hasPrefix("http") { continue }
                out.append(s)
            }
        }
        return out
    }

    /// After each text block, the images its text mentions (each image once per message, at most 8).
    static func addMentions(_ blocks: [MarkdownView.Block], streamingTail: Bool = false) -> [MarkdownView.Block] {
        var seen = Set<String>()
        var shown = 0
        return addMentions(blocks, seen: &seen, shown: &shown, streamingTail: streamingTail)
    }

    static func addMentions(_ blocks: [MarkdownView.Block], seen: inout Set<String>, shown: inout Int, streamingTail: Bool = false) -> [MarkdownView.Block] {
        for b in blocks { if case .image(let s, _) = b { seen.insert(s) } }
        var out: [MarkdownView.Block] = []
        out.reserveCapacity(blocks.count)
        for (idx, b) in blocks.enumerated() {
            out.append(b)
            guard shown < 8 else { continue }
            let text: String
            switch b {
            case .paragraph(let t), .quote(let t), .heading(_, let t): text = t
            case .bullet(let t, _), .numbered(_, let t, _): text = t
            case .table(let h, let rows, _): text = (h + rows.flatMap { $0 }).joined(separator: "\n")
            default: continue
            }
            let isTail = streamingTail && idx == blocks.count - 1
            var found: [String] = []
            for s in mentions(text, streamingTail: isTail) where !seen.contains(s) && shown + found.count < 8 { seen.insert(s); found.append(s) }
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
