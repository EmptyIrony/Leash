import CoreGraphics
import XCTest
@testable import Leash

final class TranscriptScrollGeometryTests: XCTestCase {
    // Representative iPhone 16 Pro portrait metrics (pt).
    private let screenH: CGFloat = 852
    private let coordinatorTop: CGFloat = 156 // status bar + nav bar + segment picker
    private let normalTop: CGFloat = 110
    private let dockH: CGFloat = 116
    private let homeH: CGFloat = 34
    private let keyboardH: CGFloat = 336 // Chinese / WeChat input keyboard

    private func visibleLastRowBottom(contentHeight: CGFloat, offsetY: CGFloat) -> CGFloat {
        contentHeight - offsetY
    }

    func testKeyboardClosedBottomGapUnchanged() {
        let vp = TranscriptScrollGeometry.Viewport(
            topSafeInset: coordinatorTop,
            bottomSafeInset: homeH + dockH,
            safeHeight: screenH - coordinatorTop - (homeH + dockH),
            topPadding: 8,
            bottomPadding: 6
        )
        let insets = TranscriptScrollGeometry.effectiveInsets(for: vp, tableHeight: screenH)
        XCTAssertEqual(insets.top, coordinatorTop + 8)
        XCTAssertEqual(insets.bottom, homeH + dockH + 6)

        let endY = TranscriptScrollGeometry.endY(contentHeight: 1400, tableHeight: screenH, insets: insets)
        let composerTop = screenH - homeH - dockH
        XCTAssertEqual(visibleLastRowBottom(contentHeight: 1400, offsetY: endY), composerTop - 6)
    }

    func testKeyboardOpenFullHeightTableKeepsLastRowAboveComposer() {
        let vp = TranscriptScrollGeometry.Viewport(
            topSafeInset: coordinatorTop,
            bottomSafeInset: keyboardH + dockH,
            safeHeight: screenH - coordinatorTop - (keyboardH + dockH),
            topPadding: 8,
            bottomPadding: 6
        )
        let insets = TranscriptScrollGeometry.effectiveInsets(for: vp, tableHeight: screenH)
        XCTAssertEqual(insets.top, coordinatorTop + 8)
        XCTAssertEqual(insets.bottom, keyboardH + dockH + 6)

        let endY = TranscriptScrollGeometry.endY(contentHeight: 1400, tableHeight: screenH, insets: insets)
        let composerTop = screenH - keyboardH - dockH // 400pt
        XCTAssertEqual(visibleLastRowBottom(contentHeight: 1400, offsetY: endY), composerTop - 6)
        XCTAssertGreaterThan(visibleLastRowBottom(contentHeight: 1400, offsetY: endY), coordinatorTop)
    }

    func testKeyboardOpenShortenedTableNeverDoubleCountsKeyboard() {
        // Even if a parent container shortens the table by the keyboard height, subtracting the shortfall
        // keeps the last row in the exact same position above the composer.
        let vp = TranscriptScrollGeometry.Viewport(
            topSafeInset: coordinatorTop,
            bottomSafeInset: keyboardH + dockH,
            safeHeight: screenH - coordinatorTop - (keyboardH + dockH),
            topPadding: 8,
            bottomPadding: 6
        )
        let shortenedHeight = screenH - keyboardH // 516pt
        let insets = TranscriptScrollGeometry.effectiveInsets(for: vp, tableHeight: shortenedHeight)
        XCTAssertEqual(insets.bottom, dockH + 6)

        let endY = TranscriptScrollGeometry.endY(contentHeight: 1400, tableHeight: shortenedHeight, insets: insets)
        let composerTop = screenH - keyboardH - dockH
        XCTAssertEqual(visibleLastRowBottom(contentHeight: 1400, offsetY: endY), composerTop - 6)
    }

    func testKeyboardHeightChangesAndGrowingComposerAndTrays() {
        for (extraKeyboard, extraDock) in [(0 as CGFloat, 0 as CGFloat), (44, 0), (-30, 84), (60, 140)] {
            let k = keyboardH + extraKeyboard
            let d = dockH + extraDock
            let vp = TranscriptScrollGeometry.Viewport(
                topSafeInset: normalTop,
                bottomSafeInset: k + d,
                safeHeight: screenH - normalTop - (k + d),
                topPadding: 8,
                bottomPadding: 6
            )
            let insets = TranscriptScrollGeometry.effectiveInsets(for: vp, tableHeight: screenH)
            let endY = TranscriptScrollGeometry.endY(contentHeight: 2000, tableHeight: screenH, insets: insets)
            XCTAssertEqual(visibleLastRowBottom(contentHeight: 2000, offsetY: endY), screenH - k - d - 6)
        }
    }

