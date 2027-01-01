import Foundation
import XCTest
@testable import Leash

/// Which conversations keep their transcript in memory (AppModel+Transcripts), and that one given up comes back whole.
@MainActor
final class TranscriptMemoryTests: XCTestCase {
    private let limit = AppModel.keptTranscripts

    private func makeModel() -> AppModel {
        let model = AppModel(persisting: false)
        model.connection = .connected
        return model
    }

    private func chunk(_ kind: String, _ text: String) -> JSON {
        ["sessionUpdate": .string(kind), "content": ["type": "text", "text": .string(text)]]
    }

    private var exchange: [JSON] {
        [["seq": 1, "update": chunk("user_message_chunk", "question")], ["seq": 2, "update": chunk("agent_message_chunk", "answer")]]
    }

    /// Opened, loaded, and left again (without the moment `unwatch` waits before it detaches).
    @discardableResult
    private func visit(_ model: AppModel, _ id: String) -> ChatStore {
        let s = model.store(for: id)
        model.watch(s)
        s.reset(events: exchange)
        s.epoch = "e-\(id)"
        s.lastSeq = 2
        s.attached = true
        model.unwatch(s)
        model.detach(s)
        return s
    }

    private func visitOthers(_ model: AppModel, _ n: Int, _ prefix: String = "other") { for i in 0..<n { visit(model, "\(prefix)-\(i)") } }

    private func kept(_ model: AppModel, _ prefix: String = "other") -> [String] {
        model.stores.values.filter { $0.sessionId.hasPrefix(prefix) && $0.hasTranscript }.map(\.sessionId).sorted()
    }

    // MARK: the limit

    func testOnlyTheConversationsLeftLastKeepTheirTranscript() {
        let model = makeModel()
        visitOthers(model, limit)
        XCTAssertEqual(kept(model).count, limit, "up to the limit nothing goes")
        visit(model, "other-0")   // opened first, but left last now
        visit(model, "new-1")
        visit(model, "new-2")
        XCTAssertFalse(model.store(for: "other-1").hasTranscript, "left longest ago")
        XCTAssertFalse(model.store(for: "other-2").hasTranscript)
        XCTAssertTrue(model.store(for: "other-0").hasTranscript)
        XCTAssertTrue(model.store(for: "other-3").hasTranscript)
        XCTAssertEqual(model.stores.values.filter(\.hasTranscript).count, limit)
    }

    func testNothingGoesWithoutAConnectionAndTheRestGoesWithTheNext() throws {
        let model = makeModel()
        model.connection = .idle
        visitOthers(model, limit + 5)
        XCTAssertEqual(kept(model).count, limit + 5, "it could not be loaded again")
        model.connection = .connected
        model.handle(try BridgeFrames.ready())
        XCTAssertEqual(kept(model).count, limit)
    }

    // MARK: what keeps one

    func testEachReasonKeepsATranscriptAndIsNotCounted() throws {
        let queued = QueuedMessage(id: "q", text: "later", imageCount: 0)
        let hold = TranscriptHold()
        let request = PendingRequest(AgentRequest(agentId: "claude", key: "k", method: .permission, sessionId: "kept", subagent: nil, createdAt: 1), params: .null)
        let reasons: [(name: String, set: (AppModel, ChatStore) -> Void, clear: (AppModel, ChatStore) -> Void)] = [
            ("on screen", { $0.watchers["kept"] = 1; _ = $1 }, { $0.watchers["kept"] = 0; _ = $1 }),
            ("under another screen", { m, _ in m.hold(hold, ["kept"]) }, { m, _ in m.release(hold) }),
            ("about to be shown", { m, _ in m.openRequest = OpenRequest(sessionId: "kept") }, { m, _ in m.openRequest = nil }),
            ("attached", { $1.attached = true }, { $1.attached = false }),
            ("attaching", { $1.attaching = true }, { $1.attaching = false }),
            ("waiting to attach", { $1.pendingAttach = true }, { $1.pendingAttach = false }),
            ("loading an older page", { $1.loadingMoreHistory = true }, { $1.loadingMoreHistory = false }),
            ("running", { $1.running = true }, { $1.running = false }),
            ("its subagents run", { m, _ in m.running.insert("kept") }, { m, _ in m.running.remove("kept") }),
            ("a command runs", { $1.shellRunning = true }, { $1.shellRunning = false }),
            ("in the outbox", { m, _ in _ = m.outbox.putBack("unsent", images: [], in: "kept", agent: "claude") },
             { m, _ in m.outbox.items(in: "kept").forEach { m.outbox.remove($0.id) } }),
            ("queued on the bridge", { $1.queued = [queued] }, { $1.queued = [] }),
            ("a removal that can be undone", { $1.removedQueued = RemovedQueued(message: queued, index: 0) }, { $1.forgetRemovedQueued() }),
            ("given back to the composer", { $1.givenBack = ["p"] }, { $1.givenBack = [] }),
            ("waiting for the user", { m, _ in m.pending["k"] = request }, { m, _ in m.pending = [:] }),
            ("a draft", { m, _ in m.setDraft("half a thought", for: "kept") }, { m, _ in m.setDraft("", for: "kept") }),
            ("a side question", { $1.sideQuestions = [SideQuestion(question: "why?")] }, { $1.sideQuestions = [] }),
        ]
        for reason in reasons {
            let model = makeModel()
            let s = visit(model, "kept")
            XCTAssertFalse(model.keepsTranscript(s), "\(reason.name): nothing keeps it yet")
            reason.set(model, s)
            visitOthers(model, limit + 3)
            XCTAssertEqual(s.entries.count, 2, "\(reason.name): keeps it")
            XCTAssertEqual(kept(model).count, limit, "\(reason.name): is not counted")
            reason.clear(model, s)
            model.trimTranscripts()
            XCTAssertFalse(s.hasTranscript, "\(reason.name): over")
        }
    }

