import Foundation
import Observation
import SwiftUI

/// Isolated draft text buffer shared by native Mac (`NSTextView`) composers.
///
/// Keystrokes edit the native `NSTextStorage` in place and update only the tiny `summary` struct (`Bool`s + optional
/// short slash token). For steady-state typing in a long draft, `summary` does not change, so **zero** SwiftUI views
/// re-evaluate and the full text never enters SwiftUI's `AttributeGraph`.
@Observable
@MainActor
final class ComposerTextBuffer {
    /// Lightweight derived flags observed by SwiftUI views (send button, shell/btw banners, command palette).
    private(set) var summary = ComposerDraftSummary()
    /// Incremented only when code outside the native editor replaces the text; never incremented while typing.
    private(set) var externalRevision: Int = 0
    /// Whether the native editor currently owns keyboard focus.
    var isFocused: Bool = false
    /// Whether the native editor currently holds active input-method marked text (e.g. Chinese pinyin composition).
    private(set) var hasMarkedText: Bool = false
    /// Incremented to ask the native editor to become first responder.
    private(set) var focusTick: Int = 0
    /// Incremented to ask the native editor to resign first responder.
    private(set) var resignFocusTick: Int = 0
    /// Incremented to clear the native editor's undo stack (e.g. switching conversations).
    private(set) var resetUndoTick: Int = 0

    @ObservationIgnored private var storedText: String
    @ObservationIgnored private var storedDirty = false
    @ObservationIgnored private var activeReaderID: UUID?
    @ObservationIgnored private var readLiveText: (() -> String)?
    /// Optional hook for external observers (e.g. mirroring non-empty presence into `ProjectsModel`).
    @ObservationIgnored var onDidEdit: (() -> Void)?

    init(_ initial: String = "") {
        self.storedText = initial
        self.summary = ComposerLogic.summarize(initial)
    }

    /// Full, unshortened text. Lazily reads from the attached native editor only when requested (send, save, voice,
    /// prefix toggle), avoiding `NSString -> String` bridging on every keystroke.
    var text: String {
        get {
            if storedDirty, let readLiveText {
                storedText = readLiveText()
                storedDirty = false
            }
            return storedText
        }
        set {
            setText(newValue, clearUndo: false)
        }
    }

    /// Lazy binding for action-only consumers (such as voice buttons) that read/write inside button closures
    /// rather than during SwiftUI `body` evaluation.
    var binding: Binding<String> {
        Binding(get: { self.text }, set: { self.text = $0 })
    }

    /// Programmatically replaces the draft (switching conversations, send clear, picking a command, voice update,
    /// refusal give-back).
    func setText(_ newValue: String, clearUndo: Bool = false) {
        storedText = newValue
        storedDirty = false
        let next = ComposerLogic.summarize(newValue)
        if summary != next { summary = next }
        if hasMarkedText { hasMarkedText = false }
        if clearUndo { resetUndoTick &+= 1 }
        externalRevision &+= 1
    }

    /// Re-synchronizes stored text, marked-text state, and summary immediately after an external replacement has been
    /// applied to the native editor (without bumping `externalRevision`).
    func syncAfterExternalApply(_ appliedText: String) {
        storedText = appliedText
        storedDirty = false
        if hasMarkedText { hasMarkedText = false }
        let next = ComposerLogic.summarize(appliedText)
        if summary != next { summary = next }
    }

    /// Updates active input-method composition state from the native editor's real `hasMarkedText()`.
    func setHasMarkedText(_ marked: Bool) {
        if hasMarkedText != marked {
            hasMarkedText = marked
        }
    }

    /// Called by the native editor on every user edit (typing, pasting, deleting, undo/redo).
    func editorDidChange(_ nsText: NSString) {
        storedDirty = true
        let next = ComposerLogic.summarize(nsText)
        if summary != next { summary = next }
        onDidEdit?()
    }

    /// Registers a live text reader for the currently mounted native editor and returns its ownership token.
    @discardableResult
    func attachEditor(read: @escaping () -> String) -> UUID {
        let id = UUID()
        activeReaderID = id
        readLiveText = read
        return id
    }

    /// Snapshots any unsaved live edits and clears the reader only if `id` is still the active reader.
    func detachEditor(id: UUID, finalText: String?) {
        guard activeReaderID == id else { return }
        if let finalText, storedDirty {
            storedText = finalText
            storedDirty = false
        }
        if hasMarkedText { hasMarkedText = false }
        activeReaderID = nil
        readLiveText = nil
    }

    func requestFocus() {
        focusTick &+= 1
    }

    func resignFocus() {
        resignFocusTick &+= 1
    }
}
