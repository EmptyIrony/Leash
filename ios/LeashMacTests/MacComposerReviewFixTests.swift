import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

/// Targeted regression tests for every must-fix (B1-B5) and minor (C) defect found in the c2a686e review.
/// Every test drives the real `ComposerNSTextView` / `MacComposerTextView` / `MacProjectTaskDock` / `MacChatDock` / `ChatView`.
@MainActor
final class MacComposerReviewFixTests: XCTestCase {
    private var restoreProjects: (() -> Void)?

    override func tearDown() async throws {
        restoreProjects?()
        restoreProjects = nil
    }

    private func flush(_ window: NSWindow) {
        CATransaction.flush()
        for _ in 0..<3 {
            _ = CFRunLoopRunInMode(.defaultMode, 0, false)
            window.contentView?.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            window.displayIfNeeded()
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

    private func hostInWindow<V: View>(_ view: V, size: CGSize = CGSize(width: 820, height: 640)) -> (NSWindow, NSHostingView<V>) {
        let hosting = NSHostingView(rootView: view)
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
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        flush(window)
        return (window, hosting)
    }

    private func makeChatModel() -> (AppModel, ChatStore, ChatStore) {
        let model = AppModel(persisting: false)
        model.connection = .connected
        model.agents = [
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", home: "/Users/tester", imageInput: true, btw: true),
        ]
        let s1 = model.store(for: "s-1")
        s1.agent = "claude"; s1.cwd = "/Users/tester/workspace"; s1.attached = true
        let s2 = model.store(for: "s-2")
        s2.agent = "claude"; s2.cwd = "/Users/tester/workspace"; s2.attached = true
        return (model, s1, s2)
    }

    private func setupSampleProject() throws -> (Project, ProjectTask) {
        let projects = ProjectsModel.shared
        let prevSample = projects.forcesSample
        let prevBoard = projects.sample
        let prevDrafts = projects.replyDrafts
        restoreProjects = {
            projects.forcesSample = prevSample
            projects.sample = prevBoard
            projects.replyDrafts = prevDrafts
        }
        projects.sample = SampleProjects()
        projects.forcesSample = true
        projects.replyDrafts = [:]
        let project = try XCTUnwrap(projects.projects.first)
        let task = try XCTUnwrap(project.tasks.first(where: { $0.status == .waitingOnYou }) ?? project.tasks.first)
        return (project, task)
    }

    // MARK: - B1 & B2: Project reply live write-through, typing during upload, send + disappear, refusal join

    func testProjectReplyUploadTypingSendDisappearAndRefusalJoin() throws {
        let (project, task) = try setupSampleProject()
        let projects = ProjectsModel.shared
        let reply = ProjectReplyState()
        reply.isOpen = true

        let dock = MacProjectTaskDock(
            project: project,
            task: task,
            reply: reply,
            style: MacProjectTaskPageStyle(),
            margin: 16
        )
        .frame(width: 560)
        .transaction { $0.disablesAnimations = true }
        .environment(projects.app)

        let (window, hosting) = hostInWindow(dock, size: CGSize(width: 600, height: 240))
        defer { window.close() }

        let textView = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(textView)
        flush(window)

        // 1. Live write-through into ProjectsModel.replyDraft(for:) & replyDrafts on every edit.
        textView.insertText("initial reply", replacementRange: NSRange(location: 0, length: 0))
        flush(window)
        XCTAssertEqual(projects.replyDraft(for: task.id), "initial reply")
        XCTAssertEqual(projects.replyDrafts[task.id], "initial reply")
        XCTAssertTrue(projects.hasReplyDraft(for: task.id))

        // 2. B1 (typing during upload): user starts send with "initial reply", then types " plus follow-up" while
        //    upload is still in flight; real `reply.take(...)` must NOT erase the newly typed draft.
        let sentWhileUploading = projects.replyDraft(for: task.id).trimmed
        textView.insertText(" plus follow-up", replacementRange: NSRange(location: (textView.string as NSString).length, length: 0))
        flush(window)
        reply.take(task.id, text: sentWhileUploading, pictures: [], picked: [])
        flush(window)
        XCTAssertEqual(textView.string, "initial reply plus follow-up")
        XCTAssertEqual(projects.replyDraft(for: task.id), "initial reply plus follow-up")

        // 3. B1 (real send + onDisappear): closing by send via real `reply.send(to:in:)` clears buffer and draft,
        //    causes `MacProjectTaskDock` to unmount `ProjectReplyField`, and `onDisappear` never brings sent text back.
        reply.isOpen = false
        reply.closesBySending = true
        reply.send(to: task, in: project.id)
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            flush(window)
            if findSubview(of: ComposerNSTextView.self, in: hosting) == nil { break }
        }
        XCTAssertNil(
            findSubview(of: ComposerNSTextView.self, in: hosting),
            "ProjectReplyField should unmount once sent draft clears (isOpen=\(reply.isOpen), att=\(reply.hasAttachments), up=\(reply.uploading), err=\(String(describing: reply.error)), hasDraft=\(projects.hasReplyDraft(for: task.id)))"
        )
        XCTAssertEqual(projects.replyDraft(for: task.id), "", "Sent reply must clear replyDrafts and stay cleared after onDisappear")
        XCTAssertFalse(projects.hasReplyDraft(for: task.id))
        XCTAssertEqual(reply.draftBuffer.text, "")

        // 4. B2 (refused reply while typing next): re-open field, type next reply, call real `reply.giveBack(...)`.
        reply.write()
        flush(window)
        let textView2 = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(textView2)
        flush(window)

        textView2.insertText("next reply being typed", replacementRange: NSRange(location: 0, length: 0))
        flush(window)
        reply.giveBack(ProjectSentReply(text: "refused first", attachments: 0), to: task.id, pictures: [], picked: [])
        flush(window)

        XCTAssertEqual(textView2.string, "refused first\nnext reply being typed")
        XCTAssertEqual(projects.replyDraft(for: task.id), "refused first\nnext reply being typed")
    }

    func testChatRefusedMessageWhileTypingNextJoinsBoth() throws {
        let (model, s1, _) = makeChatModel()
        model.watch(s1)
        let composer = MacComposerState()
        let dock = MacChatDock(
            store: s1,
            composer: composer,
            detailWidth: 800,
            sideMargin: 24,
            isDropTargeted: false,
            embedded: false,
            openFile: { _ in },
            onShowQuota: {},
            onPickMode: { _ in },
            onSent: {},
            onStopped: {}
        )
        .frame(width: 800, height: 220, alignment: .bottom)
        .environment(model)

        let (window, hosting) = hostInWindow(dock, size: CGSize(width: 800, height: 220))
        defer { model.unwatch(s1); window.close() }

        let textView = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(textView)
        flush(window)

        textView.insertText("typing the next message", replacementRange: NSRange(location: 0, length: 0))
        flush(window)

        // Bridge refuses / returns a prior message via real AppModel.putBack -> store.givenBack -> MacChatDock.onChange.
        model.putBack("refused prior message", s1)
        flush(window)

        XCTAssertEqual(textView.string, "refused prior message\ntyping the next message")
        XCTAssertEqual(composer.draft, "refused prior message\ntyping the next message")
        XCTAssertEqual(model.drafts[s1.sessionId], "refused prior message\ntyping the next message")
    }

    // MARK: - B3: External replacement during IME composition (real Send & real ChatView conversation switch)

    func testSendAndConversationSwitchWhileComposingResetFlagsAndDiscardMarkedText() throws {
        let (model, s1, s2) = makeChatModel()
        model.setDraft("!ls -la", for: s2.sessionId)

        // Part 1: Real MacChatDock Send while IME marked text is active.
        let composer = MacComposerState()
        let dock = MacChatDock(
            store: s1,
            composer: composer,
            detailWidth: 800,
            sideMargin: 24,
            isDropTargeted: false,
            embedded: false,
            openFile: { _ in },
            onShowQuota: {},
            onPickMode: { _ in },
            onSent: {},
            onStopped: {}
        )
        let (dockWin, dockHost) = hostInWindow(
            dock.frame(width: 800, height: 220, alignment: .bottom).environment(model),
            size: CGSize(width: 800, height: 220)
        )
        defer { dockWin.close() }

        let dockTV = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: dockHost))
        dockWin.makeFirstResponder(dockTV)
        flush(dockWin)

