import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import Leash

/// Pure geometry, selection, axis stepping, non-crossing invariants, and gradient stops for the V4 dispatch graph.
@MainActor
final class DispatchGraphLayoutTests: XCTestCase {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }()

    /// Fixed 2026-12-24 22:30 Asia/Shanghai for deterministic round-clock assertions.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 22, minute: 30))!
    }

    private let phoneSize = CGSize(width: 333, height: 129)
    private let macSize = CGSize(width: 710, height: 129)

    private func at(_ minutesAgo: Double) -> Double { (now.timeIntervalSince1970 - minutesAgo * 60) * 1000 }

    private func task(_ id: String, _ status: ProjectTaskStatus, created: Double, since: Double,
                      spans: [(Double, Double?)] = [], reason: ProjectWaitReason = .permission,
                      agent: String = "claude", earlier: [(String, Double, Double)] = []) -> ProjectTask {
        let actualSpans = spans.isEmpty ? [(created, status == .working ? nil : since)] : spans
        let past = earlier.enumerated().map { ProjectPastSession(agent: $0.element.0, sessionId: "s-\(id)-p\($0.offset)", since: at($0.element.1), until: at($0.element.2)) }
        return ProjectTask(
            id: id, title: id, agent: agent, sessionId: "s-" + id, earlier: past, status: status, statusAt: at(since),
            wait: status == .waitingOnYou ? ProjectTaskWait(reason: reason, at: at(since), requestKey: nil, detail: nil) : nil,
            running: status == .working, step: "", summary: nil, isolation: .shared, worktree: nil, handoff: nil, outputs: [],
            spans: actualSpans.map { ProjectSpan(start: at($0.0), end: $0.1.map(at)) },
            stats: ProjectStats(turns: 0, tools: 0, activeMs: 0, files: 0, adds: 0, dels: 0, commits: 0, checksPassed: 0, checksFailed: 0),
            createdAt: at(created), updatedAt: at(since)
        )
    }

    private func layout(_ tasks: [ProjectTask], size: CGSize? = nil, metrics: DispatchGraphLayout.Metrics = .hero,
                        at date: Date? = nil) -> DispatchGraphLayout {
        let sz = size ?? CGSize(width: phoneSize.width,
                                height: metrics.hasTicks ? DispatchGraphLayout.Metrics.heroHeight(lanes: min(metrics.maxLanes, tasks.filter { $0.status != .done }.count)) : DispatchGraphLayout.Metrics.compactHeight)
        return DispatchGraphLayout.make(tasks: tasks, now: date ?? now, size: sz, metrics: metrics, calendar: calendar)
    }

    private func branch(_ id: String, in l: DispatchGraphLayout) throws -> DispatchGraphLayout.Branch {
        try XCTUnwrap(l.branches.first { $0.id == id })
    }

    /// Verifies that for every pair of rising open strands (older on higher lane vs newer on lower lane),
    /// the older curve stays strictly left of the newer curve at every shared height `y ∈ [y_lower, trunkY]`.
    private func assertNoOpenCrossings(_ l: DispatchGraphLayout, file: StaticString = #filePath, line: UInt = #line) {
        let rising = l.branches.filter { !$0.entersAtEdge }.sorted { $0.lane < $1.lane }
        guard rising.count >= 2 else { return }

        func xAt(branch b: DispatchGraphLayout.Branch, targetY: CGFloat) -> CGFloat {
            if targetY <= b.y { return b.land }
            var lo: CGFloat = 0, hi: CGFloat = 1
            for _ in 0..<24 {
                let mid = (lo + hi) * 0.5
                if b.curvePoint(t: mid, trunkY: l.trunkY).y > targetY { lo = mid } else { hi = mid }
            }
            return b.curvePoint(t: (lo + hi) * 0.5, trunkY: l.trunkY).x
        }

        for i in 0..<(rising.count - 1) {
            let lower = rising[i]
            let upper = rising[i + 1]
            XCTAssertLessThan(upper.fork, lower.fork + 1e-4, "upper \(upper.id) fork must stay left of lower \(lower.id)", file: file, line: line)
            for step in 1...16 {
                let frac = CGFloat(step) / 16
                let sampleY = l.trunkY - (l.trunkY - lower.y) * frac
                let xu = xAt(branch: upper, targetY: sampleY)
                let xl = xAt(branch: lower, targetY: sampleY)
                XCTAssertLessThan(xu, xl + 0.5, "strands \(upper.id) and \(lower.id) crossed at y=\(sampleY)", file: file, line: line)
            }
        }
    }

    // MARK: - Purity & selection

    func testLayoutIsPureAndDeterministic() {
        let tasks = [
            task("a", .done, created: 400, since: 320),
            task("b", .waitingOnYou, created: 90, since: 12),
            task("c", .working, created: 40, since: 5),
        ]
        XCTAssertEqual(layout(tasks), layout(tasks))
    }

    func testAtMostSixStrandsChosenByPriorityAndOrderedNewestNearestTrunk() {
        // 8 open tasks: 2 waiting, 5 working, 1 readyForReview -> keeps 2 waiting + 4 newest working (6 total, 2 hidden).
        let tasks = [
            task("r1", .readyForReview, created: 44, since: 10),
            task("w1", .waitingOnYou, created: 40, since: 16, reason: .decision),
            task("runOld", .working, created: 36, since: 12),
            task("run1", .working, created: 31, since: 10),
            task("w2", .waitingOnYou, created: 25, since: 8, reason: .permission),
            task("run2", .working, created: 21, since: 21),
            task("run3", .working, created: 15, since: 15),
            task("run4", .working, created: 8, since: 8),
        ]
        let l = layout(tasks)
        XCTAssertEqual(l.lanes, 6)
        XCTAssertEqual(l.hidden, 2)
        // Expected kept set: w1, w2 (both waiting) + run1, run2, run3, run4 (4 newest working); ordered newest -> oldest!
        XCTAssertEqual(l.branches.map(\.id), ["run4", "run3", "run2", "w2", "run1", "w1"])
        XCTAssertEqual(l.branches.map(\.lane), [0, 1, 2, 3, 4, 5])
        // Newest is lowest (largest Y, nearest trunk); oldest is highest (smallest Y).
        for (a, b) in zip(l.branches, l.branches.dropFirst()) {
            XCTAssertGreaterThan(a.y, b.y)
            XCTAssertEqual(a.y - b.y, l.metrics.lanePitch, accuracy: 1e-6)
        }
        assertNoOpenCrossings(l)
    }

    // MARK: - Cases B, C, D & random fuzz non-crossing

    func testCasesBCDHaveNoCrossingsAndKeepHeadClearance() throws {
        // Case B: 1 task from 7h ago resumed 42m ago + 1 task 28m ago -> old task enters from left edge!
        let caseB = [
            task("b1", .waitingOnYou, created: 420, since: 18, spans: [(420, 395), (42, 18)]),
            task("b2", .working, created: 28, since: 28),
        ]
        let lb = layout(caseB)
        XCTAssertTrue(try branch("b1", in: lb).entersAtEdge)
        XCTAssertFalse(try branch("b2", in: lb).entersAtEdge)
        assertNoOpenCrossings(lb)

        // Case C: 5 earlier done + 5 open (including a 4-minute short wait)
        let caseC = [
            task("c1", .done, created: 1120, since: 980),
            task("c2", .done, created: 900, since: 820),
            task("c3", .done, created: 640, since: 540),
            task("c4", .done, created: 430, since: 320),
            task("c5", .done, created: 245, since: 155),
            task("c6", .readyForReview, created: 138, since: 24, spans: [(138, 95), (68, 24)]),
            task("c7", .waitingOnYou, created: 110, since: 12, spans: [(110, 72), (45, 12)], reason: .decision),
            task("c8", .waitingOnYou, created: 78, since: 4, spans: [(78, 48), (26, 4)], reason: .permission),
            task("c9", .working, created: 96, since: 9, spans: [(96, 71), (60, 34), (9, nil)]),
            task("c10", .working, created: 19, since: 19),
        ]
        let lc = layout(caseC)
        XCTAssertNotNil(lc.axis.splitMs, "earlier done marks trigger honest Earlier compression")
        XCTAssertTrue(lc.ticks.contains { $0.kind == .earlier })
        XCTAssertEqual(lc.doneMarks.reduce(0) { $0 + $1.count }, 5)
        // Short wait (4m) still keeps room for the right-edge hand icon and stays clear of neighbours
        let c8 = try branch("c8", in: lc)
        XCTAssertLessThanOrEqual(c8.head, lc.axis.x1 - lc.metrics.headRadius - 14)
        // Forks right of 20:00 stay separated
        let c6 = try branch("c6", in: lc), c7 = try branch("c7", in: lc), c9 = try branch("c9", in: lc)
        XCTAssertGreaterThanOrEqual(c7.fork - c6.fork, 16)
        XCTAssertGreaterThanOrEqual(c9.fork - c7.fork, 16)
        assertNoOpenCrossings(lc)

        // Case D on both iPhone and Mac widths
        let caseD: [ProjectTask] = (0..<8).map { i in
            let st: ProjectTaskStatus = (i == 1 || i == 4) ? .waitingOnYou : .working
            return task("d\(i)", st, created: Double(44 - i * 5), since: Double(16 - min(14, i * 2)))
        }
        for sz in [phoneSize, macSize] {
            let ld = layout(caseD, size: sz)
            XCTAssertEqual(ld.lanes, 6)
            XCTAssertLessThanOrEqual(ld.trunkY, 120, "plot with 6 strands stays <= 120 pt")
            assertNoOpenCrossings(ld)
        }
    }

    func testRandomOverlappingBoardsNeverCross() {
        var rng = UInt64(0x5EED_C0DE)
        func nextDouble() -> Double {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double((rng >> 33) & 0xFFFF) / Double(0xFFFF)
        }
        let statuses: [ProjectTaskStatus] = [.working, .waitingOnYou, .readyForReview, .done]
        for seed in 0..<40 {
            let count = 2 + (seed % 10)
            let tasks: [ProjectTask] = (0..<count).map { i in
                let st = statuses[Int(nextDouble() * Double(statuses.count)) % statuses.count]
                let created = nextDouble() * 180
                let since = nextDouble() * created
                return task("r\(seed)-\(i)", st, created: created, since: since)
            }
            for metrics in [DispatchGraphLayout.Metrics.hero, .compact] {
                assertNoOpenCrossings(layout(tasks, metrics: metrics))
            }
        }
    }

    // MARK: - Gradient stops & true-start brightening

    func testStopsFadeInAtForkAndReachFullStrengthAtTrueStart() throws {
        let t = task("w", .working, created: 3, since: 3, spans: [(3, nil)])
        let l = layout([t])
        let b = try branch("w", in: l)
        let stops = ProjectGraphPainter.makeStops(task: t, branch: b, axis: l.axis, dark: true, highContrast: false, dimmed: false, selected: false)
        XCTAssertGreaterThan(stops.count, 10)
        // First stop at fork is transparent (6 pt fork fade-in prevents 1px trunk thickening)
        XCTAssertEqual(stops.first?.location ?? -1, 0, accuracy: 1e-6)
        // Last stop reaches full agent colour
        XCTAssertEqual(stops.last?.location ?? -1, 1, accuracy: 1e-6)
        XCTAssertGreaterThan(b.trueStartX, b.fork, "climb begins before true work start")
    }

    private func srgb(_ color: Color) -> (r: Double, g: Double, b: Double) {
        let c = NSColor(color).usingColorSpace(.sRGB)!
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }

    func testStopsUseAgentColoursAndBlendAcrossHandoffs() throws {
        let agents: [(String, PaletteColor)] = [
            ("claude", LeashPalette.agentClaude),
            ("agy", LeashPalette.agentAgy),
            ("codex", LeashPalette.agentCodex),
            ("custom", LeashPalette.accent),
        ]
        for dark in [true, false] {
            for (agent, pal) in agents {
                let t = task("a-\(agent)", .working, created: 20, since: 20, spans: [(20, nil)], agent: agent)
                let l = layout([t])
                let b = try branch(t.id, in: l)
                let last = try XCTUnwrap(ProjectGraphPainter.makeStops(task: t, branch: b, axis: l.axis, dark: dark, highContrast: false, dimmed: false, selected: false).last)
                let got = srgb(last.color), hex = dark ? pal.dark : pal.light
                XCTAssertEqual(got.r, Double((hex >> 16) & 0xFF) / 255, accuracy: 0.02)
                XCTAssertEqual(got.g, Double((hex >> 8) & 0xFF) / 255, accuracy: 0.02)
                XCTAssertEqual(got.b, Double(hex & 0xFF) / 255, accuracy: 0.02)
            }
        }

        // Handed-over task: Claude for [50m..25m], Antigravity for [25m..0m].
        let handed = task("ho", .working, created: 50, since: 50, spans: [(50, 26), (24, nil)],
                          agent: "agy", earlier: [("claude", 50, 25)])
        let lh = layout([handed])
        let bh = try branch("ho", in: lh)
        let hStops = ProjectGraphPainter.makeStops(task: handed, branch: bh, axis: lh.axis, dark: true, highContrast: false, dimmed: false, selected: false)
        let midEarly = srgb(hStops[hStops.count * 45 / 100].color)
        let end = srgb(try XCTUnwrap(hStops.last).color)
        XCTAssertGreaterThan(midEarly.r, midEarly.b, "earlier stretch uses Claude orange")
        XCTAssertGreaterThan(end.b, end.r, "current stretch uses Antigravity blue")

        // Earlier stretch ending before the visible axis start must not leak onto the strand.
        let oldHand = task("oldho", .working, created: 420, since: 20, spans: [(420, 400), (20, nil)],
                           agent: "agy", earlier: [("claude", 420, 400)])
        let lo = layout([oldHand])
        let bo = try branch("oldho", in: lo)
        let oStops = ProjectGraphPainter.makeStops(task: oldHand, branch: bo, axis: lo.axis, dark: true, highContrast: false, dimmed: false, selected: false)
        let firstVisible = srgb(oStops[oStops.count / 2].color)
        XCTAssertGreaterThan(firstVisible.b, firstVisible.r, "off-screen earlier agent does not tint visible strand")
    }

    func testCacheInvalidatesWhenAgentOrEarlierChanges() throws {
        let cache = ProjectGraphCache()
        let t1 = task("x", .working, created: 40, since: 40, spans: [(40, nil)], agent: "claude")
        let t2 = task("x", .working, created: 40, since: 40, spans: [(40, nil)], agent: "agy")
        let t3 = task("x", .working, created: 40, since: 40, spans: [(40, nil)], agent: "agy", earlier: [("claude", 40, 20)])
        _ = cache.resolved(of: [t1], now: now, size: phoneSize, metrics: .hero, dark: true, highContrast: false, focused: nil)
        let s1 = try XCTUnwrap(cache.stops["x"])
        _ = cache.resolved(of: [t2], now: now, size: phoneSize, metrics: .hero, dark: true, highContrast: false, focused: nil)
        let s2 = try XCTUnwrap(cache.stops["x"])
        _ = cache.resolved(of: [t3], now: now, size: phoneSize, metrics: .hero, dark: true, highContrast: false, focused: nil)
        let s3 = try XCTUnwrap(cache.stops["x"])
        XCTAssertNotEqual(srgb(try XCTUnwrap(s1.last).color).r, srgb(try XCTUnwrap(s2.last).color).r, accuracy: 0.1)
        XCTAssertNotEqual(srgb(s2[s2.count * 45 / 100].color).r, srgb(s3[s3.count * 45 / 100].color).r, accuracy: 0.1)
    }

    // MARK: - Axis steps & special cases (Point 3)

    func testAxisStepsDoNotJumpEveryMinute() {
        let t0 = task("a", .working, created: 2, since: 2)
        let l1 = layout([t0], at: now)
        let l2 = layout([t0], at: now.addingTimeInterval(60))
        // Both stay in the 10-minute stepped bucket (2m and 3m <= 8m)
        XCTAssertEqual(l1.axis.endMs - l1.axis.startMs, 10 * 60_000, accuracy: 1)
        XCTAssertEqual(l2.axis.endMs - l2.axis.startMs, 10 * 60_000, accuracy: 1)
        // Stepping up: 20m -> 30m bucket; 45m -> 60m bucket
        let l30 = layout([task("b", .working, created: 20, since: 5)])
        XCTAssertEqual(l30.axis.endMs - l30.axis.startMs, 30 * 60_000, accuracy: 1)
        let l60 = layout([task("c", .working, created: 45, since: 5)])
        XCTAssertEqual(l60.axis.endMs - l60.axis.startMs, 60 * 60_000, accuracy: 1)
    }

    func testSpecialRealWorldCases() throws {
        // 1. Empty board
        let empty = layout([])
        XCTAssertEqual(empty.lanes, 0)
        XCTAssertTrue(empty.branches.isEmpty)
        XCTAssertFalse(empty.ticks.isEmpty)

        // 2. Everything finished
        let allDone = layout([task("d1", .done, created: 90, since: 60), task("d2", .done, created: 50, since: 20)])
        XCTAssertEqual(allDone.lanes, 0)
        XCTAssertEqual(allDone.doneMarks.reduce(0) { $0 + $1.count }, 2)

        // 3. Task older than 24h window enters from left edge
        let ancient = layout([task("old", .working, created: 36 * 60, since: 10, spans: [(10, nil)])])
        XCTAssertTrue(try branch("old", in: ancient).entersAtEdge)

        // 4. Many tasks started within one minute: zero crossings, forks distinct
        let burst = (0..<6).map { i in task("s\(i)", .working, created: 5.0 - Double(i) * 0.1, since: 1) }
        let lBurst = layout(burst)
        assertNoOpenCrossings(lBurst)

        // 5. Task handed out seconds ago still gets a gentle curve
        let brandNew = layout([task("sec", .working, created: 0.05, since: 0.05)])
        let bNew = try branch("sec", in: brandNew)
        XCTAssertLessThan(bNew.fork, bNew.land)
        XCTAssertLessThanOrEqual(bNew.head, brandNew.axis.x1 + 1e-6)

        // 6. Task with dozens of short turns
        let turns: [(Double, Double?)] = (0..<32).map { i in (Double(50 - i), Double(50 - i) - 0.5) }
        let manyTurns = layout([task("busy", .working, created: 50, since: 1, spans: turns)])
        XCTAssertFalse(try branch("busy", in: manyTurns).spans.isEmpty)

        // 7. Bridge clock ahead of device (negative age) clamps safely inside [x0, x1]
        let future = layout([task("ahead", .working, created: -5, since: -5)])
        let bFuture = try branch("ahead", in: future)
        XCTAssertLessThanOrEqual(bFuture.head, future.axis.x1 + 1e-6)
        XCTAssertGreaterThanOrEqual(bFuture.fork, future.axis.x0 - 1e-6)
    }

    func testCompactFitsHeightAndPickingSelectsNearestStrand() throws {
        let tasks = (0..<6).map { i in task("t\(i)", .working, created: Double(40 - i * 5), since: 1) }
        let compact = layout(tasks, metrics: .compact)
        XCTAssertEqual(compact.lanes, 4)
        XCTAssertEqual(compact.hidden, 2)
        XCTAssertTrue(compact.ticks.isEmpty)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(compact.branches.map(\.y).min()), compact.metrics.headRadius)

        let hero = layout([task("a", .working, created: 40, since: 5), task("b", .waitingOnYou, created: 20, since: 10)])
        let a = try branch("a", in: hero), b = try branch("b", in: hero)
        XCTAssertEqual(hero.branch(at: CGPoint(x: hero.axis.x1 - 10, y: a.y + 3))?.id, "a")
        XCTAssertEqual(hero.branch(at: CGPoint(x: hero.axis.x1 - 10, y: b.y - 3))?.id, "b")
        XCTAssertNil(hero.branch(at: CGPoint(x: hero.axis.x0, y: b.y - 50)))
    }

    func testMidGrowthHeightsKeepAllLanesNonNegativeAndRestLayoutUnchanged() throws {
        func openTasks(_ count: Int) -> [ProjectTask] {
            (0..<count).map { i in task("g\(i)", .working, created: Double(60 - i * 5), since: 1) }
        }
        // Rest layout for 1, 2, 3, and 8 tasks matches the resting hero and compact geometry exactly.
        for count in [1, 2, 3, 8] {
            let tasks = openTasks(count)
            let hero = layout(tasks, metrics: .hero)
            let heroLanes = min(DispatchGraphLayout.Metrics.hero.maxLanes, count)
            let heroRestHeight = DispatchGraphLayout.Metrics.heroHeight(lanes: heroLanes)
            XCTAssertEqual(hero.lanes, heroLanes)
            XCTAssertEqual(hero.trunkY, heroRestHeight - hero.metrics.axisHeight, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(hero.branches.last).y, hero.metrics.topPad, accuracy: 1e-6)
            for b in hero.branches {
                let expectedY = hero.trunkY - hero.metrics.trunkGap - CGFloat(b.lane) * hero.metrics.lanePitch
                XCTAssertEqual(b.y, expectedY, accuracy: 1e-6)
            }
            let compact = layout(tasks, metrics: .compact)
            XCTAssertEqual(compact.trunkY, DispatchGraphLayout.Metrics.compactHeight - compact.metrics.axisHeight, accuracy: 1e-6)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(compact.branches.map(\.y).min()), compact.metrics.topPad)
        }
        // Sweeping height from old lane count to new lane count never puts any lane at a negative y.
        for (oldLanes, newCount) in [(0, 1), (1, 2), (2, 3), (1, 6), (2, 8)] {
            let tasks = openTasks(newCount)
            let newLanes = min(DispatchGraphLayout.Metrics.hero.maxLanes, newCount)
            let h0 = DispatchGraphLayout.Metrics.heroHeight(lanes: oldLanes)
            let h1 = DispatchGraphLayout.Metrics.heroHeight(lanes: newLanes)
            for step in 0...16 {
                let h = h0 + (h1 - h0) * CGFloat(step) / 16
                let mid = layout(tasks, size: CGSize(width: phoneSize.width, height: h), metrics: .hero)
                XCTAssertEqual(mid.lanes, newLanes)
                for b in mid.branches {
                    XCTAssertGreaterThanOrEqual(b.y, mid.metrics.topPad, "lane \(b.lane) clipped at h=\(h)")
                    XCTAssertGreaterThanOrEqual(b.y, 0)
                }
            }
        }
    }

    // MARK: - Real SwiftUI view rendering (hero, compact, placeholder, Mac task list)

    func testRealDispatchGraphViewsRenderNonBlank() {
        let exportDir = (try? String(contentsOfFile: "/tmp/leash_timeline_app_shots.txt", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let dirURL = exportDir.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let dirURL { try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true) }

        let nowReal = Date()
        func liveAt(_ m: Double) -> Double { (nowReal.timeIntervalSince1970 - m * 60) * 1000 }
        func mk(_ id: String, _ title: String, _ agent: String, _ st: ProjectTaskStatus, created: Double, since: Double,
                spans: [(Double, Double?)], reason: ProjectWaitReason? = nil, step: String = "",
                earlier: [(String, Double, Double)] = []) -> ProjectTask {
            let past = earlier.enumerated().map { idx, e in
                ProjectPastSession(agent: e.0, sessionId: "s-\(id)-e\(idx)", since: liveAt(e.1), until: liveAt(e.2))
            }
            return ProjectTask(id: id, title: title, agent: agent, sessionId: "s-" + id, earlier: past, status: st, statusAt: liveAt(since),
                               wait: st == .waitingOnYou ? ProjectTaskWait(reason: reason ?? .permission, at: liveAt(since), requestKey: nil, detail: nil) : nil,
                               running: st == .working, step: step, summary: nil, isolation: .shared, worktree: nil, handoff: nil, outputs: [],
                               spans: spans.map { ProjectSpan(start: liveAt($0.0), end: $0.1.map(liveAt)) },
                               stats: ProjectStats(turns: spans.count, tools: 12, activeMs: 900_000, files: 2, adds: 48, dels: 12, commits: 1, checksPassed: 1, checksFailed: 0),
                               createdAt: liveAt(created), updatedAt: liveAt(since))
        }
        func proj(_ id: String, _ tasks: [ProjectTask], name: String = "Leash 1.4 发布", tint: ProjectTint = .indigo,
                  agent: String = "claude", cwd: String = "/Users/me/Leash", step: String = "正在推进 1.4 发布清单") -> Project {
            let c = { (s: ProjectTaskStatus) in tasks.filter { $0.status == s }.count }
            return Project(id: id, name: name, tint: tint, agent: agent, cwd: cwd, workspace: nil,
                           coordinator: ProjectCoordinator(sessionId: "c1", since: liveAt(120), running: true, pending: 0,
                                                           step: step, contextUsed: 42_000, contextSize: 200_000, crowded: false, earlier: [], error: nil),
                           tasks: tasks, counts: ProjectCounts(working: c(.working), waiting: c(.waitingOnYou), review: c(.readyForReview), done: c(.done)),
                           stats: ProjectStats(turns: 8, tools: 45, activeMs: 3_600_000, files: 9, adds: 310, dels: 54, commits: 4, checksPassed: 3, checksFailed: 0),
                           context: ProjectContextInfo(revision: 2, chars: 120, preview: "", updatedAt: liveAt(5), by: .coordinator),
                           reports: [], wakes: ProjectWakes(enabled: true, used: 2, limit: 12, held: false), createdAt: liveAt(1200), updatedAt: liveAt(2))
        }

        let pA = proj("pa", [mk("a1", "修复 macOS 聊天列表切换会话后滚动位置偶发跳动", "claude", .working, created: 2, since: 2, spans: [(2, nil)], step: "测量 NSTableView 行高缓存")])
        let pB = proj("pb", [
            mk("b1", "商店内购弹窗弱网回调死锁排查", "claude", .waitingOnYou, created: 420, since: 18, spans: [(420, 395), (42, 18)], reason: .permission),
            mk("b2", "重做锁屏 Live Activity 灵动岛紧凑态进度展示", "agy", .working, created: 28, since: 28, spans: [(28, nil)], step: "核对深浅色对比度"),
        ])
        let pC = proj("pc", [
            mk("c1", "清理 bridge-rs 重连残留订阅", "codex", .done, created: 1120, since: 980, spans: [(1120, 1060), (1030, 980)]),
            mk("c2", "升级 Rust 依赖检查", "claude", .done, created: 900, since: 820, spans: [(900, 820)]),
            mk("c3", "Bark 重复推送去重", "codex", .done, created: 640, since: 540, spans: [(640, 595), (575, 540)]),
            mk("c4", "统一双端项目卡片状态文案", "agy", .done, created: 430, since: 320, spans: [(430, 380), (360, 320)]),
            mk("c5", "补齐协议层 14 个推送 fixture", "codex", .done, created: 245, since: 155, spans: [(245, 200), (185, 155)]),
            mk("c6", "排查 iPad 分屏侧边栏动画卡顿", "claude", .readyForReview, created: 138, since: 24, spans: [(138, 95), (68, 24)]),
            mk("c7", "Live Activity 新样式二选一", "agy", .waitingOnYou, created: 110, since: 12, spans: [(110, 72), (45, 12)], reason: .decision),
            mk("c8", "商店内购弹窗弱网回调假死排查与修复", "claude", .waitingOnYou, created: 78, since: 4, spans: [(78, 48), (26, 4)], reason: .permission),
            mk("c9", "修复 Mac 聊天列表 NSTableView 第 312 行跳动", "claude", .working, created: 96, since: 9, spans: [(96, 71), (60, 34), (9, nil)], step: "验证重用高度"),
            mk("c10", "整理 1.4 中英文更新日志与截图", "agy", .working, created: 19, since: 19, spans: [(19, nil)], step: "归类 23 条提交"),
        ])
        let pD = proj("pd", [
            mk("d1", "重构重连退避策略", "claude", .readyForReview, created: 44, since: 10, spans: [(44, 24), (19, 10)]),
            mk("d2", "Live Activity 紧凑态两版对比", "agy", .waitingOnYou, created: 40, since: 16, spans: [(40, 16)], reason: .decision),
            mk("d3", "补齐协议序列化边界测试", "codex", .working, created: 36, since: 12, spans: [(36, 18), (12, nil)]),
            mk("d4", "修复 NSTableView 第 312 行跳动", "claude", .working, created: 31, since: 10, spans: [(31, 15), (10, nil)]),
            mk("d5", "商店内购弹窗弱网验证命令授权", "claude", .waitingOnYou, created: 25, since: 8, spans: [(25, 8)], reason: .permission),
            mk("d6", "排查 Windows 高分屏文字模糊", "codex", .working, created: 21, since: 21, spans: [(21, nil)]),
            mk("d7", "生成 1.4 更新日志与截图", "agy", .working, created: 15, since: 15, spans: [(15, nil)]),
            mk("d8", "检查 CI 打包 notarization 配置", "claude", .working, created: 8, since: 8, spans: [(8, nil)]),
        ])

        let savedAgents = AppModel.shared.agents
        AppModel.shared.agents = [
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", imageInput: true),
            AgentInfo(id: "agy", label: "Antigravity", state: "ready", imageInput: true),
            AgentInfo(id: "codex", label: "Codex", state: "ready", imageInput: true),
        ]
        defer { AppModel.shared.agents = savedAgents }

        let appModel = AppModel()
        @ViewBuilder func tasksPage(_ p: Project) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                ProjectDispatchGraph(project: p, style: .hero)
                if let first = p.tasks.first(where: { $0.status == .waitingOnYou }) ?? p.tasks.first(where: { $0.status == .working }) {
                    ProjectTaskCard(project: p, task: first)
                }
            }
            .padding(14)
            .background(SpaceBackground())
            .environment(appModel)
        }

        renderRealView("tasks_case-a_dark", width: 393, fixedHeight: nil, dark: true, dir: dirURL, view: tasksPage(pA))
        renderRealView("tasks_case-b_dark", width: 393, fixedHeight: nil, dark: true, dir: dirURL, view: tasksPage(pB))
        renderRealView("tasks_case-c_dark", width: 393, fixedHeight: nil, dark: true, dir: dirURL, view: tasksPage(pC))
        renderRealView("tasks_case-d_dark", width: 393, fixedHeight: nil, dark: true, dir: dirURL, view: tasksPage(pD))
        renderRealView("tasks_case-c_light", width: 393, fixedHeight: nil, dark: false, dir: dirURL, view: tasksPage(pC))
        renderRealView("tasks_case-d_light", width: 393, fixedHeight: nil, dark: false, dir: dirURL, view: tasksPage(pD))

        renderRealView("mac_tasks_case-d_dark", width: 760, fixedHeight: 520, dark: true, dir: dirURL,
                       view: MacProjectTaskList(project: pD, state: MacProjectsState(isMain: true), height: 640).background(Theme.macCanvas).environment(appModel))
        renderRealView("project-card_compact_dark", width: 393, fixedHeight: nil, dark: true, dir: dirURL,
                       view: ProjectCard(project: pC, style: .row).padding(16).background(SpaceBackground()).environment(appModel))
        renderRealView("project-card_compact_light", width: 393, fixedHeight: nil, dark: false, dir: dirURL,
                       view: ProjectCard(project: pC, style: .row).padding(16).background(SpaceBackground()).environment(appModel))
        renderRealView("placeholder_dark", width: 260, fixedHeight: 136, dark: true, settle: 1.3, dir: dirURL,
                       view: ProjectDispatchGraph(style: .placeholder).frame(width: 220, height: 96).padding(20)
                           .background(SpaceBackground()))

        let pAll = proj("pall", [
            mk("d1", "清理旧缓存", "codex", .done, created: 420, since: 360, spans: [(420, 360)]),
            mk("d2", "更新图标资源", "claude", .done, created: 280, since: 220, spans: [(280, 220)]),
            mk("d3", "补齐单测", "agy", .done, created: 170, since: 125, spans: [(170, 125)]),
            mk("a6", "协议层边界回归", "codex", .readyForReview, created: 105, since: 22, spans: [(105, 65), (50, 22)]),
            mk("a5", "交接渲染管线优化", "agy", .working, created: 92, since: 92, spans: [(92, 58), (48, nil)], earlier: [("claude", 92, 54)]),
            mk("a4", "构建脚本失败排查", "codex", .waitingOnYou, created: 78, since: 18, spans: [(78, 18)], reason: .failed),
            mk("a3", "配色方案二选一", "agy", .waitingOnYou, created: 62, since: 14, spans: [(62, 38), (30, 14)], reason: .decision),
            mk("a2", "执行发布前命令授权", "claude", .waitingOnYou, created: 48, since: 10, spans: [(48, 28), (22, 10)], reason: .permission),
            mk("a1", "核对 iOS 布局约束", "claude", .working, created: 32, since: 32, spans: [(32, nil)]),
        ])
        let pClaude = proj("pcl", [
            mk("cl4", "Claude 等待决定", "claude", .waitingOnYou, created: 52, since: 16, spans: [(52, 16)], reason: .decision),
            mk("cl3", "Claude 等待授权", "claude", .waitingOnYou, created: 38, since: 11, spans: [(38, 11)], reason: .permission),
            mk("cl2", "Claude 刚触发等待", "claude", .waitingOnYou, created: 24, since: 2, spans: [(24, 2)], reason: .permission),
            mk("cl1", "Claude 正在运行", "claude", .working, created: 14, since: 14, spans: [(14, nil)]),
        ], name: "Claude 对照", step: "Claude 运行中紧挨着等待中（长等待 + 短等待）")
        let pHandoff = proj("pho", [
            mk("ho4", "Codex → Claude 待审", "claude", .readyForReview, created: 95, since: 18, spans: [(95, 62), (50, 18)], earlier: [("codex", 95, 56)]),
            mk("ho3", "Codex → Claude → Agy", "agy", .working, created: 82, since: 82, spans: [(82, 58), (52, 30), (24, nil)], earlier: [("codex", 82, 55), ("claude", 55, 27)]),
            mk("ho2", "Agy → Codex 等决定", "codex", .waitingOnYou, created: 64, since: 12, spans: [(64, 40), (34, 12)], reason: .decision, earlier: [("agy", 64, 37)]),
            mk("ho1", "Claude → Agy 运行中", "agy", .working, created: 46, since: 46, spans: [(46, 26), (22, nil)], earlier: [("claude", 46, 24)]),
        ], name: "任务交接", step: "按交接节点分段柔和过渡各 Agent 主题色")
        let pCards = [
            proj("card-claude", [mk("t1", "整理发布说明", "claude", .working, created: 26, since: 26, spans: [(26, nil)])],
                 name: "Leash", tint: .indigo, agent: "claude", cwd: "/Users/me/Leash", step: "正在整理发布清单与回归脚本"),
            proj("card-agy", [mk("t2", "补齐视觉校验", "agy", .working, created: 19, since: 19, spans: [(19, nil)])],
                 name: "RE_Roguelike", tint: .cyan, agent: "agy", cwd: "/Users/me/RE_Roguelike", step: "正在校验第三章场景材质与光影"),
            proj("card-codex", [mk("t3", "修复桥接重连", "codex", .working, created: 34, since: 34, spans: [(34, nil)])],
                 name: "Bridge Core", tint: .mint, agent: "codex", cwd: "/Users/me/Bridge", step: "正在跑协议层重连边界测试"),
        ]

        @ViewBuilder func heroAndCard(_ p: Project) -> some View {
            VStack(alignment: .leading, spacing: 12) {
                ProjectDispatchGraph(project: p, style: .hero)
                ProjectCard(project: p, style: .row)
            }
            .padding(14).background(SpaceBackground()).environment(appModel)
        }
        @ViewBuilder func threeCards() -> some View {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(pCards) { ProjectCard(project: $0, style: .row) }
            }
            .padding(14).background(SpaceBackground()).environment(appModel)
        }

        for dark in [true, false] {
            let mode = dark ? "dark" : "light"
            renderRealView("hero_all_statuses_\(mode)", width: 393, fixedHeight: nil, dark: dark, dir: dirURL,
                           view: ProjectDispatchGraph(project: pAll, style: .hero).padding(14).background(SpaceBackground()).environment(appModel))
            renderRealView("hero_claude_vs_waiting_\(mode)", width: 393, fixedHeight: nil, dark: dark, dir: dirURL, view: heroAndCard(pClaude))
            renderRealView("hero_handoff_\(mode)", width: 393, fixedHeight: nil, dark: dark, dir: dirURL, view: heroAndCard(pHandoff))
            renderRealView("cards_three_agents_\(mode)", width: 393, fixedHeight: nil, dark: dark, dir: dirURL, view: threeCards())
        }
    }

    private func renderRealView<V: View>(_ name: String, width: CGFloat, fixedHeight: CGFloat?, dark: Bool, settle: TimeInterval = 0.08, dir: URL?, view: V) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        var rep: NSBitmapImageRep!
        appearance.performAsCurrentDrawingAppearance {
            let root = view.frame(width: width, height: fixedHeight, alignment: .top)
                .environment(\.colorScheme, dark ? .dark : .light)
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = appearance
            let h = fixedHeight ?? max(80, ceil(hosting.fittingSize.height))
            let size = CGSize(width: width, height: h)
            hosting.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = appearance
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            hosting.layoutSubtreeIfNeeded()
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            bitmap.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            rep = bitmap
            window.orderOut(nil)
        }
        guard let data = rep.bitmapData else { XCTFail("\(name): no pixels"); return }
        var lo = 255, hi = 0
        for px in stride(from: 0, to: rep.pixelsWide * rep.pixelsHigh, by: max(1, (rep.pixelsWide * rep.pixelsHigh) / 4000)) {
            let o = px * 4
            let lum = (Int(data[o]) * 299 + Int(data[o + 1]) * 587 + Int(data[o + 2]) * 114) / 1000
            lo = min(lo, lum); hi = max(hi, lum)
        }
        XCTAssertGreaterThan(hi - lo, 12, "\(name): rendered view appears blank")
        if let dir, let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}
