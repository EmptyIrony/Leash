import AppKit
import Metal
import Observation
import QuartzCore
import SwiftUI
import XCTest
@testable import Leash

@Observable
@MainActor
private final class PillSwitchState {
    var store: ChatStore
    var windowVisible = true
    init(store: ChatStore) { self.store = store }
}

private struct PillSwitchDockView: View {
    let model: AppModel
    let state: PillSwitchState
    let composer: MacComposerState
    var height: CGFloat = 220

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.macCanvas
            MacChatDock(
                store: state.store,
                composer: composer,
                detailWidth: 760,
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
        .frame(width: 760, height: height, alignment: .bottom)
        .environment(model)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "zh-Hans"))
        .environment(\.isWindowVisible, state.windowVisible)
    }
}

@MainActor
final class MacLiveTelemetryPillSwitchTests: XCTestCase {
    private let canvasSize = CGSize(width: 760, height: 220)

    private struct PillGeometry {
        let contentRect: CGRect?
        let glassRect: CGRect?
        let settleRingRect: CGRect?
        let keyProxyRect: CGRect?
    }

    private func makeModel() -> AppModel {
        let model = AppModel(persisting: false)
        model.connection = .connected
        model.agents = [
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", home: "/Users/tester", imageInput: true),
            AgentInfo(id: "agy", label: "Antigravity", state: "ready", home: "/Users/tester", imageInput: true),
        ]
        return model
    }

    private func makeRunningShort(_ model: AppModel, id: String) -> ChatStore {
        let s = model.store(for: id)
        s.agent = "claude"
        s.cwd = "/Users/tester/workspace/Leash"
        s.attached = true
        s.running = true
        s.turnStartedAt = Date().addingTimeInterval(-9.0)
        s.entries = [.message(MessageItem(role: .user, text: "Check", messageId: "u-\(id)"))]
        return s
    }

    private func makeFinishedLong(_ model: AppModel, id: String, tps: Double = 119.4) -> ChatStore {
        let s = model.store(for: id)
        s.agent = "claude"
        s.cwd = "/Users/tester/workspace/Leash"
        s.attached = true
        s.running = false
        s.lastStopReason = "end_turn"
        s.entries = [
            .message(MessageItem(role: .user, text: "Summary", messageId: "u-\(id)")),
            .message(MessageItem(role: .agent, text: "Done.", messageId: "a-\(id)")),
            .stats(TurnStats([
                "tokensPerSecond": .number(tps),
                "durationMs": .number(11200),
                "costUsd": .number(0.42),
                "stopReason": .string("end_turn"),
                "usage": [
                    "inputTokens": .number(12400),
                    "cachedReadTokens": .number(142000),
                    "cachedWriteTokens": .number(4000),
                    "outputTokens": .number(3200),
                ],
            ])),
        ]
        return s
    }

    private func finishStore(_ s: ChatStore, tps: Double = 119.4) {
        s.running = false
        s.lastStopReason = "end_turn"
        s.entries.append(.stats(TurnStats([
            "tokensPerSecond": .number(tps),
            "durationMs": .number(11200),
            "costUsd": .number(0.42),
            "stopReason": .string("end_turn"),
            "usage": [
                "inputTokens": .number(12400),
                "cachedReadTokens": .number(142000),
                "cachedWriteTokens": .number(4000),
                "outputTokens": .number(3200),
            ],
        ])))
    }

    private func makeNoTelemetry(_ model: AppModel, id: String) -> ChatStore {
        let s = model.store(for: id)
        s.agent = "claude"
        s.cwd = "/Users/tester/workspace/Leash"
        s.attached = true
        s.running = false
        s.entries = []
        s.promptCache = nil
        return s
    }

