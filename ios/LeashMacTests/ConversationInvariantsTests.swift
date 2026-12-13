import Foundation
import XCTest
@testable import Leash

/// Tests every implicit invariant of Leash's conversation and streaming state machine.
/// - Holding invariants assert and PASS.
/// - Broken invariants (discovered bugs) assert the true invariant under `expectKnownBug(...)`
///   so each bug is proven with a concrete failing counterexample without modifying product logic.
@MainActor
final class ConversationInvariantsTests: XCTestCase {

    // MARK: - Helpers

    private func assertFreshCacheMatch(_ store: ChatStore, file: StaticString = #filePath, line: UInt = #line) {
        let cached = store.displayItems()
        store.cachedDisplayItems = nil
        store.cachedDisplayKey = nil
        let fresh = store.displayItems()

        XCTAssertEqual(cached.map(\.id), fresh.map(\.id), "Cached displayItems IDs drifted from fresh build", file: file, line: line)
        XCTAssertEqual(cached.map(kindTag), fresh.map(kindTag), "Cached displayItems structure drifted from fresh build", file: file, line: line)
    }

    private func kindTag(_ item: DisplayItem) -> String {
        switch item {
        case .user(let m): return "user:\(m.text)"
        case .activity(let g): return "activity:live=\(g.live):ans=\(g.answerFollows):steps=\(g.steps.count):plan=\(g.planEntries.count)"
        case .segment(let s): return "segment:steps=\(s.steps.count):live=\(s.liveLine != nil)"
        case .thought(let m): return "thought:\(m.text)"
        case .answer(let m): return "answer:\(m.text)"
        case .stats: return "stats"
        case .notice(let n): return "notice:\(n.title)"
        case .planDoc(let p): return "planDoc:\(p.markdown ?? "")"
        case .changes(let c): return "changes:\(c.files.count):commit=\(c.canCommit):+\(c.adds)-\(c.dels)"
        }
    }

    // MARK: - Holding Invariants

    /// I1: Every DisplayItem emitted by ChatStore.displayItems() has a unique UUID across all turn shapes
    /// (live, finished, expanded, collapsed, thoughts, tools, subagents, plans, notices, stats, pendingEcho).
    func testI1_DisplayItemsAlwaysHaveUniqueIDsAcrossAllTurnShapes() throws {
        let store = ChatStore(sessionId: "i1-all-shapes")
        let fullTurn = try TestFixtures.loadJSON("full-turn-tools-diff")
        let stream = try XCTUnwrap(fullTurn["promptStream"]?.array)

        for frame in stream {
            if frame["op"]?.string == "turn" {
                store.running = frame["running"]?.bool == true
            } else if frame["op"]?.string == "update" {
                store.ingest(seq: frame["seq"]?.int ?? 0, update: frame["update"] ?? .null, live: true)
            }
            let items = store.displayItems()
            let ids = items.map(\.id)
            XCTAssertEqual(ids.count, Set(ids).count, "Duplicate DisplayItem ID at seq \(store.lastSeq)")
            assertFreshCacheMatch(store)

            // Also verify toggling expansion of every activity group keeps IDs unique.
            for item in items {
                if case .activity(let g) = item {
                    store.expandedGroups.insert(g.id)
                    let expIDs = store.displayItems().map(\.id)
                    XCTAssertEqual(expIDs.count, Set(expIDs).count)
                    store.expandedGroups.remove(g.id)
                }
            }
        }
    }

