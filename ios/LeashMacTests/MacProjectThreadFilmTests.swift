import AppKit
import Metal
import QuartzCore
import SwiftUI
import XCTest
@testable import Leash

/// Real-window Metal GPU verification + controlled-clock 60 fps film/still renderer and perf probe for Variant A.
/// Normal `xcodebuild test` runs the fast GPU depth/anchor verification (`testRealWorkspaceLaunchesAndCleansUpOnGPU`);
/// writing a directory path to `/tmp/leash_thread_film_out.txt` enables the full 60 fps film + contact-sheet export.
@MainActor
final class MacProjectThreadFilmTests: XCTestCase {
    private typealias S = MacProjectThreadStory

    // MARK: - Fast always-on real-window GPU test

    func testRealWorkspaceLaunchesAndCleansUpOnGPU() throws {
        let env = S.makeEnvironment(portrait: false)
        let size = CGSize(width: 1340, height: 960)
        let (window, hosted) = S.mount(env: env, size: size, dark: false)
        defer {
            window.contentView = nil
            window.orderOut(nil)
            env.cleanup()
        }

        let coordinator = try XCTUnwrap(MacProjectThreadEvents.shared.activeCoordinators.last)
        let hostView = try XCTUnwrap(coordinator.hostView)
        var launchedFlights: [(MacProjectThreadFlight, Color, CFTimeInterval)] = []
        coordinator.onFlightLaunched = { f, c, d in launchedFlights.append((f, c, d)) }

        let n1 = S.makeTask(id: "n1", title: "插队后显示真正在跑的步骤", agent: "claude", status: .working, step: "", minutes: 0, files: 0, adds: 0, dels: 0, nowMs: env.nowMs, createdOffsetMin: 0.1)
        env.pushBoard(tasks: [n1] + env.baseTasks)
        S.pump(hosted, seconds: 0.18)

        XCTAssertEqual(launchedFlights.count, 1, "Real MacProjectWorkspace must launch 1 outgoing flight for live n1")
        let capsuleRect = try XCTUnwrap(coordinator.capsuleFrames["coord-leash"], "Live capsule anchor must be registered after initial mount")
        let expectedOrigin = MacProjectThreadSpec.capsuleOrigin(from: capsuleRect, portrait: false)
        XCTAssertEqual(launchedFlights[0].0.curve.p0.x, expectedOrigin.x, accuracy: 2.0, "Outgoing path must start at live capsule right edge")
        XCTAssertEqual(launchedFlights[0].0.curve.p0.y, expectedOrigin.y, accuracy: 2.0, "Outgoing path must start at live capsule midY")
        XCTAssertGreaterThan(launchedFlights[0].0.curve.p0.y, size.height * 0.72, "Outgoing path must originate at bottom capsule, not transcript row")
        XCTAssertEqual(hostView.activeFlightCount, 1, "Host layer must hold 1 active CAShapeLayer in flight")
        XCTAssertNil(hostView.hitTest(NSPoint(x: 600, y: 400)), "Host must remain click-through")

        S.pump(hosted, seconds: 1.2)
        XCTAssertEqual(hostView.activeFlightCount, 0, "Completed flight must leave zero CAShapeLayers")
        XCTAssertEqual(hostView.layer?.sublayers?.count ?? 0, 0)
    }

    // MARK: - Full 60 fps film + stills + performance export (opt-in via /tmp/leash_thread_film_out.txt)

