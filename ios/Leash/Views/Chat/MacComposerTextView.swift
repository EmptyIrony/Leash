#if os(macOS)
import AppKit
import SwiftUI

/// Native AppKit `NSTextView` composer field backed by TextKit 1 non-contiguous layout and a `ComposerTextBuffer`.
///
/// Keystrokes edit `NSTextStorage` in place and update only `buffer.summary` (O(1) flags), keeping the full draft
/// string completely out of SwiftUI's `AttributeGraph`. Height grows from 1 to `maxLines` using a bounded layout
/// probe (never laying out lines beyond `maxLines + 1`) and then scrolls smoothly inside.
struct MacComposerTextView: View {
    let buffer: ComposerTextBuffer
    let placeholder: String
    var accessibilityLabel: String = ""
    var font: NSFont
    var lineSpacing: CGFloat = 4
    var maxLines: Int = 10
    var isEnabled: Bool = true
    var autocorrectionDisabled: Bool = false
    var acceptsAttachmentPaste: Bool = true
    var submitOnReturn: Bool = true
    var onSubmit: () -> Void
    var onTab: (() -> Bool)? = nil
    var onEscape: (() -> Bool)? = nil
    var onPasteAttachment: ((PastedAttachment) -> Void)? = nil

    var body: some View {
        ZStack(alignment: .topLeading) {
            MacComposerTextHost(
                buffer: buffer,
                placeholder: placeholder,
                accessibilityLabel: accessibilityLabel.isEmpty ? placeholder : accessibilityLabel,
                font: font,
                lineSpacing: lineSpacing,
                maxLines: maxLines,
                isEnabled: isEnabled,
                autocorrectionDisabled: autocorrectionDisabled,
                acceptsAttachmentPaste: acceptsAttachmentPaste,
                submitOnReturn: submitOnReturn,
                externalRevision: buffer.externalRevision,
                focusTick: buffer.focusTick,
                resignFocusTick: buffer.resignFocusTick,
                resetUndoTick: buffer.resetUndoTick,
                onSubmit: onSubmit,
                onTab: onTab,
                onEscape: onEscape,
                onPasteAttachment: onPasteAttachment
            )

            if buffer.summary.isEmpty && !buffer.hasMarkedText && !placeholder.isEmpty {
                Text(verbatim: placeholder)
                    .font(Font(font))
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(Color(nsColor: .placeholderTextColor))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct MacComposerTextHost: NSViewRepresentable {
    let buffer: ComposerTextBuffer
    let placeholder: String
    let accessibilityLabel: String
    let font: NSFont
    let lineSpacing: CGFloat
    let maxLines: Int
    let isEnabled: Bool
    let autocorrectionDisabled: Bool
    let acceptsAttachmentPaste: Bool
    let submitOnReturn: Bool
    let externalRevision: Int
    let focusTick: Int
    let resignFocusTick: Int
    let resetUndoTick: Int
    let onSubmit: () -> Void
    let onTab: (() -> Bool)?
    let onEscape: (() -> Bool)?
    let onPasteAttachment: ((PastedAttachment) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(buffer: buffer) }

    func makeNSView(context: Context) -> ComposerTextScrollView {
        let scrollView = ComposerTextScrollView(font: font, lineSpacing: lineSpacing, maxLines: maxLines)
        let coord = context.coordinator
        coord.scrollView = scrollView
        coord.bind(
            buffer: buffer,
            submitOnReturn: submitOnReturn,
            onSubmit: onSubmit,
            onTab: onTab,
            onEscape: onEscape,
            onPasteAttachment: onPasteAttachment
        )
        scrollView.textView.delegate = coord
        scrollView.textView.textStorage?.delegate = coord
        scrollView.textView.onFocusChange = { [weak coord] focused in
            coord?.handleFocusChange(focused)
        }
        scrollView.textView.onMarkedTextChange = { [weak coord] marked, ns in
            coord?.handleMarkedTextChange(marked: marked, text: ns)
        }
        scrollView.textView.onCommandReturn = { [weak coord] in
            coord?.onSubmit()
        }
        scrollView.textView.onPasteAttachment = { [weak coord] pasted in
            coord?.onPasteAttachment?(pasted)
        }

        // Apply initial text and style
        coord.lastExternalRevision = externalRevision
        coord.lastFocusTick = focusTick
        coord.lastResignFocusTick = resignFocusTick
        coord.lastResetUndoTick = resetUndoTick
        scrollView.applyStyle(
            font: font,
            lineSpacing: lineSpacing,
            maxLines: maxLines,
            isEnabled: isEnabled,
            autocorrectionDisabled: autocorrectionDisabled,
            acceptsAttachmentPaste: acceptsAttachmentPaste,
            accessibilityLabel: accessibilityLabel,
            placeholder: placeholder
        )
        let initial = buffer.text
        if !initial.isEmpty {
            coord.applyExternalText(initial, clearUndo: true)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: ComposerTextScrollView, context: Context) {
        let coord = context.coordinator
        coord.bind(
            buffer: buffer,
            submitOnReturn: submitOnReturn,
            onSubmit: onSubmit,
            onTab: onTab,
            onEscape: onEscape,
            onPasteAttachment: onPasteAttachment
        )
        scrollView.applyStyle(
            font: font,
            lineSpacing: lineSpacing,
            maxLines: maxLines,
            isEnabled: isEnabled,
            autocorrectionDisabled: autocorrectionDisabled,
            acceptsAttachmentPaste: acceptsAttachmentPaste,
            accessibilityLabel: accessibilityLabel,
            placeholder: placeholder
        )

        let clearUndo = resetUndoTick != coord.lastResetUndoTick
        if clearUndo {
            coord.lastResetUndoTick = resetUndoTick
        }
        if externalRevision != coord.lastExternalRevision {
            coord.lastExternalRevision = externalRevision
            coord.applyExternalText(buffer.text, clearUndo: clearUndo)
        } else if clearUndo {
            scrollView.textView.undoManager?.removeAllActions()
        }

        if focusTick != coord.lastFocusTick {
            coord.lastFocusTick = focusTick
            let tv = scrollView.textView
            if isEnabled {
                DispatchQueue.main.async {
                    guard let window = tv.window, tv.isEditable else { return }
                    if window.firstResponder !== tv {
                        window.makeFirstResponder(tv)
                    }
                }
            }
        }
        if resignFocusTick != coord.lastResignFocusTick {
            coord.lastResignFocusTick = resignFocusTick
            let tv = scrollView.textView
            DispatchQueue.main.async {
                if let window = tv.window, window.firstResponder === tv {
                    window.makeFirstResponder(nil)
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scrollView: ComposerTextScrollView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? max(scrollView.bounds.width, 200)
        let height = scrollView.measuredHeight(forWidth: width)
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ scrollView: ComposerTextScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        weak var scrollView: ComposerTextScrollView?
        private var buffer: ComposerTextBuffer
        var submitOnReturn: Bool = true
        var onSubmit: () -> Void = {}
        var onTab: (() -> Bool)?
        var onEscape: (() -> Bool)?
        var onPasteAttachment: ((PastedAttachment) -> Void)?

        var lastExternalRevision = 0
        var lastFocusTick = 0
        var lastResignFocusTick = 0
        var lastResetUndoTick = 0
        private var isApplyingExternal = false

        init(buffer: ComposerTextBuffer) {
            self.buffer = buffer
        }

        func bind(
            buffer: ComposerTextBuffer,
            submitOnReturn: Bool,
            onSubmit: @escaping () -> Void,
            onTab: (() -> Bool)?,
            onEscape: (() -> Bool)?,
            onPasteAttachment: ((PastedAttachment) -> Void)?
        ) {
            if self.buffer !== buffer {
                self.buffer.detachEditor(finalText: scrollView?.textView.string)
                self.buffer = buffer
            }
            self.submitOnReturn = submitOnReturn
            self.onSubmit = onSubmit
            self.onTab = onTab
            self.onEscape = onEscape
            self.onPasteAttachment = onPasteAttachment
            if let tv = scrollView?.textView {
                self.buffer.attachEditor { [weak tv] in tv?.string ?? "" }
            }
        }

        func detach() {
            buffer.detachEditor(finalText: scrollView?.textView.string)
            if buffer.isFocused {
                buffer.isFocused = false
            }
        }

        func handleFocusChange(_ focused: Bool) {
            if buffer.isFocused != focused {
                buffer.isFocused = focused
            }
        }

        func handleMarkedTextChange(marked: Bool, text: NSString) {
            guard !isApplyingExternal else { return }
            buffer.setHasMarkedText(marked)
            buffer.editorDidChange(text)
            scrollView?.updateHeightIfNeeded(scrollCaretToVisible: true)
        }

        func applyExternalText(_ text: String, clearUndo: Bool) {
            guard let scrollView else { return }
            let tv = scrollView.textView
            if tv.hasMarkedText() {
                tv.unmarkText()
            }
            isApplyingExternal = true
            defer { isApplyingExternal = false }

            let current = tv.string as NSString
            if !(current as String == text) {
                if let storage = tv.textStorage {
                    let attrs = scrollView.currentTypingAttributes()
                    storage.beginEditing()
                    storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
                    if storage.length > 0 {
                        storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
                    }
                    storage.endEditing()
                } else {
                    tv.string = text
                }
                tv.typingAttributes = scrollView.currentTypingAttributes()
            }
            if clearUndo {
                tv.undoManager?.removeAllActions()
            }
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            scrollView.invalidateHeightProbe()
            scrollView.updateHeightIfNeeded(scrollCaretToVisible: true)
        }

        // MARK: NSTextStorageDelegate

        nonisolated func textStorage(
            _ textStorage: NSTextStorage,
            didProcessEditing editedMask: NSTextStorageEditActions,
            range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                scrollView?.noteEdited(location: editedRange.location)
            }
        }

        // MARK: NSTextViewDelegate

        func textDidChange(_ notification: Notification) {
            guard !isApplyingExternal, let scrollView else { return }
            let tv = scrollView.textView
            let ns = (tv.textStorage?.string as NSString?) ?? (tv.string as NSString)
            buffer.setHasMarkedText(tv.hasMarkedText())
            buffer.editorDidChange(ns)
            scrollView.updateHeightIfNeeded(scrollCaretToVisible: true)
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // While an input method (e.g. Chinese pinyin) has active marked text, never hijack Return, Tab, Esc, or arrows.
            if textView.hasMarkedText() { return false }

            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                guard submitOnReturn else { return false }
                let mods = NSApp.currentEvent?.modifierFlags.intersection([.shift, .option, .command, .control]) ?? []
                if mods.contains(.shift) || mods.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                onSubmit()
                return true
            }

            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                if let onTab, onTab() { return true }
                textView.window?.selectNextKeyView(textView)
                return true
            }

            if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
                textView.window?.selectPreviousKeyView(textView)
                return true
            }

            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if let onEscape, onEscape() { return true }
                return false
            }

            return false
        }
    }
}
#endif
