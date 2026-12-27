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
                      sidebar: CGFloat? = nil, paneWidth: CGFloat? = nil) -> Layout {
        Layout.resolve(size: CGSize(width: w - (sidebar ?? self.sidebar), height: h - toolbar), window: CGSize(width: w, height: h),
                       placement: placement, current: current, preferredPaneWidth: paneWidth)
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
        // the same for the width that both need (turning points unchanged from 800 pt workspace width)
        let room = Layout.sideMinWidth + sidebar
        XCTAssertEqual(room, 800 + sidebar)
        XCTAssertEqual(main(room + 10, 800, from: .stacked).kind, .stacked)
        XCTAssertEqual(main(room + 10, 800, from: .side).kind, .side)
        XCTAssertEqual(main(room - 1, 800, from: .side).kind, .stacked)
        XCTAssertEqual(main(room + Layout.widthSlack, 800, from: .stacked).kind, .side)
        // Projects window's own list collapses from full to rail at the same 800 pt remaining width
        let full = Layout.resolve(size: CGSize(width: 1032, height: 700), window: CGSize(width: 1032, height: 700), placement: .auto, ownList: true)
        let rail = Layout.resolve(size: CGSize(width: 1031, height: 700), window: CGSize(width: 1031, height: 700), placement: .auto, ownList: true)
        XCTAssertEqual(full.list, .full)
        XCTAssertEqual(rail.list, .rail)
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
                for preferred in [nil, 200, 300, 360, 480, 560, 700] as [CGFloat?] {
                    let size = CGSize(width: w, height: 700)
                    let l = Layout.resolve(size: size, window: size, placement: .auto, ownList: own, preferredPaneWidth: preferred)
                    guard l.kind == .side else { continue }
                    XCTAssertGreaterThanOrEqual(w - l.list.width - l.paneWidth, Layout.coordinatorMin, "at \(w)")
                    XCTAssertGreaterThanOrEqual(l.paneWidth, Layout.paneMin)
                    XCTAssertLessThanOrEqual(l.paneWidth, Layout.paneMax)
                    XCTAssertEqual(l.list == .none, !own)
                }
            }
        }
    }

    func testDefaultPaneWidthIs360WheneverThereIsRoom() {
        for w in [1280, 1440, 1920, 2560] as [CGFloat] {
            let l = main(w, 900)
            XCTAssertEqual(l.kind, .side)
            XCTAssertEqual(l.paneWidth, 360, "window width \(w)")
        }
        // exact minimum width that fits 360 + coordinatorMin (460) = 820 workspace (+ 310 sidebar = 1130)
        XCTAssertEqual(main(1130, 800).paneWidth, 360)
        // smaller side window clamps below 360 to preserve coordinatorMin (460)
        XCTAssertEqual(main(1110, 800).paneWidth, 340)
    }

    func testPaneWidthClampsAtBothEndsAndInSmallWindows() {
        // wide window: clamps to 300...560
        XCTAssertEqual(main(1920, 970, paneWidth: 220).paneWidth, 300)
        XCTAssertEqual(main(1920, 970, paneWidth: 300).paneWidth, 300)
        XCTAssertEqual(main(1920, 970, paneWidth: 440).paneWidth, 440)
        XCTAssertEqual(main(1920, 970, paneWidth: 560).paneWidth, 560)
        XCTAssertEqual(main(1920, 970, paneWidth: 720).paneWidth, 560)
        // 1280 window (970 workspace): 560 clamps to 510 so coordinator keeps 460
        XCTAssertEqual(main(1280, 800, paneWidth: 560).paneWidth, 510)
        XCTAssertEqual(main(1280, 800, paneWidth: 300).paneWidth, 300)
        // forced side at 760 workspace (+ 310 sidebar = 1070): clamps to 300 so coordinator keeps 460
        XCTAssertEqual(main(1070, 900, .trailing, paneWidth: 420).paneWidth, 300)
    }

    func testRememberedPaneWidthSurvivesShrinkingAndRestoresSeparatelyFromPortrait() {
        let prefs = MacProjectPanePrefs.shared
        let before = (prefs.paneWidth, prefs.dragged)
        defer {
            prefs.paneWidth = before.0
            prefs.dragged = before.1
        }
        prefs.paneWidth = 520
        prefs.dragged = [.overview: 0.35]

        // shrunk window clamps display to 340 without mutating the remembered 520
        XCTAssertEqual(main(1110, 800, paneWidth: prefs.paneWidth).paneWidth, 340)
        XCTAssertEqual(prefs.paneWidth, 520)
        // when the window widens again, 520 returns
        XCTAssertEqual(main(1920, 970, paneWidth: prefs.paneWidth).paneWidth, 520)
        XCTAssertEqual(UserDefaults.standard.double(forKey: "projectsPaneWidth"), 520)
        // resetting width does not disturb portrait heights
        prefs.paneWidth = nil
        XCTAssertEqual(main(1920, 970, paneWidth: prefs.paneWidth).paneWidth, 360)
        XCTAssertEqual(prefs.dragged[.overview], 0.35)
    }

    func testTranscriptEffectiveWidthStaysStableAboveReadingWidth() {
        let coord = MacTranscriptCoordinator()
        XCTAssertEqual(coord.effectiveWidth(1250), Theme.readingWidth)
        XCTAssertEqual(coord.effectiveWidth(900), Theme.readingWidth)
        XCTAssertEqual(coord.effectiveWidth(700), Theme.readingWidth)
        XCTAssertEqual(coord.effectiveWidth(610), 610)
    }

    // MARK: the pane over the coordinator

    func testTheOverviewIsAsTallAsItsRowsUpToAThird() {
        let total: CGFloat = 1800
        XCTAssertEqual(Layout.paneHeight(total: total, content: .overview, needs: 330, dragged: nil), 330)
        XCTAssertEqual(Layout.paneHeight(total: total, content: .overview, needs: 90, dragged: nil), 90, "one task leaves no hole")
        XCTAssertEqual(Layout.paneHeight(total: total, content: .overview, needs: 2000, dragged: nil), 600)
    }

    func testAnOpenedTaskTakesUpTo45Percent() {
        let total: CGFloat = 1800
        XCTAssertEqual(Layout.paneHeight(total: total, content: .page, needs: 730, dragged: nil), 730)
        XCTAssertEqual(Layout.paneHeight(total: total, content: .page, needs: 3000, dragged: nil), 810)
        XCTAssertEqual(Layout.paneHeight(total: total, content: .page, needs: nil, dragged: nil), 810, "notes and reports take what they get")
    }

    func testADraggedDividerWinsAndLeavesRoomForBoth() {
        XCTAssertEqual(Layout.paneHeight(total: 1800, content: .overview, needs: 330, dragged: 0.5), 900)
        XCTAssertEqual(Layout.paneHeight(total: 1800, content: .page, needs: 730, dragged: 0.2), 360)
        for total in stride(from: CGFloat(560), through: 2400, by: 40) {
            for content in [Layout.Content.overview, .page] {
                for dragged in [nil, 0, 0.24, 0.64, 1] as [CGFloat?] {
                    let pane = Layout.paneHeight(total: total, content: content, needs: nil, dragged: dragged)
                    XCTAssertGreaterThanOrEqual(pane, content.minHeight, "\(total)")
                    XCTAssertGreaterThanOrEqual(total - pane, Layout.coordinatorMinHeight, "\(total)")
                }
            }
        }
        XCTAssertEqual(Layout.paneHeight(total: 400, content: .page, needs: nil, dragged: 0.64), 180, "too low for both minimums: a fixed share")
        XCTAssertEqual(Layout.paneHeight(total: 0, content: .overview, needs: nil, dragged: nil), 0)
    }

    func testTheTimelineLeavesMoreThanHalfToTheRows() {
        for w in stride(from: Layout.pagingBelow, through: 2000, by: 20) {
            XCTAssertLessThan(Layout.timelineWidth(in: w), w / 2, "at \(w)")
        }
        XCTAssertEqual(Layout.timelineWidth(in: 862), 344)
    }

    func testTheArrowKeysStopAtTheEnds() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(Layout.neighbour(of: nil, step: 1, in: ids), "a")
        XCTAssertEqual(Layout.neighbour(of: "a", step: 1, in: ids), "b")
        XCTAssertEqual(Layout.neighbour(of: "c", step: 1, in: ids), "c")
        XCTAssertEqual(Layout.neighbour(of: "a", step: -1, in: ids), "a")
        XCTAssertEqual(Layout.neighbour(of: "gone", step: 1, in: ids), "a")
        XCTAssertNil(Layout.neighbour(of: "a", step: 1, in: []))
    }
}
