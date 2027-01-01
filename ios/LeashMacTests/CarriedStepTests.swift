import Foundation
import XCTest
@testable import Leash

/// What a running turn shows between a message sent into it and the agent taking that message up (android CarriedStepTest).
@MainActor
final class CarriedStepTests: XCTestCase {
    private func chunk(_ kind: String, _ t: String, meta: JSON = .null) -> JSON {
        ["sessionUpdate": .string(kind), "content": ["type": "text", "text": .string(t)], "_meta": meta]
    }
    private func user(_ t: String) -> JSON {
        chunk("user_message_chunk", t, meta: ["leash": ["synthetic": true, "promptId": .string(t)]])
    }
    private func tool(_ id: String, kind: String = "execute", status: String = "in_progress") -> JSON {
        ["sessionUpdate": "tool_call", "toolCallId": .string(id), "title": .string(id), "kind": .string(kind), "status": .string(status),
         "rawInput": ["command": .string(id)]]
    }
    private func toolIs(_ id: String, _ status: String) -> JSON {
        ["sessionUpdate": "tool_call_update", "toolCallId": .string(id), "status": .string(status)]
    }
    private func subagent(_ id: String, _ state: String) -> JSON {
        ["sessionUpdate": "subagent_update", "sessionId": .string(id), "title": .string(id), "state": ["state": .string(state)]]
    }
    private func ended(_ reason: String) -> JSON {
        ["sessionUpdate": "leash_turn_stats", "stopReason": .string(reason), "durationMs": 1000]
    }

    private func feed(_ s: ChatStore, _ updates: JSON...) {
        for u in updates { s.ingest(seq: s.lastSeq + 1, update: u, live: true) }
    }
    private func running(_ agent: String = "claude", _ updates: JSON...) -> ChatStore {
        let s = ChatStore(sessionId: "s1")
        s.agent = agent
        s.running = true
        for u in updates { feed(s, u) }
        return s
    }
    private func groups(_ s: ChatStore) -> [ActivityGroup] {
        s.displayItems().compactMap { if case .activity(let g) = $0 { return g }; return nil }
    }
    private func segments(_ s: ChatStore) -> [StepSegment] {
        s.displayItems().compactMap { if case .segment(let seg) = $0 { return seg }; return nil }
    }
    private func live(_ s: ChatStore) throws -> ActivityGroup { try XCTUnwrap(groups(s).last { $0.live }) }
    private func runLine(_ cmd: String) -> String { String(localized: "Running \(cmd)…") }

    private func assertCarried(_ s: ChatStore, _ id: String, messageNext: Bool = true, line: UInt = #line) throws {
        let g = try live(s)
        let carried = try XCTUnwrap(g.carried, line: line)
        let expected = try XCTUnwrap(s.entries.first {
            switch $0 {
            case .tool(let t): return t.toolCallId == id
            case .subagent(let a): return a.sessionId == id
            default: return false
            }
        }, line: line)
        XCTAssertEqual(carried.step.id, expected.id, line: line)
        XCTAssertEqual(carried.messageNext, messageNext, line: line)
        XCTAssertEqual(g.liveAction, carried.action, line: line)
        let above = try XCTUnwrap(groups(s).first { $0.id == g.carriedGroup }, line: line)
        XCTAssertTrue(above.working && !above.live, line: line)
        // the capsule says the same
        let snap = s.liveTelemetrySnapshot()
        XCTAssertEqual(snap.carried, carried.action, line: line)
        XCTAssertEqual(snap.phase, .tools, line: line)
    }

    private func assertWaits(_ s: ChatStore, line: UInt = #line) throws {
        XCTAssertNil(try live(s).carried, line: line)
        XCTAssertFalse(groups(s).contains { $0.working }, line: line)
        let snap = s.liveTelemetrySnapshot(at: Date().addingTimeInterval(5))
        XCTAssertNil(snap.carried, line: line)
        XCTAssertEqual(snap.phase, .thinking, line: line)
    }