        dockTV.insertText("hello ", replacementRange: NSRange(location: 0, length: 0))
        dockTV.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(dockWin)
        XCTAssertTrue(dockTV.hasMarkedText())
        XCTAssertTrue(composer.hasMarkedText)

        // Invoke real mounted MacChatDock.send() via its wired `onSubmit` closure (same path as clicking Send while composing).
        dockTV.onCommandReturn?()
        flush(dockWin)
        XCTAssertFalse(dockTV.hasMarkedText(), "Real Send must discard active IME marked text")
        XCTAssertFalse(composer.hasMarkedText)
        XCTAssertEqual(dockTV.string, "")
        XCTAssertTrue(composer.summary.isEmpty)
        XCTAssertFalse(composer.summary.hasText)

        // Part 2: Real ChatView conversation switch while composing "/btw <marked>" to s2 whose saved draft is "!ls -la".
        @MainActor final class Switcher: ObservableObject {
            @Published var active: ChatStore
            init(_ store: ChatStore) { self.active = store }
        }
        struct SwitcherHost: View {
            @ObservedObject var switcher: Switcher
            var body: some View { ChatView(store: switcher.active) }
        }
        let switcher = Switcher(s1)
        let (chatWin, chatHost) = hostInWindow(
            SwitcherHost(switcher: switcher).environment(model),
            size: CGSize(width: 860, height: 640)
        )
        defer { chatWin.close() }

