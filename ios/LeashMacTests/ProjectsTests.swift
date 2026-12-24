import XCTest
@testable import LeashMac

/// The Mac workspace's layout rules, and the sample projects the screens can be tried on.
@MainActor
final class ProjectsTests: XCTestCase {
    private func layout(_ w: CGFloat, _ h: CGFloat, _ placement: MacInspectorPlacement = .auto, ownList: Bool = true) -> MacProjectLayout {
        MacProjectLayout.resolve(size: CGSize(width: w, height: h), placement: placement, ownList: ownList, listCollapsed: false)
    }

    func testLayoutFollowsTheWindow() {
        XCTAssertEqual(layout(1080, 1920).kind, .stacked, "a portrait monitor")
        XCTAssertEqual(layout(1600, 1000).kind, .side)
        XCTAssertEqual(layout(820, 700).kind, .stacked)
        XCTAssertEqual(layout(560, 900).kind, .paging)
        XCTAssertEqual(layout(560, 900, .trailing).kind, .paging, "a placement does not fit what cannot hold it")
    }

    func testPlacementIsHonouredWhereItFits() {
        XCTAssertEqual(layout(1600, 1000, .bottom).kind, .stacked)
        XCTAssertEqual(layout(900, 1400, .trailing).kind, .side)
        XCTAssertEqual(layout(700, 1400, .trailing).kind, .stacked)
    }

    func testSideKeepsTheCoordinatorReadable() {
        for w in stride(from: CGFloat(1080), through: 2560, by: 40) {
            for own in [true, false] {
                let l = layout(w, 900, ownList: own)
                guard l.kind == .side else { continue }
                XCTAssertGreaterThanOrEqual(w - l.list.width - l.paneWidth, MacProjectLayout.coordinatorMin, "at \(w)")
                XCTAssertGreaterThanOrEqual(l.paneWidth, MacProjectLayout.paneMin)
                XCTAssertLessThanOrEqual(l.paneWidth, MacProjectLayout.paneMax)
            }
        }
    }

    func testPaneHeightLeavesRoomForBoth() {
        XCTAssertEqual(MacProjectLayout.paneHeight(total: 1840, ratio: 0.42), 772.8, accuracy: 0.01)
        XCTAssertEqual(MacProjectLayout.paneHeight(total: 500, ratio: 0.64), 280, accuracy: 0.01)
        XCTAssertEqual(MacProjectLayout.paneHeight(total: 500, ratio: 0.1), 220, accuracy: 0.01)
        XCTAssertEqual(MacProjectLayout.paneHeight(total: 300, ratio: 0.42), 150, accuracy: 0.01)
    }

    func testSampleProjectsAgreeWithThemselves() throws {
        let sample = SampleProjects()
        XCTAssertEqual(sample.board.waiting, sample.board.projects.reduce(0) { $0 + $1.counts.waiting })
        for p in sample.board.projects {
            XCTAssertEqual(p.counts.total, p.tasks.count)
            for t in p.tasks {
                XCTAssertEqual(t.wait != nil, t.status == .waitingOnYou, t.id)
                XCTAssertEqual(t.running, t.spans.last.map { $0.end == nil } ?? false, t.id)
                XCTAssertNoThrow(try sample.detail(t.id, in: p.id))
            }
            for r in p.reports { XCTAssertEqual(try sample.report(r.id).head, r) }
        }
    }

    func testSampleAnswerAndArchive() throws {
        var sample = SampleProjects()
        let (task, request) = try XCTUnwrap(sample.requests.first)
        sample.answered(request.key)
        XCTAssertNil(sample.requests[task])
        XCTAssertEqual(sample.board.projects.flatMap(\.tasks).first { $0.id == task }?.status, .working)

        let id = try XCTUnwrap(sample.board.projects.first?.id)
        sample.archive(id)
        XCTAssertFalse(sample.board.projects.contains { $0.id == id })
        sample.restore(id)
        XCTAssertTrue(sample.board.projects.contains { $0.id == id })
        XCTAssertFalse(sample.board.archived.contains { $0.id == id })
    }

    func testNotificationLink() {
        XCTAssertEqual(ProjectAlerts.link(project: "p1", task: "t2"), "leash://project?id=p1&task=t2")
        XCTAssertEqual(ProjectAlerts.link(project: "p1", task: nil), "leash://project?id=p1")
    }
}
