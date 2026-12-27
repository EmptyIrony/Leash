#if os(macOS)
import AppKit
import SwiftUI

/// Scroll container owning the TextKit 1 `ComposerNSTextView` and bounded O(maxLines) height probe.
final class ComposerTextScrollView: NSScrollView {
    let textView: ComposerNSTextView
    private let textStorageRef: NSTextStorage
    private let layoutManagerRef: NSLayoutManager
    private let textContainerRef: NSTextContainer

    private var currentFont: NSFont
    private var currentLineSpacing: CGFloat
    private var currentMaxLines: Int
    private var currentAutocorrectionDisabled = false
    private var currentEnabled = true

    private var cachedHeight: CGFloat = 0
    private var lastMeasuredWidth: CGFloat = 0
    private var isClampedAtMax = false
    private var clampedCutoffCharIndex = 0
    private var minEditedLocation = Int.max
    private var pendingScrollCaretToVisible = false

    init(font: NSFont, lineSpacing: CGFloat, maxLines: Int) {
        self.currentFont = font
        self.currentLineSpacing = lineSpacing
        self.currentMaxLines = maxLines

        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        lm.allowsNonContiguousLayout = true
        lm.backgroundLayoutEnabled = true
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        lm.addTextContainer(container)
        storage.addLayoutManager(lm)

        self.textStorageRef = storage
        self.layoutManagerRef = lm
        self.textContainerRef = container
        self.textView = ComposerNSTextView(frame: .zero, textContainer: container)

        super.init(frame: .zero)

        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = false
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        contentView.drawsBackground = false

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = .zero
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.allowsUndo = true
        textView.focusRingType = .none
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        // Let Finder file/image drags fall through to SwiftUI's .onDrop while keeping plain-text drag/drop working.
        textView.unregisterDraggedTypes()
        textView.registerForDraggedTypes([.string])

        documentView = textView
        applyTypography(force: true)
        cachedHeight = singleLineHeight
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var singleLineHeight: CGFloat {
        max(16, ceil(layoutManagerRef.defaultLineHeight(for: currentFont)))
    }

    private var maxHeight: CGFloat {
        let lines = max(1, currentMaxLines)
        return ceil(CGFloat(lines) * singleLineHeight + CGFloat(lines - 1) * currentLineSpacing)
    }

    func currentTypingAttributes() -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = currentLineSpacing
        return [
            .font: currentFont,
            .foregroundColor: NSColor(Theme.textPrimary),
            .paragraphStyle: style,
        ]
    }

    func applyStyle(
        font: NSFont,
        lineSpacing: CGFloat,
        maxLines: Int,
        isEnabled: Bool,
        autocorrectionDisabled: Bool,
        acceptsAttachmentPaste: Bool,
        accessibilityLabel: String,
        placeholder: String
    ) {
        let typoChanged = font != currentFont || abs(lineSpacing - currentLineSpacing) > 0.01 || maxLines != currentMaxLines
        currentFont = font
        currentLineSpacing = lineSpacing
        currentMaxLines = maxLines
        if typoChanged {
            applyTypography(force: false)
            invalidateHeightProbe()
            updateHeightIfNeeded(scrollCaretToVisible: false)
        }

        if isEnabled != currentEnabled {
            currentEnabled = isEnabled
            textView.isEditable = isEnabled
            textView.isSelectable = isEnabled
            if !isEnabled, let window = textView.window, window.firstResponder === textView {
                window.makeFirstResponder(nil)
            }
        }

        if autocorrectionDisabled != currentAutocorrectionDisabled {
            currentAutocorrectionDisabled = autocorrectionDisabled
            textView.isAutomaticSpellingCorrectionEnabled = !autocorrectionDisabled
        }

        textView.acceptsAttachmentPaste = acceptsAttachmentPaste
        if textView.accessibilityLabel() != accessibilityLabel {
            textView.setAccessibilityLabel(accessibilityLabel)
        }
        if (textView.accessibilityPlaceholderValue() as? String) != placeholder {
            textView.setAccessibilityPlaceholderValue(placeholder)
        }
    }

    private func applyTypography(force: Bool) {
        let attrs = currentTypingAttributes()
        let style = attrs[.paragraphStyle] as? NSParagraphStyle
        textView.font = currentFont
        textView.textColor = NSColor(Theme.textPrimary)
        textView.insertionPointColor = NSColor(Theme.textPrimary)
        textView.defaultParagraphStyle = style
        textView.typingAttributes = attrs
        if !force, textStorageRef.length > 0 {
            let full = NSRange(location: 0, length: textStorageRef.length)
            textStorageRef.beginEditing()
            textStorageRef.addAttributes(attrs, range: full)
            textStorageRef.endEditing()
        }
    }

    func noteEdited(location: Int) {
        if location < minEditedLocation {
            minEditedLocation = location
        }
    }

    func invalidateHeightProbe() {
        isClampedAtMax = false
        clampedCutoffCharIndex = 0
        minEditedLocation = 0
    }

