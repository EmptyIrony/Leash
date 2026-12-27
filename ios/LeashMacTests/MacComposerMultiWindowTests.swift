import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

/// Real-view tests for multi-window shared `ComposerTextBuffer` (e.g. one task open in main + Projects windows),
/// peer IME preservation, and reopening a reply field mid-closing animation.
@MainActor
final class MacComposerMultiWindowTests: XCTestCase {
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

    private func findSubview<T: NSView>(of type: T.Type, in root: NSView) -> T? {
        for sub in root.subviews {
            if let match = sub as? T { return match }
            if let found = findSubview(of: type, in: sub) { return found }
        }
        return nil
    }

    private func hostInWindow<V: View>(_ view: V, size: CGSize = CGSize(width: 600, height: 240)) -> (NSWindow, NSHostingView<V>) {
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

    private func makeDock(_ project: Project, _ task: ProjectTask, _ reply: ProjectReplyState) -> some View {
        MacProjectTaskDock(
            project: project,
            task: task,
            reply: reply,
            style: MacProjectTaskPageStyle(),
            margin: 16
        )
        .frame(width: 560)
        .environment(ProjectsModel.shared.app)
    }

    private func latestUserReply(for taskId: String, in projectId: String) -> String? {
        (try? ProjectsModel.shared.sample.detail(taskId, in: projectId))?.entries.last(where: { $0.kind == .you })?.text
    }

    // MARK: - Two windows sharing one ProjectReplyState

    func testTwoDocksShareEditsSendFromEitherAndSurviveClosingEitherWindow() throws {
        let (project, task) = try setupSampleProject()
        let projects = ProjectsModel.shared
        let reply = ProjectReplyState()
        reply.isOpen = true

        // 1. Open Window 1 and type "delete it"
        let (w1, h1) = hostInWindow(makeDock(project, task, reply))
        defer { w1.close() }
        let tv1 = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: h1))
        w1.makeFirstResponder(tv1)
        flush(w1)

        tv1.insertText("delete it", replacementRange: NSRange(location: 0, length: 0))
        flush(w1)
        XCTAssertEqual(projects.replyDraft(for: task.id), "delete it")