    private func waitIdle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func makeWindow(model: AppModel, initial: ChatStore, height: CGFloat = 220)
        -> (NSWindow, NSHostingView<PillSwitchDockView>, PillSwitchState)
    {
        let size = CGSize(width: 760, height: height)
        let composer = MacComposerState()
        let state = PillSwitchState(store: initial)
        let hosting = NSHostingView(rootView: PillSwitchDockView(model: model, state: state, composer: composer, height: height))
        hosting.appearance = NSAppearance(named: .darkAqua)!
        hosting.frame = CGRect(origin: .zero, size: size)
        let win = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: 160, y: 200), size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentView = hosting
        win.orderFront(nil)
        waitIdle(0.30)
        return (win, hosting, state)
    }

    private func measurePill(in hosting: NSView, maxY: CGFloat = 115) -> PillGeometry {
        var contentRect: CGRect?
        var glassRect: CGRect?
        var settleRingRect: CGRect?
        var keyProxyRect: CGRect?

        func walkViews(_ v: NSView) {
            guard !v.isHidden else { return }
            let name = String(describing: type(of: v))
            let r = v.convert(v.bounds, to: hosting)
            if name == "KeyViewProxy", r.minY < maxY, r.height >= 24, r.height <= 34 {
                keyProxyRect = r
            }
            if name == "_FocusRingView", r.minY < maxY, r.height >= 24, r.height <= 34 {
                contentRect = r
            }
            for sub in v.subviews { walkViews(sub) }
        }
        walkViews(hosting)

        if let root = hosting.layer {
            func walkLayers(_ l: CALayer) {
                let name = String(describing: type(of: l))
                let r = l.convert(l.bounds, to: root)
                if name == "CASDFElementLayer", r.minY < maxY, r.height >= 20, r.height <= 40, glassRect == nil {
                    glassRect = l.presentation().map { $0.convert($0.bounds, to: root.presentation() ?? root) } ?? r
                }
                if l.borderWidth > 0.5, l.cornerRadius >= 12, r.minY < maxY {
                    let op = l.presentation()?.opacity ?? l.opacity
                    if op > 0.05 {
                        settleRingRect = l.presentation().map { $0.convert($0.bounds, to: root.presentation() ?? root) } ?? r
                    }
                }
                for sub in l.sublayers ?? [] { walkLayers(sub) }
            }
            walkLayers(root)
        }

        return PillGeometry(
            contentRect: contentRect,
            glassRect: glassRect,
            settleRingRect: settleRingRect,
            keyProxyRect: keyProxyRect
        )
    }

    /// Renders the live layer tree via Metal `CARenderer` (destructive on window attachment: call at end of a scenario).
    private func renderLivePixels(of hosting: NSView, size: CGSize, scale: CGFloat = 2) throws -> CAVisualHarness.RGBAImage {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let hostLayer = try XCTUnwrap(hosting.layer)
        let pw = Int(size.width * scale), ph = Int(size.height * scale)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))

        let now = CACurrentMediaTime()
        hostLayer.removeFromSuperlayer()
        let root = CALayer()
        root.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        root.anchorPoint = .zero
        root.position = .zero
        hostLayer.anchorPoint = .zero
        hostLayer.position = .zero
        hostLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        root.addSublayer(hostLayer)

        let renderer = CARenderer(mtlTexture: tex, options: [
            kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            kCARendererMetalCommandQueue: queue,
        ])
        renderer.layer = root
        renderer.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        CATransaction.flush()

        renderer.beginFrame(atTime: now, timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        cb.commit()
        cb.waitUntilCompleted()

        var bgra = [UInt8](repeating: 0, count: pw * ph * 4)
        tex.getBytes(&bgra, bytesPerRow: pw * 4, from: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0)
        var rgba = [UInt8](repeating: 0, count: pw * ph * 4)
        for y in 0..<ph {
            let sy = ph - 1 - y
            for x in 0..<pw {
                let si = (sy * pw + x) * 4
                let di = (y * pw + x) * 4
                rgba[di] = bgra[si + 2]
                rgba[di + 1] = bgra[si + 1]
                rgba[di + 2] = bgra[si]
                rgba[di + 3] = bgra[si + 3]
            }
        }
        return CAVisualHarness.RGBAImage(width: pw, height: ph, bytes: rgba)
    }

    /// Measures horizontal span of bright text/pill pixels in the pill band (in points, 2x image).
    private func renderedPillHorizontalSpan(in img: CAVisualHarness.RGBAImage, bandYPoints: ClosedRange<CGFloat>, scale: CGFloat = 2) -> (minX: CGFloat, maxX: CGFloat, width: CGFloat) {
        let bg = img.pixel(10, 10)
        let y0 = max(0, Int(bandYPoints.lowerBound * scale))
        let y1 = min(img.height - 1, Int(bandYPoints.upperBound * scale))
        var minPx = img.width
        var maxPx = -1
        for y in y0...y1 {
            for x in 40..<(img.width - 40) {
                let p = img.pixel(x, y)
                let d = max(abs(p.r - bg.r), max(abs(p.g - bg.g), abs(p.b - bg.b)))
                if d >= 28 {
                    if x < minPx { minPx = x }
                    if x > maxPx { maxPx = x }
                }
            }
        }
        guard maxPx >= minPx else { return (0, 0, 0) }
        return (CGFloat(minPx) / scale, CGFloat(maxPx) / scale, CGFloat(maxPx - minPx) / scale)
    }

    private var exportDir: URL? {
        let raw = ProcessInfo.processInfo.environment["LEASH_PILL_SNAPSHOT_DIR"]
            ?? (try? String(contentsOfFile: "/tmp/leash_pill_snapshot_dir.txt", encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        let url = URL(fileURLWithPath: raw, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - 1. Switch from running short -> finished long (direct swap, no settle pulse, no stuck glass/clip)

    func testSwitchFromRunningShortToFinishedLongMatchesFullWidthWithoutSettlePulse() throws {
        let model = makeModel()
        let baselineStore = makeFinishedLong(model, id: "baseline-long")
        let expectedRect: CGRect
        do {
            let (win, host, _) = makeWindow(model: model, initial: baselineStore)
            defer { win.orderOut(nil); win.close() }
            expectedRect = try XCTUnwrap(measurePill(in: host).glassRect)
        }
        XCTAssertGreaterThan(expectedRect.width, 280, "Long finished pill should be wide (~318pt)")

        let runShort = makeRunningShort(model, id: "switch-run-short")
        let finLong = makeFinishedLong(model, id: "switch-fin-long")
        let (win, host, state) = makeWindow(model: model, initial: runShort)
        defer { win.orderOut(nil); win.close() }

        let initialGlass = try XCTUnwrap(measurePill(in: host).glassRect)
        XCTAssertLessThan(initialGlass.width, 180, "Running short pill should start narrow")

        // Switch conversation
        state.store = finLong
        waitIdle(0.28)

        let early = measurePill(in: host)
        XCTAssertNil(early.settleRingRect, "Conversation switch must never fire the green settle pulse ring")
        let earlyGlass = try XCTUnwrap(early.glassRect)
        let earlyContent = try XCTUnwrap(early.contentRect)
        XCTAssertEqual(earlyGlass.width, expectedRect.width, accuracy: 2.0, "Glass body must not stall half-expanded after switch")
        XCTAssertEqual(earlyGlass.minX, expectedRect.minX, accuracy: 2.0, "Glass body must stay centered after switch")
        XCTAssertEqual(earlyContent.width, expectedRect.width, accuracy: 2.0)
        XCTAssertEqual(earlyContent.minX, expectedRect.minX, accuracy: 2.0)
        // Verify hit-testing covers left, center, and right of the full pill
        let midY = earlyGlass.midY
        XCTAssertNotNil(host.hitTest(NSPoint(x: earlyGlass.minX + 12, y: midY)))
        XCTAssertNotNil(host.hitTest(NSPoint(x: earlyGlass.midX, y: midY)))
        XCTAssertNotNil(host.hitTest(NSPoint(x: earlyGlass.maxX - 12, y: midY)))

        let pixels = try renderLivePixels(of: host, size: canvasSize)
        let span = renderedPillHorizontalSpan(in: pixels, bandYPoints: 83...115)
        XCTAssertGreaterThan(span.width, expectedRect.width - 28, "Rendered pill pixels must not be clipped by a narrow glass mask (span=\(span.width), expected=\(expectedRect.width))")

        if let dir = exportDir {
            try pixels.writePNG(to: dir.appendingPathComponent("after_switch_t028.png"))
        }
    }

    // MARK: - 2. Rapid switch storm (0..600ms delays, no telemetry, background window, turn ending around switch)

    func testRapidSwitchStormWithBackgroundAndEndingTurnNeverSticksGlass() throws {
        let model = makeModel()
        let baselineStore = makeFinishedLong(model, id: "storm-baseline")
        let expectedLong: CGRect
        do {
            let (win, host, _) = makeWindow(model: model, initial: baselineStore)
            defer { win.orderOut(nil); win.close() }
            expectedLong = try XCTUnwrap(measurePill(in: host).glassRect)
        }

        let runShort = makeRunningShort(model, id: "storm-run")
        let finLong = makeFinishedLong(model, id: "storm-fin")
        let noTel = makeNoTelemetry(model, id: "storm-none")
        let endingBefore = makeRunningShort(model, id: "storm-end-before")
        let endingAfter = makeRunningShort(model, id: "storm-end-after")

        let (win, host, state) = makeWindow(model: model, initial: runShort)
        defer { win.orderOut(nil); win.close() }

        let delays: [TimeInterval] = [0.0, 0.02, 0.05, 0.10, 0.18, 0.30, 0.45, 0.60]
        for (i, d) in delays.enumerated() {
            state.store = finLong
            if d > 0 { waitIdle(min(d, 0.12)) }
            if i == 2 {
                state.windowVisible = false
                win.orderOut(nil)
            }
            state.store = (i % 3 == 0) ? noTel : runShort
            if d > 0 { waitIdle(min(d, 0.10)) }
            if i == 4 {
                state.windowVisible = true
                win.orderFront(nil)
            }
        }

        // Turn finishes shortly before switching away, then another finishes shortly after switching in
        state.store = endingBefore
        waitIdle(0.10)
        finishStore(endingBefore, tps: 124.0)
        waitIdle(0.12)
        state.store = endingAfter
        waitIdle(0.08)
        finishStore(endingAfter, tps: 131.0)
        waitIdle(0.10)

        // Quick ping-pong ending on finLong
        state.store = runShort
        waitIdle(0.08)
        state.store = finLong
        waitIdle(0.65)

        let settled = measurePill(in: host)
        XCTAssertNil(settled.settleRingRect, "No stray settle ring after switching onto finished conversation")
        let glass = try XCTUnwrap(settled.glassRect)
        let content = try XCTUnwrap(settled.contentRect)
        XCTAssertEqual(glass.width, expectedLong.width, accuracy: 2.0, "Glass body stuck after rapid switch storm")
        XCTAssertEqual(glass.minX, expectedLong.minX, accuracy: 2.0, "Glass body off-center after rapid switch storm")
        XCTAssertEqual(content.width, expectedLong.width, accuracy: 2.0)
        XCTAssertEqual(content.minX, expectedLong.minX, accuracy: 2.0)
        if let proxy = settled.keyProxyRect {
            XCTAssertEqual(proxy.width, expectedLong.width, accuracy: 2.0)
        }

        let pixels = try renderLivePixels(of: host, size: canvasSize)
        let span = renderedPillHorizontalSpan(in: pixels, bandYPoints: 83...115)
        XCTAssertGreaterThan(span.width, expectedLong.width - 28, "Rendered text clipped after rapid switch storm (span=\(span.width), expected=\(expectedLong.width))")

        if let dir = exportDir {
            try pixels.writePNG(to: dir.appendingPathComponent("after_quick_switch_t065.png"))
        }
    }

    // MARK: - 3. Same conversation turn end keeps green settle pulse AND synchronized glass expansion

    func testSameConversationTurnEndAnimatesSettlePulseWithoutGlassLag() throws {
        let model = makeModel()
        let same = makeRunningShort(model, id: "same-conv-end")
        let (win, host, _) = makeWindow(model: model, initial: same)
        defer { win.orderOut(nil); win.close() }

        let startGlass = try XCTUnwrap(measurePill(in: host).glassRect)
        XCTAssertLessThan(startGlass.width, 180)

        finishStore(same, tps: 119.4)
        waitIdle(0.28)

        let mid = measurePill(in: host)
        let midRing = try XCTUnwrap(mid.settleRingRect, "Same-conversation turn end must still show green settle pulse ring")
        let midGlass = try XCTUnwrap(mid.glassRect)
        XCTAssertEqual(midGlass.width, midRing.width, accuracy: 12.0, "Glass body and green settle ring must expand together without glass freezing at narrow width (glass=\(midGlass.width), ring=\(midRing.width))")

        waitIdle(0.95)
        let settled = measurePill(in: host)
        XCTAssertNil(settled.settleRingRect, "Settle pulse ring must fade out after pulse completes")
        let finalGlass = try XCTUnwrap(settled.glassRect)
        let finalContent = try XCTUnwrap(settled.contentRect)
        XCTAssertEqual(finalGlass.width, finalContent.width, accuracy: 2.0, "Settled glass body must match final content width")
        XCTAssertGreaterThan(finalGlass.width, 280)

        if let dir = exportDir {
            let pixels = try renderLivePixels(of: host, size: canvasSize)
            try pixels.writePNG(to: dir.appendingPathComponent("after_same_conv_settled.png"))
        }
    }
}
