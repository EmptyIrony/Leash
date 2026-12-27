#if os(macOS)
import AppKit
import SwiftUI

/// Native AppKit `NSTextView` composer field backed by TextKit 1 non-contiguous layout and a `ComposerTextBuffer`.
///
/// Keystrokes edit `NSTextStorage` in place and update only `buffer.summary` (O(1) flags), keeping the full draft
/// string completely out of SwiftUI's `AttributeGraph`. Height grows from 1 to `maxLines` using a bounded layout
/// probe (never laying out lines beyond `maxLines + 2`) and then scrolls smoothly inside.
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
    var onFocusChange: ((Bool) -> Void)? = nil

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
                onPasteAttachment: onPasteAttachment,
                onFocusChange: onFocusChange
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
    let onFocusChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(buffer: buffer) }

    func makeNSView(context: Context) -> ComposerTextScrollView {
        let scrollView = ComposerTextScrollView(font: font, lineSpacing: lineSpacing, maxLines: maxLines)
        let coord = context.coordinator
        coord.scrollView = scrollView

        // Read any existing text BEFORE attaching the new empty editor's reader.
        let initialText = buffer.text

        scrollView.textView.delegate = coord
        scrollView.textView.textStorage?.delegate = coord
        scrollView.textView.onFocusChange = { [weak coord] focused in
            coord?.handleFocusChange(focused)
        }
        scrollView.textView.onMarkedTextChange = { [weak coord] marked, committed, localBase, localOffset, ns in
            coord?.handleMarkedTextChange(marked: marked, committedText: committed, localBase: localBase, localOffset: localOffset, text: ns)
        }
        scrollView.textView.onMarkedTextOnlyChange = { [weak coord] marked in
            coord?.handleMarkedTextOnlyChange(marked)
        }
        scrollView.textView.onCommandReturn = { [weak coord] in
            coord?.onSubmit()
        }
        scrollView.textView.onPasteAttachment = { [weak coord] pasted in
            coord?.onPasteAttachment?(pasted)
        }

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
        coord.updateCallbacks(
            submitOnReturn: submitOnReturn,
            onSubmit: onSubmit,
            onTab: onTab,
            onEscape: onEscape,
            onPasteAttachment: onPasteAttachment,
            onFocusChange: onFocusChange
        )
        if !initialText.isEmpty {
            coord.applyExternalText(initialText)
        }
        coord.attachReader(to: buffer)
        return scrollView
    }

    func updateNSView(_ scrollView: ComposerTextScrollView, context: Context) {
        let coord = context.coordinator
        let bufferChanged = coord.isDifferentBuffer(buffer)
        let shouldApplyExternal = bufferChanged || externalRevision != coord.lastExternalRevision

        // Read target external text BEFORE `applyStyle` (disabling may resign focus) and BEFORE attaching a new reader.
        let pendingExternalText = shouldApplyExternal ? buffer.text : nil

        if bufferChanged {
            coord.switchBuffer(to: buffer)
        }
        coord.updateCallbacks(
            submitOnReturn: submitOnReturn,
            onSubmit: onSubmit,
            onTab: onTab,
            onEscape: onEscape,
            onPasteAttachment: onPasteAttachment,
            onFocusChange: onFocusChange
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
        if let text = pendingExternalText {
            coord.lastExternalRevision = externalRevision
            coord.applyExternalText(text)
        } else if clearUndo {
            coord.clearUndo()
        }

        if bufferChanged {
            coord.attachReader(to: buffer)
        }

        if focusTick != coord.lastFocusTick {
            coord.lastFocusTick = focusTick
            let tv = scrollView.textView
            if isEnabled {
                DispatchQueue.main.async {
                    guard let window = tv.window, tv.isEditable else { return }
                    if let key = NSApp.keyWindow, window !== key { return }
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
        private var readerID: UUID?
        private let editorUndoManager = UndoManager()
        var submitOnReturn: Bool = true
        var onSubmit: () -> Void = {}
        var onTab: (() -> Bool)?
        var onEscape: (() -> Bool)?
        var onPasteAttachment: ((PastedAttachment) -> Void)?
        var onFocusChange: ((Bool) -> Void)?

        var lastExternalRevision = 0
        var lastFocusTick = 0
        var lastResignFocusTick = 0
        var lastResetUndoTick = 0
        private var isApplyingExternal = false

        init(buffer: ComposerTextBuffer) {
            self.buffer = buffer
        }

        func isDifferentBuffer(_ next: ComposerTextBuffer) -> Bool {
            buffer !== next
        }

        func switchBuffer(to next: ComposerTextBuffer) {
            if let readerID {
                buffer.detachEditor(id: readerID, finalText: scrollView?.textView.string)
                self.readerID = nil
            }
            buffer = next
        }

        func attachReader(to target: ComposerTextBuffer) {
            buffer = target
            guard let tv = scrollView?.textView else { return }
            readerID = target.attachEditor(
                read: { [weak tv] in tv?.string ?? "" },
                syncFromPeer: { [weak self] mirrored in self?.applyPeerSyncText(mirrored) },
                hasMarkedText: { [weak tv] in tv?.hasMarkedText() ?? false }
            )
        }

        func updateCallbacks(
            submitOnReturn: Bool,
            onSubmit: @escaping () -> Void,
            onTab: (() -> Bool)?,
            onEscape: (() -> Bool)?,
            onPasteAttachment: ((PastedAttachment) -> Void)?,
            onFocusChange: ((Bool) -> Void)?
        ) {
            self.submitOnReturn = submitOnReturn
            self.onSubmit = onSubmit
            self.onTab = onTab
            self.onEscape = onEscape
            self.onPasteAttachment = onPasteAttachment
            self.onFocusChange = onFocusChange
        }

        func detach() {
            if let readerID {
                buffer.detachEditor(id: readerID, finalText: scrollView?.textView.string)
                self.readerID = nil
            }
            onFocusChange?(false)
        }

        func clearUndo() {
            editorUndoManager.removeAllActions()
        }

        func handleFocusChange(_ focused: Bool) {
            onFocusChange?(focused)
            guard let readerID else { return }
            buffer.editorFocusDidChange(id: readerID, focused: focused)
        }

        func handleMarkedTextOnlyChange(_ marked: Bool) {
            guard !isApplyingExternal, let readerID else { return }
            buffer.editorMarkedTextOnlyDidChange(id: readerID, marked: marked)
        }

        func handleMarkedTextChange(marked: Bool, committedText: String?, localBase: String?, localOffset: Int?, text: NSString) {
            guard !isApplyingExternal, let readerID else { return }
            buffer.editorMarkedTextDidChange(
                id: readerID,
                marked: marked,
                committedText: committedText,
                localBaseText: localBase,
                localCommitOffset: localOffset,
                nsText: text
            )
            scrollView?.updateHeightIfNeeded(scrollCaretToVisible: true)
        }

        func applyPeerSyncText(_ text: String) {
            guard let scrollView else { return }
            let tv = scrollView.textView
            isApplyingExternal = true
            defer { isApplyingExternal = false }

            let attrs = scrollView.currentTypingAttributes()
            var wasAtEnd = true
            let savedScrollOrigin = scrollView.contentView.bounds.origin
            if let storage = tv.textStorage {
                let oldText = storage.string
                if oldText != text {
                    let oldLen = storage.length
                    let oldSel = tv.selectedRange()
                    wasAtEnd = oldSel.location >= oldLen
                    let newLoc = ComposerTextBuffer.mapUTF16Offset(oldSel.location, from: oldText, to: text)
                    storage.beginEditing()
                    storage.replaceCharacters(in: NSRange(location: 0, length: oldLen), with: text)
                    if storage.length > 0 {
                        storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
                    }
                    storage.endEditing()
                    tv.setSelectedRange(NSRange(location: min(newLoc, storage.length), length: 0))
                    editorUndoManager.removeAllActions()
                }
                tv.typingAttributes = attrs
            } else if tv.string != text {
                let oldText = tv.string
                let oldSel = tv.selectedRange()
                wasAtEnd = oldSel.location >= (oldText as NSString).length
                let newLoc = ComposerTextBuffer.mapUTF16Offset(oldSel.location, from: oldText, to: text)
                tv.string = text
                tv.setSelectedRange(NSRange(location: min(newLoc, (text as NSString).length), length: 0))
                tv.typingAttributes = attrs
                editorUndoManager.removeAllActions()
            }
            scrollView.invalidateHeightProbe()
            scrollView.updateHeightIfNeeded(scrollCaretToVisible: wasAtEnd)
            if !wasAtEnd {
                let maxY = max(0, (scrollView.documentView?.bounds.height ?? 0) - scrollView.contentView.bounds.height)
                let clamped = NSPoint(x: 0, y: min(savedScrollOrigin.y, maxY))
                scrollView.contentView.scroll(to: clamped)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        func applyExternalText(_ text: String) {
            guard let scrollView else { return }
            let tv = scrollView.textView
            // Set guard FIRST so discarding marked text cannot report the old string back into the buffer.
            isApplyingExternal = true
            defer { isApplyingExternal = false }

            if tv.hasMarkedText() {
                tv.inputContext?.discardMarkedText()
                tv.unmarkText()
            }

            let attrs = scrollView.currentTypingAttributes()
            if let storage = tv.textStorage {
                let current = storage.string as NSString
                if !current.isEqual(to: text) {
                    storage.beginEditing()
                    storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
                    if storage.length > 0 {
                        storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
                    }
                    storage.endEditing()
                }
                tv.typingAttributes = attrs
            } else if tv.string != text {
                tv.string = text
                tv.typingAttributes = attrs
            }

            // Always reset this editor's own undo stack on external replacement (leaving window undo untouched).
            editorUndoManager.removeAllActions()
            let end = tv.textStorage?.length ?? (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            buffer.syncAfterExternalApply(text)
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

        func undoManager(for view: NSTextView) -> UndoManager? {
            editorUndoManager
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingExternal, let scrollView, let readerID else { return }
            let tv = scrollView.textView
            if tv.isInMarkedTextTransition { return }
            let ns = (tv.textStorage?.string as NSString?) ?? (tv.string as NSString)
            buffer.editorMarkedTextOnlyDidChange(id: readerID, marked: tv.hasMarkedText())
            buffer.editorDidChange(id: readerID, ns)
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

            if commandSelector == #selector(NSResponder.cancelOperation(_:))
                || commandSelector == #selector(NSTextView.complete(_:)) {
                if let onEscape, onEscape() { return true }
                if let tv = textView as? ComposerNSTextView, let ev = tv.activeKeyDownEvent {
                    // Forward unhandled Esc past NSTextView's completion handler so ancestor `.onKeyPress(.escape)` fires.
                    tv.nextResponder?.keyDown(with: ev)
                    return true
                }
                return false
            }

            return false
        }
    }
}
#endif
