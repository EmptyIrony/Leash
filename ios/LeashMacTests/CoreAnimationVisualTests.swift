import AppKit
import Metal
import QuartzCore
import SwiftUI
import XCTest
@testable import Leash

/// Verifies live Core Animation layer rendering via CARenderer -> Metal texture readback (no Screen Recording permission):
/// shimmer sourceAtop isolation (vs defect control and Canvas fixedPhase), equalizer bottom-anchoring, breathing head alignment,
/// and beacon centering. When LEASH_CA_VISUAL_DIR is set, writes visual comparison strips to that directory.
@MainActor
final class CoreAnimationVisualTests: XCTestCase {
    private static let darkBg = Color(red: 0.10, green: 0.11, blue: 0.15)
    private static let lightBg = Color(red: 0.97, green: 0.97, blue: 0.98)

    private struct RGBAImage {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
            let i = (y * width + x) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
        }

        func writePNG(to url: URL) throws {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .calibratedRGB, bytesPerRow: width * 4, bitsPerPixel: 32
            )!
            _ = bytes.withUnsafeBytes { src in
                memcpy(rep.bitmapData!, src.baseAddress!, bytes.count)
            }
            try rep.representation(using: .png, properties: [:])!.write(to: url)
        }
    }

    private var exportDir: URL? {
        guard let raw = (try? String(contentsOfFile: "/tmp/leash_ca_visual_dir.txt", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let url = URL(fileURLWithPath: raw, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - CARenderer (live Core Animation) & ImageRenderer (Canvas fixedPhase reference)

    private func renderCARenderer<V: View>(
        _ view: V, size: CGSize, dark: Bool, scale: CGFloat = 2,
        times: (CALayer, CFTimeInterval) -> [CFTimeInterval]
    ) throws -> [RGBAImage] {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: 80, y: 80), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        let hosted = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.scenePhase, .active)
            .environment(\.isWindowVisible, true))
        hosted.appearance = appearance
        hosted.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosted
        window.orderFront(nil)
        hosted.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        hosted.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        let baseTime = CACurrentMediaTime()
        let hostLayer = try XCTUnwrap(hosted.layer)
        let evalTimes = times(hostLayer, baseTime)

        window.contentView = nil
        window.orderOut(nil)
        hostLayer.removeFromSuperlayer()

        let pw = Int(size.width * scale), ph = Int(size.height * scale)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))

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

        var out: [RGBAImage] = []
        var bgra = [UInt8](repeating: 0, count: pw * ph * 4)
        for t in evalTimes {
            renderer.beginFrame(atTime: t, timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            let cb = try XCTUnwrap(queue.makeCommandBuffer())
            cb.commit()
            cb.waitUntilCompleted()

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
            out.append(RGBAImage(width: pw, height: ph, bytes: rgba))
        }
        return out
    }

    private func renderReference<V: View>(_ view: V, size: CGSize, dark: Bool, scale: CGFloat = 2) throws -> RGBAImage {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        var img: CGImage?
        appearance.performAsCurrentDrawingAppearance {
            let r = ImageRenderer(content: view.frame(width: size.width, height: size.height, alignment: .topLeading)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.isWindowVisible, true))
            r.scale = scale
            img = r.cgImage
        }
        let cg = try XCTUnwrap(img)
        let pw = cg.width, ph = cg.height
        var rgba = [UInt8](repeating: 0, count: pw * ph * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: &rgba, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: pw, height: ph))
        return RGBAImage(width: pw, height: ph, bytes: rgba)
    }

    private func findShimmerAnimation(_ layer: CALayer) -> (CALayer, CAAnimation)? {
        if let anim = layer.animation(forKey: "leash.shimmer") { return (layer, anim) }
        for sub in layer.sublayers ?? [] {
            if let hit = findShimmerAnimation(sub) { return hit }
        }
        return nil
    }

    private func findAnimation(named key: String, in layer: CALayer) -> CAAnimation? {
        if let anim = layer.animation(forKey: key) { return anim }
        for sub in layer.sublayers ?? [] {
            if let hit = findAnimation(named: key, in: sub) { return hit }
        }
        return nil
    }

    private func shimmerTime(forPhase target: Double, in root: CALayer, baseTime: CFTimeInterval) -> CFTimeInterval {
        guard let (_, anim) = findShimmerAnimation(root) else { return baseTime }
        let start = anim.beginTime > 0 ? anim.beginTime : baseTime
        let curPhase = ((baseTime - start) / Shimmer.period).truncatingRemainder(dividingBy: 1)
        let normCur = curPhase < 0 ? curPhase + 1 : curPhase
        var deltaPhase = target - normCur
        if deltaPhase < 0 { deltaPhase += 1 }
        return baseTime + deltaPhase * Shimmer.period
    }

    private func stackVertically(_ panels: [RGBAImage], gap: Int = 8, dark: Bool) -> RGBAImage {
        let w = panels.map(\.width).max() ?? 1
        let h = panels.reduce(0) { $0 + $1.height } + max(0, panels.count - 1) * gap
        let bg: UInt8 = dark ? 44 : 210
        var out = [UInt8](repeating: bg, count: w * h * 4)
        for i in stride(from: 3, to: out.count, by: 4) { out[i] = 255 }
        var yOff = 0
        for p in panels {
            for y in 0..<p.height {
                let src = y * p.width * 4
                let dst = (yOff + y) * w * 4
                out.replaceSubrange(dst..<(dst + p.width * 4), with: p.bytes[src..<(src + p.width * 4)])
            }
            yOff += p.height + gap
        }
        return RGBAImage(width: w, height: h, bytes: out)
    }

    // MARK: - 1. Shimmer pixel proof (defect control + live vs Canvas fixedPhase, dark & light)

    private struct DefectNoBlendSweep: NSViewRepresentable {
        let dark: Bool
        final class V: NSView {
            let grad = CAGradientLayer()
            override var isFlipped: Bool { true }
            override init(frame: NSRect) {
                super.init(frame: frame)
                wantsLayer = true
                layer?.masksToBounds = true
                grad.startPoint = CGPoint(x: 0, y: 0.5)
                grad.endPoint = CGPoint(x: 1, y: 0.5)
                let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
                grad.colors = [clear, CGColor(srgbRed: 0.35, green: 0.42, blue: 1, alpha: 0.55),
                               CGColor(srgbRed: 0.94, green: 0.98, blue: 1, alpha: 0.98),
                               CGColor(srgbRed: 0.31, green: 0.85, blue: 0.93, alpha: 0.72), clear]
                grad.locations = [0, 0.26, 0.5, 0.74, 1]
                layer?.addSublayer(grad)
            }
            required init?(coder: NSCoder) { nil }
            override func layout() {
                super.layout()
                CATransaction.begin(); CATransaction.setDisableActions(true)
                grad.bounds = CGRect(x: 0, y: 0, width: max(bounds.width * 0.56, 76), height: bounds.height)
                grad.position = CGPoint(x: bounds.width * 0.5, y: bounds.height / 2)
                CATransaction.commit()
            }
        }
        func makeNSView(context: Context) -> V { V(frame: .zero) }
        func updateNSView(_ v: V, context: Context) {}
    }

    func testShimmerPixelsMatchCanvasAndIsolateBackground() throws {
        let savedSample = ProjectsModel.shared.forcesSample
        ProjectsModel.shared.forcesSample = true
        defer { ProjectsModel.shared.forcesSample = savedSample }

        let size = CGSize(width: 340, height: 112)
        let phases = [0.36, 0.46, 0.56]
        let nowMs = Date().timeIntervalSince1970 * 1000
        let sampleTask = ProjectTask(
            id: "t-pill", title: "Working task", agent: "claude", sessionId: "s1", earlier: [], status: .working,
            statusAt: nowMs - 60_000, wait: nil, running: true, step: "Building", summary: nil, isolation: .shared,
            worktree: nil, handoff: nil, outputs: [], spans: [ProjectSpan(start: nowMs - 60_000, end: nil)],
            stats: ProjectStats(turns: 1, tools: 2, activeMs: 60_000, files: 0, adds: 0, dels: 0, commits: 0, checksPassed: 0, checksFailed: 0),
            createdAt: nowMs - 60_000, updatedAt: nowMs
        )

        @ViewBuilder func scene(dark: Bool, active: Bool, fixedPhase: Double?, defectNoBlend: Bool = false) -> some View {
            let bg = dark ? Self.darkBg : Self.lightBg
            VStack(alignment: .leading, spacing: 10) {
                if defectNoBlend {
                    Text(verbatim: "Measuring NSTableView row heights")
                        .font(Theme.mono).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        .overlay { DefectNoBlendSweep(dark: dark) }
                } else {
                    Text(verbatim: "Measuring NSTableView row heights")
                        .font(Theme.mono).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        .shimmer(active, fixedPhase: fixedPhase)
                }

                // ActivityRow-style icon + text with leadingInset: 30
                HStack(spacing: 12) {
                    Circle().fill(Theme.accent).frame(width: 18, height: 18)
                    Text(verbatim: "Reading ProjectGraphStage.swift")
                        .font(Theme.MacFont.activityHeader)
                        .foregroundStyle(Theme.textPrimary.opacity(dark ? 0.68 : 0.70))
                        .lineLimit(1)
                        .shimmer(active, leadingInset: 30, fixedPhase: fixedPhase)
                }

                // Real ProjectStatusPill (beacon + shimmering label inside tinted capsule)
                if active && fixedPhase == nil && !defectNoBlend {
                    ProjectStatusPill(task: sampleTask)
                } else {
                    HStack(spacing: 5) {
                        OrbitLiveBeacon(size: 5, fixedPhase: fixedPhase ?? 0.5)
                        Text(verbatim: sampleTask.statusStyle.label)
                            .foregroundStyle(Theme.textPrimary).lineLimit(1)
                            .shimmer(active, fixedPhase: fixedPhase)
                    }
                    .font(Theme.MacFont.meta.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(sampleTask.statusStyle.color.opacity(0.14), in: .capsule)
                }
            }
            .padding(14)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(bg)
        }

        for dark in [true, false] {
            let mode = dark ? "dark" : "light"
            // 1a. Plain unshimmered CARenderer baseline -> defines exact background mask
            let base = try renderCARenderer(scene(dark: dark, active: false, fixedPhase: nil), size: size, dark: dark) { _, t in [t] }[0]
            let bgPx = base.pixel(2, 2)

            // 1b. Defect control (no blend): MUST fail background isolation check!
            let defect = try renderCARenderer(scene(dark: dark, active: false, fixedPhase: nil, defectNoBlend: true), size: size, dark: dark) { _, t in [t] }[0]
            var defectBgMax = 0
            for y in 0..<base.height {
                for x in 0..<base.width {
                    let bp = base.pixel(x, y)
                    let isBg = abs(bp.r - bgPx.r) <= 1 && abs(bp.g - bgPx.g) <= 1 && abs(bp.b - bgPx.b) <= 1
                    guard isBg else { continue }
                    let dp = defect.pixel(x, y)
                    let d = max(abs(dp.r - bp.r), max(abs(dp.g - bp.g), abs(dp.b - bp.b)))
                    if d > defectBgMax { defectBgMax = d }
                }
            }
            XCTAssertGreaterThan(defectBgMax, 120, "\(mode) defect control must expose unblended gradient rectangle on background (got \(defectBgMax))")

            // 1c. Live CARenderer captures at phases 0.38, 0.52, 0.66
            let liveFrames = try renderCARenderer(scene(dark: dark, active: true, fixedPhase: nil), size: size, dark: dark) { root, t0 in
                phases.map { self.shimmerTime(forPhase: $0, in: root, baseTime: t0) }
            }

            // 1d. Reference Canvas fixedPhase captures at identical phases (+ unshimmered ImageRenderer baseline)
            let refBase = try renderReference(scene(dark: dark, active: false, fixedPhase: nil), size: size, dark: dark)
            let refFrames = try phases.map { p in
                try renderReference(scene(dark: dark, active: true, fixedPhase: p), size: size, dark: dark)
            }

            var strip: [RGBAImage] = [base, defect]
            for (idx, p) in phases.enumerated() {
                let live = liveFrames[idx]
                let ref = refFrames[idx]
                strip.append(ref)
                strip.append(live)

                var bgMax = 0, bgLeaked = 0
                var liveGlyphLit = 0, refGlyphLit = 0
                var liveCentroidSum = 0.0, liveWeightSum = 0.0
                var refCentroidSum = 0.0, refWeightSum = 0.0

                for y in 0..<base.height {
                    for x in 0..<base.width {
                        let bp = base.pixel(x, y)
                        let lp = live.pixel(x, y)
                        let rbp = refBase.pixel(x, y)
                        let rp = ref.pixel(x, y)
                        let isBg = abs(bp.r - bgPx.r) <= 1 && abs(bp.g - bgPx.g) <= 1 && abs(bp.b - bgPx.b) <= 1
                        if isBg {
                            let d = max(abs(lp.r - bp.r), max(abs(lp.g - bp.g), abs(lp.b - bp.b)))
                            if d > bgMax { bgMax = d }
                            if d > 4 { bgLeaked += 1 }
                        } else if y < Int(size.height * 2 * 0.65) {
                            let ld = Double(abs(lp.r - bp.r) + abs(lp.g - bp.g) + abs(lp.b - bp.b))
                            let rd = Double(abs(rp.r - rbp.r) + abs(rp.g - rbp.g) + abs(rp.b - rbp.b))
                            if ld > 30 {
                                liveGlyphLit += 1
                                liveCentroidSum += Double(x) * ld
                                liveWeightSum += ld
                            }
                            if rd > 30 {
                                refGlyphLit += 1
                                refCentroidSum += Double(x) * rd
                                refWeightSum += rd
                            }
                        }
                    }
                }
                let liveCx = liveWeightSum > 0 ? liveCentroidSum / liveWeightSum : 0
                let refCx = refWeightSum > 0 ? refCentroidSum / refWeightSum : 0
                print(String(format: "SHIMMER[%@ p=%.2f] defectBgMax=%d liveBgMax=%d leaked=%d lit(live=%d ref=%d) cx(live=%.1f ref=%.1f)",
                             mode, p, defectBgMax, bgMax, bgLeaked, liveGlyphLit, refGlyphLit, liveCx, refCx))

                XCTAssertEqual(bgLeaked, 0, "\(mode) p=\(p): shimmer leaked outside glyphs onto background (max=\(bgMax), px=\(bgLeaked))")
                XCTAssertLessThanOrEqual(bgMax, 2, "\(mode) p=\(p): background changed under shimmer (max=\(bgMax))")
                XCTAssertGreaterThan(liveGlyphLit, 40, "\(mode) p=\(p): live shimmer did not visibly illuminate glyphs")
                XCTAssertLessThan(abs(liveCx - refCx), 35.0, "\(mode) p=\(p): live band centroid \(liveCx) drifted too far from Canvas ref \(refCx)")
            }

            if let dir = exportDir {
                try stackVertically(strip, dark: dark).writePNG(to: dir.appendingPathComponent("shimmer_compare_\(mode).png"))
            }
        }
    }

    // MARK: - 2. MacLiveEqualizer bottom-anchoring & motion

    func testMacLiveEqualizerAnchoredAtBottom() throws {
        let size = CGSize(width: 44, height: 32)
        let view = ZStack {
            Self.darkBg
            MacLiveEqualizer(tint: Theme.running, height: 14)
        }
        let frames = try renderCARenderer(view, size: size, dark: true) { _, t0 in
            [t0, t0 + 0.18, t0 + 0.36, t0 + 0.54]
        }
        let bg = frames[0].pixel(2, 2)
        var bottoms: [Int] = []
        var tops: [Int] = []
        for f in frames {
            var minY = f.height, maxY = -1
            for y in 0..<f.height {
                for x in 0..<f.width {
                    let p = f.pixel(x, y)
                    if max(abs(p.r - bg.r), max(abs(p.g - bg.g), abs(p.b - bg.b))) > 20 {
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            tops.append(minY)
            bottoms.append(maxY)
        }
        print("EQUALIZER tops=\(tops) bottoms=\(bottoms)")
        XCTAssertEqual(Set(bottoms).count, 1, "Equalizer bars must stay anchored at the exact same bottom Y: \(bottoms)")
        XCTAssertGreaterThan(Set(tops).count, 1, "Equalizer bars must animate vertically across frames: \(tops)")
        if let dir = exportDir {
            try stackVertically(frames, dark: true).writePNG(to: dir.appendingPathComponent("equalizer_frames.png"))
        }
    }

    // MARK: - 3. ProjectGraphStage breathing ring/disc alignment & opacity breath (hero + compact)

    func testBreathingHeadCenteredAndAnimatingHeroAndCompact() throws {
        let savedSample = ProjectsModel.shared.forcesSample
        ProjectsModel.shared.forcesSample = true
        defer { ProjectsModel.shared.forcesSample = savedSample }

        let now = Date()
        let ago = { (m: Double) in (now.timeIntervalSince1970 - m * 60) * 1000 }
        let task = ProjectTask(
            id: "t1", title: "Running", agent: "claude", sessionId: "s1", earlier: [], status: .working,
            statusAt: ago(10), wait: nil, running: true, step: "Working", summary: nil, isolation: .shared,
            worktree: nil, handoff: nil, outputs: [], spans: [ProjectSpan(start: ago(20), end: nil)],
            stats: ProjectStats(turns: 1, tools: 4, activeMs: 600_000, files: 1, adds: 10, dels: 2, commits: 0, checksPassed: 0, checksFailed: 0),
            createdAt: ago(20), updatedAt: ago(1)
        )
        let project = Project(
            id: "p1", name: "Leash", tint: .indigo, agent: "claude", cwd: "/tmp", workspace: nil,
            coordinator: ProjectCoordinator(sessionId: "c1", since: ago(60), running: false, pending: 0, step: "", contextUsed: 0, contextSize: 0, crowded: false, earlier: [], error: nil),
            tasks: [task], counts: ProjectCounts(working: 1, waiting: 0, review: 0, done: 0),
            stats: task.stats, context: ProjectContextInfo(revision: 1, chars: 0, preview: "", updatedAt: nil, by: nil),
            reports: [], wakes: ProjectWakes(enabled: false, used: 0, limit: 0, held: false), createdAt: ago(60), updatedAt: ago(1)
        )

        let cases: [(String, DispatchGraphLayout.Metrics, CGSize)] = [
            ("hero", .hero, CGSize(width: 280, height: DispatchGraphLayout.Metrics.heroHeight(lanes: 1))),
            ("compact", .compact, CGSize(width: 280, height: DispatchGraphLayout.Metrics.compactHeight)),
        ]

        for (label, metrics, size) in cases {
            let cache = ProjectGraphCache()
            let view = ZStack {
                Self.darkBg
                ProjectGraphStage(project: project, metrics: metrics, cache: cache)
            }
            let halfPeriod = Double.pi / 2.4
            let frames = try renderCARenderer(view, size: size, dark: true) { root, t0 in
                // Sample across the breath cycle (fromValue=lo at beginTime, toValue=hi at beginTime + halfPeriod)
                let start = self.findAnimation(named: "leash.breath", in: root)?.beginTime ?? t0
                return [start, start + halfPeriod * 0.5, start + halfPeriod]
            }
            let layout = try XCTUnwrap(cache.layout)
            let b = try XCTUnwrap(layout.branches.first)
            let expectedX = b.head * 2
            let expectedY = b.y * 2

            // Measure centroid & cyan intensity around the head in the CARenderer output
            var intensities: [Double] = []
            var cx = 0.0, cy = 0.0
            let radiusPx = Int((metrics.headRadius + 4) * 2)
            for (i, f) in frames.enumerated() {
                var sumW = 0.0, sumX = 0.0, sumY = 0.0
                let x0 = max(0, Int(expectedX) - radiusPx), x1 = min(f.width - 1, Int(expectedX) + radiusPx)
                let y0 = max(0, Int(expectedY) - radiusPx), y1 = min(f.height - 1, Int(expectedY) + radiusPx)
                for y in y0...y1 {
                    for x in x0...x1 {
                        let p = f.pixel(x, y)
                        // Running ring/disc is cyan (high G & B relative to R)
                        let cyan = Double(max(0, min(p.g, p.b) - p.r))
                        if cyan > 25 {
                            sumW += cyan
                            sumX += Double(x) * cyan
                            sumY += Double(y) * cyan
                        }
                    }
                }
                XCTAssertGreaterThan(sumW, 500, "\(label) frame \(i): breathing head not found at expected head position")
                intensities.append(sumW)
                if i == 0 { cx = sumX / sumW; cy = sumY / sumW }
            }
            let dx = abs(cx - expectedX) / 2.0
            let dy = abs(cy - expectedY) / 2.0
            let spread = (intensities.max()! - intensities.min()!) / intensities.max()!
            print(String(format: "BREATH[%@] expected=(%.1f,%.1f) actual=(%.1f,%.1f) err=(%.2f,%.2f)pt spread=%.3f",
                         label, b.head, b.y, cx / 2, cy / 2, dx, dy, spread))
            XCTAssertLessThan(dx, 0.75, "\(label) breathing head X misaligned by \(dx)pt")
            XCTAssertLessThan(dy, 0.75, "\(label) breathing head Y misaligned by \(dy)pt")
            XCTAssertGreaterThan(spread, 0.04, "\(label) breathing head opacity did not animate across half-period")
            if let dir = exportDir {
                // Save composite (static Canvas via cacheDisplay + live breathing layer note) and live CARenderer strip
                try stackVertically(frames, dark: true).writePNG(to: dir.appendingPathComponent("breath_\(label)_frames.png"))
            }
        }
    }

    // MARK: - 4. OrbitLiveBeacon centered & pulsing

    func testOrbitLiveBeaconCenteredAndPulsing() throws {
        let size = CGSize(width: 40, height: 40)
        let view = ZStack {
            Self.darkBg
            OrbitLiveBeacon(size: 6)
        }
        let frames = try renderCARenderer(view, size: size, dark: true) { _, t0 in
            [t0, t0 + Shimmer.period * 0.25, t0 + Shimmer.period * 0.5]
        }
        let bg = frames[0].pixel(2, 2)
        var areas: [Int] = []
        for (i, f) in frames.enumerated() {
            var sumX = 0.0, sumY = 0.0, count = 0
            for y in 0..<f.height {
                for x in 0..<f.width {
                    let p = f.pixel(x, y)
                    if max(abs(p.r - bg.r), max(abs(p.g - bg.g), abs(p.b - bg.b))) > 10 {
                        sumX += Double(x); sumY += Double(y); count += 1
                    }
                }
            }
            XCTAssertGreaterThan(count, 20, "Beacon frame \(i) blank")
            let cx = sumX / Double(count) / 2.0
            let cy = sumY / Double(count) / 2.0
            XCTAssertLessThan(abs(cx - size.width / 2), 0.75, "Beacon X off-center: \(cx)")
            XCTAssertLessThan(abs(cy - size.height / 2), 0.75, "Beacon Y off-center: \(cy)")
            areas.append(count)
        }
        print("BEACON areas=\(areas)")
        XCTAssertGreaterThan(Set(areas).count, 1, "Beacon did not pulse across frames: \(areas)")
        if let dir = exportDir {
            try stackVertically(frames, dark: true).writePNG(to: dir.appendingPathComponent("beacon_frames.png"))
        }
    }
}
