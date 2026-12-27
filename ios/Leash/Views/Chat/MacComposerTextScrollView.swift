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
    private var currentAutocorrectionDisabled: Bool?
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
        // Match SwiftUI TextField defaults on macOS (smart quotes/dashes off; text replacement & grammar on).
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = true
        textView.isGrammarCheckingEnabled = true
        applyAutocorrection(disabled: false)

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

    func currentTypingAttributes() -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = currentLineSpacing
        return [
            .font: currentFont,
            .foregroundColor: NSColor(Theme.textPrimary),
            .paragraphStyle: style,
        ]
    }

    private func applyAutocorrection(disabled: Bool) {
        guard currentAutocorrectionDisabled != disabled else { return }
        currentAutocorrectionDisabled = disabled
        textView.isContinuousSpellCheckingEnabled = !disabled
        textView.isAutomaticSpellingCorrectionEnabled = !disabled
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

        applyAutocorrection(disabled: autocorrectionDisabled)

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

    /// Computes height bounded to `1...maxLines` real laid-out lines (handling taller CJK/Emoji line fragments)
    /// in O(maxLines) using non-contiguous layout.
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

        // Probe tall enough for CJK/Emoji scripts (e.g. PingFang SC is ~15% taller than Latin SF Pro).
        let lineLimit = max(1, currentMaxLines)
        let probeHeight = ceil(CGFloat(lineLimit + 2) * (singleLineHeight * 1.45 + currentLineSpacing))
        let probeRect = CGRect(x: 0, y: 0, width: width, height: probeHeight)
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
            lastProbeGlyphEnd = effectiveRange.location + effectiveRange.length
            if lines >= lineLimit {
                let hasMore = lastProbeGlyphEnd < totalGlyphs || layoutManagerRef.extraLineFragmentRect.height > 0
                if hasMore {
                    overflows = true
                    // `lineFragmentRect` on a non-final line includes trailing `lineSpacing`; exclude it on the last visible line.
                    maxY = max(maxY, rect.maxY - currentLineSpacing)
                } else {
                    maxY = max(maxY, rect.maxY)
                }
                break
            }
            maxY = max(maxY, rect.maxY)
            glyphIndex = lastProbeGlyphEnd
        }

        if !overflows && lines < lineLimit {
            let extra = layoutManagerRef.extraLineFragmentRect
            if extra.height > 0 {
                maxY = max(maxY, extra.maxY)
            }
        }

        let measured = max(singleLineHeight, ceil(maxY))
        cachedHeight = measured
        isClampedAtMax = overflows
        if isClampedAtMax {
            let charRange = layoutManagerRef.characterRange(forGlyphRange: NSRange(location: 0, length: lastProbeGlyphEnd), actualGlyphRange: nil)
            clampedCutoffCharIndex = charRange.location + charRange.length
        } else {
            clampedCutoffCharIndex = 0
        }
        updateScrollerVisibility(overflows: overflows)
        return measured
    }

    func updateHeightIfNeeded(scrollCaretToVisible: Bool) {
        let width = bounds.width > 40 ? bounds.width : (lastMeasuredWidth > 40 ? lastMeasuredWidth : 400)
        // Fast path: already clamped at maxLines and edit occurred past the top-maxLines cutoff.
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

/// Custom `NSTextView` supporting plain-text paste, clipboard image/file paste, ⌘Return submit, Esc passthrough,
/// Finder drop passthrough, and synchronous IME marked-text notifications.
final class ComposerNSTextView: NSTextView {
    var acceptsAttachmentPaste = true
    var onFocusChange: ((Bool) -> Void)?
    /// Reports `(hasMarkedText, committedTextIfJustCommitted, fullText)` synchronously on IME transitions.
    var onMarkedTextChange: ((Bool, String?, NSString) -> Void)?
    var onMarkedTextOnlyChange: ((Bool) -> Void)?
    var onCommandReturn: (() -> Void)?
    var onPasteAttachment: ((PastedAttachment) -> Void)?
    /// Active keyDown event being processed by `interpretKeyEvents`, so `doCommandBy` can forward unhandled Esc.
    private(set) var activeKeyDownEvent: NSEvent?
    /// True while inside `setMarkedText`/`unmarkText`/`insertText` (from marked state) so `textDidChange` does not
    /// fire before `onMarkedTextChange` reconciles any pending peer sync.
    private(set) var isInMarkedTextTransition = false

    /// Restrict drag registration to plain text even after `isEditable` toggles off and back on,
    /// so Finder file/image drags always reach SwiftUI's `.onDrop(of: [.fileURL])`.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        [.string]
    }

    private func notifyMarkedTextState(committedText: String? = nil) {
        let ns = (textStorage?.string as NSString?) ?? (string as NSString)
        onMarkedTextChange?(hasMarkedText(), committedText, ns)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        isInMarkedTextTransition = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        isInMarkedTextTransition = false
        notifyMarkedTextState()
    }

    override func unmarkText() {
        isInMarkedTextTransition = true
        super.unmarkText()
        isInMarkedTextTransition = false
        notifyMarkedTextState()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let wasMarked = hasMarkedText()
        if wasMarked {
            let plain: String? = (string as? String) ?? (string as? NSAttributedString)?.string
            isInMarkedTextTransition = true
            super.insertText(string, replacementRange: replacementRange)
            isInMarkedTextTransition = false
            let committed = !hasMarkedText() ? plain : nil
            notifyMarkedTextState(committedText: committed)
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            // Report only marked state on focus loss — never mark the buffer dirty with old text during disable/update.
            onMarkedTextOnlyChange?(hasMarkedText())
            onFocusChange?(false)
        }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        // Always let super.keyDown -> interpretKeyEvents run first so input methods (even with candidate popups and
        // no marked text) receive Esc before our doCommandBy handler runs.
        activeKeyDownEvent = event
        defer { activeKeyDownEvent = nil }
        super.keyDown(with: event)
    }

    @objc func undo(_ sender: Any?) {
        if let editorUndo = undoManager, editorUndo.canUndo {
            editorUndo.undo()
            return
        }
        if let winUndo = window?.undoManager, winUndo !== undoManager, winUndo.canUndo {
            winUndo.undo()
        }
    }

    @objc func redo(_ sender: Any?) {
        if let editorUndo = undoManager, editorUndo.canRedo {
            editorUndo.redo()
            return
        }
        if let winUndo = window?.undoManager, winUndo !== undoManager, winUndo.canRedo {
            winUndo.redo()
        }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(ComposerNSTextView.undo(_:)) {
            if let editorUndo = undoManager, editorUndo.canUndo {
                (item as? NSMenuItem)?.title = editorUndo.undoMenuItemTitle
                return true
            }
            if let winUndo = window?.undoManager, winUndo !== undoManager, winUndo.canUndo {
                (item as? NSMenuItem)?.title = winUndo.undoMenuItemTitle
                return true
            }
            return false
        }
        if item.action == #selector(ComposerNSTextView.redo(_:)) {
            if let editorUndo = undoManager, editorUndo.canRedo {
                (item as? NSMenuItem)?.title = editorUndo.redoMenuItemTitle
                return true
            }
            if let winUndo = window?.undoManager, winUndo !== undoManager, winUndo.canRedo {
                (item as? NSMenuItem)?.title = winUndo.redoMenuItemTitle
                return true
            }
            return false
        }
        return super.validateUserInterfaceItem(item)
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
