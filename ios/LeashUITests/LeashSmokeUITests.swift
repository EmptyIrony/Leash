import XCTest

/// Single physical-iPhone smoke test:
/// Launch -> connect to local fake bridge -> open conversation -> send one message -> receive reply -> did not crash.
@MainActor
final class LeashSmokeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testLaunchOpenChatSendMessageReceiveReply() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["LEASH_FAKE_BRIDGE_HOST"], !host.isEmpty,
              let port = env["LEASH_FAKE_BRIDGE_PORT"], !port.isEmpty else {
            throw XCTSkip("Set LEASH_FAKE_BRIDGE_HOST and LEASH_FAKE_BRIDGE_PORT to run the physical iPhone smoke test")
        }
        let token = env["LEASH_FAKE_BRIDGE_TOKEN"] ?? "leash-test-token"

        addUIInterruptionMonitor(withDescription: "System Permission Alerts") { alert in
            for label in ["Allow", "OK", "允许", "好"] {
                let button = alert.buttons[label]
                if button.exists {
                    button.tap()
                    return true
                }
            }
            return false
        }

        let bundleId = env["LEASH_TARGET_BUNDLE_ID"] ?? "dev.leash.personal"
        let app = XCUIApplication(bundleIdentifier: bundleId)
        app.launchArguments = [
            "-leash-test-host", host,
            "-leash-test-port", port,
            "-leash-test-token", token,
        ]
        app.launch()

        // 1. Open the recorded smoke conversation from the session list (the app starts on Projects).
        let chatsTab = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Chats", "对话"])).firstMatch
        XCTAssertTrue(chatsTab.waitForExistence(timeout: 15), "Chats tab did not appear")
        chatsTab.tap()
        let sessionById = app.descendants(matching: .any)["session-row-smoke-1"].firstMatch
        let sessionByText = app.staticTexts["Smoke Test Chat"].firstMatch
        let openedRow: XCUIElement
        if sessionById.waitForExistence(timeout: 15) {
            openedRow = sessionById
        } else {
            XCTAssertTrue(sessionByText.waitForExistence(timeout: 10), "Session 'Smoke Test Chat' did not appear from fake bridge")
            openedRow = sessionByText
        }
        openedRow.tap()

        // 2. Wait for the transcript history and composer to appear (proves opening chat did not crash).
        let composerReady = app.textFields["chat-composer-input"].waitForExistence(timeout: 15)
            || app.textViews["chat-composer-input"].waitForExistence(timeout: 5)
        XCTAssertTrue(composerReady, "Chat composer did not appear after opening conversation")
        let inputField = app.textFields["chat-composer-input"].exists
            ? app.textFields["chat-composer-input"]
            : app.textViews["chat-composer-input"]

        let initialReply = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Ready for smoke test."))
            .firstMatch
        XCTAssertTrue(initialReply.waitForExistence(timeout: 10), "Initial conversation history did not render")

        // 3. Type and send one message.
        let message = "smoke-hello"
        inputField.tap()
        inputField.typeText(message)

        let sendButton = app.buttons["chat-action-button"].firstMatch
        XCTAssertTrue(sendButton.waitForExistence(timeout: 5), "Send button not found")
        sendButton.tap()

        // 4. Verify the replayed streaming reply appears and the app stayed alive.
        let expectedReply = "SMOKE_REPLY_OK: \(message)"
        let replyElement = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", expectedReply))
            .firstMatch
        XCTAssertTrue(replyElement.waitForExistence(timeout: 15), "Expected reply '\(expectedReply)' did not appear")
        XCTAssertEqual(app.state, .runningForeground, "App must still be running in foreground without crashing")
    }
}
