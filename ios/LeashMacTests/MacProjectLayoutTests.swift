import XCTest
@testable import Leash

/// Where the Mac's project workspace puts the tasks: beside the coordinator in a landscape window, over it in a portrait
/// one.
@MainActor
final class MacProjectLayoutTests: XCTestCase {
    private typealias Layout = MacProjectLayout

    /// The app's sidebar takes this much of the main window's width, and the toolbar this much of its height.
    private let sidebar: CGFloat = 310, toolbar: CGFloat = 52

    private func main(_ w: CGFloat, _ h: CGFloat, _ placement: MacProjectPanePlacement = .auto, from current: Layout.Kind? = nil,
                      sidebar: CGFloat? = nil) -> Layout {
        Layout.resolve(size: CGSize(width: w - (sidebar ?? self.sidebar), height: h - toolbar), window: CGSize(width: w, height: h),
                       placement: placement, current: current)
    }

    func testALandscapeWindowHasTheTasksBeside() {
        XCTAssertEqual(main(1600, 1000).kind, .side)
        XCTAssertEqual(main(2560, 1440).kind, .side)
        XCTAssertEqual(main(1140, 1000).kind, .side, "the window is wider than tall, though the area beside the sidebar is not")
    }

    func testAPortraitWindowNeverHasThemBeside() {
        for w in stride(from: CGFloat(620), through: 2160, by: 20) {
            for extra in [CGFloat(0), 1, 40, 400, 1600] {
                for current: Layout.Kind? in [nil, .side, .stacked, .paging] {
                    XCTAssertNotEqual(main(w, w + extra, from: current).kind, .side, "\(w) × \(w + extra)")
                }
            }
        }
        XCTAssertEqual(main(1440, 2560).kind, .stacked, "a portrait monitor")
        XCTAssertEqual(main(1080, 1920).kind, .stacked)
    }

    func testALandscapeWindowTooNarrowForBothStacksThem() {
        XCTAssertEqual(main(1000, 700).kind, .stacked)
    }

    func testHidingTheSidebarMovesNothing() {
        for (w, h) in [(1140, 1000), (1400, 1300), (1440, 2560), (1200, 1210)] as [(CGFloat, CGFloat)] {
            let shown = main(w, h)
            XCTAssertEqual(main(w, h, from: shown.kind, sidebar: 0).kind, shown.kind, "\(w) × \(h)")
        }
    }

    func testAWindowResizedAroundTheTurningPointDoesNotFlip() {
        // square: stays as it was
        XCTAssertEqual(main(1220, 1200, from: .stacked).kind, .stacked)
        XCTAssertEqual(main(1220, 1200, from: .side).kind, .side)
        // past it on either side: turns
        XCTAssertEqual(main(1280, 1200, from: .stacked).kind, .side)
        XCTAssertEqual(main(1190, 1200, from: .side).kind, .stacked)
        // the same for the width that both need
        let room = Layout.paneMin + Layout.coordinatorMin + sidebar
        XCTAssertEqual(main(room + 10, 800, from: .stacked).kind, .stacked)
        XCTAssertEqual(main(room + 10, 800, from: .side).kind, .side)
        XCTAssertEqual(main(room - 1, 800, from: .side).kind, .stacked)
        XCTAssertEqual(main(room + Layout.widthSlack, 800, from: .stacked).kind, .side)
    }

    func testTheUsersChoiceWinsWhereItFits() {
        XCTAssertEqual(main(1600, 1000, .top).kind, .stacked)
        XCTAssertEqual(main(1440, 2560, .trailing).kind, .side)
        XCTAssertEqual(main(1000, 1400, .trailing).kind, .stacked, "no room for two columns")
        XCTAssertEqual(main(700, 900, .trailing).kind, .paging)
        XCTAssertEqual(main(700, 900, .top).kind, .paging)
    }

    func testAnUnknownStoredPlacementIsAutomatic() {
        XCTAssertNil(MacProjectPanePlacement(rawValue: "bottom"))
        XCTAssertEqual(MacProjectPanePlacement.allCases, [.auto, .trailing, .top])
    }

    func testSideKeepsTheCoordinatorReadable() {
        for w in stride(from: CGFloat(900), through: 2560, by: 20) {
            for own in [true, false] {
                let size = CGSize(width: w, height: 700)
                let l = Layout.resolve(size: size, window: size, placement: .auto, ownList: own)
                guard l.kind == .side else { continue }
                XCTAssertGreaterThanOrEqual(w - l.list.width - l.paneWidth, Layout.coordinatorMin, "at \(w)")
                XCTAssertGreaterThanOrEqual(l.paneWidth, Layout.paneMin)
                XCTAssertLessThanOrEqual(l.paneWidth, Layout.paneMax)
                XCTAssertEqual(l.list == .none, !own)
            }
        }
    }

    /// Only a pane over the coordinator can be wide enough for the list and a task: beside it, or in a narrow portrait
    /// window, a task opens in the list's place.
    func testTheListAndATaskStandBesideEachOtherOnlyInAWidePane() {
        XCTAssertLessThan(Layout.paneMax, Layout.listAndTaskFrom)
        XCTAssertGreaterThanOrEqual(1440 - sidebar, Layout.listAndTaskFrom, "a portrait monitor has room")
        XCTAssertLessThan(900 - sidebar, Layout.listAndTaskFrom, "a narrow portrait window has not")
        XCTAssertGreaterThanOrEqual(Layout.listAndTaskFrom - Layout.taskListWidth, 400, "a task beside the list stays readable")
    }

    func testTheConversationHasTheLargerShare() {
        let total: CGFloat = 1800
        let pane = Layout.paneHeight(total: total, ratio: MacProjectPanePrefs.defaultRatio)
        XCTAssertEqual(pane, 720)
        XCTAssertLessThan(pane, total - pane)
    }

    func testTheDividerLeavesRoomForBoth() {
        for total in stride(from: CGFloat(560), through: 2400, by: 40) {
            for ratio in [CGFloat(0), 0.24, 0.4, 0.64, 1] {
                let pane = Layout.paneHeight(total: total, ratio: ratio)
                XCTAssertGreaterThanOrEqual(pane, Layout.paneMinHeight, "\(total) at \(ratio)")
                XCTAssertGreaterThanOrEqual(total - pane, Layout.coordinatorMinHeight, "\(total) at \(ratio)")
            }
        }
        XCTAssertEqual(Layout.paneHeight(total: 400, ratio: 0.64), 180, "too low for both minimums: a fixed share")
        XCTAssertEqual(Layout.paneHeight(total: 0, ratio: 0.4), 0)
    }
}
