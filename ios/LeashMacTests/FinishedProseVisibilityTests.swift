import Foundation
import XCTest
@testable import Leash

@MainActor
final class FinishedProseVisibilityTests: XCTestCase {

    func testConsecutiveAgentMessagesStayVisibleOutsideCollapsedActivity() {
        let store = ChatStore(sessionId: "consecutive-agent-answers")
        store.ingest(seq: 1, update: [
            "sessionUpdate": "user_message_chunk",
            "content": ["type": "text", "text": "Diagnose egress failure"],
        ])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "t1",
            "title": "Read task-890.log",
            "kind": "read",
            "status": "completed",
        ])
        store.ingest(seq: 3, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "Analyzing relay logs."],
        ])
        store.ingest(seq: 4, update: [
            "sessionUpdate": "agent_message_chunk",
            "messageId": "msg-main",
            "content": ["type": "text", "text": "Root cause found.\n\n### Details\n- Relay timed out."],
        ])
        store.ingest(seq: 5, update: [
            "sessionUpdate": "agent_message_chunk",
            "messageId": "msg-followup",
            "content": ["type": "text", "text": "Follow-up: relay-04 also timed out."],
        ])
        store.ingest(seq: 6, update: [
            "sessionUpdate": "leash_turn_stats",
            "durationMs": 4200,
            "model": "Gemini 4 Neon",
            "stopReason": "end_turn",
        ])

        let items = store.displayItems()
        let answers = items.compactMap { if case .answer(let m) = $0 { return m.text }; return nil }
        let activities = items.compactMap { if case .activity(let g) = $0 { return g }; return nil }

        XCTAssertEqual(answers, [
            "Root cause found.\n\n### Details\n- Relay timed out.",
            "Follow-up: relay-04 also timed out.",
        ])
        XCTAssertEqual(activities.count, 1)
        XCTAssertFalse(activities[0].steps.contains {
            if case .message(let m) = $0 { return m.role == .agent }
            return false
        })
        XCTAssertEqual(items.map(\.id).count, Set(items.map(\.id)).count)
    }

    func testInterleavedToolsAndThoughtsKeepAllAssistantProseVisibleAndAggregateChanges() {
        let store = ChatStore(sessionId: "interleaved-prose-and-tools")
        store.ingest(seq: 1, update: [
            "sessionUpdate": "user_message_chunk",
            "content": ["type": "text", "text": "Fix both files"],
        ])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "Inspecting A.swift"],
        ])
        store.ingest(seq: 3, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "e1",
            "kind": "edit",
            "status": "completed",
            "content": [["type": "diff", "path": "/repo/A.swift", "oldText": "a", "newText": "a1"]],
            "_meta": ["leash": ["tool": ["editedPath": "/repo/A.swift", "adds": 1, "dels": 1, "created": false, "commit": false]]],
        ])
        store.ingest(seq: 4, update: [
            "sessionUpdate": "agent_message_chunk",
            "messageId": "m1",
            "content": ["type": "text", "text": "Updated A.swift; now checking B.swift."],
        ])
        store.ingest(seq: 5, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "Inspecting B.swift"],
        ])
        store.ingest(seq: 6, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "e2",
            "kind": "edit",
            "status": "completed",
            "content": [["type": "diff", "path": "/repo/B.swift", "oldText": "b", "newText": "b1"]],
            "_meta": ["leash": ["tool": ["editedPath": "/repo/B.swift", "adds": 1, "dels": 1, "created": false, "commit": false]]],
        ])
        store.ingest(seq: 7, update: [
            "sessionUpdate": "agent_message_chunk",
            "messageId": "m2",
            "content": ["type": "text", "text": "Updated B.swift as well."],
        ])
        store.ingest(seq: 8, update: [
            "sessionUpdate": "leash_turn_stats",
            "durationMs": 9500,
            "model": "Gemini 4 Neon",
            "stopReason": "end_turn",
        ])

        let items = store.displayItems()
        let kinds = items.map { item -> String in
            switch item {
            case .user: return "user"
            case .activity: return "activity"
            case .answer(let m): return "answer:\(m.text)"
            case .changes: return "changes"
            case .stats: return "stats"
            default: return "other"
            }
        }
        XCTAssertEqual(kinds, [
            "user",
            "activity",
            "answer:Updated A.swift; now checking B.swift.",
            "activity",
            "answer:Updated B.swift as well.",
            "changes",
            "stats",
        ])

        let activities = items.compactMap { if case .activity(let g) = $0 { return g }; return nil }
        XCTAssertNil(activities[0].stats)
        XCTAssertEqual(activities[0].turnModel, "Gemini 4 Neon")
        XCTAssertTrue(store.isGeminiTurn(activities[0]))
        XCTAssertEqual(activities[1].stats?.durationMs, 9500)

        let changes = items.compactMap { if case .changes(let c) = $0 { return c }; return nil }
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].files.map(\.path), ["/repo/A.swift", "/repo/B.swift"])
        XCTAssertEqual(items.map(\.id).count, Set(items.map(\.id)).count)
    }

    func testTrailingStepsToolOrBlankThoughtDoesNotHideFinalAnswer() {
        let store = ChatStore(sessionId: "trailing-steps-tool")
        store.ingest(seq: 1, update: [
            "sessionUpdate": "user_message_chunk",
            "content": ["type": "text", "text": "Wrap up"],
        ])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "r1",
            "kind": "read",
            "status": "completed",
            "title": "Read file",
        ])
        store.ingest(seq: 3, update: [
            "sessionUpdate": "agent_message_chunk",
            "messageId": "m1",
            "content": ["type": "text", "text": "Everything is fixed and verified."],
        ])
        store.ingest(seq: 4, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "s1",
            "name": "update_steps",
            "status": "completed",
            "rawInput": ["steps": [
                ["title": "Fix bug", "status": "done"],
                ["title": "Verify", "status": "done"],
            ]],
        ])
        store.ingest(seq: 5, update: [
            "sessionUpdate": "agent_thought_chunk",
            "content": ["type": "text", "text": "   \n"],
        ])
        store.ingest(seq: 6, update: [
            "sessionUpdate": "leash_turn_stats",
            "durationMs": 3000,
            "stopReason": "end_turn",
        ])

        let items = store.displayItems()
        let answers = items.compactMap { if case .answer(let m) = $0 { return m.text }; return nil }
        let activities = items.compactMap { if case .activity(let g) = $0 { return g }; return nil }

        XCTAssertEqual(answers, ["Everything is fixed and verified."])
        XCTAssertEqual(activities.count, 1)
        XCTAssertEqual(activities[0].visibleChecklist.count, 2)
    }

    func testConsecutiveAgentMessagesWithoutToolsDoNotInventActivityGroup() {
        let store = ChatStore(sessionId: "prose-only-multi-message")
        store.ingest(seq: 1, update: [
            "sessionUpdate": "user_message_chunk",
            "content": ["type": "text", "text": "Hello"],
        ])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "agent_message_chunk",
            "messageId": "m1",
            "content": ["type": "text", "text": "First paragraph."],
        ])
        store.ingest(seq: 3, update: [
            "sessionUpdate": "agent_message_chunk",
            "messageId": "m2",
            "content": ["type": "text", "text": "Second follow-up."],
        ])
        store.ingest(seq: 4, update: [
            "sessionUpdate": "leash_turn_stats",
            "durationMs": 800,
            "stopReason": "end_turn",
        ])

        let items = store.displayItems()
        let activities = items.filter { if case .activity = $0 { return true }; return false }
        let answers = items.compactMap { if case .answer(let m) = $0 { return m.text }; return nil }

        XCTAssertTrue(activities.isEmpty)
        XCTAssertEqual(answers, ["First paragraph.", "Second follow-up."])
    }

    func testSubagentFoldKeepsConsecutiveAndInterleavedProseVisible() {
        let sub = SubagentItem(sessionId: "sub-prose")
        sub.appendText(role: .user, block: ["type": "text", "text": "Check logs"], messageId: "u1")
        let t1 = ToolItem(toolCallId: "t1")
        t1.kind = "read"
        t1.status = "completed"
        sub.entries.append(.tool(t1))
        sub.appendText(role: .agent, block: ["type": "text", "text": "Main finding."], messageId: "a1")
        sub.appendText(role: .agent, block: ["type": "text", "text": "Extra confirmation."], messageId: "a2")

        let items = SubagentTranscript.fold(sub)
        let answers = items.compactMap { if case .answer(let m) = $0 { return m.text }; return nil }
        XCTAssertEqual(answers, ["Main finding.", "Extra confirmation."])
        XCTAssertEqual(items.map(\.id).count, Set(items.map(\.id)).count)
    }
}
