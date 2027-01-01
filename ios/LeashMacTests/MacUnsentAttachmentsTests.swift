import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

/// Attachments of an unsent message in the real chat view: switching, leaving, late arrivals, sending, two windows.
@MainActor
final class MacUnsentAttachmentsTests: XCTestCase {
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

    private func textView(in root: NSView) -> ComposerNSTextView? {
        for sub in root.subviews {
            if let match = sub as? ComposerNSTextView ?? textView(in: sub) { return match }
        }
        return nil
    }

    private func host<V: View>(_ view: V, height: CGFloat = 640) -> (NSWindow, NSView) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(x: 0, y: 0, width: 860, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        flush(window)
        return (window, hosting)
    }

    private func makeModel() -> (AppModel, ChatStore, ChatStore) {
        let model = AppModel(persisting: false)
        model.connection = .connected
        model.agents = [AgentInfo(id: "claude", label: "Claude Code", state: "ready", home: "/Users/tester", imageInput: true, btw: true)]
        func store(_ id: String) -> ChatStore {
            let s = model.store(for: id)
            s.agent = "claude"
            s.cwd = "/Users/tester/workspace"
            s.attached = true
            return s
        }
        return (model, store("s-1"), store("s-2"))
    }

    private func dock(_ store: ChatStore, _ composer: MacComposerState) -> MacChatDock {
        MacChatDock(store: store, composer: composer, detailWidth: 800, sideMargin: 24, isDropTargeted: false, embedded: false,
                    openFile: { _ in }, onShowQuota: {}, onPickMode: { _ in }, onSent: {}, onStopped: {})
    }

    private func hostDock(_ store: ChatStore, _ composer: MacComposerState, _ model: AppModel) -> (NSWindow, NSView) {
        host(dock(store, composer).frame(width: 800, height: 260, alignment: .bottom).environment(model), height: 260)
    }

    private func file(_ name: String) -> PendingFile { PendingFile(name: name, data: Data(name.utf8)) }

    private func png() throws -> Data {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 2, height: 2).fill(); image.unlockFocus()
        return try XCTUnwrap(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
    }

    @MainActor private final class Switcher: ObservableObject {
        @Published var active: ChatStore
        init(_ store: ChatStore) { active = store }
    }

    private struct SwitcherHost: View {
        @ObservedObject var switcher: Switcher
        var body: some View { ChatView(store: switcher.active) }
    }

    // MARK: switching and leaving

    func testSwitchingAwayAndBackKeepsTextAndAttachmentsApart() throws {
        let (model, s1, s2) = makeModel()
        let switcher = Switcher(s1)
        let (window, root) = host(SwitcherHost(switcher: switcher).environment(model))
        defer { window.close() }
        let field = try XCTUnwrap(textView(in: root))
        window.makeFirstResponder(field)
        field.insertText("look at this", replacementRange: NSRange(location: 0, length: 0))
        field.onPasteAttachment?(.image(try png()))
        s1.unsent.files.append(file("notes.txt"))
        flush(window)
        XCTAssertEqual(s1.unsent.images.count, 1)

        switcher.active = s2
        flush(window)
        XCTAssertEqual(field.string, "")
        XCTAssertTrue(s2.unsent.isEmpty, "the other conversation got the attachments")
        field.onPasteAttachment?(.image(try png()))
        field.onPasteAttachment?(.image(try png()))
        flush(window)
        XCTAssertEqual(s2.unsent.images.count, 2)

        switcher.active = s1
        flush(window)
        XCTAssertEqual(field.string, "look at this")
        XCTAssertEqual(s1.unsent.images.count, 1)
        XCTAssertEqual(s1.unsent.files.map(\.name), ["notes.txt"])
        XCTAssertEqual(s2.unsent.images.count, 2)
    }

    func testANewViewOfTheConversationHasThemAgain() throws {
        let (model, s1, _) = makeModel()
        let (first, firstRoot) = host(ChatView(store: s1).environment(model))
        try XCTUnwrap(textView(in: firstRoot)).onPasteAttachment?(.image(try png()))
        flush(first)
        first.contentView = NSView()   // the view goes, as Back does on the iPhone
        flush(first)
        first.close()
        XCTAssertEqual(s1.unsent.images.count, 1)

        s1.attached = true   // no bridge here to attach to
        let (second, secondRoot) = hostDock(s1, MacComposerState(), model)
        defer { second.close() }
        try XCTUnwrap(textView(in: secondRoot)).onCommandReturn?()
        flush(second)
        XCTAssertEqual(model.outbox.items.map(\.images.count), [1], "the picture alone is a message")
    }

    /// The dock a file was picked in is a value with its conversation; the view shows another one when the file comes.
    func testALateFileGoesToTheConversationItWasPickedIn() {
        let (model, s1, s2) = makeModel()
        let pickedIn = dock(s1, MacComposerState())
        let switcher = Switcher(s1)
        let (window, _) = host(SwitcherHost(switcher: switcher).environment(model))
        defer { window.close() }
        switcher.active = s2
        flush(window)
        pickedIn.addFiles(PendingFile.LoadResult(files: [file("late.pdf")]))
        XCTAssertEqual(s1.unsent.files.map(\.name), ["late.pdf"])
        XCTAssertTrue(s2.unsent.isEmpty)
    }

    // MARK: sending

    func testSentAttachmentsAreGoneAndComeBackOnceWhenRefused() throws {
        let (model, s1, _) = makeModel()
        model.watch(s1)
        let (window, root) = hostDock(s1, MacComposerState(), model)
        defer { model.unwatch(s1); window.close() }
        let field = try XCTUnwrap(textView(in: root))
        window.makeFirstResponder(field)
        field.insertText("first", replacementRange: NSRange(location: 0, length: 0))
        s1.unsent.images = [Data([1])]
        s1.unsent.files = [file("a.txt")]
        flush(window)
        field.onCommandReturn?()
        flush(window)
        XCTAssertTrue(s1.unsent.isEmpty)
        XCTAssertEqual(model.outbox.items.map(\.images.count), [1])
        XCTAssertEqual(model.outbox.items.map(\.files.count), [1])

        // one picked meanwhile stays, after what comes back
        s1.unsent.images = [Data([9])]
        model.putBack("refused", images: [Data([1])], s1)
        flush(window)
        XCTAssertEqual(field.string, "refused")
        XCTAssertEqual(s1.unsent.images, [Data([1]), Data([9])])
    }

    func testTwoWindowsShowTheSameOnesAndSendThemOnce() throws {
        let (model, s1, _) = makeModel()
        let (w1, root1) = hostDock(s1, MacComposerState(), model)
        let (w2, root2) = hostDock(s1, MacComposerState(), model)
        defer { w1.close(); w2.close() }
        let field1 = try XCTUnwrap(textView(in: root1)), field2 = try XCTUnwrap(textView(in: root2))
        w1.makeFirstResponder(field1)
        field1.insertText("written in the first", replacementRange: NSRange(location: 0, length: 0))
        field1.onPasteAttachment?(.image(try png()))
        w2.makeFirstResponder(field2)
        field2.insertText("written in the second", replacementRange: NSRange(location: 0, length: 0))
        flush(w1); flush(w2)

        field2.onCommandReturn?()
        flush(w1); flush(w2)
        field1.onCommandReturn?()
        flush(w1); flush(w2)
        XCTAssertEqual(model.outbox.items.map(\.text), ["written in the second", "written in the first"])
        XCTAssertEqual(model.outbox.items.map(\.images.count), [1, 0], "sent once")
    }
}