    func testAHoldEndsWithItsView() {
        let model = makeModel()
        var hold: TranscriptHold? = TranscriptHold()
        model.hold(hold!, ["kept"])
        let s = visit(model, "kept")
        visitOthers(model, limit + 1)
        XCTAssertTrue(s.hasTranscript)
        hold = nil
        model.trimTranscripts()
        XCTAssertFalse(s.hasTranscript)
        XCTAssertTrue(model.transcriptHolds.isEmpty)
    }

    func testOneThatEndsItsTurnOffScreenGoesWithTheTurn() throws {
        let model = makeModel()
        let s = visit(model, "kept")
        model.handle(["op": "turn", "agentId": "claude", "sessionId": "kept", "running": true, "subagents": 0, "bytesPerToken": 4, "startedAt": 1])
        visitOthers(model, limit)
        XCTAssertTrue(s.hasTranscript)
        model.handle(["op": "turn", "agentId": "claude", "sessionId": "kept", "running": false, "subagents": 0, "bytesPerToken": 4, "stopReason": "end_turn", "turnEndedAt": 2])
        XCTAssertFalse(s.hasTranscript)
        XCTAssertEqual(kept(model).count, limit)
    }

    // MARK: giving it up

    func testATranscriptGivenUpIsFreed() throws {
        let model = makeModel()
        let s = visit(model, "gone")
        s.reset(events: exchange + [
            ["seq": 3, "update": ["sessionUpdate": "tool_call", "toolCallId": "t", "title": "Read", "kind": "read", "status": "completed"]],
            ["seq": 4, "update": ["sessionUpdate": "subagent_update", "sessionId": "child", "state": ["state": "idle"]]],
        ])
        _ = s.displayItems()
        weak var message: MessageItem?
        weak var tool: ToolItem?
        weak var child: SubagentItem?
        if case .message(let m)? = s.entries.first { message = m }
        tool = s.toolIndex["t"]
        child = s.subagent("child")
        XCTAssertNotNil(message)
        XCTAssertNotNil(tool)
        XCTAssertNotNil(child)
        visitOthers(model, limit)
        XCTAssertNil(message)
        XCTAssertNil(tool)
        XCTAssertNil(child)
        XCTAssertNil(model.bufferedChunks["gone"])
    }

    /// What 40 long conversations take with the limit, against the same 40 without a connection, when nothing is given up.
    func testFortyLongConversationsTakeTheMemoryOfTwenty() {
        func used(afterOpening n: Int, trimming: Bool) -> Int {
            let model = makeModel()
            if !trimming { model.connection = .idle }
            let before = bytesInUse()
            for i in 0..<n {
                let s = visit(model, "long-\(i)")
                s.reset(events: (1...400).map { ["seq": .number(Double($0)), "update": chunk($0 % 2 == 1 ? "user_message_chunk" : "agent_message_chunk", "\($0) " + String(repeating: "x", count: 2000))] })
                _ = s.displayItems()
            }
            model.trimTranscripts()
            return withExtendedLifetime(model) { bytesInUse() - before }
        }
        let all = used(afterOpening: limit * 2, trimming: false)
        let limited = used(afterOpening: limit * 2, trimming: true)
        print("[transcript memory] \(limit * 2) long conversations: \(all / 1024) KB all kept, \(limited / 1024) KB with the limit")
        XCTAssertGreaterThan(all, limit * 2 * 400 * 2000 / 2, "the measure sees the transcripts")
        XCTAssertLessThan(Double(limited), Double(all) * 0.65)
    }