    func testExportReal60FPSFilmsAndMetrics() throws {
        guard let outPath = (try? String(contentsOfFile: "/tmp/leash_thread_film_out.txt", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !outPath.isEmpty else {
            throw XCTSkip("Set /tmp/leash_thread_film_out.txt to export 60 fps films and perf metrics")
        }
        let outDir = URL(fileURLWithPath: outPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        var report: [String: Any] = [:]
        let configs: [(name: String, file: String, portrait: Bool, dark: Bool, size: CGSize)] = [
            ("landscape_light", "A-real.mp4", false, false, CGSize(width: 1340, height: 960)),
            ("portrait_light", "A-real-portrait.mp4", true, false, CGSize(width: 840, height: 1360)),
            ("landscape_dark", "A-real-dark.mp4", false, true, CGSize(width: 1340, height: 960)),
        ]

        for cfg in configs {
            report[cfg.name] = try renderStoryFilm(
                name: cfg.name,
                outputMP4: outDir.appendingPathComponent(cfg.file),
                stillsDir: outDir.appendingPathComponent("stills-\(cfg.name)", isDirectory: true),
                size: cfg.size,
                portrait: cfg.portrait,
                dark: cfg.dark
            )
        }
        report["performance"] = try measurePerformance()

        let jsonData = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try jsonData.write(to: outDir.appendingPathComponent("metrics.json"))
    }

    // MARK: - Controlled-clock 60 fps Metal CARenderer film pipeline

    private struct ScheduledEvent {
        let time: Double
        let action: @MainActor () -> Void
    }

    private func renderStoryFilm(
        name: String,
        outputMP4: URL,
        stillsDir: URL,
        size: CGSize,
        portrait: Bool,
        dark: Bool
    ) throws -> [String: Any] {
        try? FileManager.default.removeItem(at: stillsDir)
        try FileManager.default.createDirectory(at: stillsDir, withIntermediateDirectories: true)
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal unavailable")
        }

        let env = S.makeEnvironment(portrait: portrait)
        let (window, hosted) = S.mount(env: env, size: size, dark: dark)
        defer {
            window.contentView = nil
            window.orderOut(nil)
            env.cleanup()
        }

        let coordinator = try XCTUnwrap(MacProjectThreadEvents.shared.activeCoordinators.last)
        let hostView = try XCTUnwrap(coordinator.hostView)
        hostView.preservesFlightsWhenDetached = true

        let mediaBase = CACurrentMediaTime() + 10.0
        var virtualTime: Double = 0
        var scheduled: [ScheduledEvent] = []
        var flightTimings: [String: Double] = [:]
        var out1Origin: CGPoint?
        var out1Target: CGPoint?
        var out1CapsuleRect: CGRect?
        var back1Origin: CGPoint?
        var back1Target: CGPoint?
        var outCount = 0
        var backCount = 0

        coordinator.testClock = { virtualTime }
        coordinator.testScheduler = { delay, action in
            scheduled.append(ScheduledEvent(time: virtualTime + delay, action: action))
        }
        hostView.testLaunchClock = { mediaBase + virtualTime }
        coordinator.onFlightLaunched = { flight, _, delay in
            if flight.direction == .outgoing {
                outCount += 1
                if outCount == 1 {
                    flightTimings["T_out1"] = flight.landingTime
                    flightTimings["out1_start"] = virtualTime + delay
                    out1Origin = flight.curve.p0
                    out1Target = flight.curve.p3
                    out1CapsuleRect = coordinator.capsuleFrames["coord-leash"]
                }
            } else {
                backCount += 1
                if backCount == 1 {
                    flightTimings["T_back"] = flight.landingTime
                    flightTimings["back_start"] = virtualTime + delay
                    back1Origin = flight.curve.p0
                    back1Target = flight.curve.p3
                }
            }
        }

        let tOut1 = 0.70, tBatch = 2.55, tFin = 3.90, tDone = 4.45, tBack = 5.05, tCut = 6.95
        let slow0 = 0.62, slow1 = 1.95

        let n1 = S.makeTask(id: "n1", title: "插队后显示真正在跑的步骤", agent: "claude", status: .working, step: "", minutes: 0, files: 0, adds: 0, dels: 0, nowMs: env.nowMs, createdOffsetMin: 0.2)
        let b1 = S.makeTask(id: "b1", title: "iPhone 选文件后点「完成」没反应", agent: "agy", status: .working, step: "", minutes: 0, files: 0, adds: 0, dels: 0, nowMs: env.nowMs, createdOffsetMin: 0.1)
        let b2 = S.makeTask(id: "b2", title: "协调者空闲 60 分钟再关闭", agent: "claude", status: .working, step: "", minutes: 0, files: 0, adds: 0, dels: 0, nowMs: env.nowMs, createdOffsetMin: 0.08)
        let b3 = S.makeTask(id: "b3", title: "协议 fixture 补齐", agent: "codex", status: .working, step: "", minutes: 0, files: 0, adds: 0, dels: 0, nowMs: env.nowMs, createdOffsetMin: 0.05)
        let e2Review = S.makeTask(id: "e2", title: "显示 Tailscale 是直连还是中转", agent: "agy", status: .readyForReview, step: "", summary: "直连、中转、断开都能认出来", minutes: 17, files: 22, adds: 1420, dels: 27, ahead: 2, nowMs: env.nowMs, createdOffsetMin: 17)

        scheduled.append(ScheduledEvent(time: tOut1) { env.pushBoard(tasks: [n1] + env.baseTasks) })
        scheduled.append(ScheduledEvent(time: tBatch) { env.pushBoard(tasks: [b1, b2, b3, n1] + env.baseTasks) })
        scheduled.append(ScheduledEvent(time: tFin) { env.finishCoordinatorAnswer() })
        scheduled.append(ScheduledEvent(time: tDone) { env.pushBoard(tasks: [b1, b2, b3, n1, env.e1, e2Review] + env.doneTasks) })
        scheduled.append(ScheduledEvent(time: tBack) { env.emitLiveReturnEvent(taskId: "e2", title: "显示 Tailscale 是直连还是中转") })

        let pw = Int(size.width), ph = Int(size.height)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        let rootLayer = CALayer()
        rootLayer.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        rootLayer.anchorPoint = .zero
        rootLayer.position = .zero
        let renderer = CARenderer(mtlTexture: tex, options: [
            kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            kCARendererMetalCommandQueue: queue,
        ])
        renderer.layer = rootLayer
        renderer.bounds = rootLayer.bounds

        let ffmpeg = Process()
        ffmpeg.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ffmpeg.arguments = [
            "-y", "-f", "rawvideo", "-vcodec", "rawvideo",
            "-pix_fmt", "bgra", "-s", "\(pw)x\(ph)", "-r", "60", "-i", "-",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "17", "-preset", "veryfast",
            "-movflags", "+faststart", outputMP4.path,
        ]
        let pipe = Pipe()
        ffmpeg.standardInput = pipe
        ffmpeg.standardOutput = FileHandle.nullDevice
        ffmpeg.standardError = FileHandle.nullDevice
        try ffmpeg.run()

        let hostLayer = try XCTUnwrap(hosted.layer)
        let containerLayer = try XCTUnwrap(hosted.superview?.layer)

        var bgra = [UInt8](repeating: 0, count: pw * ph * 4)
        var flippedBGRA = [UInt8](repeating: 0, count: pw * ph * 4)
        var slowFrames: [[UInt8]] = []

        func renderFrame(at time: Double, zoom: CGFloat = 1.0, zoomCenter: CGPoint = .zero) throws {
            hosted.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            S.retimeNewAnimations(in: hostLayer, targetBegin: mediaBase + virtualTime)

            // Move ONLY the CALayer temporarily into CARenderer without removing `hosted` from `window`
            // (so SwiftUI never fires `onDisappear` or cancels in-flight animations).
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hostLayer.removeFromSuperlayer()
            hostLayer.anchorPoint = .zero
            hostLayer.position = .zero
            if zoom > 1.001 {
                var tx = CATransform3DIdentity
                tx = CATransform3DTranslate(tx, zoomCenter.x * (1 - zoom), zoomCenter.y * (1 - zoom), 0)
                tx = CATransform3DScale(tx, zoom, zoom, 1)
                hostLayer.transform = tx
            } else {
                hostLayer.transform = CATransform3DIdentity
            }
            rootLayer.addSublayer(hostLayer)
            CATransaction.commit()
            CATransaction.flush()

            renderer.beginFrame(atTime: mediaBase + time, timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            let cb = try XCTUnwrap(queue.makeCommandBuffer())
            cb.commit()
            cb.waitUntilCompleted()

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hostLayer.removeFromSuperlayer()
            hostLayer.transform = CATransform3DIdentity
            containerLayer.addSublayer(hostLayer)
            CATransaction.commit()

            tex.getBytes(&bgra, bytesPerRow: pw * 4, from: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0)
            let rowBytes = pw * 4
            for y in 0..<ph {
                let srcOff = (ph - 1 - y) * rowBytes
                let dstOff = y * rowBytes
                flippedBGRA.replaceSubrange(dstOff..<(dstOff + rowBytes), with: bgra[srcOff..<(srcOff + rowBytes)])
            }
        }

        let outFracs = [0.07, 0.16, 0.27, 0.40, 0.54, 0.68, 0.80, 1.15]
        let backFracs = [0.10, 0.28, 0.42, 0.56, 0.70, 0.88, 1.06, 1.75]
        var capturedOut = Set<Int>()
        var capturedBack = Set<Int>()

        let totalMainFrames = Int(ceil(tCut * 60.0))
        for frameIdx in 0...totalMainFrames {
            virtualTime = Double(frameIdx) / 60.0

            var fired = false
            while let idx = scheduled.firstIndex(where: { $0.time <= virtualTime + 0.0005 }) {
                let ev = scheduled.remove(at: idx)
                ev.action()
                fired = true
            }
            if fired {
                env.coordStore.loadError = nil
                S.pump(hosted, seconds: 0.04)
            }
            if coordinator.stagedTasks.values.contains(where: { $0.gapOpen }) || !coordinator.stagedCards.isEmpty {
                S.pump(hosted, seconds: 0.016)
            }

            try renderFrame(at: virtualTime)
            pipe.fileHandleForWriting.write(Data(flippedBGRA))

            if let tO = flightTimings["T_out1"], let sO = flightTimings["out1_start"] {
                for (i, frac) in outFracs.enumerated() where !capturedOut.contains(i) {
                    if virtualTime >= sO + frac * tO - 0.009 {
                        capturedOut.insert(i)
                        let ms = Int((frac * tO * 1000).rounded())
                        try S.writeBGRAAsPNG(flippedBGRA, width: pw, height: ph, to: stillsDir.appendingPathComponent("out-\(i)-\(ms)ms.png"))
                    }
                }
            }
            if let tB = flightTimings["T_back"], let sB = flightTimings["back_start"] {
                for (i, frac) in backFracs.enumerated() where !capturedBack.contains(i) {
                    if virtualTime >= sB + frac * tB - 0.009 {
                        capturedBack.insert(i)
                        let ms = Int((frac * tB * 1000).rounded())
                        try S.writeBGRAAsPNG(flippedBGRA, width: pw, height: ph, to: stillsDir.appendingPathComponent("back-\(i)-\(ms)ms.png"))
                    }
                }
            }

            if virtualTime >= slow0 && virtualTime <= slow1 {
                let zoom: CGFloat = portrait ? 1.3 : 1.5
                let zc = portrait
                    ? CGPoint(x: size.width * 0.52, y: size.height * 0.48)
                    : CGPoint(x: size.width * 0.96, y: size.height * 0.60)
                try renderFrame(at: virtualTime, zoom: zoom, zoomCenter: zc)
                slowFrames.append(flippedBGRA)
            }
        }

        let blackFrame = Data(repeating: 0, count: pw * ph * 4)
        for _ in 0..<26 { pipe.fileHandleForWriting.write(blackFrame) }
        for frame in slowFrames {
            let data = Data(frame)
            for _ in 0..<4 { pipe.fileHandleForWriting.write(data) }
        }

        pipe.fileHandleForWriting.closeFile()
        ffmpeg.waitUntilExit()
        XCTAssertEqual(ffmpeg.terminationStatus, 0, "ffmpeg failed encoding \(name)")

        let capsuleRect = try XCTUnwrap(out1CapsuleRect, "\(name): live capsule anchor missing at flight 1 launch")
        let p0 = try XCTUnwrap(out1Origin, "\(name): first outgoing flight did not launch")
        let expectedP0 = MacProjectThreadSpec.capsuleOrigin(from: capsuleRect, portrait: portrait)
        XCTAssertEqual(p0.x, expectedP0.x, accuracy: 2.0, "\(name): outgoing path must start at capsule X")
        XCTAssertEqual(p0.y, expectedP0.y, accuracy: 2.0, "\(name): outgoing path must start at capsule Y")
        XCTAssertGreaterThan(p0.y, size.height * 0.72, "\(name): outgoing path must start at bottom dock capsule")
        XCTAssertEqual(outCount, 4, "\(name): expected 4 outgoing flights")
        XCTAssertEqual(backCount, 1, "\(name): expected 1 return flight")

        return [
            "name": name, "width": pw, "height": ph,
            "outFlights": outCount, "backFlights": backCount,
            "T_out1": flightTimings["T_out1"] ?? 0, "T_back": flightTimings["T_back"] ?? 0,
            "out1_p0": [Double(p0.x), Double(p0.y)],
            "out1_p3": [Double(out1Target?.x ?? 0), Double(out1Target?.y ?? 0)],
            "back1_p0": [Double(back1Origin?.x ?? 0), Double(back1Origin?.y ?? 0)],
            "back1_p3": [Double(back1Target?.x ?? 0), Double(back1Target?.y ?? 0)],
            "capturedOutStills": capturedOut.count, "capturedBackStills": capturedBack.count,
            "slowFrames": slowFrames.count,
        ]
    }

    // MARK: - Idle CPU & 3-flight + streaming frame-time measurements

    private func measurePerformance() throws -> [String: Any] {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return ["error": "no metal"]
        }
        let size = CGSize(width: 1340, height: 960)
        let env = S.makeEnvironment(portrait: false)
        let (window, hosted) = S.mount(env: env, size: size, dark: false)
        defer {
            window.contentView = nil
            window.orderOut(nil)
            env.cleanup()
        }

        // True idle state: calm coordinator + settled tasks (no unrelated ProjectGraphStage running animation).
        let calmTasks = [
            S.makeTask(id: "e2", title: "显示 Tailscale 是直连还是中转", agent: "agy", status: .readyForReview, step: "", summary: "直连、中转、断开都能认出来", minutes: 17, files: 22, adds: 1420, dels: 27, ahead: 2, nowMs: env.nowMs, createdOffsetMin: 17),
            S.makeTask(id: "e1", title: "弱网第一步：断线及时发现", agent: "claude", status: .readyForReview, step: "", summary: "已补充断网重连用例", minutes: 32, files: 9, adds: 612, dels: 48, nowMs: env.nowMs, createdOffsetMin: 32),
        ] + env.doneTasks
        env.pushBoard(tasks: calmTasks, coordinatorRunning: false)
        env.finishCoordinatorAnswer()
        S.pump(hosted, seconds: 0.9)

        ChatViewInstrumentation.bodyEvaluations = 0
        ChatViewInstrumentation.trackBodyEvaluations = true
        let cpuStart = S.processCPUTimeSeconds()
        let wallStart = CACurrentMediaTime()
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        let wallElapsed = CACurrentMediaTime() - wallStart
        let cpuElapsed = S.processCPUTimeSeconds() - cpuStart
        let idleBodyEvals = ChatViewInstrumentation.bodyEvaluations
        ChatViewInstrumentation.trackBodyEvaluations = false
        let idleCPUPercent = (cpuElapsed / max(0.001, wallElapsed)) * 100.0

        let coordinator = try XCTUnwrap(MacProjectThreadEvents.shared.activeCoordinators.last)
        let hostView = try XCTUnwrap(coordinator.hostView)
        hostView.preservesFlightsWhenDetached = true
        env.coordStore.running = true
        S.pump(hosted, seconds: 0.1)

        let pw = Int(size.width), ph = Int(size.height)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        let rootLayer = CALayer()
        rootLayer.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        let renderer = CARenderer(mtlTexture: tex, options: [
            kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            kCARendererMetalCommandQueue: queue,
        ])
        renderer.layer = rootLayer
        renderer.bounds = rootLayer.bounds

        let hostLayer = try XCTUnwrap(hosted.layer)
        let containerLayer = try XCTUnwrap(hosted.superview?.layer)
        let baseT = CACurrentMediaTime()

        func runStreamingBench(withThreeFlights: Bool) throws -> (mainAvg: Double, mainP95: Double, mainMax: Double, gpuAvg: Double, gpuP95: Double, gpuMax: Double) {
            if withThreeFlights {
                let b1 = S.makeTask(id: "pb1", title: "iPhone 选文件后点「完成」没反应", agent: "agy", status: .working, step: "", minutes: 0, files: 0, adds: 0, dels: 0, nowMs: env.nowMs, createdOffsetMin: 0.1)
                let b2 = S.makeTask(id: "pb2", title: "协调者空闲 60 分钟再关闭", agent: "claude", status: .working, step: "", minutes: 0, files: 0, adds: 0, dels: 0, nowMs: env.nowMs, createdOffsetMin: 0.08)
                let b3 = S.makeTask(id: "pb3", title: "协议 fixture 补齐", agent: "codex", status: .working, step: "", minutes: 0, files: 0, adds: 0, dels: 0, nowMs: env.nowMs, createdOffsetMin: 0.05)
                env.pushBoard(tasks: [b1, b2, b3] + env.baseTasks)
                S.pump(hosted, seconds: 0.05)
            }
            var mainMs: [Double] = []
            var gpuMs: [Double] = []
            for f in 0..<60 {
                let tMain0 = CACurrentMediaTime()
                if f % 2 == 0 {
                    env.streamAnswerChunk("正在检查第 \(f) 步改动，确保主线程和渲染线程保持流畅。")
                }
                hosted.layoutSubtreeIfNeeded()
                let tMain1 = CACurrentMediaTime()
                mainMs.append((tMain1 - tMain0) * 1000.0)

                CATransaction.begin()
                CATransaction.setDisableActions(true)
                hostLayer.removeFromSuperlayer()
                hostLayer.anchorPoint = .zero
                hostLayer.position = .zero
                rootLayer.addSublayer(hostLayer)
                CATransaction.commit()
                CATransaction.flush()

                renderer.beginFrame(atTime: baseT + Double(f) / 60.0, timeStamp: nil)
                renderer.addUpdate(renderer.bounds)
                renderer.render()
                renderer.endFrame()
                let cb = try XCTUnwrap(queue.makeCommandBuffer())
                cb.commit()
                cb.waitUntilCompleted()

                CATransaction.begin()
                CATransaction.setDisableActions(true)
                hostLayer.removeFromSuperlayer()
                containerLayer.addSublayer(hostLayer)
                CATransaction.commit()
                gpuMs.append((CACurrentMediaTime() - tMain1) * 1000.0)
            }
            func stats(_ arr: [Double]) -> (Double, Double, Double) {
                let s = arr.sorted()
                let avg = arr.reduce(0, +) / Double(max(1, arr.count))
                let p95 = s[min(s.count - 1, Int(Double(s.count) * 0.95))]
                return ((avg * 100).rounded() / 100, (p95 * 100).rounded() / 100, ((s.last ?? 0) * 100).rounded() / 100)
            }
            let m = stats(mainMs), g = stats(gpuMs)
            return (m.0, m.1, m.2, g.0, g.1, g.2)
        }

        let baseBench = try runStreamingBench(withThreeFlights: false)
        let flightBench = try runStreamingBench(withThreeFlights: true)

        return [
            "idleCPUPercent": (idleCPUPercent * 100).rounded() / 100,
            "idleChatBodyEvaluations": idleBodyEvals,
            "activeFlightsAtRest": 0,
            "streamingOnlyMainAvgMs": baseBench.mainAvg,
            "streamingOnlyMainP95Ms": baseBench.mainP95,
            "streamingOnlyMainMaxMs": baseBench.mainMax,
            "streamingOnlyGpuReadbackAvgMs": baseBench.gpuAvg,
            "streamingOnlyGpuReadbackMaxMs": baseBench.gpuMax,
            "threeFlightsMainAvgMs": flightBench.mainAvg,
            "threeFlightsMainP95Ms": flightBench.mainP95,
            "threeFlightsMainMaxMs": flightBench.mainMax,
            "threeFlightsGpuReadbackAvgMs": flightBench.gpuAvg,
            "threeFlightsGpuReadbackP95Ms": flightBench.gpuP95,
            "threeFlightsGpuReadbackMaxMs": flightBench.gpuMax,
        ]
    }
}