    /// I2: Memoization transparency — displayItems() cache must never serve stale output after any valid state transition.
    func testI2_DisplayCacheMatchesFreshBuildAcrossStreamingTransitions() {
        let store = ChatStore(sessionId: "i2-cache")
        store.running = true
        assertFreshCacheMatch(store)

        // Blank thought arrives first, then gains visible text -> must invalidate cache so liveTimeline emits .thought.
        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Hi"]], live: true)
        assertFreshCacheMatch(store)

        store.ingest(seq: 2, update: ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "   "]], live: true)
        assertFreshCacheMatch(store)
        XCTAssertFalse(store.displayItems().contains { if case .thought = $0 { return true }; return false })

        store.ingest(seq: 3, update: ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "thinking now"]], live: true)
        assertFreshCacheMatch(store)
        XCTAssertTrue(store.displayItems().contains { if case .thought = $0 { return true }; return false })

        // Tool followed by blank agent message gaining visible content -> must flip g.answerFollows to true.
        store.ingest(seq: 4, update: ["sessionUpdate": "tool_call", "toolCallId": "t1", "kind": "read", "status": "completed", "title": "Read a"], live: true)
        assertFreshCacheMatch(store)

        store.ingest(seq: 5, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": " "]], live: true)
        assertFreshCacheMatch(store)

        store.ingest(seq: 6, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Done"]], live: true)
        assertFreshCacheMatch(store)
        let liveGroup = store.displayItems().compactMap { if case .activity(let g) = $0 { return g }; return nil }.first
        XCTAssertEqual(liveGroup?.answerFollows, true)

        store.running = false
        assertFreshCacheMatch(store)
    }

    /// I3: Sequence monotonicity & idempotency — duplicate or older seq numbers in ingest/ingestBatch are ignored.
    func testI3_SeqMonotonicityAndIdempotency() {
        let store = ChatStore(sessionId: "i3-seq")
        store.ingest(seq: 1, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Hello"]])
        store.ingest(seq: 1, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": " DUPLICATE"]])
        store.ingest(seq: 0, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": " OLD"]])

        store.ingestBatch([
            (seq: 1, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": " DUP2"]]),
            (seq: 2, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": " world"]]),
            (seq: 2, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": " DUP3"]]),
        ], live: true)

        XCTAssertEqual(store.lastSeq, 2)
        XCTAssertEqual(store.entries.count, 1)
        if case .message(let m) = store.entries[0] {
            XCTAssertEqual(m.text, "Hello world")
        } else {
            XCTFail("Expected single merged agent message")
        }
    }

    /// I4: Compacted reset snapshots can contain non-monotonic seqs (e.g. tool_call at seq 8 before message at seq 7
    /// from bridge-rs compact_events) and reset(events:) must apply all of them without dropping any event.
    func testI4_CompactedSnapshotWithNonMonotonicSeqsAppliesAllEvents() throws {
        let fixture = try TestFixtures.loadJSON("reconnect-and-catchup")
        let snap = try XCTUnwrap(fixture["initialSnapshot"])
        let events = try XCTUnwrap(snap["events"]?.array)

        let store = ChatStore(sessionId: "reconnect-and-catchup")
        store.reset(events: events)
        store.lastSeq = snap["lastSeq"]?.int ?? 0

        XCTAssertEqual(store.entries.count, 4, "All 4 compacted events including seq 7 after seq 8 must be applied")
        XCTAssertEqual(store.toolIndex["t1"]?.status, "completed")
        if case .message(let m) = store.entries.last {
            XCTAssertEqual(m.text, "part 1 ")
            XCTAssertEqual(m.messageId, "m2")
        } else {
            XCTFail("Expected trailing message m2")
        }
    }

    /// I5: Optimistic pendingEcho sits as the last user row, suppresses premature live group creation,
    /// adopts the bridge's echo in-place (preserving MessageItem.id), skips duplicate local images,
    /// and is NEVER adopted by synthetic shell ("!") user_message_chunk entries.
    func testI5_PendingEchoAdoptionPreservesIdentityAndIgnoresShell() {
        let store = ChatStore(sessionId: "i5-echo")
        let imgBytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let optimistic = MessageItem(role: .user, text: "Check screenshot", messageId: nil)
        optimistic.synthetic = true
        optimistic.images = [.local(imgBytes)]
        let originalID = optimistic.id

        store.pendingEcho = PendingEcho(item: optimistic)
        store.running = true

        // While pendingEcho is waiting, no live ActivityGroup should appear above it.
        let beforeItems = store.displayItems()
        XCTAssertEqual(beforeItems.count, 1)
        if case .user(let u) = beforeItems[0] {
            XCTAssertEqual(u.id, originalID)
        } else {
            XCTFail("Expected pendingEcho user bubble alone")
        }

        // A shell entry must NOT adopt pendingEcho.
        store.ingest(seq: 1, update: [
            "sessionUpdate": "user_message_chunk",
            "content": ["type": "text", "text": "<bash-input>ls</bash-input>"],
            "_meta": ["leash": ["synthetic": true, "shell": true]],
        ], live: true)
        XCTAssertNotNil(store.pendingEcho, "Shell user_message_chunk must not consume pendingEcho")

        // Real bridge echo text adopts pendingEcho in place, keeping originalID.
        store.ingest(seq: 2, update: [
            "sessionUpdate": "user_message_chunk",
            "content": ["type": "text", "text": "Check screenshot"],
            "_meta": ["leash": ["synthetic": true]],
        ], live: true)
        XCTAssertNil(store.pendingEcho)
        if case .message(let adopted)? = store.entries.last {
            XCTAssertEqual(adopted.id, originalID, "Adopted echo must keep exact MessageItem UUID")
            XCTAssertEqual(adopted.images.count, 1)
        } else {
            XCTFail("Expected adopted user message at end of entries")
        }

        // Echo's image block must be skipped (already shown locally) instead of duplicating.
        store.ingest(seq: 3, update: [
            "sessionUpdate": "user_message_chunk",
            "content": ["type": "image", "ref": "img-hash-1", "mimeType": "image/jpeg"],
            "_meta": ["leash": ["synthetic": true]],
        ], live: true)
        if case .message(let adopted)? = store.entries.last {
            XCTAssertEqual(adopted.images.count, 1, "Echoed image block should be deduplicated")
        }

        // Now that pendingEcho is nil and running is true, live ActivityGroup appears below the user bubble.
        let afterItems = store.displayItems()
        XCTAssertTrue(afterItems.contains { if case .activity(let g) = $0 { return g.live }; return false })
    }

    /// I6: Live turn timeline unfolds thoughts/interim answers/segments while running, collapses into one
    /// `.activity` row when manually expanded (no duplicate display), and folds back when turn finishes.
    func testI6_LiveTimelineUnfoldExpandAndFoldCycle() throws {
        let fixture = try TestFixtures.loadJSON("live-thought-crash")
        let events = try XCTUnwrap(fixture["attach"]?["events"]?.array)
        let store = ChatStore(sessionId: "i6-timeline")
        store.running = true
        store.reset(events: events)

        let unfolded = store.displayItems()
        XCTAssertTrue(unfolded.contains { if case .thought = $0 { return true }; return false })
        XCTAssertTrue(unfolded.contains { if case .segment = $0 { return true }; return false })
        XCTAssertTrue(unfolded.contains { if case .answer = $0 { return true }; return false })

        let groupID = try XCTUnwrap(unfolded.compactMap { if case .activity(let g) = $0 { return g.id }; return nil }.first)

        // Manually expanding live header replaces liveTimeline rows with a single .activity row.
        store.expandedGroups.insert(groupID)
        let expanded = store.displayItems()
        XCTAssertFalse(expanded.contains { if case .thought = $0 { return true }; return false })
        XCTAssertFalse(expanded.contains { if case .segment = $0 { return true }; return false })
        XCTAssertEqual(expanded.filter { if case .activity = $0 { return true }; return false }.count, 1)

        // Unexpanding + ending the turn folds into finished .activity (no live .thought or .segment rows).
        store.expandedGroups.remove(groupID)
        store.running = false
        let finished = store.displayItems()
        XCTAssertFalse(finished.contains { if case .thought = $0 { return true }; return false })
        XCTAssertFalse(finished.contains { if case .segment = $0 { return true }; return false })
        let doneGroup = finished.compactMap { if case .activity(let g) = $0 { return g }; return nil }.first
        XCTAssertEqual(doneGroup?.live, false)
    }

    /// I7: Consecutive non-failed reads coalesce in StepRowModel.build; failed reads break coalescing;
    /// update_steps tools are hidden from visibleTools and unfinished checklists hide when turn ends.
    func testI7_ReadCoalescingAndStepsToolChecklistVisibility() {
        let r1 = ToolItem(toolCallId: "r1"); r1.kind = "read"; r1.status = "completed"
        let r2 = ToolItem(toolCallId: "r2"); r2.kind = "read"; r2.status = "completed"
        let rFail = ToolItem(toolCallId: "r3"); rFail.kind = "read"; rFail.status = "failed"
        let r4 = ToolItem(toolCallId: "r4"); r4.kind = "read"; r4.status = "completed"
        let stepsTool = ToolItem(toolCallId: "s1")
        stepsTool.apply([
            "name": "update_steps",
            "status": "completed",
            "rawInput": ["steps": [
                ["title": "Step 1", "status": "completed"],
                ["title": "Step 2", "status": "in_progress"],
            ]],
        ])

        let rows = StepRowModel.build([.tool(r1), .tool(r2), .tool(stepsTool), .tool(rFail), .tool(r4)])
        XCTAssertEqual(rows.count, 3, "r1+r2 coalesce, stepsTool skipped, rFail stands alone, r4 stands alone")
        if case .reads(let batch) = rows[0].kind { XCTAssertEqual(batch.count, 2) } else { XCTFail("Expected coalesced reads") }
        if case .tool(let t) = rows[1].kind { XCTAssertEqual(t.toolCallId, "r3") } else { XCTFail("Expected failed read tool") }
        if case .tool(let t) = rows[2].kind { XCTAssertEqual(t.toolCallId, "r4") } else { XCTFail("Expected trailing single read") }

        var group = ActivityGroup(id: UUID(), steps: [.tool(stepsTool)], live: true)
        XCTAssertEqual(group.visibleTools.count, 0)
        XCTAssertEqual(group.visibleChecklist.count, 2, "Unfinished checklist shows while live")
        group.live = false
        XCTAssertEqual(group.visibleChecklist.count, 0, "Stale unfinished checklist hides after turn ends")
    }

    /// I8: At most one TurnChanges row has `canCommit == true`, only for the newest finished turn with edits
    /// and no subsequent `git commit`, excluding failed/in_progress edits and including subagent edits.
    func testI8_TurnChangesCanCommitAndSubagentAggregation() {
        let store = ChatStore(sessionId: "i8-changes")

        // Turn 1: edits a.swift (completed) + failed edit b.swift
        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Turn 1"]])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call", "toolCallId": "e1", "kind": "edit", "status": "completed",
            "content": [["type": "diff", "path": "/repo/a.swift", "oldText": "x", "newText": "y\nz"]],
        ])
        store.ingest(seq: 3, update: [
            "sessionUpdate": "tool_call", "toolCallId": "e2", "kind": "edit", "status": "failed",
            "content": [["type": "diff", "path": "/repo/b.swift", "oldText": "x", "newText": "y"]],
        ])
        store.ingest(seq: 4, update: ["sessionUpdate": "leash_turn_stats", "stopReason": "end_turn"])

        // Turn 2: subagent edits c.swift
        store.ingest(seq: 5, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Turn 2"]])
        store.ingest(seq: 6, update: ["sessionUpdate": "subagent_update", "sessionId": "sub-1", "title": "Coder", "state": ["state": "idle"]])
        store.ingest(seq: 7, update: [
            "sessionUpdate": "tool_call", "toolCallId": "e3", "kind": "edit", "status": "completed",
            "content": [["type": "diff", "path": "/repo/c.swift", "oldText": "", "newText": "new file"]],
            "_meta": ["leash": ["subagent": "sub-1"]],
        ])
        store.ingest(seq: 8, update: ["sessionUpdate": "leash_turn_stats", "stopReason": "end_turn"])

        let changesBeforeCommit = store.displayItems().compactMap { if case .changes(let c) = $0 { return c }; return nil }
        XCTAssertEqual(changesBeforeCommit.count, 2)
        XCTAssertEqual(changesBeforeCommit[0].files.map(\.path), ["/repo/a.swift"], "Failed edit b.swift must be excluded")
        XCTAssertFalse(changesBeforeCommit[0].canCommit, "Older turn must not have canCommit")
        XCTAssertEqual(changesBeforeCommit[1].files.map(\.path), ["/repo/c.swift"], "Subagent edit must be included")
        XCTAssertTrue(changesBeforeCommit[1].canCommit, "Newest uncommitted turn must have canCommit")

        // Turn 3: git commit clears canCommit across all prior turns
        store.ingest(seq: 9, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Commit"]])
        store.ingest(seq: 10, update: [
            "sessionUpdate": "tool_call", "toolCallId": "c1", "kind": "execute", "status": "completed",
            "rawInput": ["CommandLine": "git -C /repo commit -m 'done'"],
        ])
        store.ingest(seq: 11, update: ["sessionUpdate": "leash_turn_stats", "stopReason": "end_turn"])

        let changesAfterCommit = store.displayItems().compactMap { if case .changes(let c) = $0 { return c }; return nil }
        XCTAssertTrue(changesAfterCommit.allSatisfy { !$0.canCommit }, "git commit must clear canCommit")
    }

    /// I9: Subagent updates are isolated to their own SubagentItem, grandchildren appear in parent lineage,
    /// and a background subagent keeps AppModel.running busy after main prompt finishes (`store.running == false`).
    func testI9_SubagentIsolationLineageAndBackgroundBusyState() throws {
        let fixture = try TestFixtures.loadJSON("subagent-and-permission")
        let frames = try XCTUnwrap(fixture["frames"]?.array)

        let model = AppModel(persisting: false)
        let store = model.store(for: "subagent-and-permission")
        store.epoch = "epoch-sub-1"

        var sawBackgroundSplit = false
        for frame in frames {
            model.handle(frame)
            model.flushAllBufferedChunks()
            if frame["op"]?.string == "turn",
               frame["running"]?.bool == false,
               (frame["subagents"]?.int ?? 0) > 0 {
                sawBackgroundSplit = true
                XCTAssertFalse(store.running, "User can prompt again once main prompt ends")
                XCTAssertTrue(model.running.contains("subagent-and-permission"), "Session stays busy while background subagent runs")
            }
        }

        XCTAssertTrue(sawBackgroundSplit)
        XCTAssertFalse(model.running.contains("subagent-and-permission"))
        XCTAssertEqual(store.lastStopReason, "end_turn")
        XCTAssertTrue(model.pending.isEmpty, "Permission request should be cleared by resolved frame")

        let child = try XCTUnwrap(store.subagent("child-1"))
        XCTAssertEqual(child.model, "Sonnet 4")
        XCTAssertEqual(child.lineage, Set(["child-1", "grand-1"]))
        XCTAssertNotNil(store.subagent("grand-1"))
    }

    /// I10: AppModel chunk buffering flushes buffered text/thought chunks BEFORE non-chunk updates and BEFORE `turn`.
    func testI10_ChunkBufferingPreservesCausalOrderBeforeToolsAndTurnEnd() {
        let model = AppModel(persisting: false)
        let store = model.store(for: "i10-order")
        store.epoch = "ep1"
        store.running = true

        // Buffer two chunks (not flushed yet).
        model.handle([
            "op": "update", "sessionId": "i10-order", "epoch": "ep1", "seq": 1,
            "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Step A "]],
        ])
        model.handle([
            "op": "update", "sessionId": "i10-order", "epoch": "ep1", "seq": 2,
            "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "done."]],
        ])
        XCTAssertEqual(model.bufferedChunks["i10-order"]?.count, 2)

        // Tool call arrives immediately -> must flush seq 1 & 2 FIRST so message precedes tool in entries.
        model.handle([
            "op": "update", "sessionId": "i10-order", "epoch": "ep1", "seq": 3,
            "update": ["sessionUpdate": "tool_call", "toolCallId": "t1", "kind": "execute", "title": "Run", "status": "completed"],
        ])
        XCTAssertNil(model.bufferedChunks["i10-order"])
        XCTAssertEqual(store.entries.count, 2)
        if case .message(let m) = store.entries[0], case .tool(let t) = store.entries[1] {
            XCTAssertEqual(m.text, "Step A done.")
            XCTAssertEqual(t.toolCallId, "t1")
        } else {
            XCTFail("Expected flushed message before tool call")
        }

        // Another chunk buffered, then `turn {running: false}` arrives -> must flush chunk before ending turn.
        model.handle([
            "op": "update", "sessionId": "i10-order", "epoch": "ep1", "seq": 4,
            "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Final answer"]],
        ])
        model.handle(["op": "turn", "sessionId": "i10-order", "running": false, "subagents": 0, "stopReason": "end_turn"])

        XCTAssertFalse(store.running)
        if case .message(let m)? = store.entries.last {
            XCTAssertEqual(m.text, "Final answer")
        } else {
            XCTFail("Expected buffered final answer flushed by turn end")
        }
    }

    /// I11: UserSegment parses shell tags, slash commands, continue divider, and hides tag-only caveats.
    func testI11_UserSegmentParsingAndVisibilityFiltering() {
        let shell = UserSegment.parse("<bash-input>echo &lt;ok&gt;</bash-input><bash-stdout>ok\n</bash-stdout><bash-exit-code>0</bash-exit-code>")
        XCTAssertEqual(shell, [.shellInput("echo <ok>"), .shellOutput(stdout: "ok\n", stderr: "", exitCode: 0)])

        let cont = UserSegment.parse("<leash-continue>Continue from where you left off.</leash-continue>")
        XCTAssertEqual(cont, [.continued])

        let caveat = MessageItem(role: .user, text: "<local-command-caveat>hidden</local-command-caveat>", messageId: nil)
        XCTAssertFalse(UserBubble.hasContent(caveat), "Tag-only caveat messages must render nothing")
    }

    // MARK: - Discovered Bugs (Broken Invariants / Counterexamples)

    /// BUG #1 (Counterexample to catch-up completeness & seq monotonicity):
    /// In AppModel+Sessions.swift:153-158, when `bridge/attach` returns `reset == false` (catch-up),
    /// `flushBufferedChunks(for:)` runs BEFORE ingesting `events`. If a live chunk (`seq: 13`) was buffered
    /// while attach was in flight, flushing it bumps `lastSeq = 13`, causing catch-up events `11` and `12`
    /// to be silently dropped by `guard seq > lastSeq`.
    func testBug1_CatchupFlushBeforeMissedEventsDropsHistory() {
        expectKnownBug("Bug #1: AppModel.attach(reset:false) flushes live bufferedChunks before ingesting catch-up events, dropping missed seqs")

        let model = AppModel(persisting: false)
        let store = model.store(for: "bug1")
        store.epoch = "ep1"
        store.lastSeq = 10

        // Live chunk seq 13 arrived while attach(sinceSeq: 10) was in flight.
        model.handle([
            "op": "update", "sessionId": "bug1", "epoch": "ep1", "seq": 13,
            "update": ["sessionUpdate": "agent_message_chunk", "messageId": "m1", "content": ["type": "text", "text": "[13]"]],
        ])

        // Exact order currently executed by AppModel+Sessions.swift lines 153-154:
        model.flushBufferedChunks(for: "bug1")
        let catchup: [JSON] = [
            ["seq": 11, "update": ["sessionUpdate": "agent_message_chunk", "messageId": "m1", "content": ["type": "text", "text": "[11]"]]],
            ["seq": 12, "update": ["sessionUpdate": "agent_message_chunk", "messageId": "m1", "content": ["type": "text", "text": "[12]"]]],
            ["seq": 13, "update": ["sessionUpdate": "agent_message_chunk", "messageId": "m1", "content": ["type": "text", "text": "[13]"]]],
        ]
        for e in catchup { store.ingest(seq: e["seq"]?.int ?? 0, update: e["update"] ?? .null) }

        let text = store.entries.compactMap { if case .message(let m) = $0 { return m.text }; return nil }.joined()
        XCTAssertEqual(text, "[11][12][13]", "Catch-up must preserve missed chunks 11 and 12 in order")
    }

    /// BUG #2 (Counterexample to per-turn plan isolation):
    /// In ChatStore+Ingestion.swift:239-250, `planItem` is never cleared between turns (only on `plan_removed` or `reset`).
    /// When Turn 2 sends a `plan` update, it mutates Turn 1's PlanItem in place — corrupting Turn 1's checklist
    /// and leaving Turn 2 with an empty checklist!
    func testBug2_PlanItemLeaksAcrossTurns() throws {
        expectKnownBug("Bug #2: ChatStore.planItem is never reset across turns, so Turn 2's plan overwrites Turn 1's plan")

        let fixture = try TestFixtures.loadJSON("queue-shell-plan")
        let events = try XCTUnwrap(fixture["twoTurnPlanEvents"]?.array)

        let store = ChatStore(sessionId: "bug2-plan")
        store.running = true
        store.reset(events: events)

        let groups = store.displayItems().compactMap { if case .activity(let g) = $0 { return g }; return nil }
        XCTAssertEqual(groups.count, 2, "Should have ActivityGroup for Turn 1 and Turn 2")
        XCTAssertEqual(groups.first?.planEntries.map(\.content), ["Turn 1 step A"], "Turn 1 must retain its own plan")
        XCTAssertEqual(groups.last?.planEntries.map(\.content), ["Turn 2 step B"], "Turn 2 must own its own plan")
    }

    /// BUG #4 (Counterexample to root/subagent tool isolation):
    /// In ChatStore+Ingestion.swift:311-317, root and all subagents share one flat `toolIndex[toolCallId]`.
    /// When a subagent emits a tool with the same `toolCallId` as a root tool (separate ACP sessions),
    /// it overwrites the root's ToolItem instead of appending to the subagent's own entries.
    func testBug4_SubagentToolCallIdCollidesWithRootToolIndex() {
        expectKnownBug("Bug #4: ChatStore.toolIndex is keyed only by toolCallId across root and subagents")

        let store = ChatStore(sessionId: "bug4-tool-collision")
        store.ingest(seq: 1, update: [
            "sessionUpdate": "tool_call", "toolCallId": "call_1", "title": "Root Read", "kind": "read", "status": "completed",
        ])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "subagent_update", "sessionId": "sub-1", "title": "Worker", "state": ["state": "running"],
        ])
        store.ingest(seq: 3, update: [
            "sessionUpdate": "tool_call", "toolCallId": "call_1", "title": "Subagent Edit", "kind": "edit", "status": "in_progress",
            "_meta": ["leash": ["subagent": "sub-1"]],
        ])

        let rootTools: [ToolItem] = store.entries.compactMap { if case .tool(let t) = $0 { return t }; return nil }
        let subTools: [ToolItem] = store.subagent("sub-1")?.entries.compactMap { if case .tool(let t) = $0 { return t }; return nil } ?? []

        XCTAssertEqual(rootTools.first?.title, "Root Read", "Subagent tool call must not overwrite root ToolItem")
        XCTAssertEqual(subTools.count, 1, "Subagent must receive its own ToolItem")
        XCTAssertEqual(subTools.first?.title, "Subagent Edit")
    }

    /// BUG #5 (Counterexample to `attached` meaning loaded):
    /// In AppModel+Sessions.swift:124, `attach(s)` when `!isReady(s.agent)` sets `s.attached = true` without
    /// fetching history, which makes ChatView treat an unloaded offline conversation as an empty new chat.
    func testBug5_AttachWhileAgentNotReadyMarksStoreAttachedWithEmptyEntries() async {
        expectKnownBug("Bug #5: AppModel.attach sets store.attached = true when agent is not ready, falsely triggering empty-chat state")

        let model = AppModel(persisting: false)
        // Disconnected / agent not ready
        XCTAssertFalse(model.isReady("agy"))
        let store = model.store(for: "bug5-offline")

        await model.attach(store)

        XCTAssertFalse(
            store.attached && store.entries.isEmpty,
            "An unloaded conversation must not satisfy `store.attached && store.entries.isEmpty` while offline"
        )
    }

    /// BUG #6 (Counterexample to diffAdds/diffDels matching current ToolItem.content):
    /// In ChatEntryModels.swift:96-105, when `tool_call_update` replaces `content` with non-diff blocks,
    /// `if !blocks.isEmpty` skips resetting `diffAdds`/`diffDels`, leaving stale diff counts.
    func testBug6_ToolUpdateReplacingContentWithNonDiffLeavesStaleDiffStats() {
        expectKnownBug("Bug #6: ToolItem.apply leaves stale diffAdds/diffDels when a later update replaces content without diffs")

        let tool = ToolItem(toolCallId: "t-diff")
        tool.apply([
            "kind": "edit",
            "status": "in_progress",
            "content": [["type": "diff", "path": "/tmp/a.swift", "oldText": "old", "newText": "new1\nnew2"]],
        ])
        XCTAssertGreaterThan(tool.diffAdds, 0)

        // Later update replaces content with a text notice (no diff blocks).
        tool.apply([
            "status": "completed",
            "content": [["type": "content", "content": ["type": "text", "text": "No diff"]]],
        ])

        XCTAssertTrue(tool.diffs.isEmpty)
        XCTAssertEqual(tool.diffAdds, 0, "diffAdds must match current content diffs")
        XCTAssertEqual(tool.diffDels, 0, "diffDels must match current content diffs")
    }

    /// BUG #7 (Counterexample to invisible/whitespace-only chunks not creating empty rows or splitting segments):
    /// A whitespace-only interim `agent_message_chunk` (`"\n"`) between two tools gets demoted into `group.steps`,
    /// splits the live tool run into two segments, emits a blank `.answer` row in `liveTimeline`,
    /// and emits a blank `.note` row in `StepRowModel.build`.
    func testBug7_WhitespaceOnlyInterimAgentChunkSplitsLiveSegmentsAndEmitsBlankRow() {
        expectKnownBug("Bug #7: Whitespace-only interim agent_message_chunk splits live segments and emits blank answer/note rows")

        let store = ChatStore(sessionId: "bug7-ws")
        store.running = true
        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Run two tools"]])
        store.ingest(seq: 2, update: ["sessionUpdate": "tool_call", "toolCallId": "t1", "kind": "read", "status": "completed", "title": "Read 1"])
        store.ingest(seq: 3, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "\n"]])
        store.ingest(seq: 4, update: ["sessionUpdate": "tool_call", "toolCallId": "t2", "kind": "read", "status": "completed", "title": "Read 2"])

        let items = store.displayItems()
        let blankAnswers = items.compactMap { item -> MessageItem? in
            if case .answer(let m) = item, !m.hasVisibleContent { return m }
            return nil
        }
        let segments = items.filter { if case .segment = $0 { return true }; return false }

        XCTAssertTrue(blankAnswers.isEmpty, "Whitespace-only interim agent chunk must not render as an empty .answer row")
        XCTAssertEqual(segments.count, 1, "Whitespace-only interim chunk must not split consecutive tools into two segments")
    }

    /// BUG #8 (Counterexample to TurnChanges.ranCommit only counting successful commits):
    /// In ChatDisplayModels.swift:160-165, `TurnChanges.ranCommit` ignores tool status, so a FAILED
    /// `git commit` suppresses `canCommit` on the edited turn.
    func testBug8_FailedGitCommitSuppressesCanCommit() {
        expectKnownBug("Bug #8: TurnChanges.ranCommit does not check tool status, so a failed git commit suppresses canCommit")

        let store = ChatStore(sessionId: "bug8-failed-commit")
        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Edit and commit"]])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call", "toolCallId": "e1", "kind": "edit", "status": "completed",
            "content": [["type": "diff", "path": "/repo/a.swift", "oldText": "a", "newText": "b"]],
        ])
        store.ingest(seq: 3, update: [
            "sessionUpdate": "tool_call", "toolCallId": "c1", "kind": "execute", "status": "failed",
            "rawInput": ["CommandLine": "git commit -m 'fails pre-commit hook'"],
        ])
        store.ingest(seq: 4, update: ["sessionUpdate": "leash_turn_stats", "stopReason": "end_turn"])

        let changes = store.displayItems().compactMap { if case .changes(let c) = $0 { return c }; return nil }.first
        XCTAssertEqual(changes?.canCommit, true, "A failed git commit must not mark changes as already committed")
    }

    /// BUG #9 (Counterexample to store.running staying in sync with AppModel.running on reconnect):
    /// In AppModel+Inbound.swift:20,37 and AppModel+Sessions.swift:114, when `ready` arrives with `running: []`
    /// while a cached store is detached (`attached == false`), `store.running` stays `true` even after `store(for:)` returns it.
    func testBug9_ReconnectReadyLeavesDetachedStoreRunningStale() {
        expectKnownBug("Bug #9: Cached detached store keeps stale running=true after ready reports session idle")

        let model = AppModel(persisting: false)
        let store = model.store(for: "bug9-stale")
        store.running = true
        store.attached = false
        model.running.insert("bug9-stale")

        // Bridge reconnects and reports no running turns.
        model.handle([
            "op": "ready",
            "agent": ["state": "ready"],
            "agents": [],
            "pending": [],
            "running": [],
        ])

        XCTAssertFalse(model.running.contains("bug9-stale"))
        XCTAssertFalse(model.store(for: "bug9-stale").running, "Cached store.running must sync with ready.running")
    }
}
