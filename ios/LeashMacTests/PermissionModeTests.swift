import Foundation
import XCTest
@testable import Leash

@MainActor
final class PermissionModeTests: XCTestCase {
    private func sampleConfigOptions(currentMode: String = "default") -> JSON {
        .array([
            [
                "id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": .string(currentMode),
                "options": [
                    ["value": "default", "name": "Default"],
                    ["value": "auto", "name": "Auto"],
                    ["value": "plan", "name": "Plan"],
                ],
            ],
        ])
    }

    private func sampleModes(currentMode: String = "default") -> JSON {
        [
            "currentModeId": .string(currentMode),
            "availableModes": [
                ["id": "default", "name": "Default"],
                ["id": "auto", "name": "Auto"],
                ["id": "plan", "name": "Plan"],
            ],
        ]
    }

    func testEmptyConfigOptionsAndModesDoNotOverwriteKnownOptions() {
        let store = ChatStore(sessionId: "mode-empty")
        store.setConfigOptions(sampleConfigOptions(currentMode: "auto"))
        store.setModes(sampleModes(currentMode: "auto"))

        store.setConfigOptions(.array([]))
        store.setModes(["availableModes": []])

        XCTAssertEqual(store.modeOption?.current.string, "auto", "Empty configOptions must not wipe known options")
        XCTAssertEqual(store.modes.map(\.id), ["default", "auto", "plan"], "Empty availableModes must not wipe known modes")
        XCTAssertEqual(store.currentMode, "auto", "Modes payload without currentModeId must not wipe currentMode")
    }

    func testCurrentModeUpdateMovesModeOptionShownByControl() {
        let store = ChatStore(sessionId: "mode-update")
        store.setConfigOptions(sampleConfigOptions(currentMode: "default"))
        store.setModes(sampleModes(currentMode: "default"))

        store.ingest(seq: 1, update: ["sessionUpdate": "current_mode_update", "currentModeId": "plan"], live: true)

        XCTAssertEqual(store.currentMode, "plan")
        XCTAssertEqual(store.modeOption?.current.string, "plan", "current_mode_update must update modeOption so the control shows the new mode")
    }

    func testRefusedSetAutoApproveRestoresModeInForce() async throws {
        let model = AppModel(persisting: false)
        model.handle(try BridgeFrames.ready(agents: [BridgeFrames.agent("agy", turbo: true)]))
        let store = model.store(for: "mode-refuse")
        store.agent = "agy"
        store.setConfigOptions(sampleConfigOptions(currentMode: "default"))
        store.setModes(sampleModes(currentMode: "default"))

        // 1. iPhone & Mac chat dock path: `choose(mode:for:)` when bridge refuses setAutoApprove.
        model.choose(mode: "turbo", for: store)
        let settled = await waitUntil(timeout: 2.0, "choose(mode:) refusal settles") {
            !store.autoApprove && store.composerError != nil
        }
        XCTAssertTrue(settled, "Refused setAutoApprove must roll back autoApprove and report error")
        XCTAssertFalse(store.autoApprove)
        XCTAssertEqual(store.modeOption?.current.string, "default")
        let displayedAfterDock = store.autoApprove && model.hasTurbo(store.agent) ? "turbo" : (store.modeOption?.current.string ?? store.currentMode ?? "default")
        XCTAssertEqual(displayedAfterDock, "default")

        // 2. Mac welcome path: `chooseModeAsync(_:for:)` when bridge refuses setAutoApprove.
        store.composerError = nil
        await model.chooseModeAsync("turbo", for: store)
        XCTAssertFalse(store.autoApprove, "Refused chooseModeAsync must roll back autoApprove")
        XCTAssertEqual(store.modeOption?.current.string, "default")
        XCTAssertNotNil(store.composerError)

        // 3. Refused `setConfig` for a non-Turbo mode must also restore the mode in force.
        store.composerError = nil
        model.choose(mode: "plan", for: store)
        let configSettled = await waitUntil(timeout: 2.0, "setConfig refusal settles") {
            store.composerError != nil
        }
        XCTAssertTrue(configSettled)
        XCTAssertEqual(store.modeOption?.current.string, "default", "Refused set_config_option must roll back modeOption")
    }
}
