import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

@MainActor
final class MacComposerIMETests: XCTestCase {
    private let suggestionText = "Explain the architecture of this repository"

    private func flush(_ window: NSWindow) {
        CATransaction.flush()
        for _ in 0..<2 {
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

    private func makeModelAndStore() -> (AppModel, ChatStore) {
        let model = AppModel(persisting: false)
        model.connection = .connected
        model.agents = [
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", home: "/Users/tester", imageInput: true),
        ]
        let store = model.store(for: "ime-chat")
        store.agent = "claude"
        store.cwd = "/Users/tester/workspace/Leash"
        store.attached = true
        store.promptSuggestions = [suggestionText]
        store.entries = [
            .message(MessageItem(role: .user, text: "Hi", messageId: "u-1")),
            .message(MessageItem(role: .agent, text: "Hello!", messageId: "a-1")),
        ]
        return (model, store)
    }

    private func makeDock(model: AppModel, store: ChatStore, composer: MacComposerState, width: CGFloat = 720) -> MacChatDock {
        MacChatDock(
            store: store,
            composer: composer,
            detailWidth: width,
            sideMargin: 24,
            isDropTargeted: false,
            embedded: false,
            openFile: { _ in },
            onShowQuota: {},
            onPickMode: { _ in },
            onSent: {},
            onStopped: {}
        )
    }

    private func suggestionAvailable(model: AppModel, store: ChatStore, composer: MacComposerState) -> String? {
        // Mirrors MacChatDock.activePromptSuggestion using the real MacComposerState driven by ComposerNSTextView.
        let enabled = model.isReady(store.agent) && store.attached
        guard enabled, !store.running,
              composer.summary.isEmpty, !composer.hasMarkedText,
              composer.images.isEmpty, composer.files.isEmpty, store.queued.isEmpty,
              let s = store.promptSuggestions.first, !s.isEmpty else { return nil }
        return s
    }

    func testMarkedTextHidesSuggestionAndBlocksTabReturnWithoutReevaluatingChatViewBody() throws {
        let (model, store) = makeModelAndStore()
        let composer = MacComposerState()
        let size = CGSize(width: 720, height: 180)
        let dockView = makeDock(model: model, store: store, composer: composer, width: size.width)
            .frame(width: size.width, height: size.height, alignment: .bottom)
            .environment(model)
            .environment(\.colorScheme, .dark)
        let hosting = NSHostingView(rootView: dockView)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        flush(window)

        let textView = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(textView)
        flush(window)

        // Initially empty with no marked text: suggestion is active.
        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertFalse(composer.hasMarkedText)
        XCTAssertEqual(suggestionAvailable(model: model, store: store, composer: composer), suggestionText)

        // 1. Start Chinese pinyin composition ("b" -> "bu" -> "bu yong")
        textView.setMarkedText("b", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertTrue(composer.hasMarkedText, "hasMarkedText must update synchronously on the first composed letter")
        XCTAssertNil(suggestionAvailable(model: model, store: store, composer: composer), "Suggestion must hide immediately on marked text")

        textView.setMarkedText("bu", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.setMarkedText("bu yong", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(window)
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertTrue(composer.hasMarkedText)
        XCTAssertNil(suggestionAvailable(model: model, store: store, composer: composer))

        // 2. While marked text is active, delegate yields Tab, Return, Esc to the input method (does not accept or send).
        let delegate = try XCTUnwrap(textView.delegate)
        let entryCountBefore = store.entries.count
        XCTAssertEqual(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertTab(_:))), false)
        XCTAssertEqual(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))), false)
        XCTAssertEqual(delegate.textView?(textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))), false)
        flush(window)
        XCTAssertEqual(textView.string, "bu yong", "Tab during composition must not accept the prompt suggestion")
        XCTAssertEqual(store.entries.count, entryCountBefore, "Return during composition must not send")

        // 3. Cancel composition (Esc / all composed letters removed): field is empty again -> suggestion returns.
        textView.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.unmarkText()
        flush(window)
        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertFalse(composer.hasMarkedText)
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(
            suggestionAvailable(model: model, store: store, composer: composer),
            suggestionText,
            "Suggestion must reappear when composition is cancelled and the field is empty"
        )

        // 4. Compose again and commit Chinese text ("不用"): suggestion stays hidden.
        textView.setMarkedText("bu yong", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.insertText("不用", replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(window)
        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertFalse(composer.hasMarkedText)
        XCTAssertEqual(textView.string, "不用")
        XCTAssertNil(
            suggestionAvailable(model: model, store: store, composer: composer),
            "Suggestion must stay hidden after committing composed text"
        )

        // 5. Clear committed text -> suggestion comes back -> plain Tab accepts it.
        textView.selectAll(nil)
        textView.deleteBackward(nil)
        flush(window)
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(suggestionAvailable(model: model, store: store, composer: composer), suggestionText)

        XCTAssertEqual(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertTab(_:))), true)
        flush(window)
        XCTAssertEqual(textView.string, suggestionText, "Tab without marked text should accept the prompt suggestion")
        XCTAssertNil(suggestionAvailable(model: model, store: store, composer: composer))
    }

    func testMarkedTextCompositionDoesNotReevaluateChatViewBody() throws {
        let (model, store) = makeModelAndStore()
        let hosting = NSHostingView(rootView: ChatView(store: store).environment(model).environment(\.colorScheme, .dark))
        let size = CGSize(width: 820, height: 640)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            ChatViewInstrumentation.trackBodyEvaluations = false
            window.close()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        flush(window)

        let textView = try XCTUnwrap(findSubview(of: ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(textView)
        flush(window)

        ChatViewInstrumentation.bodyEvaluations = 0
        ChatViewInstrumentation.trackBodyEvaluations = true

        for partial in ["b", "bu", "bu y", "bu yo", "bu yon", "bu yong"] {
            textView.setMarkedText(partial, selectedRange: NSRange(location: (partial as NSString).length, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            flush(window)
        }
        textView.insertText("不用", replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(window)
        textView.selectAll(nil)
        textView.deleteBackward(nil)
        flush(window)

        XCTAssertEqual(
            ChatViewInstrumentation.bodyEvaluations,
            0,
            "Changing marked text state across composition letters must not re-evaluate ChatView.body"
        )
    }

    func testOffscreenRenderWithMarkedTextWhileSuggestionAvailable() throws {
        let (model, store) = makeModelAndStore()
        let composer = MacComposerState()
        let size = CGSize(width: 720, height: 180)
        let appearance = NSAppearance(named: .darkAqua)!
        let card = VStack(alignment: .leading, spacing: 0) {
            MacComposerFieldSurface(
                composer: composer,
                sessionId: store.sessionId,
                agent: store.agent,
                placeholder: "Ask Claude…",
                isShell: false,
                isBtw: false,
                canWrite: true,
                suggestion: suggestionText,
                onSubmit: {},
                onAcceptSuggestion: { false },
                onPasteAttachment: { _ in }
            )
        }
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
                .strokeBorder(Theme.macCardBorder, lineWidth: 1)
        }
        .padding(24)
        .frame(width: size.width, height: size.height, alignment: .center)
        .background(Theme.macCanvas)
        .environment(model)
        .environment(\.colorScheme, .dark)

        var beforeRep: NSBitmapImageRep!
        var markedRep: NSBitmapImageRep!

        appearance.performAsCurrentDrawingAppearance {
            let hosting = NSHostingView(rootView: card)
            hosting.appearance = appearance
            hosting.frame = CGRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()

            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.backgroundColor = NSColor(srgbRed: 0.03, green: 0.035, blue: 0.055, alpha: 1)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            hosting.layoutSubtreeIfNeeded()
            defer { window.orderOut(nil); window.close() }

            func capture() -> NSBitmapImageRep {
                let bmp = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(size.width * 2),
                    pixelsHigh: Int(size.height * 2),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )!
                bmp.size = size
                hosting.cacheDisplay(in: hosting.bounds, to: bmp)
                return bmp
            }

            beforeRep = capture()

            guard let textView = findSubview(of: ComposerNSTextView.self, in: hosting) else {
                XCTFail("Missing ComposerNSTextView")
                return
            }
            textView.setMarkedText("bu yong", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            hosting.layoutSubtreeIfNeeded()

            XCTAssertTrue(textView.hasMarkedText())
            XCTAssertTrue(composer.hasMarkedText)
            XCTAssertNil(suggestionAvailable(model: model, store: store, composer: composer))

            markedRep = capture()
        }

        let before = try XCTUnwrap(beforeRep)
        let marked = try XCTUnwrap(markedRep)

        func lumRange(_ bmp: NSBitmapImageRep) throws -> Int {
            let data = try XCTUnwrap(bmp.bitmapData)
            var minLum = 255
            var maxLum = 0
            let total = bmp.pixelsWide * bmp.pixelsHigh
            for px in stride(from: 0, to: total, by: max(1, total / 4000)) {
                let off = px * 4
                let lum = (Int(data[off]) * 299 + Int(data[off + 1]) * 587 + Int(data[off + 2]) * 114) / 1000
                if lum < minLum { minLum = lum }
                if lum > maxLum { maxLum = lum }
            }
            return maxLum - minLum
        }

        XCTAssertGreaterThan(try lumRange(before), 12, "Before-composition render must not be blank")
        XCTAssertGreaterThan(try lumRange(marked), 12, "Marked-text render must not be blank")

        // The two frames must differ visibly (suggestion + Tab badge replaced by marked text "bu yong")
        let beforePNG = try XCTUnwrap(before.representation(using: .png, properties: [:]))
        let markedPNG = try XCTUnwrap(marked.representation(using: .png, properties: [:]))
        XCTAssertNotEqual(beforePNG, markedPNG, "Marked text frame must differ from suggestion-visible frame")

        if let dir = snapshotDir {
            try beforePNG.write(to: dir.appendingPathComponent("ime_before_composition.png"))
            try markedPNG.write(to: dir.appendingPathComponent("ime_marked_text_with_suggestion.png"))
        }
    }
}
