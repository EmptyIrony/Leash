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
        let later = message(box, "b", at: at(400))
        XCTAssertEqual(box.next(in: "s", now: at(400))?.id, later, "one that was not sent holds nothing up")

        box.sendAgain(id, after: nil, sendingNow: true, now: at(500))
        XCTAssertEqual(box.items.map(\.id), [later, id], "sent again under its id, as if written now")
        XCTAssertEqual(box.item(id)?.state, .waiting)
        XCTAssertNil(box.item(id)?.after)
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
        XCTAssertNil(after(.running))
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
        XCTAssertEqual(again.pendingFiles(item).map(\.source), [.upload(Data("hello".utf8))])
        XCTAssertEqual(item.files[0].link?["uri"]?.string, "file:///tmp/a.txt", "it is not uploaded twice")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 3, "the index and two blobs; the removed one's is gone")

        let old = Outbox(disk: try XCTUnwrap(OutboxDisk(directory: dir)), now: at(31 * 24 * 3600))
        XCTAssertTrue(old.items.isEmpty)
    }
}
