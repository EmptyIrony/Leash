import Foundation
import XCTest
@testable import Leash

/// End-to-end integration tests driving real `AppModel` + `BridgeConnection` over WebSocket
/// against the replay-only fake bridge (`ios/Tests/FakeBridge/fake-bridge.mjs`).
/// No real bridge-rs or real coding agent is involved.
@MainActor
final class FakeBridgeReplayTests: XCTestCase {

    private func connectModel() async throws -> AppModel {
        let env = ProcessInfo.processInfo.environment
        guard let portStr = env["LEASH_FAKE_BRIDGE_PORT"], let port = Int(portStr), port > 0 else {
            throw XCTSkip("Set LEASH_FAKE_BRIDGE_PORT (start ios/Tests/FakeBridge/fake-bridge.mjs) to execute WebSocket replay tests")
        }
        let host = env["LEASH_FAKE_BRIDGE_HOST"] ?? "127.0.0.1"
        let token = env["LEASH_FAKE_BRIDGE_TOKEN"] ?? "leash-test-token"

        let model = AppModel(persisting: false)
        model.host = host
        model.port = port
        model.token = token
        model.reconfigure()

        let connected = await waitUntil(timeout: 5.0, "WebSocket ready") {
            model.isConnected && model.agentReady
        }
        XCTAssertTrue(connected, "AppModel failed to connect to fake bridge at \(host):\(port) (state: \(model.connection))")
        return model
    }

