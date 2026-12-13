import Foundation
import XCTest
@testable import Leash

/// Regression tests for bc5f0ec ("iOS/macOS: derive unique ActivityGroup IDs to prevent duplicate row crash on live turns").
/// Must FAIL (red) on the parent commit 1ee834b and PASS (green) on bc5f0ec and later.
@MainActor
final class CrashRegressionTests: XCTestCase {

    /// Reproduces the exact crash on opening a live conversation whose turn starts with a thought:
    /// before bc5f0ec, ActivityGroup used `m.id` directly, so `liveTimeline` emitted both
    /// `.activity(id: m.id)` and `.thought(id: m.id)`, causing `Dictionary(uniqueKeysWithValues:)`
    /// in IOSTranscriptCoordinator to trap with a fatal error.
    func testLiveTurnStartingWithThoughtHasUniqueDisplayItemIDs() throws {
        let fixture = try TestFixtures.loadJSON("live-thought-crash")
        let attach = try XCTUnwrap(fixture["attach"])
        let events = try XCTUnwrap(attach["events"]?.array)

        let store = ChatStore(sessionId: "live-thought-crash")
        store.running = attach["running"]?.bool ?? true
        store.reset(events: events)

        let items = store.displayItems()
        XCTAssertGreaterThanOrEqual(items.count, 4, "Live turn should unfold into user + activity + thought/segments")

        let ids = items.map(\.id)
        let unique = Set(ids)
        XCTAssertEqual(
            ids.count,
            unique.count,
            "Duplicate DisplayItem IDs detected on live turn (reproduces bc5f0ec crash): \(ids)"
        )

        // Verify the activity header and the first thought row specifically have distinct IDs.
        guard case .activity(let group) = items[1] else {
            return XCTFail("Expected live ActivityGroup at index 1, got \(items[1])")
        }
        guard case .thought(let firstThought) = items[2] else {
            return XCTFail("Expected first visible thought at index 2, got \(items[2])")
        }
        XCTAssertTrue(group.live)
        XCTAssertNotEqual(group.id, firstThought.id, "ActivityGroup.id must not equal its first thought's id")
        XCTAssertEqual(group.id, firstThought.id.derived(1))
    }

    /// Reproduces the duplicate-ID bug when a turn starts with a markdown `plan_update`:
    /// before bc5f0ec, `ActivityGroup(id: p.id)` collided with `.planDoc(p)` (also `p.id`).
    func testMarkdownPlanTurnHasUniqueDisplayItemIDs() throws {
        let fixture = try TestFixtures.loadJSON("live-thought-crash")
        let events = try XCTUnwrap(fixture["planMarkdownEvents"]?.array)

        let store = ChatStore(sessionId: "plan-doc-turn")
        store.running = false
        store.reset(events: events)

        let items = store.displayItems()
        let ids = items.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "planDoc and ActivityGroup must not share the same UUID")

        let planDocs = items.compactMap { if case .planDoc(let p) = $0 { return p }; return nil }
        let groups = items.compactMap { if case .activity(let g) = $0 { return g }; return nil }
        XCTAssertEqual(planDocs.count, 1)
        XCTAssertEqual(groups.count, 1)
        XCTAssertNotEqual(planDocs[0].id, groups[0].id)
    }

    /// Verifies that TurnChanges derived ID uses salt 4 (so `base.derived(1).derived(4)` != `base.derived(2)`).
    func testDerivedIDsForGroupSegmentAndChangesArePairwiseDistinct() {
        let base = UUID()
        let groupID = base.derived(1)
        let segmentID = base.derived(2)
        let changesID = groupID.derived(4)

        let all = [base, groupID, segmentID, changesID]
        XCTAssertEqual(Set(all).count, 4, "Base, group, segment, and changes UUIDs must all be distinct")

        // Verify live tool + finished TurnChanges produces distinct IDs in actual ChatStore output.
        let store = ChatStore(sessionId: "edit-turn")
        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Edit file"]])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "e1",
            "kind": "edit",
            "title": "Edit a.swift",
            "status": "completed",
            "content": [["type": "diff", "path": "/tmp/a.swift", "oldText": "a", "newText": "b"]],
        ])

        store.running = true
        let liveIDs = store.displayItems().map(\.id)
        XCTAssertEqual(liveIDs.count, Set(liveIDs).count)

        store.running = false
        let doneItems = store.displayItems()
        let doneIDs = doneItems.map(\.id)
        XCTAssertEqual(doneIDs.count, Set(doneIDs).count)

        let group = doneItems.compactMap { if case .activity(let g) = $0 { return g }; return nil }.first
        let changes = doneItems.compactMap { if case .changes(let c) = $0 { return c }; return nil }.first
        XCTAssertNotNil(group)
        XCTAssertNotNil(changes)
        if let group, let changes {
            XCTAssertEqual(changes.id, group.id.derived(4))
        }
    }
}
