#if os(iOS)
import SwiftUI
import UIKit

/// Coalesces consecutive settled Markdown text blocks (headings, paragraphs, list items, quotes) on iOS into one
/// lightweight TextKit 1 view backed by LRU caches for both `NSAttributedString` and exact measured `CGSize`.
///
/// Compared to one SwiftUI `Text` + `HStack` + marker per block, a 40-block answer collapses from 150+ SwiftUI view
/// nodes to a single cached CALayer draw with <0.01ms height lookup during 120Hz scrolling.
/// Links (`leash-file:` code spans and web URLs) are tapped via direct TextKit glyph hit-testing with zero gesture
/// latency, leaving long-press free for the answer's `.messageMenu` (Copy / Select Text).
struct IOSMarkdownText: UIViewRepresentable, Equatable {
    struct Item: Equatable, Hashable {
        let block: MarkdownView.Block
        let spacingBefore: CGFloat
    }

    let items: [Item]
    let size: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> IOSMarkdownTextView {
        let view = IOSMarkdownTextView.make()
        view.onOpenURL = { url in
            Haptics.selection()
            context.coordinator.openURL?(url)
        }
        return view
    }

    func updateUIView(_ view: IOSMarkdownTextView, context: Context) {
        context.coordinator.openURL = context.environment.openURL
        view.show(items: items, size: size)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: IOSMarkdownTextView, context: Context) -> CGSize? {
        view.show(items: items, size: size)
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return view.fit(width: width)
    }

    @MainActor final class Coordinator {
        var openURL: OpenURLAction?
    }

