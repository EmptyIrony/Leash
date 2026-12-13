import AppKit
import SwiftUI

/// A run of an answer's consecutive text blocks (headings, paragraphs, list items, quotes) on the Mac, drawn as one
/// TextKit text view so a drag selection runs across them. SwiftUI's selectable `Text` keeps a selection inside the
/// one `Text` it started in, and every block is a `Text` of its own, so a selection stopped at the end of a paragraph or
/// list item. Code blocks, tables, images and embeds stay SwiftUI views between runs (a selection ends at them).
///
/// Used for settled text only (MarkdownReveal): a block still revealing draws through the SwiftUI reveal renderer.
/// The layout mirrors `MarkdownBlockView`'s Mac branch: same fonts, line spacing, list indents and block gaps.
struct MacMarkdownText: NSViewRepresentable, Equatable {
    struct Item: Equatable, Hashable {
        let block: MarkdownView.Block
        /// Space above this block (MarkdownReveal.gap); ignored for the first item, whose gap sits outside the run.
        let spacingBefore: CGFloat
    }

    let items: [Item]
    /// Reading size (the Mac's text zoom).
    let size: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MarkdownTextView {
        let view = MarkdownTextView.make()
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MarkdownTextView, context: Context) {
        context.coordinator.openURL = context.environment.openURL
        view.show(items: items, size: size)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MarkdownTextView, context: Context) -> CGSize? {
        view.show(items: items, size: size)
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return view.fit(width: width)
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        /// MarkdownView's handler: files on the agent's host open in the file viewer, the rest go to the system.
        var openURL: OpenURLAction?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let openURL, let url = (link as? URL) ?? (link as? String).flatMap({ URL(string: $0) }) else { return false }
            openURL(url)
            return true
        }
    }

    // MARK: attributed text cache

    private final class CacheKey: NSObject {
        let items: [Item]
        let size: CGFloat
        let precomputedHash: Int
        init(items: [Item], size: CGFloat) {
            self.items = items
            self.size = size
            var h = Hasher()
            h.combine(items)
            h.combine(Int((size * 2).rounded()))
            self.precomputedHash = h.finalize()
        }
        override var hash: Int { precomputedHash }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return precomputedHash == other.precomputedHash && size == other.size && items == other.items
        }
    }

    private final class CachedAttributed: NSObject {
        let text: NSAttributedString
        let trailing: CGFloat
        init(text: NSAttributedString, trailing: CGFloat) {
            self.text = text
            self.trailing = trailing
        }
    }

    @MainActor private static let attributedCache: NSCache<CacheKey, CachedAttributed> = {
        let c = NSCache<CacheKey, CachedAttributed>()
        c.countLimit = 600
        return c
    }()

    /// The run as one attributed string (one paragraph per block, a block's own line breaks as line separators) and
    /// the line spacing TextKit adds under its last line, which SwiftUI's `lineSpacing` does not.
    @MainActor static func attributed(_ items: [Item], size: CGFloat) -> (text: NSAttributedString, trailing: CGFloat) {
        let key = CacheKey(items: items, size: size)
        if let hit = attributedCache.object(forKey: key) {
            return (hit.text, hit.trailing)
        }
        let built = buildAttributed(items, size: size)
        attributedCache.setObject(CachedAttributed(text: built.text, trailing: built.trailing), forKey: key)
        return built
    }

    @MainActor private static func buildAttributed(_ items: [Item], size: CGFloat) -> (text: NSAttributedString, trailing: CGFloat) {
        let out = NSMutableAttributedString()
        let primary = NSColor(Theme.textPrimary)
        let secondary = NSColor(Theme.textSecondary)
        let body = NSFont.systemFont(ofSize: size)
        let reading = Theme.MacFont.readingLineSpacing
        var previousSpacing: CGFloat = 0
        var previousQuote = false
        var previousFont = body
        var previousStyle = NSParagraphStyle.default

        for (index, item) in items.enumerated() {
            let style = NSMutableParagraphStyle()
            var font = body
            var color = primary
            var marker: NSAttributedString?
            var quote = false
            let inline: String
            switch item.block {
            case .heading(let level, let t):
                font = .systemFont(ofSize: size + (level == 1 ? 4 : (level == 2 ? 2 : 0.5)), weight: .semibold)
                style.lineSpacing = 4
                inline = t
            case .paragraph(let t):
                style.lineSpacing = reading
                inline = t
            case .bullet(let t, let indent):
                let lead = 6 + CGFloat(indent) * 18
                let start = lead + 4.5 + 10
                style.lineSpacing = reading
                style.firstLineHeadIndent = lead
                style.headIndent = start
                style.tabStops = [NSTextTab(textAlignment: .left, location: start)]
                marker = NSAttributedString(string: "\u{2022}\t", attributes: [.font: body, .foregroundColor: secondary])
                inline = t
            case .numbered(let n, let t, let indent):
                let lead = 2 + CGFloat(indent) * 18
                let digits = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
                let label = n + "."
                let width = ceil((label as NSString).size(withAttributes: [.font: digits]).width)
                let start = lead + width + 8
                style.lineSpacing = reading
                style.firstLineHeadIndent = lead
                style.headIndent = start
                style.tabStops = [NSTextTab(textAlignment: .left, location: start)]
                marker = NSAttributedString(string: label + "\t", attributes: [.font: digits, .foregroundColor: secondary])
                inline = t
            case .quote(let t):
                style.lineSpacing = reading
                style.firstLineHeadIndent = 12.5   // the 2.5 pt bar and 10 pt of room
                style.headIndent = 12.5
                color = secondary
                quote = true
                inline = t
            case .code, .table, .rule, .embed, .image, .mentionedImages:
                continue   // never grouped into a run (MarkdownReveal)
            }
            if index > 0 {
                // a quote keeps 2 pt above and below (its padding in the SwiftUI layout)
                let extra: CGFloat = (quote ? 2 : 0) + (previousQuote ? 2 : 0)
                style.paragraphSpacingBefore = max(0, item.spacingBefore + extra - previousSpacing)
                // the separator ends the paragraph above: its font and style, so it doesn't change that last line
                out.append(NSAttributedString(string: "\n", attributes: [.font: previousFont, .paragraphStyle: previousStyle]))
            }
            let start = out.length
            if let marker { out.append(marker) }
            out.append(runs(MarkdownView.inline(inline, size: size), font: font, color: color, size: size))
            let range = NSRange(location: start, length: out.length - start)
            // a block's own line breaks stay inside its paragraph (indent, spacing)
            out.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", options: [], range: range)
            out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: out.length - start))
            if quote { out.addAttribute(.leashQuote, value: true, range: NSRange(location: start, length: out.length - start)) }
            previousSpacing = style.lineSpacing
            previousQuote = quote
            previousFont = font
            previousStyle = style
        }
        return (out, previousSpacing)
    }

    /// MarkdownView.inline's runs in AppKit attributes: bold, italic and struck text, quiet inline code, links.
    @MainActor private static func runs(_ a: AttributedString, font base: NSFont, color: NSColor, size: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let codeFont = NSFont.monospacedSystemFont(ofSize: Theme.MacFont.inlineCodeSize(reading: size), weight: .regular)
        let codeInk = NSColor(Theme.codeInk)
        let codeBg = NSColor(Theme.codeBg)
        let accent = NSColor(Theme.accent)
        for run in a.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attrs: [NSAttributedString.Key: Any] = [:]
            var font = base
            if intent.contains(.code) {
                font = codeFont
                attrs[.foregroundColor] = codeInk
                attrs[.backgroundColor] = codeBg
            } else {
                if intent.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
                if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                attrs[.foregroundColor] = run.link != nil ? accent : color
            }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attrs[.link] = link }
            attrs[.font] = font
            out.append(NSAttributedString(string: String(a[run.range].characters), attributes: attrs))
        }
        return out
    }
}

