import Foundation
import XCTest
@testable import Leash

/// The dispatch graph's geometry, with a fixed now.
@MainActor
final class DispatchGraphLayoutTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hero = CGSize(width: 640, height: 262)

    private func at(_ minutesAgo: Double) -> Double { (now.timeIntervalSince1970 - minutesAgo * 60) * 1000 }

    /// Times are minutes before now.
    private func task(_ id: String, _ status: ProjectTaskStatus, created: Double, since: Double, spans: [(Double, Double?)] = [],
                      reason: ProjectWaitReason = .decision) -> ProjectTask {
        ProjectTask(id: id, title: id, agent: "claude", sessionId: "s-" + id, earlier: [], status: status, statusAt: at(since),
                    wait: status == .waitingOnYou ? ProjectTaskWait(reason: reason, at: at(since), requestKey: nil, detail: nil) : nil,
                    running: status == .working, step: "", summary: nil, isolation: .shared, worktree: nil, handoff: nil, outputs: [],
                    spans: spans.map { ProjectSpan(start: at($0.0), end: $0.1.map(at)) },
                    stats: ProjectStats(turns: 0, tools: 0, activeMs: 0, files: 0, adds: 0, dels: 0, commits: 0, checksPassed: 0, checksFailed: 0),
                    createdAt: at(created), updatedAt: at(since))
    }

    private func layout(_ tasks: [ProjectTask], size: CGSize? = nil, metrics: DispatchGraphLayout.Metrics = .hero) -> DispatchGraphLayout {
        DispatchGraphLayout.make(tasks: tasks, now: now, size: size ?? hero, metrics: metrics)
    }

    private func branch(_ id: String, in l: DispatchGraphLayout) throws -> DispatchGraphLayout.Branch {
        try XCTUnwrap(l.branches.first { $0.id == id })
    }

    // MARK: time

    func testTimeRunsLeftToRightAndIsClamped() {
        let axis = layout([]).axis
        XCTAssertEqual(axis.x(age: 0), axis.x1, accuracy: 1e-9)
        XCTAssertEqual(axis.x(age: 24 * 3600), axis.x0, accuracy: 1e-6)
        XCTAssertEqual(axis.x(age: 90 * 3600), axis.x0, accuracy: 1e-6, "before the window")
        XCTAssertEqual(axis.x(age: -600), axis.x1, accuracy: 1e-9, "the bridge's clock may run ahead")
        var last = CGFloat.infinity
        for age in stride(from: 0.0, through: 24 * 3600, by: 97) {
            let x = axis.x(age: age)
            XCTAssertLessThan(x, last)
            last = x
        }
        XCTAssertGreaterThan(axis.x(age: 0) - axis.x(age: 3600), axis.x(age: 3600) - axis.x(age: 6 * 3600), "the last hour has the most room")
    }

    func testTicksThinOutWhenNarrow() {
        XCTAssertEqual(layout([]).ticks.map(\.age), [0, 60, 600, 3600, 21_600, 86_400])
        XCTAssertEqual(layout([], size: CGSize(width: 300, height: 120)).ticks.map(\.age), [0, 600, 3600, 86_400])
        XCTAssertTrue(layout([], metrics: .compact).ticks.isEmpty)
    }

    // MARK: lanes

    func testLanesDoNotOverlap() throws {
        var tasks: [ProjectTask] = []
        for i in 0..<24 {
            let created = Double(1400 - i * 55)
            tasks.append(task("d\(i)", .done, created: created, since: max(1, created - Double(20 + (i * 37) % 160)), spans: [(created, created - 10)]))
        }
        tasks += [task("w", .working, created: 40, since: 2, spans: [(2, nil)]), task("q", .waitingOnYou, created: 90, since: 12), task("new", .working, created: 0, since: 0)]
        for metrics in [DispatchGraphLayout.Metrics.hero, .compact] {
            let l = layout(tasks, size: metrics == .hero ? hero : CGSize(width: 320, height: 44), metrics: metrics)
            XCTAssertLessThanOrEqual(l.lanes, metrics.maxLanes)
            for (lane, all) in Dictionary(grouping: l.branches.filter { !$0.folded }, by: \.lane) {
                XCTAssertLessThan(lane, l.lanes)
                let row = all.sorted { $0.fork < $1.fork }
                for (a, b) in zip(row, row.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.fork + 1e-6, "\(a.id) and \(b.id) on lane \(lane)") }
            }
            for b in l.branches {
                XCTAssertGreaterThanOrEqual(b.fork, l.axis.x0 - 1e-6)
                XCTAssertLessThanOrEqual(b.head, l.axis.x1 + 1e-6)
                for bar in b.bars {
                    XCTAssertGreaterThanOrEqual(bar.x0, b.railStart - 1e-6)
                    XCTAssertLessThanOrEqual(bar.x1, b.railEnd + 1e-6)
                    XCTAssertGreaterThanOrEqual(bar.x1 - bar.x0, metrics.spanWidth - 1e-6)
                }
            }
        }
    }

    func testADoneTaskGivesItsLaneBack() throws {
        let l = layout([task("a", .done, created: 200, since: 100), task("b", .working, created: 150, since: 5), task("c", .working, created: 90, since: 5)])
        XCTAssertEqual(try branch("a", in: l).lane, 0)
        XCTAssertEqual(try branch("b", in: l).lane, 1)
        XCTAssertEqual(try branch("c", in: l).lane, 0)
        XCTAssertEqual(l.lanes, 2)
    }

    func testEveryLaneFitsItsHeight() throws {
        let tasks = (0..<10).map { task("t\($0)", .working, created: Double(10 + $0), since: 1) }
        let l = layout(tasks, size: CGSize(width: 640, height: DispatchGraphLayout.Metrics.heroHeight(lanes: 10)))
        XCTAssertEqual(l.lanes, 10)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(l.branches.map(\.y).min()), l.metrics.headRadius)
        let small = layout(Array(tasks.prefix(5)), size: CGSize(width: 300, height: 44), metrics: .compact)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(small.branches.map(\.y).min()), small.metrics.headRadius)
    }

    // MARK: which tasks

    func testOverTheMaximumKeepsWhatMatters() {
        var tasks = (0..<4).map { task("run\($0)", .working, created: 100, since: Double(10 + $0)) }
        tasks += (0..<3).map { task("review\($0)", .readyForReview, created: 100, since: Double(20 + $0)) }
        tasks += [task("wait", .waitingOnYou, created: 100, since: 99), task("done", .done, created: 100, since: 5), task("past", .done, created: 300, since: 200)]
        let l = layout(tasks, size: CGSize(width: 320, height: 44), metrics: .compact)
        XCTAssertEqual(Set(l.branches.map(\.id)), ["wait", "run0", "run1", "run2", "run3", "past"], "waiting, then working; an old one still fits beside none of them")
        XCTAssertEqual(l.lanes, 5)
        XCTAssertEqual(l.hidden, 4)
        XCTAssertEqual(layout(tasks).hidden, 0)
    }

    func testDoneTasksLeaveWithTheWindow() {
        let tasks = [task("old", .done, created: 9 * 60, since: 7 * 60), task("slow", .working, created: 9 * 60, since: 7 * 60)]
        XCTAssertEqual(layout(tasks, size: CGSize(width: 320, height: 44), metrics: .compact).branches.map(\.id), ["slow"])
        XCTAssertEqual(layout(tasks).branches.count, 2)
    }

    // MARK: heads

    func testAWaitingHeadStopsWhereItBeganToWait() throws {
        // its turn is still open while it asks: the work stops at the head all the same
        let l = layout([task("w", .waitingOnYou, created: 60, since: 12, spans: [(30, nil)], reason: .permission)])
        let b = try branch("w", in: l)
        XCTAssertEqual(b.head, l.axis.x(age: 12 * 60), accuracy: 1e-6)
        XCTAssertEqual(b.end, l.axis.x1, accuracy: 1e-6, "the gap runs on to now")
        XCTAssertFalse(b.merges)
        XCTAssertEqual(try XCTUnwrap(b.bars.last).x1, b.head, accuracy: 1e-6)
        XCTAssertFalse(try XCTUnwrap(b.bars.last).live)
    }

    func testAWorkingHeadIsAtNow() throws {
        let l = layout([task("w", .working, created: 60, since: 12, spans: [(50, 40), (12, nil)])])
        let b = try branch("w", in: l)
        XCTAssertEqual(b.head, l.axis.x1, accuracy: 1e-6)
        XCTAssertEqual(b.bars.map(\.live), [false, true])
        XCTAssertEqual(b.fork, l.axis.x(age: 3600), accuracy: 1e-6)
    }

    func testADoneTaskMerges() throws {
        let l = layout([task("d", .done, created: 180, since: 30, spans: [(180, 30)])])
        let b = try branch("d", in: l)
        XCTAssertTrue(b.merges)
        XCTAssertFalse(b.folded)
        XCTAssertEqual(b.head, l.axis.x(age: 30 * 60), accuracy: 1e-6)
        XCTAssertEqual(b.end, b.head, accuracy: 1e-6)
        XCTAssertEqual(b.railEnd, b.head - b.elbow, accuracy: 1e-6)
        XCTAssertGreaterThan(b.elbow, 0)
        XCTAssertLessThanOrEqual(b.railStart, b.railEnd)
    }

    func testAnOldShortTaskFoldsIntoItsDotAndTakesNoLane() throws {
        let l = layout([task("d", .done, created: 20 * 60 + 5, since: 20 * 60)])
        XCTAssertTrue(try branch("d", in: l).folded)
        XCTAssertEqual(l.lanes, 0)
    }

    func testAnOlderTaskComesInFromTheEdge() throws {
        let l = layout([task("o", .working, created: 40 * 60, since: 5, spans: [(5, nil)])])
        let b = try branch("o", in: l)
        XCTAssertTrue(b.entersAtEdge)
        XCTAssertEqual(b.railStart, l.axis.x0, accuracy: 1e-6)
    }

    func testABrandNewTaskStillBends() throws {
        let l = layout([task("n", .working, created: 0, since: 0)])
        let b = try branch("n", in: l)
        XCTAssertEqual(b.elbow, l.metrics.elbow, accuracy: 1e-6)
        XCTAssertLessThan(b.railStart, b.head)
    }

    // MARK: picking

    func testPickingTheNearestLane() throws {
        let l = layout([task("a", .working, created: 100, since: 5), task("b", .waitingOnYou, created: 50, since: 20)])
        let a = try branch("a", in: l), b = try branch("b", in: l)
        XCTAssertEqual(l.branch(at: CGPoint(x: l.axis.x1 - 5, y: a.y + 4))?.id, "a")
        XCTAssertEqual(l.branch(at: CGPoint(x: l.axis.x1 - 5, y: b.y - 4))?.id, "b", "on its gap too")
        XCTAssertNil(l.branch(at: CGPoint(x: l.axis.x0, y: b.y)), "before it was handed out")
    }
}