    func testTheRestOfTheConversationStays() {
        let model = makeModel()
        let s = visit(model, "gone")
        s.agent = "claude"
        s.title = "Title"
        s.cwd = "/tmp/a"
        s.currentMode = "plan"
        s.usage = (10, 100)
        s.promptCache = PromptCache(expiresAt: 1, ttlMs: 1, assumed: false, contextTokens: 1, hitUsd: 1, missUsd: 1, notable: true, savedUsd: nil)
        visitOthers(model, limit)
        XCTAssertFalse(s.hasTranscript)
        let again = model.store(for: "gone")
        XCTAssertTrue(again === s, "one conversation, one store")
        XCTAssertEqual([again.agent, again.title, again.cwd, again.currentMode], ["claude", "Title", "/tmp/a", "plan"])
        XCTAssertEqual(again.usage?.used, 10)
        XCTAssertNotNil(again.promptCache)
    }

    /// What was still on its way when the conversation was left must not look like its transcript.
    func testALiveUpdateDoesNotStartATranscript() {
        let model = makeModel()
        let s = visit(model, "gone")
        visitOthers(model, limit)
        func push(_ seq: Int, _ update: JSON) {
            model.handle(["op": "update", "agentId": "claude", "sessionId": "gone", "epoch": "e-gone", "seq": .number(Double(seq)), "update": update])
        }
        push(3, chunk("agent_message_chunk", "late"))
        push(4, ["sessionUpdate": "tool_call", "toolCallId": "t", "title": "Read", "kind": "read", "status": "completed"])
        model.flushAllBufferedChunks()
        XCTAssertTrue(s.entries.isEmpty)
        XCTAssertEqual(s.lastSeq, 0, "the next attach asks for everything")
        XCTAssertNil(s.epoch)
        XCTAssertFalse(s.attached || s.attaching || s.pendingAttach)
        // one that comes while it is loaded again waits for the answer, as for any conversation
        s.attaching = true
        push(5, chunk("agent_message_chunk", " and more"))
        XCTAssertTrue(s.entries.isEmpty)
        s.attaching = false
        s.reset(events: exchange)
        s.lastSeq = 2
        model.flushBufferedChunks(for: "gone")
        XCTAssertEqual(s.lastSeq, 5)
    }

    func testARewindElsewhereDoesNotAttachOneThatWasLeft() throws {
        let model = makeModel()
        model.agents = [AgentInfo(BridgeFrames.agent("agy"))]
        let s = visit(model, "left")
        model.handle(try BridgeFrames.push("session_rewound", SessionRewoundPush(agentId: "agy", sessionId: "left", epoch: "new", lastSeq: 1)))
        model.handle(["op": "update", "agentId": "agy", "sessionId": "left", "epoch": "new", "seq": 2, "update": chunk("agent_message_chunk", "x")])
        XCTAssertEqual(s.epoch, "e-left", "the bridge no longer knows it, and sends everything")
        XCTAssertEqual(s.entries.count, 2)
    }

    // MARK: coming back

    /// Every recorded stream: seen live, given up, and replayed as a whole.
    func testAConversationComesBackAsItWas() throws {
        let parity = FixtureParityTests()
        for (name, stream) in [("full-turn-tools-diff", "promptStream"), ("subagent-and-permission", "frames"), ("steer-mid-step", "frames"),
                               ("tool-notes", "commitTurn"), ("queue-shell-plan", "twoTurnPlanEvents"), ("project-notes", "replayEvents")] {
            let fixture = try TestFixtures.loadJSON(name)
            let model = makeModel()
            let s = model.store(for: "s")
            s.agent = fixture["session"]?["_leash"]?["agent"]?.string ?? s.agent
            let before = fixture["attach"]?["events"]?.array ?? []
            let live = (fixture[stream]?.array ?? []).filter { $0["update"] != nil }
            XCTAssertFalse(live.isEmpty, name)
            s.reset(events: before)
            s.lastSeq = before.last?["seq"]?.int ?? 0
            s.running = true
            for f in live { s.ingest(seq: f["seq"]?.int ?? 0, update: f["update"] ?? .null, live: true) }
            s.running = false
            s.epoch = "e"
            let shown = JSON.array(s.displayItems().map(parity.project))
            XCTAssertFalse(s.entries.isEmpty, name)
            model.noteLeft(s)
            visitOthers(model, limit)
            XCTAssertTrue(s.displayItems().isEmpty, name)
            s.reset(events: before + live)
            XCTAssertEqual(JSON.array(s.displayItems().map(parity.project)), shown, "\(name) came back different")
        }
    }