    func testReplayLiveThoughtCrashOverWebSocket() async throws {
        let model = try await connectModel()
        defer { model.link.disconnect() }

        let store = model.store(for: "live-thought-crash")
        await model.attach(store)

        XCTAssertTrue(store.attached)
        XCTAssertTrue(store.running)
        let items = store.displayItems()
        let ids = items.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "Live thought conversation from fake bridge must have unique row IDs")
        XCTAssertGreaterThanOrEqual(items.count, 5)
    }

    func testReplayFullTurnToolsDiffOverWebSocket() async throws {
        let model = try await connectModel()
        defer { model.link.disconnect() }

        let store = model.store(for: "full-turn-tools-diff")
        await model.attach(store)
        XCTAssertTrue(store.attached)

        model.send(store, text: "Fix the off-by-one bug in parser.swift", images: [])

        let finished = await waitUntil(timeout: 5.0, "full turn completion") {
            !store.running && store.lastStopReason == "end_turn" && store.entries.contains {
                if case .stats = $0 { return true }
                return false
            }
        }
        XCTAssertTrue(finished, "Full recorded turn did not complete")
        model.flushAllBufferedChunks()

        let items = store.displayItems()
        let ids = items.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count)

        let answers = items.compactMap { if case .answer(let m) = $0 { return m.text }; return nil }
        XCTAssertEqual(answers.last, "Fixed the off-by-one bug in `parser.swift` and verified all 12 tests pass.")

        let changes = items.compactMap { if case .changes(let c) = $0 { return c }; return nil }
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].files.map(\.path), ["/tmp/leash-demo/parser.swift"])
        XCTAssertTrue(changes[0].canCommit)

        // Command preamble stripping from agy output
        let execTool = store.toolIndex["t-exec-1"]
        if case .text(let out)? = execTool?.content.first {
            XCTAssertEqual(out, "All 12 tests passed.")
        } else {
            XCTFail("Expected stripped text output on t-exec-1")
        }

        // Duplicate command names from attach must be deduped
        XCTAssertEqual(store.commands.map(\.name), ["review"])
    }

    func testReplaySubagentAndPermissionOverWebSocket() async throws {
        let model = try await connectModel()
        defer { model.link.disconnect() }

        let store = model.store(for: "subagent-and-permission")
        store.agent = "claude"
        await model.attach(store)

        model.send(store, text: "Delegate repo audit", images: [])

        let finished = await waitUntil(timeout: 5.0, "subagent turn completion") {
            !store.running && !model.running.contains("subagent-and-permission") && store.lastStopReason == "end_turn"
        }
        XCTAssertTrue(finished)
        model.flushAllBufferedChunks()

        let child = try XCTUnwrap(store.subagent("child-1"))
        XCTAssertEqual(child.model, "Sonnet 4")
        XCTAssertEqual(child.lineage, Set(["child-1", "grand-1"]))
        XCTAssertTrue(model.pending.isEmpty)
    }

    func testReplayReconnectCatchupAndEpochResyncOverWebSocket() async throws {
        let model = try await connectModel()
        defer { model.link.disconnect() }

        let store = model.store(for: "reconnect-and-catchup")
        // 1. Initial compacted snapshot (non-monotonic seq 8 before seq 7)
        await model.attach(store)
        XCTAssertEqual(store.epoch, "epoch-1")
        XCTAssertEqual(store.lastSeq, 8)
        XCTAssertEqual(store.entries.count, 4)

        // 2. Incremental catch-up (reset: false, seq 9..10)
        await model.attach(store)
        XCTAssertEqual(store.epoch, "epoch-1")
        XCTAssertEqual(store.lastSeq, 10)
        if case .message(let m)? = store.entries.last {
            XCTAssertEqual(m.text, "part 1 part 2 part 3.")
        } else {
            XCTFail("Expected merged catch-up text")
        }

        // 3. Agent restart -> epoch-2 reset snapshot
        await model.attach(store)
        XCTAssertEqual(store.epoch, "epoch-2")
        XCTAssertEqual(store.lastSeq, 3)
        XCTAssertFalse(store.running)
        XCTAssertEqual(store.lastStopReason, "agent_exited")
    }

    func testReplaySmokeConversationRoundTripOverWebSocket() async throws {
        let model = try await connectModel()
        defer { model.link.disconnect() }

        await model.refreshSessions()
        XCTAssertTrue(model.sessions.contains { $0.id == "smoke-1" })

        let store = model.store(for: "smoke-1")
        await model.attach(store)
        XCTAssertEqual(store.entries.count, 3)

        model.send(store, text: "hello-mac-replay", images: [])
        XCTAssertEqual(store.outgoing.count, 1)
        XCTAssertTrue(store.awaitsEcho)

        let replied = await waitUntil(timeout: 5.0, "smoke reply") {
            !store.running && store.entries.contains {
                if case .message(let m) = $0, m.role == .agent {
                    return m.text.contains("SMOKE_REPLY_OK: hello-mac-replay")
                }
                return false
            }
        }
        XCTAssertTrue(replied, "Did not receive expected recorded smoke reply")
        XCTAssertTrue(store.outgoing.isEmpty, "The bubble must be adopted by the bridge's echo")
    }

    /// End-to-end WebSocket regression for BUG #1:
    /// Live seq 13 arriving while catch-up attach [11, 12, 13] is in flight must not drop chunks 11 and 12.
    func testReplayBug1_CatchupRaceOverWebSocketDropsMissedChunks() async throws {
        let model = try await connectModel()
        defer { model.link.disconnect() }

        let store = model.store(for: "catchup-race")
        await model.attach(store)
        XCTAssertEqual(store.lastSeq, 10)

        // Second attach triggers fake-bridge's catchup-race: live seq 13 arrives before attach returns [11, 12, 13].
        await model.attach(store)
        model.flushAllBufferedChunks()

        let agentText = store.entries.compactMap { item -> String? in
            if case .message(let m) = item, m.role == .agent { return m.text }
            return nil
        }.joined()
        XCTAssertEqual(agentText, "[chunk-11][chunk-12][chunk-13]")
    }

    /// End-to-end WebSocket regression for BUG #3:
    /// Sending a message mid-turn when the bridge rejects it must set `composerError` AND give the text back.
    func testReplayBug3_MidTurnSendErrorDropsUnsentDraftOverWebSocket() async throws {
        let model = try await connectModel()
        defer { model.link.disconnect() }

        let store = model.store(for: "midturn-error")
        model.watch(store)
        await model.attach(store)
        XCTAssertTrue(store.running)

        model.send(store, text: "Important follow-up that must not vanish", images: [], steer: true)

        let gotError = await waitUntil(timeout: 3.0, "composer error") {
            store.composerError != nil
        }
        XCTAssertTrue(gotError, "Expected bridge error in composerError")
        XCTAssertEqual(
            model.takeBack(store)?.text,
            "Important follow-up that must not vanish",
            "Refused mid-turn prompt must go back into the composer so the user does not lose it"
        )
    }

    func testAgentUpdatesAreReadAndFollowedAcrossEvents() throws {
        let model = AppModel(persisting: false)
        model.handle(try BridgeFrames.ready(agents: [
            BridgeFrames.agent("agy", label: "Antigravity", canUpdate: true),
            BridgeFrames.agent("claude", label: "Claude Code"),
        ]))
        XCTAssertEqual(model.agent("agy")?.canUpdate, true)
        XCTAssertEqual(model.agent("claude")?.canUpdate, false)
        XCTAssertNil(model.agent("agy")?.update)

        let updating = AgentUpdate(state: .updating, failure: nil, detail: nil, version: nil, previousVersion: nil, at: 1_700_000_000_000)
        model.handle(try BridgeFrames.push("agent_update", AgentUpdatePush(agentId: "agy", update: updating)))
        XCTAssertEqual(model.agent("agy")?.isUpdating, true)
        XCTAssertEqual(model.agent("agy")?.update?.state, .updating)

        let updated = AgentUpdate(state: .updated, failure: nil, detail: nil, version: "1.6.1", previousVersion: "1.6.0", at: 1_700_000_005_000)
        model.handle(try BridgeFrames.push("agent_update", AgentUpdatePush(agentId: "agy", update: updated)))
        XCTAssertEqual(model.agent("agy")?.isUpdating, false)
        XCTAssertEqual(model.agent("agy")?.update?.state, .updated)
        XCTAssertEqual(model.agent("agy")?.update?.version, "1.6.1")

        let failed = AgentUpdate(state: .failed, failure: .cliNotFound, detail: nil, version: nil, previousVersion: nil, at: 1_700_000_009_000)
        XCTAssertEqual(failed.failureText, String(localized: "Update failed: the CLI is not on the computer"))
    }

    /// A push that does not match its type is dropped, not read with defaults, and the list says why.
    func testAMalformedAgentPushIsReportedNotGuessed() throws {
        let model = AppModel(persisting: false)
        model.handle(try BridgeFrames.ready(agents: [BridgeFrames.agent("agy")]))
        model.handle(["op": "agent", "agentId": "agy", "state": "down"])
        XCTAssertEqual(model.agent("agy")?.state, "ready")
        XCTAssertNotNil(model.sessionsError)

        let exited = AgentProblem(kind: .exited, code: 1, signal: nil, detail: "boom", install: nil)
        model.handle(try BridgeFrames.push("agent", AgentPush(agentId: "agy", agent: BridgeFrames.agent("agy", state: .down, error: exited))))
        XCTAssertEqual(model.agent("agy")?.state, "down")
        XCTAssertEqual(model.agentError, exited)
        XCTAssertEqual(exited.text, String(localized: "Exited with code \(1)") + "\nboom")
    }

    func testReplayRefusedSetAutoApproveOverWebSocketRestoresModeInForce() async throws {
        let model = try await connectModel()
        defer { model.link.disconnect() }

        let store = model.store(for: "smoke-1")
        await model.attach(store)
        store.agent = "agy"
        store.setConfigOptions(.array([
            [
                "id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": "default",
                "options": [
                    ["value": "default", "name": "Default"],
                    ["value": "auto", "name": "Auto"],
                ],
            ],
        ]))
        XCTAssertTrue(model.hasTurbo("agy"))
        XCTAssertFalse(store.autoApprove)

        // fake-bridge rejects `bridge/setAutoApprove` with RPC error -32601.
        model.choose(mode: "turbo", for: store)
        let settled = await waitUntil(timeout: 3.0, "bridge/setAutoApprove RPC refusal") {
            store.composerError != nil && !store.autoApprove
        }
        XCTAssertTrue(settled, "Refused bridge/setAutoApprove over WebSocket must roll back autoApprove")
        XCTAssertFalse(store.autoApprove)
        XCTAssertEqual(store.modeOption?.current.string, "default")
    }

}