extension NSAttributedString.Key {
    /// A quote's paragraphs: MarkdownTextView draws the bar beside them.
    static let leashQuote = NSAttributedString.Key("leashQuote")
}

/// The text view of a MacMarkdownText run: read-only, selectable, transparent, sized by SwiftUI (TextKit 1, so it lays
/// out like the measuring stack that sizes it).
final class MarkdownTextView: NSTextView {
    private var shownItems: [MacMarkdownText.Item]?
    private var shownSize: CGFloat = 0
    private var trailing: CGFloat = 0
    private var fits: [CGFloat: CGSize] = [:]

    static func make() -> MarkdownTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        layout.addTextContainer(container)
        let view = MarkdownTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.allowsUndo = false
        view.usesFontPanel = false
        view.isAutomaticLinkDetectionEnabled = false
        view.focusRingType = .none
        // colours come from the text's own attributes (inline code links keep the code ink); a link shows the hand
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        return view
    }

    func show(items: [MacMarkdownText.Item], size: CGFloat) {
        guard items != shownItems || size != shownSize else { return }
        shownItems = items
        shownSize = size
        fits.removeAll()
        let built = MacMarkdownText.attributed(items, size: size)
        trailing = built.trailing
        textStorage?.setAttributedString(built.text)
    }

    /// The run's size at `width` (nil: its widest line), from a measuring stack set up like this view's: measuring
    /// here would re-lay this view out at the probed width while it stays on screen at another.
    func fit(width: CGFloat?) -> CGSize {
        let key = width.map { ($0 * 2).rounded() / 2 } ?? -1
        if let hit = fits[key] { return hit }
        if let items = shownItems {
            let globalKey = MeasureKey(items: items, size: shownSize, width: key)
            if let cached = Self.globalFitCache.object(forKey: globalKey) {
                let sz = cached.sizeValue
                if fits.count > 8 { fits.removeAll() }
                fits[key] = sz
                return sz
            }
            guard let storage = textStorage else { return .zero }
            let used = Self.measure(storage, width: width ?? 100_000)
            let result = CGSize(width: width ?? ceil(used.width), height: max(1, ceil(used.bottom - trailing)))
            Self.globalFitCache.setObject(NSValue(size: result), forKey: globalKey)
            if fits.count > 8 { fits.removeAll() }
            fits[key] = result
            return result
        }
        guard let storage = textStorage else { return .zero }
        let used = Self.measure(storage, width: width ?? 100_000)
        let result = CGSize(width: width ?? ceil(used.width), height: max(1, ceil(used.bottom - trailing)))
        if fits.count > 8 { fits.removeAll() }
        fits[key] = result
        return result
    }

    private final class MeasureKey: NSObject {
        let items: [MacMarkdownText.Item]
        let size: CGFloat
        let width: CGFloat
        let precomputedHash: Int
        init(items: [MacMarkdownText.Item], size: CGFloat, width: CGFloat) {
            self.items = items
            self.size = size
            self.width = width
            var h = Hasher()
            h.combine(items)
            h.combine(Int((size * 2).rounded()))
            h.combine(Int((width * 2).rounded()))
            self.precomputedHash = h.finalize()
        }
        override var hash: Int { precomputedHash }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? MeasureKey else { return false }
            return precomputedHash == other.precomputedHash && width == other.width && size == other.size && items == other.items
        }
    }

    @MainActor private static let globalFitCache: NSCache<MeasureKey, NSValue> = {
        let c = NSCache<MeasureKey, NSValue>()
        c.countLimit = 1200
        return c
    }()

    private static let measuringStorage = NSTextStorage()
    private static let measuringContainer: NSTextContainer = {
        let layout = NSLayoutManager()
        measuringStorage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        return container
    }()

    /// The widest line and the bottom of the last line fragment (its line spacing included, as for every line).
    private static func measure(_ text: NSAttributedString, width: CGFloat) -> (width: CGFloat, bottom: CGFloat) {
        let container = measuringContainer
        guard let layout = container.layoutManager else { return (0, 0) }
        container.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        measuringStorage.setAttributedString(text)
        layout.ensureLayout(for: container)
        let glyphs = layout.numberOfGlyphs
        guard glyphs > 0 else { return (0, 0) }
        let last = layout.lineFragmentRect(forGlyphAt: glyphs - 1, effectiveRange: nil)
        return (layout.usedRect(for: container).width, last.maxY)
    }

    // MARK: quote bars

    override func draw(_ dirtyRect: NSRect) {
        drawQuoteBars()
        super.draw(dirtyRect)
    }

    private func drawQuoteBars() {
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer, storage.length > 0 else { return }
        let origin = textContainerOrigin
        NSColor(Theme.accent).withAlphaComponent(0.35).setFill()
        storage.enumerateAttribute(.leashQuote, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let spacing = (storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
            rect.size.height -= spacing
            let bar = NSRect(x: origin.x, y: origin.y + rect.minY - 2, width: 2.5, height: rect.height + 4)
            NSBezierPath(roundedRect: bar, xRadius: 1.25, yRadius: 1.25).fill()
        }
    }

    // MARK: selection, copy, menu

    /// One selection at a time across the transcript's runs: leaving a run clears the one it had.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { setSelectedRange(NSRange(location: selectedRange().location, length: 0)) }
        return resigned
    }

    /// Plain text, as the message's own Copy gives it: list markers followed by a space, a block's line breaks as
    /// newlines.
    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else { return super.copy(sender) }
        let plain = storage.attributedSubstring(from: range).string
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\t", with: " ")
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(plain, forType: .string)
    }

    /// With nothing selected, a right-click is the message's (its Copy and Select Text menu); with a selection, the
    /// text's own menu (Copy, Look Up, Services).
    override func rightMouseDown(with event: NSEvent) {
        if selectedRange().length == 0, let up = superview {
            up.rightMouseDown(with: event)
            return
        }
        super.rightMouseDown(with: event)
    }
}