    /// Computes height bounded to `1...maxLines` lines in O(maxLines) using non-contiguous layout.
    func measuredHeight(forWidth rawWidth: CGFloat) -> CGFloat {
        let width = max(40, floor(rawWidth))
        let widthChanged = abs(width - lastMeasuredWidth) >= 0.5

        if !widthChanged && isClampedAtMax && minEditedLocation >= clampedCutoffCharIndex {
            minEditedLocation = Int.max
            return cachedHeight
        }

        if widthChanged {
            lastMeasuredWidth = width
            textContainerRef.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            if abs(textView.frame.width - width) >= 0.5 {
                var frame = textView.frame
                frame.size.width = width
                textView.frame = frame
            }
        }

        minEditedLocation = Int.max

        guard textStorageRef.length > 0 else {
            isClampedAtMax = false
            clampedCutoffCharIndex = 0
            cachedHeight = singleLineHeight
            updateScrollerVisibility(overflows: false)
            return cachedHeight
        }

        let cap = maxHeight
        let probeRect = CGRect(x: 0, y: 0, width: width, height: cap + singleLineHeight)
        layoutManagerRef.ensureLayout(forBoundingRect: probeRect, in: textContainerRef)

        let totalGlyphs = layoutManagerRef.numberOfGlyphs
        var glyphIndex = 0
        var maxY: CGFloat = 0
        var lines = 0
        var lastProbeGlyphEnd = 0
        var overflows = false

        while glyphIndex < totalGlyphs {
            var effectiveRange = NSRange(location: 0, length: 0)
            let rect = layoutManagerRef.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &effectiveRange)
            if effectiveRange.length == 0 { break }
            lines += 1
            maxY = max(maxY, rect.maxY)
            lastProbeGlyphEnd = effectiveRange.location + effectiveRange.length
            if lines >= currentMaxLines || maxY >= cap {
                if lastProbeGlyphEnd < totalGlyphs || maxY > cap || layoutManagerRef.extraLineFragmentRect.height > 0 {
                    overflows = true
                }
                break
            }
            glyphIndex = lastProbeGlyphEnd
        }

        if !overflows && lines < currentMaxLines {
            let extra = layoutManagerRef.extraLineFragmentRect
            if extra.height > 0 {
                maxY = max(maxY, extra.maxY)
                if maxY > cap { overflows = true }
            }
        }

        let clamped = min(cap, max(singleLineHeight, ceil(maxY)))
        cachedHeight = clamped
        isClampedAtMax = overflows && clamped >= cap - 0.5
        if isClampedAtMax {
            let charRange = layoutManagerRef.characterRange(forGlyphRange: NSRange(location: 0, length: lastProbeGlyphEnd), actualGlyphRange: nil)
            clampedCutoffCharIndex = charRange.location + charRange.length
        } else {
            clampedCutoffCharIndex = 0
        }
        updateScrollerVisibility(overflows: overflows)
        return clamped
    }

    func updateHeightIfNeeded(scrollCaretToVisible: Bool) {
        let width = bounds.width > 40 ? bounds.width : (lastMeasuredWidth > 40 ? lastMeasuredWidth : 400)
        // Fast path: already clamped at maxHeight and edit occurred past the visible top-10-lines cutoff.
        if isClampedAtMax && abs(width - lastMeasuredWidth) < 0.5 && minEditedLocation >= clampedCutoffCharIndex {
            minEditedLocation = Int.max
            if scrollCaretToVisible {
                textView.scrollRangeToVisible(textView.selectedRange())
            }
            return
        }

        let previous = cachedHeight
        let next = measuredHeight(forWidth: width)
        if abs(next - previous) > 0.5 {
            invalidateIntrinsicContentSize()
            if scrollCaretToVisible {
                pendingScrollCaretToVisible = true
            }
        } else if scrollCaretToVisible {
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }

    private func updateScrollerVisibility(overflows: Bool) {
        if hasVerticalScroller != overflows {
            hasVerticalScroller = overflows
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: cachedHeight > 0 ? cachedHeight : singleLineHeight)
    }

    override func layout() {
        super.layout()
        let contentWidth = contentSize.width
        if contentWidth > 0, abs(textView.frame.width - contentWidth) >= 0.5 {
            var frame = textView.frame
            frame.size.width = contentWidth
            if frame.size.height < contentSize.height {
                frame.size.height = contentSize.height
            }
            textView.frame = frame
            textContainerRef.containerSize = NSSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        if pendingScrollCaretToVisible {
            pendingScrollCaretToVisible = false
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // When the composer has not overflowed into scrolling, forward wheel events so the transcript scrolls smoothly.
        if !hasVerticalScroller {
            nextResponder?.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        textView.textColor = NSColor(Theme.textPrimary)
        textView.insertionPointColor = NSColor(Theme.textPrimary)
    }
}

/// Custom `NSTextView` supporting plain-text paste, clipboard image/file paste, ⌘Return submit, and focus notifications.
final class ComposerNSTextView: NSTextView {
    var acceptsAttachmentPaste = true
    var onFocusChange: ((Bool) -> Void)?
    var onMarkedTextChange: ((Bool, NSString) -> Void)?
    var onCommandReturn: (() -> Void)?
    var onPasteAttachment: ((PastedAttachment) -> Void)?

    private func notifyMarkedTextState() {
        let ns = (textStorage?.string as NSString?) ?? (string as NSString)
        onMarkedTextChange?(hasMarkedText(), ns)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        notifyMarkedTextState()
    }

    override func unmarkText() {
        super.unmarkText()
        notifyMarkedTextState()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        notifyMarkedTextState()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            notifyMarkedTextState()
            onFocusChange?(false)
        }
        return ok
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText() else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if mods == .command, event.keyCode == 36 || event.keyCode == 76 {
            onCommandReturn?()
            return true
        }
        if acceptsAttachmentPaste, mods == .command, event.charactersIgnoringModifiers?.lowercased() == "v",
           let pasted = PastedAttachment.read(.general) {
            onPasteAttachment?(pasted)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        if acceptsAttachmentPaste, let pasted = PastedAttachment.read(.general) {
            onPasteAttachment?(pasted)
            return
        }
        pasteAsPlainText(sender)
    }
}
#endif