    func testHowLongASubagentRanComesBack() throws {
        let model = makeModel()
        let s = visit(model, "gone")
        func child(_ state: String) -> JSON { ["sessionUpdate": "subagent_update", "sessionId": "child", "state": ["state": .string(state)]] }
        s.ingest(seq: 3, update: child("running"), live: true)
        s.ingest(seq: 4, update: child("idle"), live: true)
        let line = try XCTUnwrap(s.subagent("child")?.secondaryLine)
        XCTAssertNotNil(s.subagent("child")?.endedAt)
        visitOthers(model, limit)
        XCTAssertNil(s.subagent("child"))
        s.reset(events: exchange + [["seq": 3, "update": child("running")], ["seq": 4, "update": child("idle")]])
        XCTAssertEqual(s.subagent("child")?.secondaryLine, line)
    }

    // MARK: over the WebSocket (ios/Tests/FakeBridge)

    private func connect() async throws -> AppModel {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["LEASH_FAKE_BRIDGE_PORT"].flatMap(Int.init), port > 0 else {
            throw XCTSkip("Set LEASH_FAKE_BRIDGE_PORT (start ios/Tests/FakeBridge/fake-bridge.mjs) to execute WebSocket replay tests")
        }
        let model = AppModel(persisting: false)
        model.host = env["LEASH_FAKE_BRIDGE_HOST"] ?? "127.0.0.1"
        model.port = port
        model.token = env["LEASH_FAKE_BRIDGE_TOKEN"] ?? "leash-test-token"
        model.reconfigure()
        let up = await waitUntil { model.isConnected && model.agentReady }
        XCTAssertTrue(up)
        return model
    }

    /// The bridge answers an attach that names an epoch with what came since: a conversation given up must not.
    func testReopeningAsksTheBridgeForEverything() async throws {
        let model = try await connect()
        defer { model.link.disconnect() }
        let s = model.store(for: "outbox-\(UUID().uuidString)")
        model.watch(s)
        await model.attach(s)
        for text in ["first", "second"] {
            model.send(s, text: text, images: [])
            let done = await waitUntil { !s.running && model.outbox.items(in: s.sessionId).isEmpty && s.entries.contains { if case .message(let m) = $0 { return m.text == "re: \(text)" }; return false } }
            XCTAssertTrue(done)
        }
        let parity = FixtureParityTests()
        let shown = JSON.array(s.displayItems().map(parity.project))
        let seq = s.lastSeq
        model.unwatch(s)
        let left = await waitUntil { !s.attached }
        XCTAssertTrue(left, "leaving detaches")
        visitOthers(model, limit)
        XCTAssertFalse(s.hasTranscript)

        model.watch(s)
        await model.attach(s)
        XCTAssertTrue(s.attached)
        XCTAssertEqual(s.lastSeq, seq)
        XCTAssertEqual(JSON.array(s.displayItems().map(parity.project)), shown)
        // and it is live again
        model.send(s, text: "third", images: [])
        let more = await waitUntil { !s.running && s.entries.contains { if case .message(let m) = $0 { return m.text == "re: third" }; return false } }
        XCTAssertTrue(more)
    }

    /// Left before the attach was answered: it must not stay attached with nobody there.
    func testLeavingWhileAttachingDetaches() async throws {
        let model = try await connect()
        defer { model.link.disconnect() }
        for _ in 0..<20 {
            let s = model.store(for: "outbox-\(UUID().uuidString)")
            model.watch(s)
            let attach = Task { await model.attach(s) }
            await Task.yield()
            let caught = s.attaching   // the answer can be there already
            model.unwatch(s)
            model.detach(s)
            await attach.value
            guard caught else { continue }
            XCTAssertFalse(s.attached || s.attaching || s.pendingAttach)
            return
        }
        XCTFail("no attach was still under way when it was left")
    }

    func testComingBackWhileAttachingStays() {
        let model = makeModel()
        let s = model.store(for: "s")
        s.attaching = true
        model.detach(s)
        XCTAssertTrue(s.leftWhileAttaching)
        model.watch(s)
        XCTAssertFalse(s.leftWhileAttaching)
    }

    /// Opened again just as it is detached: the detach must not reach the bridge after the attach and silence it.
    func testReopeningInTheMomentOfDetachingStaysLive() async throws {
        let model = try await connect()
        defer { model.link.disconnect() }
        let s = model.store(for: "outbox-\(UUID().uuidString)")
        await model.attach(s)
        model.detach(s)
        model.watch(s)
        await model.attach(s)
        model.send(s, text: "hello", images: [])
        let answered = await waitUntil(timeout: 2) { !s.running && s.entries.contains { if case .message(let m) = $0 { return m.text == "re: hello" }; return false } }
        XCTAssertTrue(answered)
    }
}

/// What the process has allocated and not freed.
private func bytesInUse() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return Int(stats.size_in_use)
}
