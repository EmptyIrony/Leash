import Foundation
import XCTest
@testable import Leash

/// When a link to the bridge counts as dead, how long one may take to open, and what a change of the network does.
final class LinkTimingTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    func testASilentLinkIsDeadAfterThePongDeadline() {
        let timing = LinkTiming()
        XCTAssertEqual(timing.deadline(pinged: at(0), heard: at(-20), patience: LinkTiming.pong), at(10))
        XCTAssertEqual(timing.deadline(pinged: at(0), heard: at(-20), patience: LinkTiming.check), at(5))
        XCTAssertEqual(timing.deadline(pinged: at(0), heard: at(7), patience: LinkTiming.pong), at(17), "any frame is a sign of life")
    }

    func testBytesUnderWayGetTheirTime() {
        var timing = LinkTiming()
        timing.sending(16 * 1024 * 60)
        XCTAssertEqual(timing.deadline(pinged: at(0), heard: at(0), patience: LinkTiming.pong), at(70), "a minute of upload at the slowest speed")
        timing.confirmedUp(to: 16 * 1024 * 30)
        XCTAssertEqual(timing.extra, 30, accuracy: 0.001)
        timing.confirmedUp(to: 16 * 1024 * 60)
        XCTAssertEqual(timing.extra, 0, accuracy: 0.001)

        timing.bulk(16 * 1024 * 20)
        XCTAssertEqual(timing.extra, 20, accuracy: 0.001)
        timing.arrived(300)
        XCTAssertEqual(timing.extra, 20, accuracy: 0.001, "a small frame is not the announced one")
        timing.arrived(16 * 1024 * 20)
        XCTAssertEqual(timing.extra, 0, accuracy: 0.001)

        timing.sending(1024 * 1024 * 1024)
        XCTAssertEqual(timing.extra, LinkTiming.mostExtra, accuracy: 0.001)
    }

    func testADoubtfulLinkHasToProveItselfSoonWhateverWasGivenToIt() {
        var timing = LinkTiming()
        timing.sending(3 * 1024 * 1024)
        XCTAssertEqual(timing.deadline(pinged: at(0), heard: at(0), patience: LinkTiming.check, mostExtra: LinkTiming.mostExtraForCheck), at(35))
        XCTAssertEqual(timing.deadline(pinged: at(0), heard: at(0), patience: LinkTiming.pong), at(202), "the usual ping leaves a slow upload its time")
    }

    func testPagesGetSmallerWhenTheyDoNotCome() {
        var size = PageSize()
        size.missed(after: 2, timedOut: false)
        XCTAssertNil(size.bytes, "the link went, but not because of the page")
        size.missed(after: 40, timedOut: false)
        XCTAssertEqual(size.bytes, 128 * 1024)
        size.missed(after: 60, timedOut: true)
        size.missed(after: 60, timedOut: true)
        XCTAssertEqual(size.bytes, 64 * 1024)
        size.reset()
        XCTAssertNil(size.bytes)
    }

    func testAConnectionThatGetsOnHasMoreTimeThanAnUnreachableHost() {
        var timing = LinkTiming()
        XCTAssertEqual(timing.openingDeadline(started: at(0), opened: nil), at(20))
        XCTAssertEqual(timing.openingDeadline(started: at(0), opened: at(15)), at(45), "open after 15 s: ready may take until 45 s")
        timing.bulk(16 * 1024 * 40)
        XCTAssertEqual(timing.openingDeadline(started: at(0), opened: at(15)), at(85), "ready itself is large")
        timing.bulk(1024 * 1024 * 1024)
        XCTAssertEqual(timing.openingDeadline(started: at(0), opened: at(15)), at(165))
    }

    func testTheFirstReportOfTheNetworkIsNoChange() {
        var n = NetworkChanges()
        XCTAssertFalse(n.note("en0"))
        XCTAssertFalse(n.note("en0"))
        XCTAssertTrue(n.note("pdp_ip0"))
        XCTAssertTrue(n.note("en0"))
    }

    func testAFlappingNetworkStartsNoReconnectStorm() {
        var n = NetworkChanges()
        XCTAssertEqual(n.act(online: true, connected: true, now: at(0)), .check, "a link that is up only has to prove it")
        XCTAssertEqual(n.act(online: false, connected: false, now: at(0)), .none)
        XCTAssertEqual(n.act(online: true, connected: false, now: at(0)), .connect(after: 0))
        XCTAssertEqual(n.act(online: true, connected: false, now: at(1)), .connect(after: 2))
        XCTAssertEqual(n.act(online: true, connected: false, now: at(2)), .connect(after: 1), "the one to come stays where it is")
        XCTAssertEqual(n.act(online: true, connected: false, now: at(10)), .connect(after: 0))
    }
}