        // 2. Open Window 2 on the exact same ProjectReplyState -> mirrors "delete it" immediately
        let (w2, h2) = hostInWindow(makeDock(project, task, reply))
        defer { w2.close() }
        let tv2 = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: h2))
        XCTAssertEqual(tv2.string, "delete it")

        // 3. Continue typing in Window 1 -> Window 2 mirrors every edit, and Send from Window 1 sends ALL of it
        tv1.insertText(" only after a backup", replacementRange: NSRange(location: (tv1.string as NSString).length, length: 0))
        flush(w1)
        flush(w2)
        XCTAssertEqual(tv1.string, "delete it only after a backup")
        XCTAssertEqual(tv2.string, "delete it only after a backup")
        XCTAssertEqual(projects.replyDraft(for: task.id), "delete it only after a backup")

        reply.send(to: task, in: project.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        flush(w1)
        flush(w2)
        XCTAssertEqual(latestUserReply(for: task.id, in: project.id), "delete it only after a backup")
        XCTAssertEqual(tv1.string, "")
        XCTAssertEqual(tv2.string, "")
        XCTAssertEqual(projects.replyDraft(for: task.id), "")

        // 4. Type in Window 2 -> Window 1 mirrors -> Send from Window 2 sends ALL of it
        w2.makeFirstResponder(tv2)
        flush(w2)
        tv2.insertText("from window two", replacementRange: NSRange(location: 0, length: 0))
        flush(w2)
        flush(w1)
        XCTAssertEqual(tv1.string, "from window two")
        XCTAssertEqual(projects.replyDraft(for: task.id), "from window two")

        reply.send(to: task, in: project.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        flush(w1)
        flush(w2)
        XCTAssertEqual(latestUserReply(for: task.id, in: project.id), "from window two")
        XCTAssertEqual(tv1.string, "")
        XCTAssertEqual(tv2.string, "")

        // 5. Type in Window 1, then close Window 2 (unmount) -> Window 1 keeps typing and sends ALL of it
        w1.makeFirstResponder(tv1)
        flush(w1)
        tv1.insertText("before closing w2", replacementRange: NSRange(location: 0, length: 0))
        flush(w1)
        flush(w2)
        XCTAssertEqual(tv2.string, "before closing w2")

        w2.contentView = NSView(frame: w2.frame)
        flush(w2)

        tv1.insertText(" and after closing w2", replacementRange: NSRange(location: (tv1.string as NSString).length, length: 0))
        flush(w1)
        XCTAssertEqual(projects.replyDraft(for: task.id), "before closing w2 and after closing w2")
        XCTAssertTrue(projects.hasReplyDraft(for: task.id))

        reply.send(to: task, in: project.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        flush(w1)
        XCTAssertEqual(latestUserReply(for: task.id, in: project.id), "before closing w2 and after closing w2")
        XCTAssertEqual(tv1.string, "")
        XCTAssertEqual(projects.replyDraft(for: task.id), "")

        // 6. Re-mount Window 2, close Window 1 first -> Window 2 keeps typing and sends ALL of it
        let (w3, h3) = hostInWindow(makeDock(project, task, reply))
        defer { w3.close() }
        let tv3 = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: h3))
        w1.contentView = NSView(frame: w1.frame)
        flush(w1)

        w3.makeFirstResponder(tv3)
        flush(w3)
        tv3.insertText("after closing w1", replacementRange: NSRange(location: 0, length: 0))
        flush(w3)
        XCTAssertEqual(projects.replyDraft(for: task.id), "after closing w1")

        reply.send(to: task, in: project.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        flush(w3)
        XCTAssertEqual(latestUserReply(for: task.id, in: project.id), "after closing w1")
        XCTAssertEqual(tv3.string, "")
    }

    // MARK: - Peer IME composition preserved and reconciled without losing either text

    func testPeerEditWhileOtherWindowComposesReconcilesOnCommitAndCancel() throws {
        let buffer = ComposerTextBuffer("delete it")
        let view1 = MacComposerTextView(buffer: buffer, placeholder: "Reply", font: Theme.MacFont.composerNSFont, onSubmit: {}).frame(width: 440)
        let view2 = MacComposerTextView(buffer: buffer, placeholder: "Reply", font: Theme.MacFont.composerNSFont, onSubmit: {}).frame(width: 440)

        let (w1, h1) = hostInWindow(view1, size: CGSize(width: 480, height: 140))
        let (w2, h2) = hostInWindow(view2, size: CGSize(width: 480, height: 140))
        defer { w1.close(); w2.close() }

        let tv1 = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: h1))
        let tv2 = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: h2))
        XCTAssertEqual(tv1.string, "delete it")
        XCTAssertEqual(tv2.string, "delete it")

        // Window 2 starts IME composition; Window 1 types meanwhile -> Window 2's marked text stays undisturbed
        w2.makeFirstResponder(tv2)
        flush(w2)
        tv2.setSelectedRange(NSRange(location: (tv2.string as NSString).length, length: 0))
        tv2.setMarkedText("bu yong", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(w2)
        XCTAssertTrue(tv2.hasMarkedText())

        tv1.insertText(" safely", replacementRange: NSRange(location: (tv1.string as NSString).length, length: 0))
        flush(w1)
        flush(w2)
        XCTAssertTrue(tv2.hasMarkedText(), "Peer edit must not discard active IME composition in the other window")
        XCTAssertEqual(tv1.string, "delete it safely")

        // Case A: Window 2 commits "不用" -> BOTH texts preserved in both windows
        tv2.insertText("不用", replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(w2)
        flush(w1)
        XCTAssertFalse(tv2.hasMarkedText())
        XCTAssertEqual(tv1.string, "delete it safely不用")
        XCTAssertEqual(tv2.string, "delete it safely不用")
        XCTAssertEqual(buffer.text, "delete it safely不用")

        // Case B: Window 2 composes again, Window 1 edits, Window 2 cancels -> Window 2 catches up to Window 1
        tv2.setSelectedRange(NSRange(location: (tv2.string as NSString).length, length: 0))
        tv2.setMarkedText("ce shi", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(w2)
        tv1.insertText("!", replacementRange: NSRange(location: (tv1.string as NSString).length, length: 0))
        flush(w1)
        XCTAssertTrue(tv2.hasMarkedText())

        tv2.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        tv2.unmarkText()
        flush(w2)
        XCTAssertFalse(tv2.hasMarkedText())
        XCTAssertEqual(tv2.string, "delete it safely不用!")
        XCTAssertEqual(tv1.string, "delete it safely不用!")
    }

    // MARK: - Reopening reply field during closing animation (animations ON)

    func testReopeningReplyDuringClosingAnimationKeepsTypingAndSendingWorking() throws {
        let (project, task) = try setupSampleProject()
        let projects = ProjectsModel.shared
        let reply = ProjectReplyState()
        reply.isOpen = true

        // Animations intentionally ON (normal production MacProjectTaskDock)
        let (window, hosting) = hostInWindow(makeDock(project, task, reply))
        defer { window.close() }

        let tv1 = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(tv1)
        flush(window)

        tv1.insertText("first animated send", replacementRange: NSRange(location: 0, length: 0))
        flush(window)

        // Start send -> triggers Motion.reveal closing animation on ProjectReplyField #1
        reply.isOpen = false
        reply.closesBySending = true
        reply.send(to: task, in: project.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        flush(window)
        XCTAssertEqual(latestUserReply(for: task.id, in: project.id), "first animated send")

        // Mid-closing-animation: reopen the reply field before the old one finishes exiting
        reply.write()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        flush(window)

        // Let the old field's closing animation finish (its onDisappear / dismantle must NOT break the reopened field)
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        flush(window)

        let tv2 = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(tv2)
        flush(window)
        tv2.insertText("second after reopen", replacementRange: NSRange(location: 0, length: 0))
        flush(window)

        XCTAssertEqual(projects.replyDraft(for: task.id), "second after reopen")
        XCTAssertTrue(projects.hasReplyDraft(for: task.id))

        reply.send(to: task, in: project.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        flush(window)
        XCTAssertEqual(latestUserReply(for: task.id, in: project.id), "second after reopen")
        XCTAssertEqual(projects.replyDraft(for: task.id), "")
    }
}
