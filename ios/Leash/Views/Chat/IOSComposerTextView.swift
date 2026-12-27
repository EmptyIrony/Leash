#if os(iOS)
import SwiftUI
import UIKit

/// Native UIKit `UITextView` composer field backed by TextKit 1 non-contiguous layout and `ComposerTextBuffer`.
///
/// Mirrors `MacComposerTextView`: keystrokes edit `NSTextStorage` in place and update only `buffer.summary`
/// (O(1) flags), keeping the full draft string out of SwiftUI's `AttributeGraph` and capping layout measurement
/// to `1...maxLines` lines so long drafts never stall typing, scrolling, or keyboard transitions.
struct IOSComposerTextView: View {
    let buffer: ComposerTextBuffer
    let placeholder: String
    var accessibilityIdentifier: String = ""
    var accessibilityLabel: String = ""
    var isShell: Bool = false
    var maxLines: Int = 8
    var isEnabled: Bool = true
    var acceptsImagePaste: Bool = true
    var onCommandReturn: (() -> Void)? = nil
    var onTab: (() -> Bool)? = nil
    var onPasteImage: ((Data) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            IOSComposerTextHost(
                buffer: buffer,
                placeholder: placeholder,
                accessibilityIdentifier: accessibilityIdentifier,
                accessibilityLabel: accessibilityLabel.isEmpty ? placeholder : accessibilityLabel,
                isShell: isShell,
                maxLines: maxLines,
                isEnabled: isEnabled,
                acceptsImagePaste: acceptsImagePaste,
                dynamicTypeKey: dynamicTypeSize.hashValue,
                externalRevision: buffer.externalRevision,
                focusTick: buffer.focusTick,
                resignFocusTick: buffer.resignFocusTick,
                resetUndoTick: buffer.resetUndoTick,
                onCommandReturn: onCommandReturn,
                onTab: onTab,
                onPasteImage: onPasteImage
            )

            if buffer.summary.isEmpty && !buffer.hasMarkedText && !placeholder.isEmpty {
                Text(verbatim: placeholder)
                    .font(isShell ? .body.monospaced() : .body)
                    .foregroundStyle(Color(uiColor: .placeholderText))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct IOSComposerTextHost: UIViewRepresentable {
    let buffer: ComposerTextBuffer
    let placeholder: String
    let accessibilityIdentifier: String
    let accessibilityLabel: String
    let isShell: Bool
    let maxLines: Int
    let isEnabled: Bool
    let acceptsImagePaste: Bool
    let dynamicTypeKey: Int
    let externalRevision: Int
    let focusTick: Int
    let resignFocusTick: Int
    let resetUndoTick: Int
    let onCommandReturn: (() -> Void)?
    let onTab: (() -> Bool)?
    let onPasteImage: ((Data) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(buffer: buffer) }

    func makeUIView(context: Context) -> ComposerUITextView {
        let tv = ComposerUITextView(maxLines: maxLines)
        let coord = context.coordinator
        coord.textView = tv
        coord.bind(
            buffer: buffer,
            onCommandReturn: onCommandReturn,
            onTab: onTab,
            onPasteImage: onPasteImage
        )
        tv.delegate = coord
        tv.textStorage.delegate = coord
        tv.onMarkedTextChange = { [weak coord] marked, ns in
            coord?.handleMarkedTextChange(marked: marked, text: ns)
        }
        tv.onCommandReturn = { [weak coord] in coord?.onCommandReturn?() }
        tv.onTab = { [weak coord] in coord?.onTab?() ?? false }
        tv.onPasteImage = { [weak coord] data in coord?.onPasteImage?(data) }

        coord.lastExternalRevision = externalRevision
        coord.lastFocusTick = focusTick
        coord.lastResignFocusTick = resignFocusTick
        coord.lastResetUndoTick = resetUndoTick

        tv.applyStyle(
            isShell: isShell,
            maxLines: maxLines,
            isEnabled: isEnabled,
            acceptsImagePaste: acceptsImagePaste,
            dynamicTypeKey: dynamicTypeKey,
            accessibilityIdentifier: accessibilityIdentifier,
            accessibilityLabel: accessibilityLabel
        )
        let initial = buffer.text
        if !initial.isEmpty {
            coord.applyExternalText(initial, clearUndo: true)
        }
        return tv
    }

    func updateUIView(_ tv: ComposerUITextView, context: Context) {
        let coord = context.coordinator
        coord.bind(
            buffer: buffer,
            onCommandReturn: onCommandReturn,
            onTab: onTab,
            onPasteImage: onPasteImage
        )
        tv.applyStyle(
            isShell: isShell,
            maxLines: maxLines,
            isEnabled: isEnabled,
            acceptsImagePaste: acceptsImagePaste,
            dynamicTypeKey: dynamicTypeKey,
            accessibilityIdentifier: accessibilityIdentifier,
            accessibilityLabel: accessibilityLabel
        )

        let clearUndo = resetUndoTick != coord.lastResetUndoTick
        if clearUndo {
            coord.lastResetUndoTick = resetUndoTick
        }
        if externalRevision != coord.lastExternalRevision {
            coord.lastExternalRevision = externalRevision
            coord.applyExternalText(buffer.text, clearUndo: clearUndo)
        } else if clearUndo {
            tv.undoManager?.removeAllActions()
        }

        if focusTick != coord.lastFocusTick {
            coord.lastFocusTick = focusTick
            if isEnabled, !tv.isFirstResponder {
                DispatchQueue.main.async {
                    if tv.window != nil, tv.isEditable, !tv.isFirstResponder {
                        tv.becomeFirstResponder()
                    }
                }
            }
        }
        if resignFocusTick != coord.lastResignFocusTick {
            coord.lastResignFocusTick = resignFocusTick
            if tv.isFirstResponder {
                DispatchQueue.main.async {
                    if tv.isFirstResponder {
                        tv.resignFirstResponder()
                    }
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView tv: ComposerUITextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? max(tv.bounds.width, 160)
        let height = tv.measuredHeight(forWidth: width)
        return CGSize(width: width, height: height)
    }

    static func dismantleUIView(_ tv: ComposerUITextView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate, NSTextStorageDelegate {
        weak var textView: ComposerUITextView?
        private var buffer: ComposerTextBuffer
        var onCommandReturn: (() -> Void)?
        var onTab: (() -> Bool)?
        var onPasteImage: ((Data) -> Void)?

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
            onCommandReturn: (() -> Void)?,
            onTab: (() -> Bool)?,
            onPasteImage: ((Data) -> Void)?
        ) {
            if self.buffer !== buffer {
                self.buffer.detachEditor(finalText: textView?.text)
                self.buffer = buffer
            }
            self.onCommandReturn = onCommandReturn
            self.onTab = onTab
            self.onPasteImage = onPasteImage
            if let tv = textView {
                self.buffer.attachEditor { [weak tv] in tv?.text ?? "" }
            }
        }

        func detach() {
            buffer.detachEditor(finalText: textView?.text)
            if buffer.isFocused {
                buffer.isFocused = false
            }
        }

        func applyExternalText(_ text: String, clearUndo: Bool) {
            guard let tv = textView else { return }
            isApplyingExternal = true
            defer { isApplyingExternal = false }
            if tv.text != text {
                tv.text = text
            }
            if clearUndo {
                tv.undoManager?.removeAllActions()
            }
            let end = (tv.text as NSString).length
            tv.selectedRange = NSRange(location: end, length: 0)
            tv.invalidateHeightProbe()
            tv.updateHeightIfNeeded(scrollCaretToVisible: true)
        }

        // MARK: NSTextStorageDelegate

        nonisolated func textStorage(
            _ textStorage: NSTextStorage,
            didProcessEditing editedMask: NSTextStorage.EditActions,
            range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                textView?.noteEdited(location: editedRange.location)
            }
        }

        func handleMarkedTextChange(marked: Bool, text: NSString) {
            guard !isApplyingExternal else { return }
            buffer.setHasMarkedText(marked)
            buffer.editorDidChange(text)
            textView?.updateHeightIfNeeded(scrollCaretToVisible: true)
        }

        // MARK: UITextViewDelegate

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !buffer.isFocused { buffer.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            buffer.setHasMarkedText(false)
            if buffer.isFocused { buffer.isFocused = false }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingExternal, let tv = self.textView else { return }
            let ns = (tv.textStorage.string as NSString)
            buffer.setHasMarkedText(tv.markedTextRange != nil)
            buffer.editorDidChange(ns)
            tv.updateHeightIfNeeded(scrollCaretToVisible: true)
        }
    }
}
#endif