    // MARK: - Attributed string cache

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
        let hasLinks: Bool
        init(text: NSAttributedString, trailing: CGFloat, hasLinks: Bool) {
            self.text = text
            self.trailing = trailing
            self.hasLinks = hasLinks
        }
    }

    @MainActor private static let attributedCache: NSCache<CacheKey, CachedAttributed> = {
        let c = NSCache<CacheKey, CachedAttributed>()
        c.countLimit = 400
        return c
    }()

    @MainActor static func trimCaches() {
        attributedCache.removeAllObjects()
        IOSMarkdownTextView.trimMeasureCache()
    }

    @MainActor static func attributed(_ items: [Item], size: CGFloat) -> (text: NSAttributedString, trailing: CGFloat, hasLinks: Bool) {
        let key = CacheKey(items: items, size: size)
        if let hit = attributedCache.object(forKey: key) {
            return (hit.text, hit.trailing, hit.hasLinks)
        }
        let built = buildAttributed(items, size: size)
        attributedCache.setObject(CachedAttributed(text: built.text, trailing: built.trailing, hasLinks: built.hasLinks), forKey: key)
        return built
    }

    @MainActor private static func buildAttributed(_ items: [Item], size: CGFloat) -> (text: NSAttributedString, trailing: CGFloat, hasLinks: Bool) {
        let out = NSMutableAttributedString()
        let primary = UIColor(Theme.textPrimary)
        let secondary = UIColor(Theme.textSecondary)
        let tertiary = UIColor(Theme.textTertiary)
        let body = UIFont.systemFont(ofSize: size)
        let readingLineSpacing: CGFloat = 4
        var previousSpacing: CGFloat = 0
        var previousQuote = false
        var previousFont = body
        var previousStyle = NSParagraphStyle.default
        var hasLinks = false

        for (index, item) in items.enumerated() {
            let style = NSMutableParagraphStyle()
            var font = body
            var color = primary
            var marker: NSAttributedString?
            var quote = false
            let inline: String

            switch item.block {
            case .heading(let level, let t):
                let headingSize: CGFloat = level == 1 ? 19 : (level == 2 ? 17 : 16)
                font = .systemFont(ofSize: headingSize, weight: .semibold)
                style.lineSpacing = 3
                inline = t
            case .paragraph(let t):
                style.lineSpacing = readingLineSpacing
                inline = t
            case .bullet(let t, let indent):
                let lead = 4 + CGFloat(indent) * 16
                let start = lead + 12
                style.lineSpacing = readingLineSpacing
                style.firstLineHeadIndent = lead
                style.headIndent = start
                style.tabStops = [NSTextTab(textAlignment: .left, location: start)]
                marker = NSAttributedString(string: "\u{2022}\t", attributes: [.font: body, .foregroundColor: tertiary])
                inline = t
            case .numbered(let n, let t, let indent):
                let lead = CGFloat(indent) * 16
                let digits = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
                let label = n + "."
                let width = ceil((label as NSString).size(withAttributes: [.font: digits]).width)
                let start = lead + width + 8
                style.lineSpacing = readingLineSpacing
                style.firstLineHeadIndent = lead
                style.headIndent = start
                style.tabStops = [NSTextTab(textAlignment: .left, location: start)]
                marker = NSAttributedString(string: label + "\t", attributes: [.font: digits, .foregroundColor: tertiary])
                inline = t
            case .quote(let t):
                style.lineSpacing = readingLineSpacing
                style.firstLineHeadIndent = 12
                style.headIndent = 12
                color = secondary
                quote = true
                inline = t
            case .code, .table, .rule, .embed, .image, .mentionedImages:
                continue
            }

            if index > 0 {
                let extra: CGFloat = (quote ? 2 : 0) + (previousQuote ? 2 : 0)
                style.paragraphSpacingBefore = max(0, item.spacingBefore + extra - previousSpacing)
                out.append(NSAttributedString(string: "\n", attributes: [.font: previousFont, .paragraphStyle: previousStyle]))
            }
            let start = out.length
            if let marker { out.append(marker) }
            let builtRuns = runs(MarkdownView.inline(inline, size: size), font: font, color: color, size: size)
            if builtRuns.hasLinks { hasLinks = true }
            out.append(builtRuns.text)
            let range = NSRange(location: start, length: out.length - start)
            out.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", options: [], range: range)
            out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: out.length - start))
            if quote { out.addAttribute(.iosLeashQuote, value: true, range: NSRange(location: start, length: out.length - start)) }
            previousSpacing = style.lineSpacing
            previousQuote = quote
            previousFont = font
            previousStyle = style
        }
        return (out, previousSpacing, hasLinks)
    }

    @MainActor private static func runs(_ a: AttributedString, font base: UIFont, color: UIColor, size: CGFloat) -> (text: NSAttributedString, hasLinks: Bool) {
        let out = NSMutableAttributedString()
        let codeFont = UIFont.monospacedSystemFont(ofSize: max(11, size - 2.5), weight: .regular)
        let codeInk = UIColor(Theme.codeInk)
        let codeBg = UIColor(Theme.codeBg)
        let accent = UIColor(Theme.accent)
        var hasLinks = false

        for run in a.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attrs: [NSAttributedString.Key: Any] = [:]
            var font = base
            if intent.contains(.code) {
                font = codeFont
                attrs[.foregroundColor] = codeInk
                attrs[.backgroundColor] = codeBg
            } else {
                var traits: UIFontDescriptor.SymbolicTraits = base.fontDescriptor.symbolicTraits
                var changed = false
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold); changed = true }
                if intent.contains(.emphasized) { traits.insert(.traitItalic); changed = true }
                if changed, let desc = base.fontDescriptor.withSymbolicTraits(traits) {
                    font = UIFont(descriptor: desc, size: base.pointSize)
                }
                attrs[.foregroundColor] = run.link != nil ? accent : color
            }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attrs[.iosLeashLink] = link
                hasLinks = true
            }
            attrs[.font] = font
            out.append(NSAttributedString(string: String(a[run.range].characters), attributes: attrs))
        }
        return (out, hasLinks)
    }
}

private extension NSAttributedString.Key {
    static let iosLeashQuote = NSAttributedString.Key("iosLeashQuote")
    static let iosLeashLink = NSAttributedString.Key("iosLeashLink")
}

