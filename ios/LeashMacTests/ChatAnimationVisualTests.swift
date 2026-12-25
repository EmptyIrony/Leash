import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import Leash

/// Visual pixel-parity tests via CARenderer -> Metal texture readback (original SwiftUI/Canvas above,
/// live Core Animation layer below) covering RoseWaitView, LiveDots, LivingHorizonBar (including phase
/// crossfade and continuous speed change), pulsing symbols & ThoughtRow baseline, and telemetry dot &
/// elapsed stopwatch baseline + VoiceOver accessibility.
@MainActor
final class ChatAnimationVisualTests: XCTestCase {
    private typealias H = CAVisualHarness

    // MARK: - 1. RoseWaitView (polar rose + label sheen)

    func testRoseWaitViewMatchesCanvasDarkAndLight() throws {
        let size = CGSize(width: 150, height: 34)
        let phases = [0.20, 0.38, 0.54]

        for dark in [true, false] {
            let bg = dark ? H.darkBg : H.lightBg
            let baseImg = try H.renderReference(ZStack { bg }, size: size, dark: dark)
            let refBaseText = try H.renderReference(ZStack(alignment: .leading) {
                bg
                HStack(spacing: 8) {
                    Color.clear.frame(width: 20, height: 20)
                    Text("Thinking").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary.opacity(dark ? 0.56 : 0.54))
                }.padding(.leading, 8)
            }, size: size, dark: dark)

            let refs: [H.RGBAImage] = try phases.map { p in
                let roseElapsed = (p * Double.pi + StreamTokens.waitTrailRadians) / StreamTokens.waitAngularSpeed
                return try H.renderReference(ZStack(alignment: .leading) {
                    bg
                    HStack(spacing: 8) {
                        Canvas { ctx, sz in RoseWaitView.drawRose(&ctx, size: sz, ink: Theme.textPrimary, elapsed: roseElapsed, reducedMotion: false) }
                            .frame(width: 20, height: 20)
                        Text("Thinking")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textPrimary.opacity(dark ? 0.56 : 0.54))
                            .overlay {
                                Canvas { ctx, sz in
                                    let bw = max(sz.width * 0.55, 42)
                                    let lead = -bw + (sz.width + bw * 2) * CGFloat(p)
                                    ctx.fill(Path(CGRect(x: lead, y: 0, width: bw, height: sz.height)),
                                             with: .linearGradient(Gradient(stops: [
                                                .init(color: .clear, location: 0),
                                                .init(color: Theme.textPrimary.opacity(0.95), location: 0.5),
                                                .init(color: .clear, location: 1),
                                             ]), startPoint: CGPoint(x: lead, y: 0), endPoint: CGPoint(x: lead + bw, y: 0)))
                                }
                                .blendMode(.sourceAtop)
                            }
                            .compositingGroup()
                    }.padding(.leading, 8)
                }, size: size, dark: dark)
            }

            let rosePeriod = Double.pi / StreamTokens.waitAngularSpeed
            let liveFrames = try H.renderCARenderer(ZStack(alignment: .leading) {
                bg
                RoseWaitView(label: "Thinking", labelSize: 13, startedAt: Date().addingTimeInterval(-5), skipGraceSeconds: 0)
                    .padding(.leading, 8)
            }, size: size, dark: dark, settle: 0.35) { _, rootLayer, now in
                let roseBegin = H.findAnimation(in: rootLayer, key: "leash.roseComet")?.beginTime ?? now
                let sheenBegin = H.findAnimation(in: rootLayer, key: "leash.roseSheen")?.beginTime ?? now
                // Sample rose & sheen at matching normalized phases (use roseBegin as anchor for rose frames, sheen for sheen).
                return phases.map { p in roseBegin + p * rosePeriod } + phases.map { p in sheenBegin + p * StreamTokens.waitSheenPeriod }
            }

            let liveRose = Array(liveFrames.prefix(3))
            let liveSheen = Array(liveFrames.suffix(3))
            let roseRect = CGRect(x: 12, y: 10, width: 48, height: 48)
            let labelRect = CGRect(x: 68, y: 8, width: 170, height: 52)
            let bgProbeRect = CGRect(x: 245, y: 10, width: 45, height: 48)

