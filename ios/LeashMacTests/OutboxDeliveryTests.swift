import Foundation
import XCTest
@testable import Leash

/// Messages over a connection that goes at the worst moment: the real AppModel and BridgeConnection against
/// ios/Tests/FakeBridge/fake-bridge.mjs, whose "outbox-…" conversations drop the link on a word in the message and tell
/// afterwards what ran.
@MainActor
final class OutboxDeliveryTests: XCTestCase {
    private struct Ran: Decodable { let ran: [String]; let shells: [String]; let stops: [Double?]; let files: Int; let queued: Int; let pageBytes: Int? }
    private struct LinkCount: Decodable { let opened: Int; let open: Int }

    private func bridge() throws -> (host: String, port: Int, token: String) {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["LEASH_FAKE_BRIDGE_PORT"].flatMap(Int.init), port > 0 else {
            throw XCTSkip("Set LEASH_FAKE_BRIDGE_PORT (start ios/Tests/FakeBridge/fake-bridge.mjs) to execute WebSocket replay tests")
        }
        return (env["LEASH_FAKE_BRIDGE_HOST"] ?? "127.0.0.1", port, env["LEASH_FAKE_BRIDGE_TOKEN"] ?? "leash-test-token")
    }

    private func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        let b = try bridge()
        let url = try XCTUnwrap(URL(string: "http://\(b.host):\(b.port)/\(path)"))
        return try JSONDecoder().decode(T.self, from: try await URLSession.shared.data(from: url).0)
    }

    @discardableResult
    private func ask(_ s: ChatStore, _ what: String = "") async throws -> Ran {
        try await get("outbox/\(s.sessionId)" + (what.isEmpty ? "" : "/" + what), as: Ran.self)
    }

    private func makeModel(disk: OutboxDisk? = nil) throws -> AppModel {
        let b = try bridge()
        let model = AppModel(persisting: false, outboxDisk: disk)
        model.host = b.host
        model.port = b.port
        model.token = b.token
        return model
    }

    /// Connected, with a new conversation on screen.
    private func open(disk: OutboxDisk? = nil) async throws -> (AppModel, ChatStore) {
        let model = try makeModel(disk: disk)
        model.reconfigure()
        let up = await waitUntil { model.isConnected && model.agentReady }
        XCTAssertTrue(up)
        let store = model.store(for: "outbox-\(UUID().uuidString)")
        model.watch(store)
        await model.attach(store)
        XCTAssertTrue(store.attached)
        return (model, store)
    }

    private func userTexts(_ s: ChatStore) -> [String] {
        s.entries.compactMap { if case .message(let m) = $0, m.role == .user { return m.text }; return nil }
    }

    /// Everything is out, and the transcript shows each message once.
    private func settled(_ model: AppModel, _ s: ChatStore, _ texts: [String], file: StaticString = #filePath, line: UInt = #line) async throws {
        let done = await waitUntil(timeout: 10) { model.outbox.items(in: s.sessionId).isEmpty && self.userTexts(s).count >= texts.count && !s.running }
        XCTAssertTrue(done, "outbox: \(model.outbox.items.map(\.state)), transcript: \(userTexts(s))", file: file, line: line)
        model.flushAllBufferedChunks()
        XCTAssertEqual(userTexts(s), texts, file: file, line: line)
        XCTAssertTrue(s.outgoing.isEmpty, file: file, line: line)
        let ran = try await ask(s).ran
        XCTAssertEqual(ran, texts, file: file, line: line)
    }

    /// The bridge answers with the folder its agent runs in; the folder of such a conversation is on the desktop.
    func testAConversationInADesktopsFolderKeepsThatFolder() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        XCTAssertEqual(s.cwd, "/tmp/leash-demo")
        let listed = await waitUntil { !model.sessions.isEmpty }
        XCTAssertTrue(listed)
        let workspace = SessionWorkspaceRef(peerId: "pc", peerName: nil, root: #"C:\Users\me\app"#, mcpServers: nil, skills: nil)
        let row = SessionSummary(id: s.sessionId, agent: s.agent, cwd: workspace.root, title: nil, updatedAt: Date(), running: false, pendingCount: 0, workspace: workspace)
        model.applySessions(model.sessions.filter { $0.id != row.id } + [row], failed: [])
        await model.attach(s)
        XCTAssertEqual(model.workspace(of: s.sessionId), workspace)
        XCTAssertEqual(s.cwd, workspace.root)
    }

    func testAMessageOnAGoodLinkRunsOnce() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "hello", images: [])
        XCTAssertEqual(s.outgoing.map(\.note), [.sending])
        XCTAssertTrue(s.running)
        try await settled(model, s, ["hello"])
    }

    func testTheLinkGoesBeforeTheBridgeHasTheMessage() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "one [lost]", images: [])
        let waits = await waitUntil { s.outgoing.map(\.note) == [.waiting] }
        XCTAssertTrue(waits, "it stays in the transcript, waiting")
        XCTAssertFalse(s.running)
        try await settled(model, s, ["one [lost]"])
    }

    func testTheLinkGoesAfterTheBridgeGotTheMessage() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "two [cut]", images: [])
        try await settled(model, s, ["two [cut]"])
    }

    func testMessagesWrittenOfflineGoOutInOrder() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.link.disconnect()
        XCTAssertTrue(model.canWrite(s))
        model.send(s, text: "first", images: [])
        model.send(s, text: "second [lost]", images: [])
        model.send(s, text: "third", images: [])
        XCTAssertEqual(s.outgoing.map(\.note), [.waiting, .waiting, .waiting])
        XCTAssertEqual(s.displayItems().count, 3)
        model.link.connect()
        try await settled(model, s, ["first", "second [lost]", "third"])
    }

    func testAMessageSurvivesTheAppBeingKilledAndGoesOutOffScreen() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try XCTUnwrap(OutboxDisk(directory: dir))
        let (model, s) = try await open(disk: disk)
        model.link.disconnect()
        model.send(s, text: "before the kill", images: [], files: [PendingFile(name: "a.txt", data: Data("x".utf8))])
        disk.flush()

        let next = try makeModel(disk: OutboxDisk(directory: dir))
        defer { next.link.disconnect() }
        next.reconfigure()
        let out = await waitUntil(timeout: 10) { next.outbox.items.isEmpty }
        XCTAssertTrue(out)
        let told = try await ask(s)
        XCTAssertEqual(told.ran, ["before the kill"])
        XCTAssertEqual(told.files, 1)
        let letGo = await waitUntil { !next.store(for: s.sessionId).attached }
        XCTAssertTrue(letGo, "nobody looks at it: it is detached again")
    }

    func testAFileIsUploadedOnceThoughTheMessageGoesTwice() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "see [lost]", images: [], files: [PendingFile(name: "a.txt", data: Data("x".utf8))])
        try await settled(model, s, ["see [lost]"])
        let files = try await ask(s).files
        XCTAssertEqual(files, 1)
    }

    func testAQueuedMessageIsSentAgainWhenTheBridgeRestarts() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "later [queue]", images: [])
        let queued = await waitUntil { s.queued.count == 1 && model.outbox.items.first?.state == .handedOver }
        XCTAssertTrue(queued)
        XCTAssertTrue(s.outgoing.isEmpty, "the queue tray shows it")
        try await ask(s, "restart")
        let down = await waitUntil { !s.inSync }
        XCTAssertTrue(down)
        let back = await waitUntil(timeout: 10) { s.inSync && s.queued.count == 1 && model.outbox.items.first?.state == .handedOver }
        XCTAssertTrue(back)
        try await ask(s, "run")
        try await settled(model, s, ["later [queue]"])
    }

    func testTheUserDecidesWhatTheBridgeCannotTell() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "risky [stuck]", images: [])
        let sent = await waitUntil { model.outbox.items.first?.attempted == true }
        XCTAssertTrue(sent)
        try await Task.sleep(nanoseconds: 100_000_000)
        try await ask(s, "restart")
        let unsure = await waitUntil(timeout: 10) { s.outgoing.map(\.note) == [.unsure] }
        XCTAssertTrue(unsure)
        let before = try await ask(s).ran
        XCTAssertEqual(before, [])
        model.discardUnsent(s, try XCTUnwrap(s.outgoing.first?.id))
        let gone = await waitUntil { model.outbox.items.isEmpty && s.outgoing.isEmpty }
        XCTAssertTrue(gone)
    }

    func testAMessageIsNotSentByItselfOnceSomeoneElseWrote() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.link.disconnect()
        model.send(s, text: "old news", images: [])
        try await ask(s, "elsewhere")
        model.link.connect()
        let held = await waitUntil(timeout: 10) { s.outgoing.map(\.note) == [.notSent] }
        XCTAssertTrue(held)
        XCTAssertFalse(s.running)
        let ran = try await ask(s).ran
        XCTAssertEqual(ran, [])
        model.sendUnsent(s, try XCTUnwrap(s.outgoing.first?.id))
        let out = await waitUntil(timeout: 10) { model.outbox.items.isEmpty && s.outgoing.isEmpty && self.userTexts(s).count == 2 }
        XCTAssertTrue(out)
        XCTAssertEqual(userTexts(s), ["someone else", "old news"])
        let told = try await ask(s).ran
        XCTAssertEqual(told, ["old news"])
    }

    func testDiscardWhileWaiting() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.link.disconnect()
        model.send(s, text: "never mind", images: [])
        model.discardUnsent(s, try XCTUnwrap(s.outgoing.first?.id))
        XCTAssertTrue(model.outbox.items.isEmpty)
        model.link.connect()
        let up = await waitUntil(timeout: 10) { s.inSync }
        XCTAssertTrue(up)
        let ran = try await ask(s).ran
        XCTAssertEqual(ran, [])
    }

    func testARefusedMessageGoesBackIntoTheComposer() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "no [refuse]", images: [Data([1])], files: [PendingFile(name: "a.txt", data: Data("x".utf8))])
        let back = await waitUntil { s.composerError != nil }
        XCTAssertTrue(back)
        XCTAssertTrue(s.outgoing.isEmpty)
        XCTAssertEqual(model.outbox.items.map(\.state), [.failed], "not lost when no composer takes it")
        let taken = try XCTUnwrap(model.takeBack(s))
        XCTAssertEqual(taken.text, "no [refuse]")
        XCTAssertEqual(taken.images, [Data([1])])
        XCTAssertEqual(taken.files.map(\.name), ["a.txt"])
        XCTAssertNil(model.takeBack(s))
        XCTAssertTrue(model.outbox.items.isEmpty)
        XCTAssertTrue(s.outgoing.isEmpty)
        XCTAssertFalse(s.running)
    }

    func testARefusedMessageIsNotLostWhenTheUserHasLeft() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "first [refuse]", images: [Data([1])])
        model.send(s, text: "second", images: [])
        model.unwatch(s)
        let kept = await waitUntil { s.outgoing.map(\.note) == [.notSent, .notSent] }
        XCTAssertTrue(kept)
        model.watch(s)
        XCTAssertNil(model.takeBack(s), "it stays where it is")
        XCTAssertEqual(model.outbox.items.map(\.text), ["first [refuse]", "second"])
        let ran = try await ask(s).ran
        XCTAssertEqual(ran, [], "the second does not go without the first")
    }

    func testARefusedMessageThatCannotBeReadShowsAsNotSent() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try XCTUnwrap(OutboxDisk(directory: dir))
        let (model, s) = try await open(disk: disk)
        defer { model.link.disconnect() }
        model.send(s, text: "no [refuse]", images: [Data([1])])
        let offered = await waitUntil { !s.givenBack.isEmpty }
        XCTAssertTrue(offered)
        disk.flush()
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name != "outbox.json" {
            try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        XCTAssertNil(model.takeBack(s))
        XCTAssertEqual(s.outgoing.map(\.note), [.notSent])
    }

    func testAMessageParkedByALockIsUnderTheRulesAgain() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "stale", images: [], files: [PendingFile(name: "a.txt", data: Data("x".utf8))])
        model.handle(["op": "session_locked", "agentId": "agy", "sessionId": .string(s.sessionId), "lockedBy": "cli"])
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNotNil(model.outbox.nextDeadline, "it can become too old")
        try await ask(s, "elsewhere")
        model.handle(["op": "session_unlocked", "agentId": "agy", "sessionId": .string(s.sessionId)])
        let held = await waitUntil(timeout: 5) { s.outgoing.map(\.note) == [.notSent] && !s.running }
        XCTAssertTrue(held)
        let ran = try await ask(s).ran
        XCTAssertEqual(ran, [], "someone else wrote meanwhile")
    }

    /// The bridge showed the message, and stopped before the agent had it.
    func testAMessageThatWasShownButNeverArrivedComesBack() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "hello", images: [])
        try await settled(model, s, ["hello"])
        model.send(s, text: "shown [gone]", images: [])
        let shown = await waitUntil { self.userTexts(s).count == 2 && s.outgoing.isEmpty }
        XCTAssertTrue(shown, "once, not twice")
        let back = await waitUntil(timeout: 10) { s.outgoing.map(\.note) == [.unsure] && self.userTexts(s) == ["hello"] }
        XCTAssertTrue(back)
        XCTAssertEqual(s.outgoing.first?.item.text, "shown [gone]")
        model.sendUnsent(s, try XCTUnwrap(s.outgoing.first?.id))
        // under a new id the fake bridge treats the word once more
        let again = await waitUntil(timeout: 10) { s.outgoing.map(\.note) == [.unsure] && s.inSync }
        XCTAssertTrue(again)
    }

    func testDiscardingOneMessageDoesNotHoldUpTheNext() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "a [queue] [cut]", images: [])
        let waits = await waitUntil { s.outgoing.map(\.note) == [.waiting] }
        XCTAssertTrue(waits)
        model.discardUnsent(s, try XCTUnwrap(s.outgoing.first?.id))
        model.send(s, text: "b", images: [])
        try await settled(model, s, ["b"])
    }

    func testAQueuedMessageComesBackThoughTheAnswerIsLost() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        for text in ["one [queue]", "two [queue] [unanswered]", "three [queue]"] {
            model.send(s, text: text, images: [])
            let queued = await waitUntil { s.queued.count == 1 && model.outbox.items.first?.state == .handedOver }
            XCTAssertTrue(queued)
            if text.hasPrefix("three") {
                // removed, and the bridge does not take it back on Undo
                model.removeQueued(s, s.queued[0])
                model.undoRemoveQueued(s)
            } else {
                model.unqueue(s, s.queued[0])
            }
            let back = await waitUntil(timeout: 10) { s.outgoing.map(\.note) == [.notSent] && s.inSync }
            XCTAssertTrue(back, text)
            XCTAssertEqual(s.outgoing.first?.item.text, text)
            XCTAssertTrue(s.queued.isEmpty)
            model.discardUnsent(s, try XCTUnwrap(s.outgoing.first?.id))
            let gone = await waitUntil { model.outbox.items.isEmpty }
            XCTAssertTrue(gone)
        }
    }

    /// Written before the app had loaded the conversation: nobody knows what the user would have seen.
    func testAMessageWrittenBlindIsTheUsersToSend() async throws {
        let (seen, s) = try await open()
        defer { seen.link.disconnect() }
        try await ask(s, "elsewhere")
        let model = try makeModel()
        defer { model.link.disconnect() }
        let blind = model.store(for: s.sessionId)
        model.watch(blind)
        XCTAssertTrue(model.canWrite(blind))
        model.send(blind, text: "blind", images: [])
        model.reconfigure()
        let held = await waitUntil(timeout: 10) { blind.outgoing.map(\.note) == [.notSent] && blind.inSync }
        XCTAssertTrue(held)
        let before = try await ask(s).ran
        XCTAssertEqual(before, [])
        model.sendUnsent(blind, try XCTUnwrap(blind.outgoing.first?.id))
        let out = await waitUntil { model.outbox.items.isEmpty }
        XCTAssertTrue(out)
        let after = try await ask(s).ran
        XCTAssertEqual(after, ["blind"])
    }

    func testAMessageIsSentWithAllOfItsFilesOrNotAtAll() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try XCTUnwrap(OutboxDisk(directory: dir))
        let (model, s) = try await open(disk: disk)
        defer { model.link.disconnect() }
        // uploaded days ago: the host has cleared it away
        let item = model.outbox.write("old upload", files: [PendingFile(name: "a.txt", data: Data("x".utf8))], in: s.sessionId, agent: s.agent, after: nil, sendingNow: true)
        model.outbox.uploaded(item.id, file: 0, as: ["type": "resource_link", "uri": "file:///tmp/a.txt", "name": "a.txt"], now: Date().addingTimeInterval(-4 * 24 * 3600))
        model.pump(s)
        try await settled(model, s, ["old upload"])
        let files = try await ask(s).files
        XCTAssertEqual(files, 1)

        model.link.disconnect()
        model.send(s, text: "with a picture", images: [Data([7])])
        disk.flush()
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name != "outbox.json" {
            try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        let next = try makeModel(disk: OutboxDisk(directory: dir))
        defer { next.link.disconnect() }
        next.reconfigure()
        let held = await waitUntil(timeout: 10) { next.store(for: s.sessionId).outgoing.map(\.note) == [.notSent] }
        XCTAssertTrue(held)
        let ran = try await ask(s).ran
        XCTAssertEqual(ran, ["old upload"])
    }

    func testAPageThatDidNotComeIsAskedForInSmallerOnes() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        var asked = try await ask(s).pageBytes
        XCTAssertNil(asked)
        model.pageSize.missed(after: 40, timedOut: false)
        await model.attach(s)
        asked = try await ask(s).pageBytes
        XCTAssertEqual(asked, 128 * 1024)
        model.link.onNetworkChange?()
        await model.attach(s)
        asked = try await ask(s).pageBytes
        XCTAssertNil(asked)
    }

    func testAShellCommandRunsOnceOrNotAtAll() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.runShell(s, command: "make [cut]")
        let known = await waitUntil(timeout: 10) { !s.shellRunning && model.outbox.items.isEmpty && s.inSync }
        XCTAssertTrue(known)
        model.runShell(s, command: "deploy [lost]")
        let held = await waitUntil(timeout: 10) { s.outgoing.map(\.note) == [.notSent] }
        XCTAssertTrue(held, "it never runs by itself")
        var shells = try await ask(s).shells
        XCTAssertEqual(shells, ["make [cut]"])
        model.sendUnsent(s, try XCTUnwrap(s.outgoing.first?.id))
        let ran = await waitUntil { model.outbox.items.isEmpty && !s.shellRunning }
        XCTAssertTrue(ran)
        shells = try await ask(s).shells
        XCTAssertEqual(shells, ["make [cut]", "deploy [lost]"])
        model.runShell(s, command: "no [refuse]")
        let kept = await waitUntil { s.outgoing.map(\.note) == [.notSent] && s.composerError != nil }
        XCTAssertTrue(kept, "a refused command is still the user's")
    }

    /// A link that says nothing any more is replaced soon once there is a reason to look; one that answers stays.
    func testADeadLinkIsReplacedAndALiveOneIsNot() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        let before = try await get("link", as: LinkCount.self).opened
        model.link.check()
        try await Task.sleep(nanoseconds: 6_000_000_000)
        let same = try await get("link", as: LinkCount.self).opened
        XCTAssertEqual(same, before)
        XCTAssertTrue(s.inSync)

        let attaches = model.attachCount
        _ = try await get("link/mute", as: LinkCount.self)
        model.link.check()
        let replaced = await waitUntil(timeout: 9) { model.attachCount > attaches && s.inSync }
        XCTAssertTrue(replaced)
        let after = try await get("link", as: LinkCount.self).opened
        XCTAssertEqual(after, before + 1)
        model.send(s, text: "over the new one", images: [])
        try await settled(model, s, ["over the new one"])
    }

    func testTheLinkGoesAfterTheBridgeQueuedTheMessageBeforeAnyAnswer() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "wait [queue] [cut]", images: [])
        let queued = await waitUntil(timeout: 10) { s.inSync && s.queued.count == 1 && model.outbox.items.first?.state == .handedOver }
        XCTAssertTrue(queued)
        let ranBefore = try await ask(s).ran
        XCTAssertEqual(ranBefore, [])
        try await ask(s, "run")
        try await settled(model, s, ["wait [queue] [cut]"])
    }

    func testASteeredMessageOnADroppedLinkRunsOnce() async throws {
        let (model, s) = try await open()
        defer { model.link.disconnect() }
        model.send(s, text: "steer before [lost]", images: [], steer: true)
        model.send(s, text: "steer after [cut]", images: [], steer: true)
        try await settled(model, s, ["steer before [lost]", "steer after [cut]"])
    }

    func testNetworkMonitorStartsStopsAndChecksOnPathChange() async throws {
        let (model, s) = try await open()
        XCTAssertTrue(model.link.isWatchingNetwork)
        let gotInitialPath = await waitUntil(timeout: 5) { model.link.hasReportedNetworkPath }
        XCTAssertTrue(gotInitialPath, "NWPathMonitor should deliver an initial path update")

        var networkChanges = 0
        let prevHandler = model.link.onNetworkChange
        model.link.onNetworkChange = {
            networkChanges += 1
            prevHandler?()
        }

        let before = try await get("link", as: LinkCount.self).opened
        let attaches = model.attachCount
        _ = try await get("link/mute", as: LinkCount.self)
        model.link.networkReported("true pdp_ip0 10.0.0.1", online: true)

        let replaced = await waitUntil(timeout: 10) { networkChanges >= 1 && model.attachCount > attaches && s.inSync }
        XCTAssertTrue(replaced, "reported path change should settle, notify, and replace a dead link")
        let after = try await get("link", as: LinkCount.self).opened
        XCTAssertEqual(after, before + 1)

        model.link.disconnect()
        XCTAssertFalse(model.link.isWatchingNetwork)
    }

    func testASlowConnectionGetsThere() async throws {
        _ = try await get("link/ready/12000", as: LinkCount.self)
        let before = try await get("link", as: LinkCount.self).opened
        let model = try makeModel()
        defer { model.link.disconnect() }
        model.reconfigure()
        let up = await waitUntil(timeout: 16) { model.isConnected }
        _ = try await get("link/ready/0", as: LinkCount.self)
        XCTAssertTrue(up)
        let after = try await get("link", as: LinkCount.self).opened
        XCTAssertEqual(after, before + 1, "on the first try")
    }
}
