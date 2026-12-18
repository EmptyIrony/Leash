import Foundation
import XCTest
@testable import Leash

@MainActor
final class LeashKineticCraftTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: LeashSoundEngine.enabledDefaultsKey)
        UserDefaults.standard.removeObject(forKey: MacIgnitionOverlay.enabledDefaultsKey)
        UserDefaults.standard.removeObject(forKey: MacAmbientPillController.enabledDefaultsKey)
        UserDefaults.standard.removeObject(forKey: MacAmbientPillController.alwaysShowDefaultsKey)
        super.tearDown()
    }

    func testAllSixUnifiedSFXAssetsAreBundled() {
        let engine = LeashSoundEngine.shared
        for sound in LeashSound.allCases {
            let url = engine.resolveURL(for: sound)
            XCTAssertNotNil(url, "Expected bundled audio asset for \(sound.rawValue)")
            if let url {
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Audio file missing at \(url.path)")
            }
        }
    }

    func testSoundEngineAndIgnitionDefaultToEnabled() {
        UserDefaults.standard.removeObject(forKey: LeashSoundEngine.enabledDefaultsKey)
        UserDefaults.standard.removeObject(forKey: MacIgnitionOverlay.enabledDefaultsKey)

        XCTAssertTrue(LeashSoundEngine.shared.isEnabled)
        XCTAssertTrue(MacIgnitionOverlay.isEnabled)

        LeashSoundEngine.shared.isEnabled = false
        XCTAssertFalse(LeashSoundEngine.shared.isEnabled)
        LeashSoundEngine.shared.isEnabled = true
        XCTAssertTrue(LeashSoundEngine.shared.isEnabled)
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
}