    func testShortConversationsStayTopAlignedOrScrollJustEnough() {
        let closedVP = TranscriptScrollGeometry.Viewport(
            topSafeInset: coordinatorTop,
            bottomSafeInset: homeH + dockH,
            safeHeight: screenH - coordinatorTop - (homeH + dockH),
            topPadding: 8,
            bottomPadding: 6
        )
        let openVP = TranscriptScrollGeometry.Viewport(
            topSafeInset: coordinatorTop,
            bottomSafeInset: keyboardH + dockH,
            safeHeight: screenH - coordinatorTop - (keyboardH + dockH),
            topPadding: 8,
            bottomPadding: 6
        )
        let closedInsets = TranscriptScrollGeometry.effectiveInsets(for: closedVP, tableHeight: screenH)
        let openInsets = TranscriptScrollGeometry.effectiveInsets(for: openVP, tableHeight: screenH)

        // 1. Very short conversation (120pt) fits even with keyboard open -> stays pinned to top (-164).
        let tinyClosed = TranscriptScrollGeometry.endY(contentHeight: 120, tableHeight: screenH, insets: closedInsets)
        let tinyOpen = TranscriptScrollGeometry.endY(contentHeight: 120, tableHeight: screenH, insets: openInsets)
        XCTAssertEqual(tinyClosed, -(coordinatorTop + 8))
        XCTAssertEqual(tinyOpen, -(coordinatorTop + 8))

        // 2. Medium-short conversation (350pt) fits closed (532pt visible), overflows open (230pt visible).
        let medClosed = TranscriptScrollGeometry.endY(contentHeight: 350, tableHeight: screenH, insets: closedInsets)
        let medOpen = TranscriptScrollGeometry.endY(contentHeight: 350, tableHeight: screenH, insets: openInsets)
        XCTAssertEqual(medClosed, -(coordinatorTop + 8))
        XCTAssertEqual(visibleLastRowBottom(contentHeight: 350, offsetY: medOpen), screenH - keyboardH - dockH - 6)
    }

    func testScrolledUpReadingPositionPreservedWhenKeyboardOpens() {
        let openVP = TranscriptScrollGeometry.Viewport(
            topSafeInset: coordinatorTop,
            bottomSafeInset: keyboardH + dockH,
            safeHeight: screenH - coordinatorTop - (keyboardH + dockH),
            topPadding: 8,
            bottomPadding: 6
        )
        let openInsets = TranscriptScrollGeometry.effectiveInsets(for: openVP, tableHeight: screenH)
        let readingY: CGFloat = 220
        XCTAssertEqual(
            TranscriptScrollGeometry.clampedY(readingY, contentHeight: 2000, tableHeight: screenH, insets: openInsets),
            readingY
        )
    }

    func testLandscapeWithKeyboard() {
        let h: CGFloat = 393
        let top: CGFloat = 54
        let k: CGFloat = 205
        let d: CGFloat = 104
        let vp = TranscriptScrollGeometry.Viewport(
            topSafeInset: top,
            bottomSafeInset: k + d,
            safeHeight: h - top - (k + d),
            topPadding: 8,
            bottomPadding: 6
        )
        let insets = TranscriptScrollGeometry.effectiveInsets(for: vp, tableHeight: h)
        let endY = TranscriptScrollGeometry.endY(contentHeight: 1200, tableHeight: h, insets: insets)
        XCTAssertEqual(visibleLastRowBottom(contentHeight: 1200, offsetY: endY), h - k - d - 6)
    }

    func testGlideBottomInsetPreventsClampDuringKeyboardClose() {
        let contentH: CGFloat = 1400
        let openBottom = keyboardH + dockH + 6 // 458
        let closedBottom = homeH + dockH + 6   // 156
        let openEndY = TranscriptScrollGeometry.endY(
            contentHeight: contentH,
            tableHeight: screenH,
            insets: .init(top: coordinatorTop + 8, bottom: openBottom)
        )
        let closedEndY = TranscriptScrollGeometry.endY(
            contentHeight: contentH,
            tableHeight: screenH,
            insets: .init(top: coordinatorTop + 8, bottom: closedBottom)
        )

        // At every step from openEndY down to closedEndY, the temporary bottom inset keeps offsetY <= maxOffset
        // and lands exactly on closedBottom at closedEndY.
        for fraction in stride(from: 0.0, through: 1.0, by: 0.25) {
            let y = openEndY + (closedEndY - openEndY) * CGFloat(fraction)
            let stepBottom = TranscriptScrollGeometry.glideBottomInset(
                offsetY: y,
                contentHeight: contentH,
                tableHeight: screenH,
                targetBottomInset: closedBottom
            )
            let maxAllowed = TranscriptScrollGeometry.endY(
                contentHeight: contentH,
                tableHeight: screenH,
                insets: .init(top: coordinatorTop + 8, bottom: stepBottom)
            )
            XCTAssertGreaterThanOrEqual(maxAllowed, y - 0.001)
            XCTAssertGreaterThanOrEqual(stepBottom, closedBottom)
        }
        XCTAssertEqual(
            TranscriptScrollGeometry.glideBottomInset(
                offsetY: closedEndY,
                contentHeight: contentH,
                tableHeight: screenH,
                targetBottomInset: closedBottom
            ),
            closedBottom
        )
    }

    func testBeforeLayoutZeroTableHeightUsesRawBottomInset() {
        let vp = TranscriptScrollGeometry.Viewport(
            topSafeInset: coordinatorTop,
            bottomSafeInset: homeH + dockH,
            safeHeight: screenH - coordinatorTop - (homeH + dockH),
            topPadding: 8,
            bottomPadding: 6
        )
        let insets = TranscriptScrollGeometry.effectiveInsets(for: vp, tableHeight: 0)
        XCTAssertEqual(insets.top, coordinatorTop + 8)
        XCTAssertEqual(insets.bottom, homeH + dockH + 6)
    }
}
