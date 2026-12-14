import Foundation
import XCTest
@testable import Leash

@MainActor
final class LiveChecklistTimelineTests: XCTestCase {

    private func stepsToolUpdate(id: String, name: String = "update_steps", steps: [(String, String)]) -> JSON {
        let items: [JSON] = steps.map { .object(["title": .string($0.0), "status": .string($0.1)]) }
        return .object([
            "sessionUpdate": "tool_call",
            "toolCallId": .string(id),
            "name": .string(name),
            "status": "completed",
            "rawInput": .object([
                "steps": .array(items),
            ]),
        ])
    }

    private func planUpdate(entries: [(String, String)], kind: String = "plan") -> JSON {
        let arr: JSON = .array(entries.map { .object(["content": .string($0.0), "status": .string($0.1), "priority": "high"]) })
        if kind == "plan_update" {
            return .object(["sessionUpdate": "plan_update", "plan": .object(["entries": arr])])
        }
        return .object(["sessionUpdate": "plan", "entries": arr])
    }

    /// When update_steps refreshes after thoughts/tools, a fresh .checklist row appends at the latest position,
    /// earlier snapshots become non-latest, and all rows fold away when the turn finishes.
    func testUpdateStepsRefreshRepositionsLatestChecklistAtEndOfLiveTimeline() throws {
        let store = ChatStore(sessionId: "live-checklist-steps")
        store.running = true

        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Refactor module"]], live: true)
        store.ingest(seq: 2, update: stepsToolUpdate(id: "s1", steps: [
            ("Inspect code", "in_progress"),
            ("Edit files", "pending"),
            ("Run tests", "pending"),
        ]), live: true)
        store.ingest(seq: 3, update: ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Inspecting dependencies first."]], live: true)
        store.ingest(seq: 4, update: ["sessionUpdate": "tool_call", "toolCallId": "r1", "kind": "read", "status": "completed", "title": "Read ChatStore.swift"], live: true)

        let beforeRefresh = store.displayItems()
        let checklists1 = beforeRefresh.compactMap { if case .checklist(let c) = $0 { return c }; return nil }
        XCTAssertEqual(checklists1.count, 1)
        XCTAssertTrue(checklists1[0].isLatest)
        XCTAssertEqual(checklists1[0].steps.map(\.status), ["in_progress", "pending", "pending"])

        // Plan refreshes after thought & tool activity -> fresh checklist must appear at the very end.
        store.ingest(seq: 5, update: stepsToolUpdate(id: "s2", steps: [
            ("Inspect code", "completed"),
            ("Edit files", "in_progress"),
            ("Run tests", "pending"),
        ]), live: true)

        let afterRefresh = store.displayItems()
        let ids = afterRefresh.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "All DisplayItem IDs must remain unique")

        let checklists2 = afterRefresh.compactMap { if case .checklist(let c) = $0 { return c }; return nil }
        XCTAssertEqual(checklists2.count, 2, "Refreshed plan should emit a second snapshot at the latest position")
        XCTAssertFalse(checklists2[0].isLatest, "Earlier snapshot must no longer be marked latest")
        XCTAssertTrue(checklists2[1].isLatest, "Newest snapshot must be marked latest")
        XCTAssertEqual(checklists2[1].steps.map(\.status), ["completed", "in_progress", "pending"])

        guard case .checklist(let lastChecklist) = afterRefresh.last else {
            return XCTFail("Expected latest checklist to sit at the end of displayItems, got \(String(describing: afterRefresh.last))")
        }
        XCTAssertEqual(lastChecklist.id, checklists2[1].id)

        // Turning off running folds all live checklist rows back into the finished ActivityGroup.
        store.running = false
        let finished = store.displayItems()
        XCTAssertFalse(finished.contains { if case .checklist = $0 { return true }; return false })
    }