            var roseCenters: [CGPoint] = []
            for i in 0..<3 {
                let rRef = H.regionStats(img: refs[i], ref: baseImg, rect: roseRect, threshold: 12)
                let rLive = H.regionStats(img: liveRose[i], ref: baseImg, rect: roseRect, threshold: 12)
                XCTAssertGreaterThan(rLive.count, 40, "Rose comet must be visible (dark=\(dark))")
                let dist = hypot(rLive.cx - rRef.cx, rLive.cy - rRef.cy)
                XCTAssertLessThan(dist, 4.0, "Rose comet centroid must match Canvas at p=\(phases[i]) (dark=\(dark), dist=\(dist))")
                roseCenters.append(CGPoint(x: rLive.cx, y: rLive.cy))

                // Background outside Thinking glyphs must stay clean (sourceAtop isolation)
                let leak = H.regionStats(img: liveSheen[i], ref: baseImg, rect: bgProbeRect, threshold: 6)
                XCTAssertEqual(leak.count, 0, "Rose sheen must not leak onto background (dark=\(dark))")

                // Label pixels must match Canvas reference closely (no dark-edge halo or bleed)
                let labelDiff = H.regionStats(img: liveSheen[i], ref: refs[i], rect: labelRect, threshold: 14)
                XCTAssertLessThan(labelDiff.count, 35, "Rose label must match Canvas reference at p=\(phases[i]) (dark=\(dark), diff=\(labelDiff.count))")
            }
            // Comet must actually move across the 3 phases
            XCTAssertGreaterThan(hypot(roseCenters[1].x - roseCenters[0].x, roseCenters[1].y - roseCenters[0].y), 2.5)
            XCTAssertGreaterThan(hypot(roseCenters[2].x - roseCenters[1].x, roseCenters[2].y - roseCenters[1].y), 2.5)