        let chatTV = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: chatHost))
        chatWin.makeFirstResponder(chatTV)
        flush(chatWin)

        chatTV.insertText("/btw ", replacementRange: NSRange(location: 0, length: 0))
        chatTV.setMarkedText("ce shi", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(chatWin)
        XCTAssertTrue(chatTV.hasMarkedText())

        // Switch conversation through real ChatView.onChange(of: store.sessionId) -> switchConversation(from:).
        switcher.active = s2
        flush(chatWin)

        XCTAssertFalse(chatTV.hasMarkedText(), "Conversation switch must discard marked text")
        XCTAssertEqual(chatTV.string, "!ls -la", "Switched conversation must load s2's saved draft")
        // Verify shell mode applied to the field (monospaced font) and old /btw state did not leak.
        XCTAssertEqual(chatTV.font, Theme.MacFont.composerMonoNSFont)
    }

    // MARK: - B4: New text + disabled in the same update

    func testDisabledAndNewTextInSameUpdateDoesNotBringBackOldText() throws {
        let buffer = ComposerTextBuffer("old text")
        var enabled = true

        func makeView() -> some View {
            MacComposerTextView(
                buffer: buffer,
                placeholder: "Message",
                font: Theme.MacFont.composerNSFont,
                isEnabled: enabled,
                onSubmit: {}
            )
            .frame(width: 480)
        }

        let (window, hosting) = hostInWindow(makeView(), size: CGSize(width: 520, height: 180))
        defer { window.close() }

        let textView = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(textView)
        flush(window)

        // Edit in-place so `storedDirty` is true, and editor is first responder.
        textView.insertText(" edited", replacementRange: NSRange(location: (textView.string as NSString).length, length: 0))
        flush(window)
        XCTAssertEqual(textView.string, "old text edited")

        // In ONE SwiftUI update: clear buffer AND disable the field (which resigns focus).
        buffer.setText("", clearUndo: true)
        enabled = false
        hosting.rootView = makeView()
        flush(window)

        XCTAssertFalse(textView.isEditable)
        XCTAssertEqual(textView.string, "", "Disabling in the same update as clearing must not resurrect old editor text")
        XCTAssertEqual(buffer.text, "")
        XCTAssertTrue(buffer.summary.isEmpty)
    }

    // MARK: - B5: Per-editor UndoManager cleared on Send, leaving window UndoManager intact

    func testUndoAfterSendUsesClearedEditorStackAndLeavesWindowUndoIntact() throws {
        let buffer = ComposerTextBuffer()
        let view = MacComposerTextView(
            buffer: buffer,
            placeholder: "Message",
            font: Theme.MacFont.composerNSFont,
            onSubmit: {}
        )
        .frame(width: 480)

        let (window, hosting) = hostInWindow(view, size: CGSize(width: 520, height: 180))
        defer { window.close() }

        let textView = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(textView)
        flush(window)

        // Register an unrelated window-level undo action (like "Remove Queued Message").
        let windowUndo = try XCTUnwrap(window.undoManager)
        final class DummyTarget: NSObject {}
        let target = DummyTarget()
        var windowUndoRan = false
        windowUndo.registerUndo(withTarget: target) { _ in windowUndoRan = true }
        windowUndo.setActionName("Remove Queued Message")
        XCTAssertTrue(windowUndo.canUndo)

        // Editor must have its own UndoManager, distinct from window.undoManager.
        let editorUndo = try XCTUnwrap(textView.undoManager)
        XCTAssertTrue(editorUndo !== windowUndo, "Editor must use its own UndoManager via undoManager(for:)")

        // Type into editor -> Send (external clear to "").
        textView.insertText("hello world", replacementRange: NSRange(location: 0, length: 0))
        flush(window)
        XCTAssertTrue(editorUndo.canUndo)

        buffer.setText("", clearUndo: false)
        flush(window)
        XCTAssertEqual(textView.string, "")
        XCTAssertFalse(editorUndo.canUndo, "External replacement must clear editor undo stack so ⌘Z after Send cannot hit stale ranges")

        // Window-level undo ("Remove Queued Message") must remain completely untouched,
        // and when the editor stack is empty, ⌘Z / ⇧⌘Z from the focused editor must validate via both
        // NSMenu.update() (validateMenuItem) and validateUserInterfaceItem, and invoke window undo.
        XCTAssertTrue(windowUndo.canUndo)
        let menu = NSMenu(title: "Edit")
        let undoItem = NSMenuItem(title: "Undo", action: #selector(ComposerNSTextView.undo(_:)), keyEquivalent: "z")
        undoItem.target = textView
        menu.addItem(undoItem)
        menu.update()
        XCTAssertTrue(undoItem.isEnabled, "Real NSMenu.update() must enable Undo via validateMenuItem when window undo exists")
        XCTAssertEqual(undoItem.title, windowUndo.undoMenuItemTitle)
        XCTAssertTrue(textView.validateMenuItem(undoItem))
        XCTAssertTrue(textView.validateUserInterfaceItem(undoItem), "validateUserInterfaceItem and validateMenuItem must agree")
        XCTAssertFalse(windowUndo.undoActionName.isEmpty)
        XCTAssertTrue(undoItem.title.contains(windowUndo.undoActionName))
        textView.undo(nil)
        XCTAssertTrue(windowUndoRan, "⌘Z with empty editor undo stack must invoke window undo")
    }

    // MARK: - C: Minor fixes (autocorrect, drag types, Esc passthrough, Chinese 10-line height, buffer swap, reader detach)

    func testAutocorrectDragTypesEscapeChineseHeightAndBufferSwap() throws {
        let buf1 = ComposerTextBuffer("first")
        let buf2 = ComposerTextBuffer("second")
        var activeBuffer = buf1
        var isShell = false
        var enabled = true
        var ancestorEscapeCount = 0

        func makeView() -> some View {
            VStack {
                MacComposerTextView(
                    buffer: activeBuffer,
                    placeholder: "Ask…",
                    font: Theme.MacFont.composerNSFont,
                    lineSpacing: 4,
                    maxLines: 10,
                    isEnabled: enabled,
                    autocorrectionDisabled: isShell,
                    onSubmit: {}
                )
                .frame(width: 480)
            }
            .onKeyPress(.escape) {
                ancestorEscapeCount += 1
                return .handled
            }
        }

        let (window, hosting) = hostInWindow(makeView(), size: CGSize(width: 520, height: 360))
        defer { window.close() }

        let scrollView = try XCTUnwrap(findSubview(of: ComposerTextScrollView.self, in: hosting))
        let textView = scrollView.textView
        window.makeFirstResponder(textView)
        flush(window)

        // 1. Autocorrect & spellcheck enabled initially, off in shell mode, restored when leaving shell mode.
        XCTAssertTrue(textView.isContinuousSpellCheckingEnabled)
        XCTAssertTrue(textView.isAutomaticSpellingCorrectionEnabled)
        XCTAssertTrue(textView.isAutomaticTextReplacementEnabled)

        isShell = true
        hosting.rootView = makeView()
        flush(window)
        XCTAssertFalse(textView.isContinuousSpellCheckingEnabled)
        XCTAssertFalse(textView.isAutomaticSpellingCorrectionEnabled)

        isShell = false
        hosting.rootView = makeView()
        flush(window)
        XCTAssertTrue(textView.isContinuousSpellCheckingEnabled)
        XCTAssertTrue(textView.isAutomaticSpellingCorrectionEnabled)

        // 2. Drag types stay plain-text only across disable -> enable toggle (Finder drops still pass through).
        enabled = false
        hosting.rootView = makeView()
        flush(window)
        enabled = true
        hosting.rootView = makeView()
        flush(window)
        XCTAssertEqual(textView.acceptableDragTypes, [.string])
        XCTAssertFalse(textView.registeredDraggedTypes.contains(.fileURL))

        // 3. Buffer object swap with EQUAL externalRevision applies the new buffer's text.
        XCTAssertEqual(buf1.externalRevision, buf2.externalRevision)
        activeBuffer = buf2
        hosting.rootView = makeView()
        flush(window)
        XCTAssertEqual(textView.string, "second")

        // 4. Chinese 10-line height fits all 10 Chinese lines without clipping at Latin height.
        let tenChineseLines = (1...10).map { "第\($0)行中文排版高度测试内容" }.joined(separator: "\n")
        buf2.setText(tenChineseLines, clearUndo: true)
        flush(window)
        XCTAssertFalse(scrollView.hasVerticalScroller, "10 Chinese lines must fit without overflowing into scrolling")
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            XCTAssertGreaterThanOrEqual(scrollView.frame.height, floor(used.height), "Actual scrollView frame height must accommodate all 10 Chinese lines")
        }

        // 5. Escape when onEscape is nil forwards up responder chain (does not get swallowed by NSTextView completion).
        window.makeFirstResponder(textView)
        flush(window)
        if let escEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ) {
            window.sendEvent(escEvent)
            flush(window)
            XCTAssertGreaterThanOrEqual(ancestorEscapeCount, 1, "Esc should bubble to ancestor SwiftUI .onKeyPress(.escape)")
        }
    }

    func testBufferDetachOnlyDetachesOwnReader() {
        let buffer = ComposerTextBuffer()
        var textA = "from A"
        var textB = "from B"

        let idA = buffer.attachEditor { textA }
        buffer.editorDidChange(id: idA, textA as NSString)
        let idB = buffer.attachEditor { textB }
        buffer.editorDidChange(id: idB, textB as NSString)

        // Detaching stale editor A must NOT cut off active editor B's reader.
        buffer.detachEditor(id: idA, finalText: textA)
        textB = "updated B"
        buffer.editorDidChange(id: idB, textB as NSString)
        XCTAssertEqual(buffer.text, "updated B")

        // Detaching active editor B snapshots its final text cleanly.
        buffer.detachEditor(id: idB, finalText: textB)
        XCTAssertEqual(buffer.text, "updated B")
    }

    func testEscapeViaCompleteCommandFiresOnEscape() throws {
        let buffer = ComposerTextBuffer()
        var escaped = false
        let view = MacComposerTextView(
            buffer: buffer,
            placeholder: "Reply",
            font: Theme.MacFont.composerNSFont,
            onSubmit: {},
            onEscape: { escaped = true; return true }
        )
        .frame(width: 400)
        let (window, hosting) = hostInWindow(view, size: CGSize(width: 440, height: 140))
        defer { window.close() }
        let tv = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(tv)
        flush(window)

        let handled = tv.delegate?.textView?(tv, doCommandBy: #selector(NSTextView.complete(_:))) ?? false
        XCTAssertTrue(handled)
        XCTAssertTrue(escaped)
    }
}
