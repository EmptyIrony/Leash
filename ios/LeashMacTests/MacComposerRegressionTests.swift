import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

@MainActor
final class MacComposerRegressionTests: XCTestCase {
    private func flush(_ window: NSWindow) {
        CATransaction.flush()
        for _ in 0..<2 {
            _ = CFRunLoopRunInMode(.defaultMode, 0, false)
            window.contentView?.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            CATransaction.flush()
        }
    }

    private func findSubview<T: NSView>(of type: T.Type, in root: NSView, where predicate: (T) -> Bool = { _ in true }) -> T? {
        for sub in root.subviews {
            if let match = sub as? T, predicate(match) { return match }
            if let found = findSubview(of: type, in: sub, where: predicate) { return found }
        }
        return nil
    }

    private func makeModelAndStore() -> (AppModel, ChatStore) {
        let model = AppModel(persisting: false)
        model.connection = .connected
        model.agents = [
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", home: "/Users/tester", imageInput: true),
        ]
        let store = model.store(for: "reg-chat")
        store.agent = "claude"
        store.cwd = "/Users/tester/workspace/Leash"
        store.attached = true
        store.commands = [
            AgentCommand(name: "compact", description: "Compact", hint: "focus"),
            AgentCommand(name: "review", description: "Review", hint: "branch"),
        ]
        store.entries = [
            .message(MessageItem(role: .user, text: "Hello", messageId: "u-1")),
            .message(MessageItem(role: .agent, text: "Hi there!", messageId: "a-1")),
        ]
        return (model, store)
    }

    // MARK: - Lead 1 regression: ChatView.body never evaluates during typing

    func testTypingAndPastingLongDraftDoesNotEvaluateChatViewBody() throws {
        let (model, store) = makeModelAndStore()
        let hosting = NSHostingView(rootView: ChatView(store: store).environment(model))
        let size = CGSize(width: 900, height: 700)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer {
            ChatViewInstrumentation.trackBodyEvaluations = false
            window.close()
        }
        flush(window)

        let textView = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(textView)
        flush(window)

        // Start counting ChatView.body evaluations only after initial mount & focus settle.
        ChatViewInstrumentation.bodyEvaluations = 0
        ChatViewInstrumentation.trackBodyEvaluations = true

        // Paste 20,000 characters
        let longDraft = String(repeating: "中英混排 test line 0123456789\n", count: 800)
        textView.insertText(longDraft, replacementRange: NSRange(location: 0, length: 0))
        flush(window)

        // Type at end, type in middle, delete, move cursor
        for i in 0..<10 {
            let end = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            textView.insertText(i % 2 == 0 ? "a" : "字", replacementRange: NSRange(location: NSNotFound, length: 0))
            flush(window)
        }
        let mid = (textView.string as NSString).length / 2
        textView.setSelectedRange(NSRange(location: mid, length: 0))
        textView.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(window)
        textView.deleteBackward(nil)
        flush(window)
        textView.moveLeft(nil)
        textView.moveRight(nil)
        flush(window)

        XCTAssertEqual(
            ChatViewInstrumentation.bodyEvaluations,
            0,
            "ChatView.body must not re-evaluate while pasting, typing, deleting, or moving cursor in the composer"
        )
    }

    // MARK: - ComposerLogic O(1) summary parity

    func testSummarizeMatchesAllModesAndEdgeCases() {
        let empty = ComposerLogic.summarize("")
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(empty.hasText)
        XCTAssertFalse(empty.isShell)
        XCTAssertFalse(empty.isBtwPrefix)
        XCTAssertNil(empty.slashQuery)
        XCTAssertNil(empty.slashCommandName)

        let ws = ComposerLogic.summarize("   \t\n\u{3000}  ")
        XCTAssertFalse(ws.isEmpty)
        XCTAssertFalse(ws.hasText)

        let shellEmpty = ComposerLogic.summarize("!   \n")
        XCTAssertTrue(shellEmpty.isShell)
        XCTAssertFalse(shellEmpty.hasShellCommand)

        let shellCmd = ComposerLogic.summarize("!git status")
        XCTAssertTrue(shellCmd.isShell)
        XCTAssertTrue(shellCmd.hasShellCommand)

        let btwBare = ComposerLogic.summarize("/BTW")
        XCTAssertTrue(btwBare.isBtwPrefix)
        XCTAssertFalse(btwBare.hasBtwQuestion)
        XCTAssertEqual(btwBare.slashQuery, "btw")

        let btwWithQ = ComposerLogic.summarize("/BtW what happened?")
        XCTAssertTrue(btwWithQ.isBtwPrefix)
        XCTAssertTrue(btwWithQ.hasBtwQuestion)
        XCTAssertNil(btwWithQ.slashQuery)
        XCTAssertEqual(btwWithQ.slashCommandName, "BtW")

        let notBtw = ComposerLogic.summarize("/btwx hello")
        XCTAssertFalse(notBtw.isBtwPrefix)
        XCTAssertEqual(notBtw.slashCommandName, "btwx")

        let slashBare = ComposerLogic.summarize("/")
        XCTAssertTrue(slashBare.startsWithSlash)
        XCTAssertEqual(slashBare.slashQuery, "")
        XCTAssertNil(slashBare.slashCommandName)

        let slashQuery = ComposerLogic.summarize("/Rev")
        XCTAssertEqual(slashQuery.slashQuery, "rev")
        XCTAssertNil(slashQuery.slashCommandName)

        let slashPicked = ComposerLogic.summarize("/review main")
        XCTAssertNil(slashPicked.slashQuery)
        XCTAssertEqual(slashPicked.slashCommandName, "review")

        // Very long unbroken slash string beyond token limit does not trigger palette
        let longPath = "/" + String(repeating: "a", count: 500)
        let longPathSummary = ComposerLogic.summarize(longPath)
        XCTAssertTrue(longPathSummary.startsWithSlash)
        XCTAssertNil(longPathSummary.slashQuery)
        XCTAssertNil(longPathSummary.slashCommandName)
    }

