import Foundation
import XCTest
@testable import Leash

/// The outbox's rules and its storage, without a connection (OutboxDeliveryTests has the way over a real one).
@MainActor
final class OutboxTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private func message(_ box: Outbox, _ text: String, in sid: String = "s", sendingNow: Bool = false, at now: Date? = nil) -> String {
        box.write(text, in: sid, agent: "claude", after: PromptBasis(epoch: "e", seq: 3), sendingNow: sendingNow, now: now ?? t0).id
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)", isDirectory: true)
    }

    func testMessagesGoOutOneByOneInOrder() {
        let box = Outbox()
        let a = message(box, "a"), b = message(box, "b"), other = message(box, "x", in: "other")
        XCTAssertEqual(box.next(in: "s", now: t0)?.id, a)
        _ = box.begin(a)
        XCTAssertNil(box.next(in: "s", now: t0), "one at a time")
        XCTAssertEqual(box.next(in: "other", now: t0)?.id, other, "conversations do not wait for each other")
        box.remove(a)
        XCTAssertEqual(box.next(in: "s", now: t0)?.id, b)
    }

    func testAMessageThatWaitedTooLongIsNotSentByItself() {
        let box = Outbox()
        let id = message(box, "a")
        XCTAssertEqual(box.nextDeadline, at(Outbox.autoSendLimit))
        XCTAssertNotNil(box.next(in: "s", now: at(Outbox.autoSendLimit - 1)))
        XCTAssertNil(box.next(in: "s", now: at(Outbox.autoSendLimit)))
        XCTAssertEqual(box.item(id)?.state, .late)

        box.sendAgain(id, after: nil, sendingNow: true, now: at(500))
        XCTAssertEqual(box.items.map(\.id), [id], "sent again under its id, as if written now")
        XCTAssertEqual(box.item(id)?.state, .waiting)
        XCTAssertEqual(box.item(id)?.writtenAt, at(500))
        XCTAssertNil(box.item(id)?.after)
    }

    /// "Now push it" does not go out without the message before it.
    func testOnceOneIsNotSentTheLaterOnesAreTheUsersToSendToo() {
        let box = Outbox()
        let a = message(box, "a"), b = message(box, "b", at: at(240)), other = message(box, "x", in: "other", at: at(240))
        XCTAssertEqual(box.expire(now: at(360)), ["s"])
        XCTAssertEqual([a, b, other].map { box.item($0)?.state }, [.late, .held, .waiting])
        XCTAssertNil(box.next(in: "s", now: at(360)))
        let c = message(box, "c", at: at(370))
        XCTAssertEqual(box.next(in: "s", now: at(370))?.id, c, "the user saw them and wrote on, also without a link")
        let e = message(box, "e", at: at(371))
        box.expire(now: at(370 + Outbox.autoSendLimit))
        XCTAssertEqual([c, e].map { box.item($0)?.state }, [.late, .held], "it holds what waited behind it")
        box.remove(e)

        // sent on a working link, with the unsent ones before the user's eyes: it goes
        let d = message(box, "d", sendingNow: true, at: at(380))
        XCTAssertEqual(box.next(in: "s", now: at(380))?.id, d)
        box.remove(d)
        XCTAssertNil(box.next(in: "s", now: at(380)))

        box.sendAgain(a, after: nil, sendingNow: false, now: at(400))
        XCTAssertEqual(box.item(b)?.state, .held, "sending the first does not send the rest")
        box.sendAgain(b, after: nil, sendingNow: false, now: at(401))
        XCTAssertEqual(box.items(in: "s").map(\.id), [a, b, c], "what the user sends follows in order")
        XCTAssertEqual(box.items(in: "s").map(\.state), [.waiting, .waiting, .late])

        let shell = Outbox()
        let refused = shell.write("make", kind: .shell, in: "s", agent: "claude", after: nil, sendingNow: false, now: t0).id
        let behind = message(shell, "b")
        shell.setNotSent(refused, .failed)
        XCTAssertEqual(shell.next(in: "s", now: t0)?.id, behind, "a command holds nothing")

        for why in [OutboxItem.State.failed, .movedOn, .unsure] {
            let box = Outbox()
            let first = message(box, "a", sendingNow: true), next = message(box, "b", sendingNow: true)
            _ = box.begin(first)
            box.setNotSent(first, why)
            XCTAssertEqual(box.item(next)?.state, .held, "\(why)")
            box.discard(first)
            XCTAssertNil(box.next(in: "s", now: t0), "discarding the first does not send the rest")
        }
    }

    /// Sent by the user on a working link, it is held to no rule; that ends as soon as it has to wait.
    func testAMessageThatHasToWaitIsUnderTheRulesAgain() {
        for wait in [{ (box: Outbox, id: String) in box.park(id) }, { box, _ in box.conversationLeft("s") }, { box, _ in box.linkDown() }] {
            let box = Outbox()
            let id = message(box, "a", sendingNow: true)
            _ = box.begin(id)
            XCTAssertNil(box.nextDeadline)
            wait(box, id)
            box.release(id)
            XCTAssertFalse(box.isByUser(id))
            box.expire(now: at(5 * 3600))
            XCTAssertEqual(box.item(id)?.state, .late)
        }
    }

    /// The echo comes before the agent has the message, so the copy here outlives it.
    func testACopyIsKeptUntilTheTurnIsOver() {
        func taken(_ box: Outbox) -> String {
            let id = message(box, "a", sendingNow: true)
            _ = box.begin(id)
            box.attempt(id)
            box.take(id)
            return id
        }
        var box = Outbox()
        var id = taken(box)
        XCTAssertEqual(box.item(id)?.state, .taken)
        let next = message(box, "b")
        XCTAssertEqual(box.next(in: "s", now: t0)?.id, next, "the next one does not wait for the turn")
        box.remove(next)
        XCTAssertFalse(box.items(in: "s")[0].state.isNotSent)
        box.turnEnded(in: "s")
        XCTAssertEqual(box.item(id)?.state, .taken, "its own call says what became of it")
        box.answered(id)
        box.turnEnded(in: "other")
        XCTAssertNotNil(box.item(id))
        box.turnEnded(in: "s")
        XCTAssertNil(box.item(id))

        for (state, becomes) in [(PromptState.running, OutboxItem.State.taken), (.unsure, .unsure), (.unknown, .waiting), (.queued, .handedOver), (.done, nil), (.dropped, nil)] {
            box = Outbox()
            id = taken(box)
            box.linkDown()
            XCTAssertEqual(box.sessionsNeedingLink, ["s": "claude"])
            XCTAssertEqual(box.toAskAbout(in: "s"), [id])
            XCTAssertFalse(box.isBusy("s"), "nothing is on its way")
            box.apply(PromptStatus(id: id, state: state), now: at(60))
            XCTAssertEqual(box.item(id)?.state, becomes, "\(state)")
        }
    }

    /// The bridge forgets after seven days: then "unknown" does not say that a message never ran.
    func testAnOldMessageTheBridgeDoesNotKnowMayHaveRun() {
        let box = Outbox()
        let id = message(box, "a")
        box.attempt(id)
        box.linkDown()
        box.apply(PromptStatus(id: id, state: .unknown), now: at(8 * 24 * 3600))
        XCTAssertEqual(box.item(id)?.state, .unsure)

        // one that the bridge had taken is no question any more
        for state in [PromptState.unknown, .unsure] {
            let taken = message(box, "b")
            box.take(taken)
            box.apply(PromptStatus(id: taken, state: state), now: at(8 * 24 * 3600))
            XCTAssertNil(box.item(taken), "\(state)")
        }
    }

    /// Taken out of the bridge's queue to be edited, and the answer with its text got lost.
    func testAMessageTheUserWantsBackIsNotDropped() {
        for (state, becomes) in [(PromptState.dropped, OutboxItem.State.failed), (.unknown, .failed), (.queued, .handedOver), (.done, nil)] {
            let box = Outbox()
            let id = message(box, "a")
            box.attempt(id)
            box.handOver(id)
            box.wantBack(id)
            box.linkDown()
            box.apply(PromptStatus(id: id, state: state))
            XCTAssertEqual(box.items.first?.state, becomes, "\(state)")
            if state == .dropped { XCTAssertNotEqual(box.items.first?.id, id, "the bridge does not take that id again") }
        }
    }

    func testUploadsAreRepeatedBeforeTheHostClearsThemAway() {
        let box = Outbox()
        let id = box.write("see", files: [PendingFile(name: "a.txt", data: Data("x".utf8))], in: "s", agent: "claude", after: nil, sendingNow: false, now: t0).id
        XCTAssertEqual(box.item(id)?.files[0].needsUpload(now: t0), true)
        box.uploaded(id, file: 0, as: ["type": "resource_link", "uri": "file:///tmp/a.txt", "name": "a.txt"], now: t0)
        XCTAssertEqual(box.item(id)?.files[0].needsUpload(now: at(3600)), false)
        XCTAssertEqual(box.item(id)?.files[0].needsUpload(now: at(2 * 24 * 3600)), true)
    }

    func testOneThatMayHaveArrivedIsNotCalledUnsentBeforeTheBridgeWasAsked() {
        let box = Outbox()
        let id = message(box, "a", sendingNow: true)
        _ = box.begin(id)
        box.attempt(id)
        box.linkDown()
        XCTAssertEqual(box.toAskAbout(in: "s"), [id])
        box.expire(now: at(1000))
        XCTAssertEqual(box.item(id)?.state, .waiting)
        box.apply(PromptStatus(id: id, state: .unknown))
        box.expire(now: at(1000))
        XCTAssertEqual(box.item(id)?.state, .late)
    }

    func testWhatTheBridgeSaysBecameOfIt() {
        func after(_ state: PromptState, from: OutboxItem.State = .waiting) -> OutboxItem.State? {
            let box = Outbox()
            let id = message(box, "a")
            box.attempt(id)
            if from == .handedOver { box.handOver(id) }
            if from == .unsure { box.setNotSent(id, .unsure) }
            if from == .discarding { box.discard(id) }
            box.apply(PromptStatus(id: id, state: state))
            return box.item(id)?.state
        }
        XCTAssertEqual(after(.unknown), .waiting)
        XCTAssertEqual(after(.unknown, from: .handedOver), .waiting, "the bridge restarted and lost its queue")
        XCTAssertEqual(after(.unknown, from: .unsure), .unsure)
        XCTAssertEqual(after(.accepted), .waiting)
        XCTAssertEqual(after(.queued), .handedOver)
        XCTAssertEqual(after(.running), .taken)
        XCTAssertNil(after(.running, from: .discarding), "too late: it runs")
        XCTAssertNil(after(.done, from: .handedOver))
        XCTAssertNil(after(.dropped))
        XCTAssertEqual(after(.unsure), .unsure)
        XCTAssertNil(after(.unsure, from: .discarding))
        XCTAssertNil(after(.unknown, from: .discarding))
        XCTAssertEqual(after(.queued, from: .discarding), .discarding, "still to be taken back")
    }

    func testAnUnsureMessageGetsANewIdWhenTheUserSendsItAgain() {
        let box = Outbox()
        let id = message(box, "a")
        box.attempt(id)
        let bubble = box.bubble(box.item(id)!)
        box.apply(PromptStatus(id: id, state: .unsure))
        box.sendAgain(id, after: nil, sendingNow: true, now: at(10))
        let again = box.items[0]
        XCTAssertNotEqual(again.id, id)
        XCTAssertFalse(again.attempted)
        XCTAssertTrue(box.bubble(again) === bubble, "the row stays the same one")
    }

    func testDiscard() {
        let box = Outbox()
        let fresh = message(box, "a"), left = message(box, "b")
        box.discard(fresh)
        XCTAssertNil(box.item(fresh))
        box.attempt(left)
        box.discard(left)
        XCTAssertEqual(box.item(left)?.state, .discarding, "the bridge may have it and must hear of it")
        XCTAssertNil(box.next(in: "s", now: t0))
        XCTAssertEqual(box.sessionsNeedingLink, ["s": "claude"])
    }

    func testAShellCommandNeverGoesOutByItself() {
        let box = Outbox()
        let id = box.write("ls", kind: .shell, in: "s", agent: "claude", after: nil, sendingNow: true, now: t0).id
        _ = box.begin(id)
        box.attempt(id)
        box.linkDown()
        XCTAssertNil(box.next(in: "s", now: t0))
        XCTAssertEqual(box.toAskAbout(in: "s"), [id])
        box.apply(PromptStatus(id: id, state: .unknown))
        XCTAssertEqual(box.item(id)?.state, .late)
        XCTAssertNil(box.next(in: "s", now: t0))
    }

    /// Two messages sent one right after the other stay two bubbles, and are one turn to the bridge's undo.
    func testMessagesWithDifferentIdsDoNotMerge() {
        let store = ChatStore(sessionId: "two")
        for (seq, id) in [(1, "p1"), (2, "p1"), (3, "p2")] {
            store.ingest(seq: seq, update: [
                "sessionUpdate": "user_message_chunk",
                "content": ["type": "text", "text": .string("part \(seq)")],
                "_meta": ["leash": ["synthetic": true, "promptId": .string(id)]],
            ])
        }
        let users = store.entries.compactMap { if case .message(let m) = $0 { return m }; return nil }
        XCTAssertEqual(users.map(\.text), ["part 1\npart 2", "part 3"])
        XCTAssertEqual(users.map { store.userTurnIndex(for: $0) }, [0, 0])
    }

    func testItSurvivesTheAppBeingKilled() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try XCTUnwrap(OutboxDisk(directory: dir))
        let box = Outbox(disk: disk, now: t0)
        let id = box.write("look", images: [Data([1, 2, 3])], files: [PendingFile(name: "a.txt", data: Data("hello".utf8))], steer: true,
                           in: "s", agent: "claude", after: PromptBasis(epoch: "e", seq: 7), sendingNow: true, now: t0).id
        let gone = box.write("gone", images: [Data([9])], in: "s", agent: "claude", after: nil, sendingNow: true, now: t0).id
        box.attempt(id)
        box.uploaded(id, file: 0, as: ["type": "resource_link", "uri": "file:///tmp/a.txt", "name": "a.txt"])
        box.remove(gone)
        disk.flush()

        let again = Outbox(disk: try XCTUnwrap(OutboxDisk(directory: dir)), now: at(60))
        XCTAssertEqual(again.items, box.items)
        let item = try XCTUnwrap(again.item(id))
        XCTAssertTrue(item.attempted)
        XCTAssertFalse(again.isByUser(id), "after a restart it goes out by itself, with the conversation's state")
        XCTAssertEqual(item.after, PromptBasis(epoch: "e", seq: 7))
        XCTAssertEqual(again.data(item.images[0]), Data([1, 2, 3]))
        XCTAssertEqual(item.files.compactMap(again.pendingFile).map(\.source), [.upload(Data("hello".utf8))])
        XCTAssertEqual(item.files[0].link?["uri"]?.string, "file:///tmp/a.txt", "it is not uploaded twice")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 3, "the index and two blobs; the removed one's is gone")

        let old = Outbox(disk: try XCTUnwrap(OutboxDisk(directory: dir)), now: at(31 * 24 * 3600))
        XCTAssertTrue(old.items.isEmpty)
    }

    /// An index that cannot be read (now, or at all) is not written over with an empty one.
    func testAnIndexThatCannotBeReadIsNotLost() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = dir.appendingPathComponent("outbox.json"), aside = dir.appendingPathComponent("elsewhere.json")
        let disk = try XCTUnwrap(OutboxDisk(directory: dir))
        let box = Outbox(disk: disk, now: t0)
        let a = message(box, "a"), b = box.write("b", images: [Data([1])], in: "s", agent: "claude", after: nil, sendingNow: false, now: t0).id
        disk.flush()

        // not now: a directory in its place stands for a file that is still encrypted
        try FileManager.default.moveItem(at: index, to: aside)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        let locked = Outbox(disk: disk, now: t0)
        XCTAssertTrue(locked.items.isEmpty)
        let c = message(locked, "c")
        disk.flush()
        try FileManager.default.removeItem(at: index)
        try FileManager.default.moveItem(at: aside, to: index)
        XCTAssertTrue(locked.readDisk(now: t0))
        XCTAssertEqual(locked.items.map(\.id), [a, b, c])
        XCTAssertEqual(locked.item(b).flatMap { locked.data($0.images[0]) }, Data([1]))
        locked.attempt(c)
        disk.flush()

        // not at all: one damaged entry does not take the others with it, and is kept
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [[String: Any]])
        rows[0]["state"] = "damaged"
        try JSONSerialization.data(withJSONObject: rows).write(to: index)
        let rest = Outbox(disk: disk, now: t0)
        XCTAssertEqual(rest.items.map(\.id), [b, c])
        rest.remove(c)
        disk.flush()
        let kept = try String(contentsOf: dir.appendingPathComponent("outbox-damaged.json"), encoding: .utf8)
        XCTAssertTrue(kept.contains(a))
    }
}
