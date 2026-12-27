import Foundation
import Observation
import SwiftUI

/// Isolated draft text buffer shared by native Mac (`NSTextView`) composers.
///
/// Keystrokes edit the native `NSTextStorage` in place and update only the tiny `summary` struct (`Bool`s + optional
/// short slash token). For steady-state typing in a single mounted editor, `summary` does not change and the full
/// string never bridges to Swift or enters SwiftUI's `AttributeGraph`. When multiple editors share one buffer (e.g.
/// the same project task open in two windows), edits mirror across mounted peers while respecting active IME
/// composition.
@Observable
@MainActor
final class ComposerTextBuffer {
    /// Lightweight derived flags observed by SwiftUI views (send button, shell/btw banners, command palette).
    private(set) var summary = ComposerDraftSummary()
    /// Incremented only when code outside the native editor replaces the text; never incremented while typing.
    private(set) var externalRevision: Int = 0
    /// Whether any attached native editor currently owns keyboard focus.
    var isFocused: Bool = false
    /// Whether any attached native editor currently holds active input-method marked text (e.g. Chinese pinyin).
    private(set) var hasMarkedText: Bool = false
    /// Incremented to ask the native editor to become first responder.
    private(set) var focusTick: Int = 0
    /// Incremented to ask the native editor to resign first responder.
    private(set) var resignFocusTick: Int = 0
    /// Incremented to clear the native editor's undo stack (e.g. switching conversations).
    private(set) var resetUndoTick: Int = 0

    private struct AttachedEditor {
        let id: UUID
        let read: () -> String
        let syncFromPeer: (String) -> Void
        let hasMarkedText: () -> Bool
        var pendingPeerSync: Bool = false
    }

    @ObservationIgnored private var storedText: String
    @ObservationIgnored private var storedDirty = false
    @ObservationIgnored private var editors: [AttachedEditor] = []
    @ObservationIgnored private var activeReaderID: UUID?
    @ObservationIgnored private var focusedEditorIDs: Set<UUID> = []
    @ObservationIgnored private var editObservers: [(id: UUID, notify: () -> Void)] = []

    init(_ initial: String = "") {
        self.storedText = initial
        self.summary = ComposerLogic.summarize(initial)
    }