    func testTheStepAboveTheMessageGoesOnUntilItEnds() throws {
        let s = running("claude", user("go"), chunk("agent_thought_chunk", "hm"), tool("git clone"))
        XCTAssertNil(try live(s).carried)
        feed(s, user("faster"))
        try assertCarried(s, "git clone")
        XCTAssertNotNil(try live(s).carried?.startedAt)
        let waiting = try live(s).id
        feed(s, toolIs("git clone", "completed"))
        try assertWaits(s)
        XCTAssertEqual(try live(s).id, waiting, "the same row goes on waiting")
        feed(s, chunk("agent_thought_chunk", "faster then"))
        XCTAssertNil(try live(s).carried)
        XCTAssertEqual(try live(s).steps.count, 1)
    }

    func testSeveralMessagesAndSeveralSteps() throws {
        let s = running("claude", user("go"), tool("one"), tool("two"), user("a"), user("b"))
        try assertCarried(s, "two")
        XCTAssertEqual(groups(s).filter(\.live).count, 1)
        feed(s, toolIs("two", "failed"))
        try assertCarried(s, "one")
        feed(s, toolIs("one", "cancelled"))
        try assertWaits(s)
    }

    func testAStoppedOrEndedTurnCarriesNothing() throws {
        for reason in ["cancelled", "end_turn"] {
            let s = running("claude", user("go"), tool("make"), user("a"), ended(reason))
            XCTAssertNil(s.carriedStep)
            s.running = false
            XCTAssertFalse(groups(s).contains { $0.working || $0.live })
        }
        let s = running("claude", user("go"), tool("make"), user("a"))
        s.running = false
        XCTAssertNil(s.carriedStep)
        XCTAssertFalse(groups(s).contains { $0.working || $0.live })
        try assertWaits(running("claude", user("go"), tool("make"), ended("cancelled"), user("again")))
        // a replayed history has no turn ends: its messages are not the bridge's echoes
        try assertWaits(running("claude", chunk("user_message_chunk", "old"), tool("make"), chunk("user_message_chunk", "older")))
    }

    func testOpeningTheChatInThisStateShowsItToo() throws {
        let events: [JSON] = [user("go"), tool("make"), user("a")].enumerated().map { ["seq": .number(Double($0.offset + 1)), "update": $0.element] }
        let cold = ChatStore(sessionId: "s1")
        cold.agent = "claude"
        cold.reset(events: events)
        cold.running = true
        try assertCarried(cold, "make")
        XCTAssertNil(try live(cold).carried?.startedAt, "nobody here saw it begin")
        let s = running("claude", user("go"), tool("make"), user("a"))
        let began = try live(s).carried?.startedAt
        s.reset(events: events)
        try assertCarried(s, "make")
        XCTAssertEqual(try live(s).carried?.startedAt, began, "a reconnect keeps when it began")
    }

    func testAQueuedMessageChangesNothing() throws {
        let s = running("claude", user("go"), tool("make"))
        s.queued = [QueuedMessage(id: "q1", text: "later", imageCount: 0, fileCount: 0)]
        XCTAssertNil(s.carriedStep)
        XCTAssertEqual(groups(s).map(\.working), [false])
    }

    func testWorkLeftInTheBackgroundIsNotCarried() throws {
        // Claude Code ends the call of a background command at once
        try assertWaits(running("claude", user("go"), tool("npm run dev", status: "completed"), user("a")))
        // it has written since, or (where an unfinished command may be a background one) gone on to another step
        try assertWaits(running("codex", user("go"), tool("npm run dev"), chunk("agent_message_chunk", "It runs."), user("a")))
        try assertWaits(running("codex", user("go"), tool("npm run dev"), tool("ls", status: "completed"), user("a")))
        try assertWaits(running("claude", user("go"), subagent("Explore", "running"), tool("ls", status: "completed"), user("a")))
        try assertCarried(running("codex", user("go"), tool("npm run dev"), tool("make"), user("a")), "make", messageNext: false)
    }

