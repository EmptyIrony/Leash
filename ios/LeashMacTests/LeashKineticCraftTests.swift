import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

@MainActor
final class LeashKineticCraftTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: MacIgnitionOverlay.enabledDefaultsKey)
        UserDefaults.standard.removeObject(forKey: MacAmbientPillController.enabledDefaultsKey)
        UserDefaults.standard.removeObject(forKey: MacAmbientPillController.alwaysShowDefaultsKey)
        super.tearDown()
    }

    func testIgnitionDefaultsToEnabled() {
        UserDefaults.standard.removeObject(forKey: MacIgnitionOverlay.enabledDefaultsKey)
        XCTAssertTrue(MacIgnitionOverlay.isEnabled)
    }

    func testSecondOpinionExtractsLatestExchangeAndBuildsFocusedPrompt() {
        let store = ChatStore(sessionId: "ses-test")
        store.agent = "claude"
        store.cwd = "/Users/tester/workspace/Leash"
        let user = MessageItem(role: .user, text: "Refactor the cache layer to avoid races.", messageId: nil)
        let agent = MessageItem(role: .agent, text: "I moved cache mutations onto an actor and added unit tests.", messageId: nil)
        store.entries = [.message(user), .message(agent)]

        XCTAssertTrue(MacSecondOpinion.hasAssistantResponse(in: store))
        let exchange = MacSecondOpinion.extractLatestExchange(from: store)
        XCTAssertNotNil(exchange)
        XCTAssertEqual(exchange?.userPrompt, "Refactor the cache layer to avoid races.")
        XCTAssertEqual(exchange?.assistantResponse, "I moved cache mutations onto an actor and added unit tests.")
        XCTAssertFalse(exchange?.responseTruncated ?? true)

        if let exchange {
            let prompt = MacSecondOpinion.buildReviewPrompt(
                exchange: exchange,
                fromAgentLabel: "Claude Code",
                focus: .bugs,
                customNote: "Focus on cancellation handling."
            )
            XCTAssertTrue(prompt.contains("Claude Code"))
            XCTAssertTrue(prompt.contains("Focus on cancellation handling."))
            XCTAssertTrue(prompt.contains("Refactor the cache layer"))
        }
    }

    func testSecondOpinionTruncatesOversizedResponsesPreservingHeadAndTail() {
        let store = ChatStore(sessionId: "ses-long")
        store.agent = "agy"
        store.cwd = "/Users/tester/workspace/Leash"
        let head = "OPENING_CONTEXT_MARKER " + String(repeating: "A", count: 4500)
        let tail = String(repeating: "Z", count: 4500) + " FINAL_CONCLUSION_MARKER"
        store.entries = [
            .message(MessageItem(role: .user, text: "Summarize everything", messageId: nil)),
            .message(MessageItem(role: .agent, text: head + tail, messageId: nil))
        ]

        let exchange = MacSecondOpinion.extractLatestExchange(from: store)
        XCTAssertNotNil(exchange)
        XCTAssertTrue(exchange?.responseTruncated ?? false)
        XCTAssertTrue(exchange?.assistantResponse.contains("OPENING_CONTEXT_MARKER") ?? false)
        XCTAssertTrue(exchange?.assistantResponse.contains("FINAL_CONCLUSION_MARKER") ?? false)
    }

    func testAmbientPillTogglePinnedEnablesAndFlips() {
        let controller = MacAmbientPillController.shared
        controller.isEnabled = false
        controller.alwaysShow = false

        let pinned = controller.togglePinned()
        XCTAssertTrue(pinned)
        XCTAssertTrue(controller.isEnabled)
        XCTAssertTrue(controller.alwaysShow)

        let unpinned = controller.togglePinned()
        XCTAssertFalse(unpinned)
        XCTAssertFalse(controller.alwaysShow)
    }

    func testSplitPaneFocusedRoutingAndSwap() {
        let nav = MacNavigation()
        nav.select("s-a")
        XCTAssertFalse(nav.isSplitActive)
        XCTAssertEqual(nav.focusedPane, .primary)

        // Opening split focuses the split pane; sidebar clicks then update split, leaving primary intact.
        nav.openSplitView(sessionId: "s-b")
        XCTAssertTrue(nav.isSplitActive)
        XCTAssertEqual(nav.focusedPane, .split)
        XCTAssertEqual(nav.selection, "s-a")
        XCTAssertEqual(nav.splitSessionId, "s-b")

        nav.openConversation("s-c")
        XCTAssertEqual(nav.selection, "s-a")
        XCTAssertEqual(nav.splitSessionId, "s-c")

        // Clicking the primary pane's conversation while focused on split swaps them cleanly (no duplicate panes).
        nav.openConversation("s-a")
        XCTAssertEqual(nav.selection, "s-c")
        XCTAssertEqual(nav.splitSessionId, "s-a")

        // Focusing primary routes sidebar clicks back to primary without touching split.
        nav.focusPane(.primary)
        XCTAssertEqual(nav.focusedPane, .primary)
        nav.openConversation("s-d")
        XCTAssertEqual(nav.selection, "s-d")
        XCTAssertEqual(nav.splitSessionId, "s-a")

        // Closing split resets focus to primary.
        nav.showInspector = false
        XCTAssertFalse(nav.isSplitActive)
        XCTAssertEqual(nav.focusedPane, .primary)
    }

    func testShortTranscriptWheelScrollUpTriggersLoadEarlierAndPrependStaysAnchored() {
        let coordinator = MacTranscriptCoordinator()
        let scroll = coordinator.build()
        scroll.frame = NSRect(x: 0, y: 0, width: 640, height: 600)
        scroll.layoutSubtreeIfNeeded()

        let loaderID = AnyHashable("loader")
        coordinator.loaderRowID = loaderID
        var nearTopHits = 0
        coordinator.onNearTop = { nearTopHits += 1 }

        func rowView(_ height: CGFloat) -> AnyView {
            AnyView(Color.clear.frame(height: height))
        }

        let initialIDs: [AnyHashable] = [loaderID, AnyHashable("msg-1"), AnyHashable("msg-2")]
        let initialHeights: [CGFloat] = [36, 48, 48]
        coordinator.update(ids: initialIDs, content: { i in rowView(initialHeights[i]) }, contentVersion: 1)
        coordinator.apply(insets: EdgeInsets(top: 16, leading: 0, bottom: 20, trailing: 0))
        coordinator.layoutChanged()

        XCTAssertTrue(coordinator.positioned)
        XCTAssertTrue(coordinator.pinned, "Short transcript fits in viewport so it starts pinned")

        // Passive check while pinned must not auto-load unprompted.
        coordinator.checkNearTop(scrollingUp: false)
        XCTAssertEqual(nearTopHits, 0)

        // Upward wheel scroll while at top of a short transcript must trigger loading earlier messages.
        coordinator.checkNearTop(scrollingUp: true)
        XCTAssertEqual(nearTopHits, 1)

        // Prepending older rows above msg-1 clamps cleanly to endY without jumping to row 0 or starting a spring glide.
        let olderIDs = (1...20).map { AnyHashable("old-\($0)") }
        let nextIDs: [AnyHashable] = [loaderID] + olderIDs + [AnyHashable("msg-1"), AnyHashable("msg-2")]
        let nextHeights: [CGFloat] = [36] + Array(repeating: 80, count: 20) + [48, 48]
        coordinator.update(ids: nextIDs, content: { i in rowView(nextHeights[i]) }, contentVersion: 2)

        XCTAssertNil(coordinator.follower, "Prepending earlier messages should anchor immediately without spring gliding from row 0")
        XCTAssertEqual(scroll.contentView.bounds.origin.y, coordinator.endY, accuracy: 1.0)
        XCTAssertGreaterThan(coordinator.contentHeight, scroll.contentView.bounds.height)
    }
}