    /// ACP `plan` / `plan_update` refreshes emit a fresh .checklist row at the latest position,
    /// while unchanged re-emissions and consecutive updates without intervening activity do not stack duplicates.
    func testAcpPlanRefreshEmitsLatestSnapshotAndDeduplicatesConsecutiveOrIdentical() throws {
        let store = ChatStore(sessionId: "live-checklist-acp")
        store.running = true

        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Build feature"]], live: true)
        store.ingest(seq: 2, update: planUpdate(entries: [("Step A", "in_progress"), ("Step B", "pending")]), live: true)
        // Back-to-back revision with no intervening activity updates in place instead of stacking two cards.
        store.ingest(seq: 3, update: planUpdate(entries: [("Step A", "in_progress"), ("Step B", "pending"), ("Step C", "pending")]), live: true)

        let initialChecklists = store.displayItems().compactMap { if case .checklist(let c) = $0 { return c }; return nil }
        XCTAssertEqual(initialChecklists.count, 1)
        XCTAssertEqual(initialChecklists[0].steps.count, 3)

        // Intervening thought + tool pushes the initial checklist up.
        store.ingest(seq: 4, update: ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Finished step A."]], live: true)
        store.ingest(seq: 5, update: ["sessionUpdate": "tool_call", "toolCallId": "e1", "kind": "edit", "status": "completed", "title": "Edit a.swift"], live: true)

        // Identical plan re-emission must NOT append a duplicate snapshot.
        store.ingest(seq: 6, update: planUpdate(entries: [("Step A", "in_progress"), ("Step B", "pending"), ("Step C", "pending")]), live: true)
        XCTAssertEqual(store.displayItems().filter { if case .checklist = $0 { return true }; return false }.count, 1)

        // Real progress refresh via plan_update appends a new snapshot at the bottom.
        store.ingest(seq: 7, update: planUpdate(entries: [("Step A", "completed"), ("Step B", "in_progress"), ("Step C", "pending")], kind: "plan_update"), live: true)

        let afterRefresh = store.displayItems()
        let checklists = afterRefresh.compactMap { if case .checklist(let c) = $0 { return c }; return nil }
        XCTAssertEqual(checklists.count, 2)
        XCTAssertFalse(checklists[0].isLatest)
        XCTAssertTrue(checklists[1].isLatest)
        XCTAssertEqual(checklists[1].steps.map(\.status), ["completed", "in_progress", "pending"])
        if case .checklist(let trailing) = afterRefresh.last {
            XCTAssertEqual(trailing.id, checklists[1].id)
        } else {
            XCTFail("Expected refreshed ACP plan checklist at end of live timeline")
        }

        // plan_removed clears all plan snapshots from the current turn.
        store.ingest(seq: 8, update: ["sessionUpdate": "plan_removed"], live: true)
        let afterRemove = store.displayItems()
        XCTAssertFalse(afterRemove.contains { if case .checklist = $0 { return true }; return false })
    }

    /// Dual emission (an agent calling update_steps AND mirroring the identical entries as ACP `plan`)
    /// must deduplicate to a single inline checklist row.
    func testDualEmissionUpdateStepsAndAcpPlanDeduplicates() {
        let store = ChatStore(sessionId: "live-checklist-dual")
        store.running = true

        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Fix bug"]], live: true)
        store.ingest(seq: 2, update: stepsToolUpdate(id: "s1", steps: [("Reproduce", "in_progress"), ("Fix", "pending")]), live: true)
        store.ingest(seq: 3, update: planUpdate(entries: [("Reproduce", "in_progress"), ("Fix", "pending")]), live: true)

        let checklists = store.displayItems().compactMap { if case .checklist(let c) = $0 { return c }; return nil }
        XCTAssertEqual(checklists.count, 1, "Mirroring identical steps via update_steps + plan must not duplicate")
    }

    /// Calling update_steps in parallel with an in-progress tool keeps the tool segment live and emits the checklist.
    func testParallelInProgressToolAndUpdateStepsKeepsToolLive() {
        let store = ChatStore(sessionId: "live-checklist-parallel")
        store.running = true

        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Test parallel"]], live: true)
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call", "toolCallId": "cmd1", "kind": "execute", "status": "in_progress",
            "title": "Run tests", "rawInput": ["CommandLine": "cargo test"],
        ], live: true)
        store.ingest(seq: 3, update: stepsToolUpdate(id: "s1", steps: [("Run tests", "in_progress"), ("Review", "pending")]), live: true)