/// Read-only, non-scrolling TextKit 1 view sized directly from an LRU measurement cache.
final class IOSMarkdownTextView: UIView {
    var onOpenURL: ((URL) -> Void)?

    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let textContainer = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))

    private var shownItems: [IOSMarkdownText.Item]?
    private var shownSize: CGFloat = 0
    private var trailing: CGFloat = 0
    private var hasLinks = false
    private var fits: [CGFloat: CGSize] = [:]
    private var tapRecognizer: UITapGestureRecognizer?

    static func make() -> IOSMarkdownTextView {
        IOSMarkdownTextView(frame: .zero)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw

        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)
        storage.addLayoutManager(layoutManager)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.isEnabled = false
        addGestureRecognizer(tap)
        tapRecognizer = tap

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: IOSMarkdownTextView, _) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(items: [IOSMarkdownText.Item], size: CGFloat) {
        guard items != shownItems || size != shownSize else { return }
        shownItems = items
        shownSize = size
        fits.removeAll()
        let built = IOSMarkdownText.attributed(items, size: size)
        trailing = built.trailing
        hasLinks = built.hasLinks
        tapRecognizer?.isEnabled = hasLinks
        storage.setAttributedString(built.text)
        isAccessibilityElement = true
        accessibilityLabel = built.text.string.replacingOccurrences(of: "\u{2028}", with: "\n")
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let targetWidth = max(1, bounds.width)
        if abs(textContainer.size.width - targetWidth) >= 0.5 {
            textContainer.size = CGSize(width: targetWidth, height: CGFloat.greatestFiniteMagnitude)
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard storage.length > 0 else { return }
        let targetWidth = max(1, bounds.width)
        if abs(textContainer.size.width - targetWidth) >= 0.5 {
            textContainer.size = CGSize(width: targetWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        drawQuoteBars()
        let glyphRange = layoutManager.glyphRange(for: textContainer)
        layoutManager.drawBackground(forGlyphRange: glyphRange, at: .zero)
        layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: .zero)
    }

    private func drawQuoteBars() {
        UIColor(Theme.accent).withAlphaComponent(0.35).setFill()
        storage.enumerateAttribute(.iosLeashQuote, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            let spacing = (storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
            rect.size.height = max(4, rect.size.height - spacing)
            let bar = CGRect(x: 0, y: rect.minY - 1, width: 2, height: rect.height + 2)
            UIBezierPath(roundedRect: bar, cornerRadius: 1).fill()
        }
    }

    @objc private func handleTap(_ gr: UITapGestureRecognizer) {
        guard hasLinks, storage.length > 0 else { return }
        let pt = gr.location(in: self)
        let targetWidth = max(1, bounds.width)
        if abs(textContainer.size.width - targetWidth) >= 0.5 {
            textContainer.size = CGSize(width: targetWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(for: pt, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
        guard glyphRect.insetBy(dx: -8, dy: -6).contains(pt) else { return }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard charIndex < storage.length else { return }
        if let url = storage.attribute(.iosLeashLink, at: charIndex, effectiveRange: nil) as? URL {
            onOpenURL?(url)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Only intercept touches when a link is actually present; otherwise pass through to scroll / contextMenu cleanly.
        guard hasLinks, bounds.contains(point) else { return nil }
        return self
    }

    // MARK: - Measurement cache

    func fit(width: CGFloat?) -> CGSize {
        let key = width.map { ($0 * 2).rounded() / 2 } ?? -1
        if let hit = fits[key] { return hit }
        if let items = shownItems {
            let globalKey = MeasureKey(items: items, size: shownSize, width: key)
            if let cached = Self.globalFitCache.object(forKey: globalKey) {
                let sz = cached.cgSizeValue
                if fits.count > 8 { fits.removeAll() }
                fits[key] = sz
                return sz
            }
            let used = Self.measure(storage, width: width ?? 100_000)
            let result = CGSize(width: width ?? ceil(used.width), height: max(1, ceil(used.bottom - trailing)))
            Self.globalFitCache.setObject(NSValue(cgSize: result), forKey: globalKey)
            if fits.count > 8 { fits.removeAll() }
            fits[key] = result
            return result
        }
        let used = Self.measure(storage, width: width ?? 100_000)
        let result = CGSize(width: width ?? ceil(used.width), height: max(1, ceil(used.bottom - trailing)))
        if fits.count > 8 { fits.removeAll() }
        fits[key] = result
        return result
    }

    private final class MeasureKey: NSObject {
        let items: [IOSMarkdownText.Item]
        let size: CGFloat
        let width: CGFloat
        let precomputedHash: Int
        init(items: [IOSMarkdownText.Item], size: CGFloat, width: CGFloat) {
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
        c.countLimit = 800
        return c
    }()

    @MainActor static func trimMeasureCache() {
        globalFitCache.removeAllObjects()
    }

    @MainActor private static let measuringStorage = NSTextStorage()
    @MainActor private static let measuringContainer: NSTextContainer = {
        let layout = NSLayoutManager()
        measuringStorage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        return container
    }()

    @MainActor private static func measure(_ text: NSAttributedString, width: CGFloat) -> (width: CGFloat, bottom: CGFloat) {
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
}
#endif
