#if os(iOS)
import SwiftUI
import UIKit

/// TextKit 1 `UITextView` with non-contiguous layout, bounded O(maxLines) height probing, image paste,
/// and hardware keyboard ⌘Return / Tab support.
final class ComposerUITextView: UITextView {
    var acceptsImagePaste = true
    var onMarkedTextChange: ((Bool, NSString) -> Void)?
    var onCommandReturn: (() -> Void)?
    var onTab: (() -> Bool)?
    var onPasteImage: ((Data) -> Void)?

    private func notifyMarkedTextState() {
        onMarkedTextChange?(markedTextRange != nil, textStorage.string as NSString)
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        super.setMarkedText(markedText, selectedRange: selectedRange)
        notifyMarkedTextState()
    }

    override func unmarkText() {
        super.unmarkText()
        notifyMarkedTextState()
    }

    private var currentIsShell = false
    private var currentMaxLines: Int
    private var currentEnabled = true
    private var currentDynamicTypeKey = 0

    private var cachedHeight: CGFloat = 0
    private var lastMeasuredWidth: CGFloat = 0
    private var isClampedAtMax = false
    private var clampedCutoffCharIndex = 0
    private var minEditedLocation = Int.max
    private var pendingScrollCaretToVisible = false

    init(maxLines: Int) {
        self.currentMaxLines = maxLines
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        lm.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: CGSize(width: 240, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        lm.addTextContainer(container)
        storage.addLayoutManager(lm)

        super.init(frame: .zero, textContainer: container)

        backgroundColor = .clear
        textColor = UIColor(Theme.textPrimary)
        tintColor = UIColor(Theme.accent)
        textContainerInset = .zero
        allowsEditingTextAttributes = false
        isScrollEnabled = true
        alwaysBounceVertical = false
        bounces = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        adjustsFontForContentSizeCategory = true
        dataDetectorTypes = []
        applyFont(isShell: false)
        cachedHeight = singleLineHeight
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var singleLineHeight: CGFloat {
        let f = font ?? UIFont.preferredFont(forTextStyle: .body)
        return max(20, ceil(f.lineHeight))
    }

    private var maxHeight: CGFloat {
        ceil(CGFloat(max(1, currentMaxLines)) * singleLineHeight)
    }

    private func applyFont(isShell: Bool) {
        let body = UIFont.preferredFont(forTextStyle: .body)
        let target = isShell
            ? UIFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular)
            : body
        font = target
        typingAttributes = [
            .font: target,
            .foregroundColor: UIColor(Theme.textPrimary),
        ]
    }

    func applyStyle(
        isShell: Bool,
        maxLines: Int,
        isEnabled: Bool,
        acceptsImagePaste: Bool,
        dynamicTypeKey: Int,
        accessibilityIdentifier: String,
        accessibilityLabel: String
    ) {
        let shellChanged = isShell != currentIsShell
        let fontChanged = shellChanged || dynamicTypeKey != currentDynamicTypeKey || maxLines != currentMaxLines
        currentIsShell = isShell
        currentMaxLines = maxLines
        currentDynamicTypeKey = dynamicTypeKey

        if fontChanged {
            applyFont(isShell: isShell)
            invalidateHeightProbe()
            updateHeightIfNeeded(scrollCaretToVisible: false)
        }

        if shellChanged {
            autocorrectionType = isShell ? .no : .default
            autocapitalizationType = isShell ? .none : .sentences
            keyboardType = isShell ? .asciiCapable : .default
            if isFirstResponder {
                reloadInputViews()
            }
        }

        if isEnabled != currentEnabled {
            currentEnabled = isEnabled
            isEditable = isEnabled
            isUserInteractionEnabled = isEnabled
            if !isEnabled, isFirstResponder {
                resignFirstResponder()
            }
        }

        self.acceptsImagePaste = acceptsImagePaste
        if !accessibilityIdentifier.isEmpty, self.accessibilityIdentifier != accessibilityIdentifier {
            self.accessibilityIdentifier = accessibilityIdentifier
        }
        if self.accessibilityLabel != accessibilityLabel {
            self.accessibilityLabel = accessibilityLabel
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

    func measuredHeight(forWidth rawWidth: CGFloat) -> CGFloat {
        let width = max(40, floor(rawWidth))
        let widthChanged = abs(width - lastMeasuredWidth) >= 0.5

        if !widthChanged && isClampedAtMax && minEditedLocation >= clampedCutoffCharIndex {
            minEditedLocation = Int.max
            return cachedHeight
        }

        if widthChanged {
            lastMeasuredWidth = width
            textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }

        minEditedLocation = Int.max

        guard textStorage.length > 0 else {
            isClampedAtMax = false
            clampedCutoffCharIndex = 0
            cachedHeight = singleLineHeight
            updateScrollBehavior(overflows: false)
            return cachedHeight
        }

        let cap = maxHeight
        let probeRect = CGRect(x: 0, y: 0, width: width, height: cap + singleLineHeight)
        layoutManager.ensureLayout(forBoundingRect: probeRect, in: textContainer)

        let totalGlyphs = layoutManager.numberOfGlyphs
        var glyphIndex = 0
        var maxY: CGFloat = 0
        var lines = 0
        var lastProbeGlyphEnd = 0
        var overflows = false

        while glyphIndex < totalGlyphs {
            var effectiveRange = NSRange(location: 0, length: 0)
            let rect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &effectiveRange)
            if effectiveRange.length == 0 { break }
            lines += 1
            maxY = max(maxY, rect.maxY)
            lastProbeGlyphEnd = effectiveRange.location + effectiveRange.length
            if lines >= currentMaxLines || maxY >= cap {
                if lastProbeGlyphEnd < totalGlyphs || maxY > cap || layoutManager.extraLineFragmentRect.height > 0 {
                    overflows = true
                }
                break
            }
            glyphIndex = lastProbeGlyphEnd
        }

        if !overflows && lines < currentMaxLines {
            let extra = layoutManager.extraLineFragmentRect
            if extra.height > 0 {
                maxY = max(maxY, extra.maxY)
                if maxY > cap { overflows = true }
            }
        }

        let clamped = min(cap, max(singleLineHeight, ceil(maxY)))
        cachedHeight = clamped
        isClampedAtMax = overflows && clamped >= cap - 0.5
        if isClampedAtMax {
            let charRange = layoutManager.characterRange(forGlyphRange: NSRange(location: 0, length: lastProbeGlyphEnd), actualGlyphRange: nil)
            clampedCutoffCharIndex = charRange.location + charRange.length
        } else {
            clampedCutoffCharIndex = 0
        }
        updateScrollBehavior(overflows: overflows)
        return clamped
    }

    func updateHeightIfNeeded(scrollCaretToVisible: Bool) {
        let width = bounds.width > 40 ? bounds.width : (lastMeasuredWidth > 40 ? lastMeasuredWidth : 240)
        if isClampedAtMax && abs(width - lastMeasuredWidth) < 0.5 && minEditedLocation >= clampedCutoffCharIndex {
            minEditedLocation = Int.max
            if scrollCaretToVisible {
                scrollRangeToVisible(selectedRange)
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
            scrollRangeToVisible(selectedRange)
        }
    }

    private func updateScrollBehavior(overflows: Bool) {
        if bounces != overflows { bounces = overflows }
        if showsVerticalScrollIndicator != overflows { showsVerticalScrollIndicator = overflows }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: cachedHeight > 0 ? cachedHeight : singleLineHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if pendingScrollCaretToVisible {
            pendingScrollCaretToVisible = false
            scrollRangeToVisible(selectedRange)
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), acceptsImagePaste, UIPasteboard.general.hasImages {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if acceptsImagePaste, !UIPasteboard.general.hasStrings,
           let image = UIPasteboard.general.image,
           let data = image.jpegData(compressionQuality: 0.9) ?? image.pngData() {
            onPasteImage?(data)
            return
        }
        super.paste(sender)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if markedTextRange == nil {
            for press in presses {
                guard let key = press.key else { continue }
                if key.keyCode == .keyboardReturnOrEnter && key.modifierFlags.contains(.command) {
                    onCommandReturn?()
                    return
                }
                if key.keyCode == .keyboardTab && key.modifierFlags.intersection([.shift, .command, .alternate, .control]).isEmpty {
                    if onTab?() == true { return }
                }
            }
        }
        super.pressesBegan(presses, with: event)
    }
}
#endif