    /// Full, unshortened text. Lazily reads from the active native editor only when requested (send, save, voice,
    /// prefix toggle), avoiding `NSString -> String` bridging on every keystroke when a single editor is mounted.
    var text: String {
        get {
            if storedDirty, let id = activeReaderID, let editor = editors.first(where: { $0.id == id }) {
                storedText = editor.read()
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
        for i in editors.indices {
            editors[i].pendingPeerSync = false
        }
        let next = ComposerLogic.summarize(newValue)
        if summary != next { summary = next }
        if hasMarkedText { hasMarkedText = false }
        if clearUndo { resetUndoTick &+= 1 }
        externalRevision &+= 1
    }

    /// Re-synchronizes stored text, marked-text state, and summary immediately after an external replacement has been
    /// applied to a native editor (without bumping `externalRevision`).
    func syncAfterExternalApply(_ appliedText: String) {
        storedText = appliedText
        storedDirty = false
        refreshMarkedTextState()
        let next = ComposerLogic.summarize(appliedText)
        if summary != next { summary = next }
    }

    /// Registers an edit observer (e.g. mirroring non-empty presence into `ProjectsModel`) and returns its token.
    @discardableResult
    func addEditObserver(_ notify: @escaping () -> Void) -> UUID {
        let id = UUID()
        editObservers.append((id, notify))
        return id
    }

    /// Removes only the observer registered with `id`.
    func removeEditObserver(id: UUID) {
        editObservers.removeAll { $0.id == id }
    }

    private func notifyEditObservers() {
        for entry in editObservers {
            entry.notify()
        }
    }

    private func refreshMarkedTextState() {
        let marked = editors.contains { $0.hasMarkedText() }
        if hasMarkedText != marked {
            hasMarkedText = marked
        }
    }

    /// Updates active input-method composition state without marking stored text dirty (e.g. focus loss on disable).
    func editorMarkedTextOnlyDidChange(id: UUID, marked: Bool) {
        let anyMarked = marked || editors.contains { $0.id != id && $0.hasMarkedText() }
        if hasMarkedText != anyMarked {
            hasMarkedText = anyMarked
        }
    }

    /// Tracks focus across one or more mounted editors.
    func editorFocusDidChange(id: UUID, focused: Bool) {
        if focused {
            focusedEditorIDs.insert(id)
        } else {
            focusedEditorIDs.remove(id)
        }
        let nowFocused = !focusedEditorIDs.isEmpty
        if isFocused != nowFocused {
            isFocused = nowFocused
        }
    }

    /// Maps a UTF-16 offset in `oldText` to its corresponding offset in `newText` using common prefix/suffix diffing.
    /// Keeps an end-of-text offset at the end, leaves offsets before the edit untouched, and shifts offsets after it.
    static func mapUTF16Offset(_ offset: Int, from oldText: String, to newText: String) -> Int {
        let oldNS = oldText as NSString
        let newNS = newText as NSString
        let oldLen = oldNS.length
        let newLen = newNS.length
        if offset >= oldLen { return newLen }
        if offset <= 0 { return 0 }
        let minLen = min(oldLen, newLen)
        var prefix = 0
        while prefix < minLen && oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minLen - prefix)
            && oldNS.character(at: oldLen - 1 - suffix) == newNS.character(at: newLen - 1 - suffix) {
            suffix += 1
        }
        let oldEditEnd = oldLen - suffix
        let newEditEnd = newLen - suffix
        if offset <= prefix { return offset }
        if offset >= oldEditEnd { return offset + (newLen - oldLen) }
        return newEditEnd
    }

    /// Called by an attached native editor when its IME marked-text state updates (start, change, commit, or cancel).
    func editorMarkedTextDidChange(
        id: UUID,
        marked: Bool,
        committedText: String?,
        localBaseText: String? = nil,
        localCommitOffset: Int? = nil,
        nsText: NSString
    ) {
        let anyMarked = marked || editors.contains { $0.id != id && $0.hasMarkedText() }
        if hasMarkedText != anyMarked {
            hasMarkedText = anyMarked
        }
        if marked {
            // Update summary so placeholders/suggestions hide immediately, but never mirror uncommitted pinyin to peers
            // and never mark a pendingPeerSync editor as the live source even if the other window just closed.
            let next = ComposerLogic.summarize(nsText)
            if summary != next { summary = next }
            if editors.count <= 1,
               let idx = editors.firstIndex(where: { $0.id == id }),
               !editors[idx].pendingPeerSync {
                activeReaderID = id
                storedDirty = true
            }
            notifyEditObservers()
            return
        }
        if let idx = editors.firstIndex(where: { $0.id == id }), editors[idx].pendingPeerSync {
            editors[idx].pendingPeerSync = false
            let base = text
            let resolved: String
            if let committed = committedText, !committed.isEmpty {
                let baseNS = base as NSString
                let insertAt: Int
                if let localBase = localBaseText, let localOffset = localCommitOffset {
                    insertAt = min(baseNS.length, max(0, Self.mapUTF16Offset(localOffset, from: localBase, to: base)))
                } else {
                    insertAt = baseNS.length
                }
                resolved = baseNS.replacingCharacters(in: NSRange(location: insertAt, length: 0), with: committed)
            } else {
                resolved = base
            }
            storedText = resolved
            storedDirty = false
            activeReaderID = id
            let next = ComposerLogic.summarize(resolved)
            if summary != next { summary = next }
            for i in editors.indices {
                if editors[i].id == id || !editors[i].hasMarkedText() {
                    editors[i].pendingPeerSync = false
                    editors[i].syncFromPeer(resolved)
                } else {
                    editors[i].pendingPeerSync = true
                }
            }
            notifyEditObservers()
            return
        }
        editorDidChange(id: id, nsText)
    }

    /// Called by an attached native editor on every user edit (typing, pasting, deleting, undo/redo).
    func editorDidChange(id: UUID, _ nsText: NSString) {
        activeReaderID = id
        let next = ComposerLogic.summarize(nsText)
        if summary != next { summary = next }

        if editors.count <= 1 {
            // Fast path: single mounted editor -> zero NSString-to-String bridge per keystroke.
            storedDirty = true
            notifyEditObservers()
            return
        }

        // Multiple editors share this buffer: mirror the edit to mounted peers that are not currently composing.
        let fullText = nsText as String
        storedText = fullText
        storedDirty = false
        for i in editors.indices where editors[i].id != id {
            if editors[i].hasMarkedText() {
                editors[i].pendingPeerSync = true
            } else {
                editors[i].pendingPeerSync = false
                editors[i].syncFromPeer(fullText)
            }
        }
        notifyEditObservers()
    }

    /// Registers a mounted native editor and returns its ownership token.
    @discardableResult
    func attachEditor(
        read: @escaping () -> String,
        syncFromPeer: @escaping (String) -> Void = { _ in },
        hasMarkedText: @escaping () -> Bool = { false }
    ) -> UUID {
        let id = UUID()
        editors.append(AttachedEditor(id: id, read: read, syncFromPeer: syncFromPeer, hasMarkedText: hasMarkedText))
        if activeReaderID == nil {
            activeReaderID = id
        }
        return id
    }

    /// Detaches only the editor matching `id`, snapshotting live text if it was the active reader and falling back
    /// to another still-mounted editor so remaining windows keep reading and sending normally.
    func detachEditor(id: UUID, finalText: String?) {
        guard let idx = editors.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = activeReaderID == id
        if wasActive, let finalText, storedDirty {
            storedText = finalText
            storedDirty = false
        }
        editors.remove(at: idx)
        focusedEditorIDs.remove(id)
        if wasActive {
            activeReaderID = editors.last?.id
        }
        let nowFocused = !focusedEditorIDs.isEmpty
        if isFocused != nowFocused {
            isFocused = nowFocused
        }
        refreshMarkedTextState()
    }

    func requestFocus() {
        focusTick &+= 1
    }

    func resignFocus() {
        resignFocusTick &+= 1
    }
}