        let items = store.displayItems()
        let segments = items.compactMap { if case .segment(let s) = $0 { return s }; return nil }
        let checklists = items.compactMap { if case .checklist(let c) = $0 { return c }; return nil }

        XCTAssertEqual(segments.count, 1)
        XCTAssertNotNil(segments[0].liveLine, "In-progress parallel tool segment must stay live even when checklist follows it")
        XCTAssertEqual(checklists.count, 1)
    }

    /// Markdown plan_update combined with entries plan preserves unique DisplayItem UUIDs and emits only one PlanDoc.
    func testMarkdownAndEntriesPlanPreserveUniqueIDs() {
        let store = ChatStore(sessionId: "live-checklist-md")
        store.running = true

        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Design plan"]], live: true)
        store.ingest(seq: 2, update: [
            "sessionUpdate": "plan_update",
            "plan": ["type": "markdown", "content": "# Design\n- Detail", "path": "/tmp/plan.md"],
        ], live: true)
        store.ingest(seq: 3, update: planUpdate(entries: [("Draft", "in_progress"), ("Implement", "pending")]), live: true)
        store.ingest(seq: 4, update: ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Moving on"]], live: true)
        store.ingest(seq: 5, update: planUpdate(entries: [("Draft", "completed"), ("Implement", "in_progress")]), live: true)
        store.ingest(seq: 6, update: [
            "sessionUpdate": "plan_update",
            "plan": ["type": "markdown", "content": "# Design v2\n- Detail", "path": "/tmp/plan.md"],
        ], live: true)

        let items = store.displayItems()
        let ids = items.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "planDoc, activity, and checklist rows must all have unique UUIDs")
        XCTAssertEqual(items.filter { if case .planDoc = $0 { return true }; return false }.count, 1, "Markdown plan_update must update in place without duplicating PlanDoc")
        XCTAssertEqual(items.filter { if case .checklist = $0 { return true }; return false }.count, 2)
    }

    /// Manual live header expansion collapses inline checklist rows, and liveActiveRowIDs tracks both header and live checklists.
    func testManualHeaderExpandAndLiveActiveRowIDs() throws {
        let store = ChatStore(sessionId: "live-checklist-expand")
        store.running = true

        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Work"]], live: true)
        store.ingest(seq: 2, update: stepsToolUpdate(id: "s1", steps: [("One", "in_progress"), ("Two", "pending")]), live: true)

        let items = store.displayItems()
        let groupID = try XCTUnwrap(items.compactMap { if case .activity(let g) = $0 { return g.id }; return nil }.first)
        let checklistID = try XCTUnwrap(items.compactMap { if case .checklist(let c) = $0 { return c.id }; return nil }.first)

        let rows = items.enumerated().map { ChatView.TranscriptRow.item($0.element, isFirst: $0.offset == 0) }
        let activeIDs = ChatView.liveActiveRowIDs(in: rows, running: true)
        XCTAssertTrue(activeIDs.contains(AnyHashable(ChatView.TranscriptRow.ID.item(groupID))))
        XCTAssertTrue(activeIDs.contains(AnyHashable(ChatView.TranscriptRow.ID.item(checklistID))))

        // Top live header checklist peek is collapsed by default while inline checklist is open by default.
        XCTAssertFalse(store.isLiveHeaderChecklistExpanded(groupID: groupID))
        XCTAssertTrue(store.isChecklistExpanded(groupID: checklistID, live: true))
        store.toggleLiveHeaderChecklist(groupID: groupID)
        XCTAssertTrue(store.isLiveHeaderChecklistExpanded(groupID: groupID))

        // Expanding the live activity group manually hides inline checklist rows.
        store.expandedGroups.insert(groupID)
        XCTAssertFalse(store.displayItems().contains { if case .checklist = $0 { return true }; return false })
    }
}