            if let dir = H.exportDir {
                try H.writeLabelledSheet(rows: [
                    ("ORIG Rose+Sheen", refs),
                    ("NEW Rose (CA)", liveRose),
                    ("NEW Sheen (CA)", liveSheen),
                ], dark: dark, to: dir.appendingPathComponent(dark ? "rose_wait_compare_dark.png" : "rose_wait_compare_light.png"))
            }
        }
    }

    // MARK: - 2. LiveDots (5x5 orbital matrix)

    func testLiveDotsMatchesCanvasDarkAndLight() throws {
        let size = CGSize(width: 48, height: 48)
        let phases = [0.10, 0.38, 0.72]

        for dark in [true, false] {
            let bg = dark ? H.darkBg : H.lightBg
            let baseImg = try H.renderReference(ZStack { bg }, size: size, dark: dark)
            let refs = try phases.map { p in
                try H.renderReference(ZStack { bg; LiveDots(size: 32, fixedPhase: p) }, size: size, dark: dark)
            }
            let live = try H.renderCARenderer(ZStack { bg; LiveDots(size: 32) }, size: size, dark: dark) { _, root, now in
                let begin = H.findAnimation(in: root, key: "leash.liveDots")?.beginTime ?? now
                return phases.map { p in begin + p * Shimmer.period }
            }

            let box = CGRect(x: 8, y: 8, width: 80, height: 80)
            var livePts: [CGPoint] = []
            for i in 0..<3 {
                let a = H.regionStats(img: refs[i], ref: baseImg, rect: box, threshold: 20)
                let b = H.regionStats(img: live[i], ref: baseImg, rect: box, threshold: 20)
                XCTAssertGreaterThan(b.count, 100, "LiveDots matrix must render cells (dark=\(dark))")
                let err = hypot(b.cx - a.cx, b.cy - a.cy)
                XCTAssertLessThan(err, 5.0, "LiveDots brightness centroid must match Canvas at p=\(phases[i]) (dark=\(dark), err=\(err))")
                livePts.append(CGPoint(x: b.cx, y: b.cy))
            }
            XCTAssertGreaterThan(hypot(livePts[1].x - livePts[0].x, livePts[1].y - livePts[0].y), 3.0, "LiveDots comet must orbit")

            if let dir = H.exportDir {
                try H.writeLabelledSheet(rows: [
                    ("ORIG LiveDots", refs),
                    ("NEW LiveDots (CA)", live),
                ], dark: dark, to: dir.appendingPathComponent(dark ? "live_dots_compare_dark.png" : "live_dots_compare_light.png"))
            }
        }
    }

    // MARK: - 3. LivingHorizonBar (thinking, tools, slow/fast streaming, phase crossfade, continuous speed change)

    func testLivingHorizonBarPhasesAndTransitionsDarkAndLight() throws {
        let size = CGSize(width: 260, height: 18)
        let barH: CGFloat = 6 // magnified vertically so 2px bar is clearly visible in comparison PNGs
        let store = ChatStore(sessionId: "horizon-test")
        store.agent = "agy"
        store.running = true

        for dark in [true, false] {
            let bg = dark ? H.darkBg : H.lightBg
            let baseImg = try H.renderReference(ZStack { bg }, size: size, dark: dark)
            let horizon = LivingHorizonBar(store: store, height: barH)
            let box = CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2)

            // Compare 4 states: thinking, tools, streaming slow (22 tok/s), streaming fast (80 tok/s with harmonic)
            let specs: [(name: String, phase: LiveTelemetryPhase, tps: Double, dt: Double)] = [
                ("thinking", .thinking, 0, 0.70),
                ("tools", .tools, 0, 0.65),
                ("stream_slow", .streaming, 22, 0.75),
                ("stream_fast", .streaming, 80, 0.42),
            ]
            var origImgs: [H.RGBAImage] = []
            var liveImgs: [H.RGBAImage] = []

            for spec in specs {
                let intensity = min(1.0, spec.tps / 88.0)
                let cps = MacLivingHorizonHostView.cyclesPerSecond(for: intensity)
                let frame = LivingHorizonFrame(
                    sweepPhase: (spec.dt * cps).truncatingRemainder(dividingBy: 1.0),
                    breathPhase: spec.dt * 2.05,
                    streamingMix: spec.phase == .streaming ? 1 : 0,
                    thinkingMix: spec.phase == .thinking ? 1 : 0,
                    toolsMix: spec.phase == .tools ? 1 : 0,
                    intensity: intensity
                )
                let ref = try H.renderReference(ZStack {
                    bg
                    HorizonCanvasHost(store: store, frame: frame, height: barH)
                }, size: size, dark: dark)
                origImgs.append(ref)

                let live = try H.renderCARenderer(ZStack {
                    bg
                    MacLivingHorizonLayerView(store: store, primary: AgentAura.color(for: "agy"), secondary: AgentAura.secondary(for: "agy"), dark: dark, animate: true)
                        .frame(height: barH)
                }, size: size, dark: dark) { hosted, _, now in
                    let host = H.findView(in: hosted, as: MacLivingHorizonHostView.self)!
                    host.setTestState(phase: spec.phase, tps: spec.tps, animated: false, at: now)
                    return [now + spec.dt]
                }
                liveImgs.append(live[0])

                let a = H.regionStats(img: ref, ref: baseImg, rect: box, threshold: 8)
                let b = H.regionStats(img: live[0], ref: baseImg, rect: box, threshold: 8)
                let diff = H.regionStats(img: live[0], ref: ref, rect: box, threshold: 16)
                XCTAssertGreaterThan(b.count, 50, "Horizon \(spec.name) must be visible (dark=\(dark))")
                XCTAssertLessThan(abs(b.cx - a.cx), 14.0, "Horizon \(spec.name) centroid must match Canvas (dark=\(dark), ref=\(a.cx), live=\(b.cx))")
                XCTAssertLessThan(Double(diff.count) / Double(max(1, a.count)), 0.12, "Horizon \(spec.name) color must match Canvas without dark fringes (dark=\(dark), diffCount=\(diff.count), refCount=\(a.count))")
            }

            if let dir = H.exportDir {
                try H.writeLabelledSheet(rows: [
                    ("ORIG Horizon", origImgs),
                    ("NEW Horizon (CA)", liveImgs),
                ], dark: dark, to: dir.appendingPathComponent(dark ? "horizon_compare_dark.png" : "horizon_compare_light.png"))
            }
        }

        // Verify (a) real GPU phase crossfade (thinking -> streaming) and (b) continuous phase across speed change (20 -> 80 tok/s)
        let box = CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2)
        let darkBase = try H.renderReference(ZStack { H.darkBg }, size: size, dark: true)
        var capturedHost: MacLivingHorizonHostView?

        let fadeFrames = try H.renderCARenderer(ZStack {
            H.darkBg
            MacLivingHorizonLayerView(store: store, primary: AgentAura.color(for: "agy"), secondary: AgentAura.secondary(for: "agy"), dark: true, animate: true)
                .frame(height: barH)
        }, size: size, dark: true) { hosted, _, now in
            let host = H.findView(in: hosted, as: MacLivingHorizonHostView.self)!
            capturedHost = host
            host.setTestState(phase: .thinking, tps: 0, animated: false, at: now)
            host.setTestState(phase: .streaming, tps: 60, animated: true, at: now + 0.20)
            return [now + 0.15, now + 0.28, now + 0.65]
        }
        XCTAssertNotNil(capturedHost?.streamingGroup.animation(forKey: "phaseFade"), "Phase change must attach GPU opacity crossfade")
        XCTAssertNotNil(capturedHost?.thinkingGroup.animation(forKey: "phaseFade"), "Outgoing phase must crossfade smoothly")

        // Speed change mid-sweep: 20 tok/s -> 80 tok/s at t = now + 0.80s
        let speedFrames = try H.renderCARenderer(ZStack {
            H.darkBg
            MacLivingHorizonLayerView(store: store, primary: AgentAura.color(for: "agy"), secondary: AgentAura.secondary(for: "agy"), dark: true, animate: true)
                .frame(height: barH)
        }, size: size, dark: true) { hosted, _, now in
            let host = H.findView(in: hosted, as: MacLivingHorizonHostView.self)!
            host.setTestState(phase: .streaming, tps: 20, animated: false, at: now)
            let tSwitch = now + 0.80
            host.setTestState(phase: .streaming, tps: 80, animated: true, at: tSwitch)
            return [tSwitch - 0.01, tSwitch + 0.01, tSwitch + 0.09]
        }
        let sBefore = H.regionStats(img: speedFrames[0], ref: darkBase, rect: box, threshold: 100)
        let sAfter = H.regionStats(img: speedFrames[1], ref: darkBase, rect: box, threshold: 100)
        let sLater = H.regionStats(img: speedFrames[2], ref: darkBase, rect: box, threshold: 100)
        XCTAssertLessThan(abs(sAfter.cx - sBefore.cx), 24.0, "Speed change must not jump sweep back to left edge (before=\(sBefore.cx), after=\(sAfter.cx))")
        XCTAssertGreaterThan(sLater.cx, sAfter.cx + 40.0, "Sweep must advance continuously after speed change (after=\(sAfter.cx), later=\(sLater.cx))")

        if let dir = H.exportDir {
            try H.writeLabelledSheet(rows: [
                ("Phase Fade", fadeFrames),
                ("Speed 20->80", speedFrames),
            ], dark: true, to: dir.appendingPathComponent("horizon_transitions.png"))
        }
    }

    // MARK: - 4. Pulsing symbols (brain & hand.raised.fill) + ThoughtRow baseline alignment

    func testPulsingSymbolsAndThoughtRowBaselineDarkAndLight() throws {
        let rowSize = CGSize(width: 220, height: 32)
        let text = "Investigating timeline CPU"
        let glyphBox = CGRect(x: 12, y: 0, width: 44, height: rowSize.height * 2)

        for dark in [true, false] {
            let bg = dark ? H.darkBg : H.lightBg
            let baseImg = try H.renderReference(ZStack { bg }, size: rowSize, dark: dark)
            let origRow = try H.renderReference(ZStack(alignment: .leading) {
                bg
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "brain")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.accent.opacity(0.85))
                        .frame(width: 18)
                    Text(text).font(.system(size: 13)).italic().foregroundStyle(Theme.thoughtInk)
                }.padding(.leading, 8)
            }, size: rowSize, dark: dark)

            let liveRows = try H.renderCARenderer(ZStack(alignment: .leading) {
                bg
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    MacPulsingSymbolView(systemName: "brain", pointSize: 12.5, color: Theme.accent.opacity(0.85), pulsing: true)
                        .fixedSize()
                        .frame(width: 18)
                    Text(text).font(.system(size: 13)).italic().foregroundStyle(Theme.thoughtInk)
                }.padding(.leading, 8)
            }, size: rowSize, dark: dark) { _, root, now in
                let begin = H.findAnimation(in: root, key: MacPulsingSymbolHostView.animKey)?.beginTime ?? now
                return [begin, begin + 0.5, begin + 1.0]
            }

            let origGlyph = H.regionStats(img: origRow, ref: baseImg, rect: glyphBox, threshold: 12)
            let peakGlyph = H.regionStats(img: liveRows[0], ref: baseImg, rect: glyphBox, threshold: 12)
            let midGlyph = H.regionStats(img: liveRows[1], ref: baseImg, rect: glyphBox, threshold: 12)
            let troughGlyph = H.regionStats(img: liveRows[2], ref: baseImg, rect: glyphBox, threshold: 12)

            XCTAssertLessThan(abs(peakGlyph.cy - origGlyph.cy), 3.0, "ThoughtRow brain baseline must align with SwiftUI Image (dark=\(dark), origY=\(origGlyph.cy), newY=\(peakGlyph.cy))")
            XCTAssertGreaterThan(peakGlyph.sum, midGlyph.sum * 1.15, "Brain pulse must dim at midpoint")
            XCTAssertGreaterThan(midGlyph.sum, troughGlyph.sum * 1.20, "Brain pulse must reach trough at t=1.0s")

            // Raised hand pulse check
            let handSize = CGSize(width: 40, height: 32)
            let handBase = try H.renderReference(ZStack { bg }, size: handSize, dark: dark)
            let handRef = try H.renderReference(ZStack {
                bg
                Image(systemName: "hand.raised.fill").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.attention)
            }, size: handSize, dark: dark)
            let handLive = try H.renderCARenderer(ZStack {
                bg
                MacPulsingSymbolView(systemName: "hand.raised.fill", pointSize: 12.5, weight: .semibold, color: Theme.attention, pulsing: true).fixedSize()
            }, size: handSize, dark: dark) { _, root, now in
                let begin = H.findAnimation(in: root, key: MacPulsingSymbolHostView.animKey)?.beginTime ?? now
                return [begin, begin + 0.5, begin + 1.0]
            }
            let hb = CGRect(x: 0, y: 0, width: handSize.width * 2, height: handSize.height * 2)
            XCTAssertGreaterThan(H.regionStats(img: handLive[0], ref: handBase, rect: hb, threshold: 10).sum,
                                 H.regionStats(img: handLive[2], ref: handBase, rect: hb, threshold: 10).sum * 1.6,
                                 "hand.raised.fill must pulse between peak and trough")

            if let dir = H.exportDir {
                try H.writeLabelledSheet(rows: [
                    ("ORIG Brain Row", [origRow, origRow, origRow]),
                    ("NEW Brain 0/0.5/1s", liveRows),
                ], dark: dark, to: dir.appendingPathComponent(dark ? "pulsing_symbols_compare_dark.png" : "pulsing_symbols_compare_light.png"))
                try H.writeLabelledSheet(rows: [
                    ("ORIG Hand", [handRef, handRef, handRef]),
                    ("NEW Hand 0/0.5/1s", handLive),
                ], dark: dark, to: dir.appendingPathComponent(dark ? "pulsing_hand_compare_dark.png" : "pulsing_hand_compare_light.png"))
            }
        }
    }

    // MARK: - 5. Telemetry dot + elapsed stopwatch row baseline & VoiceOver accessibility

    func testTelemetryDotAndElapsedRowBaselineAndAccessibilityDarkAndLight() throws {
        let rowSize = CGSize(width: 190, height: 30)
        let startedAt = Date().addingTimeInterval(-12.4)
        let dotBox = CGRect(x: 16, y: 8, width: 32, height: 44)
        let elapsedBox = CGRect(x: 180, y: 8, width: 160, height: 44)

        for dark in [true, false] {
            let bg = dark ? H.darkBg : H.lightBg
            let baseImg = try H.renderReference(ZStack { bg }, size: rowSize, dark: dark)
            let origStart = try H.renderReference(ZStack(alignment: .leading) {
                bg
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(Theme.running.opacity(0.32)).frame(width: 10, height: 10).scaleEffect(0.72).opacity(0.55)
                        Circle().fill(Theme.running).frame(width: 6, height: 6)
                    }.frame(width: 10, height: 10)
                    Text("Thinking…").fontWeight(.medium).foregroundStyle(Theme.textSecondary)
                    Text(verbatim: "·").foregroundStyle(Theme.textTertiary.opacity(0.6))
                    Text(verbatim: "12.4s").foregroundStyle(Theme.textTertiary)
                }.font(.system(size: 11.5).monospacedDigit()).padding(.leading, 12)
            }, size: rowSize, dark: dark)

            let origPeak = try H.renderReference(ZStack(alignment: .leading) {
                bg
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(Theme.running.opacity(0.32)).frame(width: 10, height: 10).scaleEffect(1.25).opacity(0.12)
                        Circle().fill(Theme.running).frame(width: 6, height: 6)
                    }.frame(width: 10, height: 10)
                    Text("Thinking…").fontWeight(.medium).foregroundStyle(Theme.textSecondary)
                    Text(verbatim: "·").foregroundStyle(Theme.textTertiary.opacity(0.6))
                    Text(verbatim: "12.4s").foregroundStyle(Theme.textTertiary)
                }.font(.system(size: 11.5).monospacedDigit()).padding(.leading, 12)
            }, size: rowSize, dark: dark)

            var elapsedHost: MacLiveElapsedHostView?
            let liveFrames = try H.renderCARenderer(ZStack(alignment: .leading) {
                bg
                HStack(spacing: 6) {
                    MacLiveTelemetryDotLayer(color: Theme.running, animate: true).frame(width: 10, height: 10)
                    Text("Thinking…").fontWeight(.medium).foregroundStyle(Theme.textSecondary)
                    Text(verbatim: "·").foregroundStyle(Theme.textTertiary.opacity(0.6))
                    MacLiveElapsedTextView(startedAt: startedAt, animate: false).fixedSize()
                }.font(.system(size: 11.5).monospacedDigit()).padding(.leading, 12)
            }, size: rowSize, dark: dark) { hosted, root, now in
                elapsedHost = H.findView(in: hosted, as: MacLiveElapsedHostView.self)
                let begin = H.findAnimation(in: root, key: MacLiveTelemetryDotHostView.animKey)?.beginTime ?? now
                return [begin, begin + 0.525, begin + 1.05]
            }

            // VoiceOver accessibility check
            let host = try XCTUnwrap(elapsedHost)
            XCTAssertTrue(host.isAccessibilityElement(), "Elapsed host must be exposed to VoiceOver")
            XCTAssertEqual(host.accessibilityRole(), .staticText)
            let a11yVal = try XCTUnwrap(host.accessibilityValue() as? String)
            XCTAssertTrue(a11yVal.hasSuffix("s"), "VoiceOver value must expose live elapsed string, got \(a11yVal)")

            // Telemetry dot alignment & halo expansion (at t=1.05s halo expands from 0.72x to 1.25x outside 6pt core)
            let dOrig0 = H.regionStats(img: origStart, ref: baseImg, rect: dotBox, threshold: 8)
            let dOrig1 = H.regionStats(img: origPeak, ref: baseImg, rect: dotBox, threshold: 8)
            let dLive0 = H.regionStats(img: liveFrames[0], ref: baseImg, rect: dotBox, threshold: 8)
            let dLive1 = H.regionStats(img: liveFrames[2], ref: baseImg, rect: dotBox, threshold: 8)
            XCTAssertLessThan(hypot(dLive0.cx - dOrig0.cx, dLive0.cy - dOrig0.cy), 2.0, "Telemetry dot must stay centered (dark=\(dark))")
            XCTAssertGreaterThan(dOrig1.count, dOrig0.count + 40, "Reference halo expands at pulsing=true")
            XCTAssertGreaterThan(dLive1.count, dLive0.count + 40, "Live halo must expand from 0.72x to 1.25x across 1.05s (dark=\(dark), c0=\(dLive0.count), c1=\(dLive1.count))")
            XCTAssertLessThan(abs(dLive1.count - dOrig1.count), 45, "Expanded halo pixel area must match SwiftUI (dark=\(dark), ref=\(dOrig1.count), live=\(dLive1.count))")

            // Elapsed digits baseline alignment inside real telemetry row
            let eOrig = H.regionStats(img: origStart, ref: baseImg, rect: elapsedBox, threshold: 10)
            let eLive = H.regionStats(img: liveFrames[0], ref: baseImg, rect: elapsedBox, threshold: 10)
            XCTAssertGreaterThan(eLive.count, 30, "Elapsed text must draw clearly")
            XCTAssertLessThan(abs(eLive.cy - eOrig.cy), 2.5, "Elapsed text vertical baseline must match SwiftUI Text (dark=\(dark), origY=\(eOrig.cy), liveY=\(eLive.cy))")

            if let dir = H.exportDir {
                try H.writeLabelledSheet(rows: [
                    ("ORIG Telemetry", [origStart, origStart, origPeak]),
                    ("NEW Telemetry (CA)", liveFrames),
                ], dark: dark, to: dir.appendingPathComponent(dark ? "telemetry_compare_dark.png" : "telemetry_compare_light.png"))
            }
        }
    }
}

/// Real SwiftUI View wrapper so `LivingHorizonBar` receives `@Environment(\.colorScheme)` inside `ImageRenderer`.
private struct HorizonCanvasHost: View {
    let store: ChatStore
    let frame: LivingHorizonFrame
    let height: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LivingHorizonBar.runningCanvas(
            frame: frame,
            primary: AgentAura.color(for: store.agent),
            secondary: AgentAura.secondary(for: store.agent),
            dark: scheme == .dark
        )
        .frame(height: height)
    }
}