    // MARK: - ComposerTextBuffer invariants

    func testBufferPreservesFullTextAcrossDetachAndDoesNotBumpExternalRevisionOnEdit() {
        let buffer = ComposerTextBuffer()
        var live = "hello"
        let readerID = buffer.attachEditor { live }
        let revBefore = buffer.externalRevision

        buffer.editorDidChange(id: readerID, live as NSString)
        XCTAssertEqual(buffer.externalRevision, revBefore)
        XCTAssertTrue(buffer.summary.hasText)

        live = String(repeating: "长文本1234567890", count: 2_000)
        buffer.editorDidChange(id: readerID, live as NSString)
        XCTAssertEqual(buffer.externalRevision, revBefore)

        // Detaching snapshots unsaved live text so closing the window never loses a draft
        buffer.detachEditor(id: readerID, finalText: live)
        XCTAssertEqual(buffer.text, live)
        XCTAssertEqual(buffer.text.count, 26_000)

        // Programmatic replacement bumps externalRevision
        buffer.setText("replaced", clearUndo: true)
        XCTAssertEqual(buffer.externalRevision, revBefore + 1)
        XCTAssertEqual(buffer.text, "replaced")
    }

    // MARK: - MacComposerTextView behaviour invariants

    func testGrowthScrollCaretVisibilityKeysUndoDisabledAndAccessibility() throws {
        let buffer = ComposerTextBuffer()
        var submitted: [String] = []
        var tabAccepted = false
        var escapeHandled = false
        var enabled = true

        func makeView() -> some View {
            MacComposerTextView(
                buffer: buffer,
                placeholder: "Ask Claude…",
                accessibilityLabel: "Ask Claude…",
                font: Theme.MacFont.composerNSFont,
                lineSpacing: 4,
                maxLines: 10,
                isEnabled: enabled,
                onSubmit: { submitted.append(buffer.text) },
                onTab: { tabAccepted = true; return true },
                onEscape: { escapeHandled = true; return true }
            )
            .frame(width: 500)
        }

        let hosting = NSHostingView(rootView: makeView())
        hosting.frame = CGRect(x: 0, y: 0, width: 520, height: 400)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 520, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        flush(window)

        let scrollView = try XCTUnwrap(findSubview(of: ComposerTextScrollView.self, in: hosting))
        let textView = scrollView.textView
        window.makeFirstResponder(textView)
        flush(window)

        // Accessibility label & placeholder
        XCTAssertEqual(textView.accessibilityLabel(), "Ask Claude…")
        XCTAssertEqual(textView.accessibilityPlaceholderValue() as? String, "Ask Claude…")

        // Single-line height initially, no vertical scroller
        let h1 = scrollView.measuredHeight(forWidth: 500)
        let h1Frame = scrollView.frame.height
        XCTAssertFalse(scrollView.hasVerticalScroller)

        // Paste 25 lines -> grows up to 10 lines, clamps, enables vertical scroller, caret visible
        let twentyFiveLines = (1...25).map { "Line \($0): 测试行内容" }.joined(separator: "\n")
        textView.insertText(twentyFiveLines, replacementRange: NSRange(location: 0, length: 0))
        flush(window)
        let h10 = scrollView.measuredHeight(forWidth: 500)
        let h10Frame = scrollView.frame.height
        XCTAssertGreaterThan(h10, h1 * 5)
        XCTAssertGreaterThan(h10Frame, h1Frame * 5, "Real laid-out scrollView frame height must grow from 1 to 10 lines")
        XCTAssertEqual(h10Frame, h10, accuracy: 2.0)
        XCTAssertTrue(scrollView.hasVerticalScroller)

        // Caret at end must be inside visibleRect after paste
        let endRange = textView.selectedRange()
        XCTAssertEqual(endRange.location, (twentyFiveLines as NSString).length)
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            let glyphRange = lm.glyphRange(forCharacterRange: NSRange(location: max(0, endRange.location - 1), length: 1), actualCharacterRange: nil)
            let caretRect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            XCTAssertTrue(textView.visibleRect.intersects(caretRect), "Caret should be visible after paste")
        }

        // Plain Return submits full unshortened text
        textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(submitted.count, 1)
        XCTAssertEqual(submitted.first, twentyFiveLines)

        // insertNewlineIgnoringFieldEditor (Option-Return / Shift-Return) inserts newline, does NOT submit
        textView.breakUndoCoalescing()
        let beforeNewlineCount = (textView.string as NSString).length
        textView.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        XCTAssertEqual(submitted.count, 1)
        XCTAssertEqual((textView.string as NSString).length, beforeNewlineCount + 1)

        // Undo / Redo works natively (in one run-loop event NSUndoManager groups edits together)
        textView.breakUndoCoalescing()
        textView.undoManager?.undo()
        flush(window)
        XCTAssertLessThan((textView.string as NSString).length, beforeNewlineCount + 1)
        textView.undoManager?.redo()
        flush(window)
        XCTAssertEqual((textView.string as NSString).length, beforeNewlineCount + 1)

        // Tab & Escape callbacks fire when no marked text is active
        textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertTrue(tabAccepted)
        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(escapeHandled)

        // Disabled state turns off editability
        enabled = false
        hosting.rootView = makeView()
        flush(window)
        XCTAssertFalse(textView.isEditable)
    }
}
