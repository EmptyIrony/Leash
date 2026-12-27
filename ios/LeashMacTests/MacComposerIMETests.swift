import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

@MainActor
final class MacComposerIMETests: XCTestCase {
    private let suggestionText = "Explain the architecture of this repository"
    private let expectedPlaceholder = String(localized: "Ask Claude…")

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

    /// Reads the live placeholder passed by `MacChatDock` -> `MacComposerFieldSurface` into the real `ComposerNSTextView`.
    /// `MacComposerFieldSurface` sets `placeholder: ""` iff `activeSuggestion != nil` (suggestion overlay visible),
    /// and restores `"Ask Claude…"` iff the suggestion overlay is hidden.
    private func isSuggestionShownByLiveView(_ textView: ComposerNSTextView) -> Bool {
        (textView.accessibilityPlaceholderValue() as? String) == ""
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

        // Initially empty with no marked text: live MacChatDock shows suggestion overlay (suppresses normal placeholder).
        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertFalse(composer.hasMarkedText)
        XCTAssertTrue(isSuggestionShownByLiveView(textView), "Live MacChatDock must show suggestion when empty and not composing")

        // 1. Start Chinese pinyin composition ("b" -> "bu" -> "bu yong")
        textView.setMarkedText("b", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertTrue(composer.hasMarkedText, "hasMarkedText must update synchronously on the first composed letter")
        flush(window)
        XCTAssertFalse(isSuggestionShownByLiveView(textView), "Live MacChatDock must hide suggestion on first composed letter")
        XCTAssertEqual(textView.accessibilityPlaceholderValue() as? String, expectedPlaceholder)

        textView.setMarkedText("bu", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.setMarkedText("bu yong", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(window)
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertTrue(composer.hasMarkedText)
        XCTAssertFalse(isSuggestionShownByLiveView(textView))

        // 2. While marked text is active, delegate yields Tab, Return, Esc to the input method (does not accept or send).
        let delegate = try XCTUnwrap(textView.delegate)
        let entryCountBefore = store.entries.count
        XCTAssertEqual(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertTab(_:))), false)
        XCTAssertEqual(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))), false)
        XCTAssertEqual(delegate.textView?(textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))), false)
        flush(window)
        XCTAssertEqual(textView.string, "bu yong", "Tab during composition must not accept the prompt suggestion")
        XCTAssertEqual(store.entries.count, entryCountBefore, "Return during composition must not send")

        // 3. Cancel composition (Esc / all composed letters removed): field is empty again -> suggestion returns in view.
        textView.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.unmarkText()
        flush(window)
        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertFalse(composer.hasMarkedText)
        XCTAssertEqual(textView.string, "")
        XCTAssertTrue(
            isSuggestionShownByLiveView(textView),
            "Live MacChatDock must restore suggestion when composition is cancelled and the field is empty"
        )

        // 4. Compose again and commit Chinese text ("不用"): suggestion stays hidden in view.
        textView.setMarkedText("bu yong", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.insertText("不用", replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(window)
        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertFalse(composer.hasMarkedText)
        XCTAssertEqual(textView.string, "不用")
        XCTAssertFalse(
            isSuggestionShownByLiveView(textView),
            "Live MacChatDock must keep suggestion hidden after committing composed text"
        )

        // 5. Clear committed text -> suggestion comes back -> plain Tab accepts it.
        textView.selectAll(nil)
        textView.deleteBackward(nil)
        flush(window)
        XCTAssertEqual(textView.string, "")
        XCTAssertTrue(isSuggestionShownByLiveView(textView))

        XCTAssertEqual(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertTab(_:))), true)
        flush(window)
        XCTAssertEqual(textView.string, suggestionText, "Tab without marked text should accept the prompt suggestion")
        XCTAssertFalse(isSuggestionShownByLiveView(textView))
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
                placeholder: expectedPlaceholder,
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
        var cancelledRep: NSBitmapImageRep!
        var committedRep: NSBitmapImageRep!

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

            func settle() {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
                hosting.layoutSubtreeIfNeeded()
            }

            guard let textView = findSubview(of: ComposerNSTextView.self, in: hosting) else {
                XCTFail("Missing ComposerNSTextView")
                return
            }

            XCTAssertTrue(isSuggestionShownByLiveView(textView))
            beforeRep = capture()

            // 1. Marked text "bu yong": suggestion & Tab badge disappear visually
            textView.setMarkedText("bu yong", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            settle()
            XCTAssertTrue(textView.hasMarkedText())
            XCTAssertFalse(isSuggestionShownByLiveView(textView))
            markedRep = capture()

            // 2. Cancel composition: suggestion & Tab badge reappear visually
            textView.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            textView.unmarkText()
            settle()
            XCTAssertFalse(textView.hasMarkedText())
            XCTAssertTrue(isSuggestionShownByLiveView(textView))
            cancelledRep = capture()

            // 3. Commit Chinese text: suggestion & Tab badge stay hidden visually
            textView.setMarkedText("bu yong", selectedRange: NSRange(location: 7, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            textView.insertText("不用", replacementRange: NSRange(location: NSNotFound, length: 0))
            settle()
            XCTAssertFalse(textView.hasMarkedText())
            XCTAssertFalse(isSuggestionShownByLiveView(textView))
            committedRep = capture()
        }

        let before = try XCTUnwrap(beforeRep)
        let marked = try XCTUnwrap(markedRep)
        let cancelled = try XCTUnwrap(cancelledRep)
        let committed = try XCTUnwrap(committedRep)

        func lumRange(_ bmp: NSBitmapImageRep, in rect: CGRect) throws -> Int {
            let data = try XCTUnwrap(bmp.bitmapData)
            let bpr = bmp.bytesPerRow
            let x0 = max(0, Int(rect.minX * 2)), x1 = min(bmp.pixelsWide, Int(rect.maxX * 2))
            let y0 = max(0, Int(rect.minY * 2)), y1 = min(bmp.pixelsHigh, Int(rect.maxY * 2))
            var minLum = 255
            var maxLum = 0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let off = y * bpr + x * 4
                    let lum = (Int(data[off]) * 299 + Int(data[off + 1]) * 587 + Int(data[off + 2]) * 114) / 1000
                    if lum < minLum { minLum = lum }
                    if lum > maxLum { maxLum = lum }
                }
            }
            return maxLum - minLum
        }

        let fullRect = CGRect(origin: .zero, size: size)
        XCTAssertGreaterThan(try lumRange(before, in: fullRect), 12)
        XCTAssertGreaterThan(try lumRange(marked, in: fullRect), 12)

        // Trailing right-hand region inside the composer card where the "Tab" badge is painted:
        let tabBadgeRegion = CGRect(x: size.width - 110, y: 74, width: 64, height: 32)
        XCTAssertGreaterThan(try lumRange(before, in: tabBadgeRegion), 20, "Tab badge must be visibly drawn before composition")
        XCTAssertLessThan(try lumRange(marked, in: tabBadgeRegion), 4, "Tab badge region must be blank background while marked text is active")
        XCTAssertGreaterThan(try lumRange(cancelled, in: tabBadgeRegion), 20, "Tab badge must visibly return after cancelling composition")
        XCTAssertLessThan(try lumRange(committed, in: tabBadgeRegion), 4, "Tab badge must stay hidden after committing composed text")

        let beforePNG = try XCTUnwrap(before.representation(using: .png, properties: [:]))
        let markedPNG = try XCTUnwrap(marked.representation(using: .png, properties: [:]))
        XCTAssertNotEqual(beforePNG, markedPNG)

        if let dir = snapshotDir {
            try beforePNG.write(to: dir.appendingPathComponent("ime_before_composition.png"))
            try markedPNG.write(to: dir.appendingPathComponent("ime_marked_text_with_suggestion.png"))
        }
    }
}