    func testTheMessageIsPromisedNextOnlyWhereThatIsCertain() throws {
        for agent in ["codex", "agy"] {
            try assertCarried(running(agent, user("go"), tool("make"), user("a")), "make", messageNext: false)
            try assertCarried(running(agent, user("go"), tool("find", kind: "search"), user("a")), "find")
        }
        let s = running("claude", user("go"), subagent("Explore", "running"), user("a"))
        try assertCarried(s, "Explore", messageNext: false)
        feed(s, subagent("Explore", "idle"))
        try assertWaits(s)
        let shell = running("claude", user("go"), tool("make"), user("<bash-input>ls</bash-input>"))
        try assertCarried(shell, "make", messageNext: false)
        feed(shell, user("a"))
        try assertCarried(shell, "make")
    }

    func testTheListRefreshesTheGroupAbove() throws {
        let s = running("claude", user("go"), tool("make"), user("a"))
        let rows = s.displayItems().enumerated().map { ChatView.TranscriptRow.item($0.element, isFirst: $0.offset == 0) }
        let ids = ChatView.liveActiveRowIDs(in: rows, running: true)
        XCTAssertEqual(ids, Set(groups(s).map { AnyHashable(ChatView.TranscriptRow.ID.item($0.id)) }))
    }

    func testALongActionKeepsItsEnds() {
        XCTAssertEqual(LiveTelemetryFormat.shortened("Running ls…", to: 24), "Running ls…")
        let s = LiveTelemetryFormat.shortened("Running git clone https://example.com/engine.git…", to: 24)
        XCTAssertEqual(s.count, 24)
        XCTAssertTrue(s.hasPrefix("Running git") && s.hasSuffix("engine.git…"))
    }

    func testClaudeToolStaysLiveAndCarriedAfterThoughtOrAgentMessage() throws {
        for after in [chunk("agent_thought_chunk", "hm"), chunk("agent_message_chunk", "Working on it.")] {
            let s = running("claude", user("go"), tool("make"), after)
            XCTAssertEqual(s.liveTelemetrySnapshot(at: Date().addingTimeInterval(5)).phase, .tools)
            let seg = try XCTUnwrap(segments(s).first)
            XCTAssertEqual(seg.liveLine, runLine("make"))
            feed(s, user("a"))
            try assertCarried(s, "make")
            feed(s, toolIs("make", "completed"))
            try assertWaits(s)
        }
    }

    func testClaudeCompletedToolOrSubagentAfterThoughtIsNotCarried() throws {
        try assertWaits(running("claude", user("go"), tool("make", status: "completed"), chunk("agent_thought_chunk", "hm"), user("a")))
        try assertWaits(running("claude", user("go"), subagent("Explore", "running"), chunk("agent_thought_chunk", "hm"), user("a")))
    }

    func testClaudeEarlierUnfinishedToolStaysLiveWhenLaterOneFinishes() throws {
        let s = running("claude", user("go"), tool("one"), tool("two"), toolIs("two", "completed"))
        let seg = try XCTUnwrap(segments(s).first)
        XCTAssertEqual(seg.liveLine, runLine("one"))
        feed(s, user("a"))
        try assertCarried(s, "one")
    }

    func testCarriedStepKeepsItsActionAfterTheStepEnds() throws {
        let s = running("claude", user("go"), tool("make"), user("a"))
        let carried = try XCTUnwrap(try live(s).carried)
        XCTAssertEqual(carried.action, runLine("make"))
        feed(s, toolIs("make", "completed"))
        XCTAssertEqual(carried.action, runLine("make"))
        try assertWaits(s)
    }

    func testOtherAgentsKeepBackgroundCommandBehaviourAfterText() throws {
        for agent in ["codex", "agy"] {
            let afterMessage = running(agent, user("go"), tool("npm run dev"), chunk("agent_message_chunk", "It runs."))
            XCTAssertNil(try XCTUnwrap(segments(afterMessage).first).liveLine)
            feed(afterMessage, user("a"))
            try assertWaits(afterMessage)
            try assertWaits(running(agent, user("go"), tool("npm run dev"), chunk("agent_thought_chunk", "next"), user("a")))
        }
    }
}
