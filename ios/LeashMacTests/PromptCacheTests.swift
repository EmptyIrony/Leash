import Foundation
import XCTest
@testable import Leash

@MainActor
final class PromptCacheTests: XCTestCase {
    private let expiry = Date(timeIntervalSince1970: 1_800_000_000)

    private func cache(notable: Bool = true) -> PromptCache {
        PromptCache(expiresAt: expiry.timeIntervalSince1970 * 1000, ttlMs: 3_600_000, assumed: false, contextTokens: 200_000,
                    hitUsd: 0.04, missUsd: 1.6, notable: notable, savedUsd: nil)
    }

    func testCountsDownOnlyTheLastMinutes() {
        let c = cache()
        XCTAssertEqual(c.phase(at: expiry.addingTimeInterval(-1800)), .fresh)
        XCTAssertNil(c.hint(at: expiry.addingTimeInterval(-1800)))
        XCTAssertEqual(c.hint(at: expiry.addingTimeInterval(-8 * 60)), .expiring(minutes: 8))
        XCTAssertEqual(c.hint(at: expiry.addingTimeInterval(-20)), .expiring(minutes: 1))
        XCTAssertEqual(c.hint(at: expiry), .expired)
        XCTAssertEqual(c.hint(at: expiry.addingTimeInterval(86_400)), .expired)
    }

    func testEveryPhaseChangeHasItsTick() {
        let c = cache()
        XCTAssertEqual(c.phaseChanges, c.phaseChanges.sorted())
        let phases = c.phaseChanges.dropFirst().map { c.phase(at: $0) }
        XCTAssertEqual(phases, (1...9).reversed().map { .expiring(minutes: $0) } + [.expired])
    }

    func testAFewCentsAreNotWorthAHint() {
        XCTAssertNil(cache(notable: false).hint(at: expiry.addingTimeInterval(60)))
    }

    func testThePushSetsAndClearsTheCache() throws {
        let model = AppModel()
        let store = ChatStore(sessionId: "cache-1")
        model.stores["cache-1"] = store
        XCTAssertFalse(store.hasTelemetry)
        let push = PromptCachePush(agentId: "claude", sessionId: "cache-1", cache: cache())
        guard case .object(var m) = try JSON(encoding: push) else { return XCTFail("not an object") }
        m["op"] = "prompt_cache"
        model.handle(.object(m))
        XCTAssertEqual(store.promptCache, cache())
        XCTAssertTrue(store.hasTelemetry)
        model.handle(["op": "prompt_cache", "agentId": "claude", "sessionId": "cache-1"])
        XCTAssertNil(store.promptCache)
    }

    func testACompactionNoticeReplacesItsToolCall() throws {
        let store = ChatStore(sessionId: "cache-2")
        store.ingest(seq: 1, update: ["sessionUpdate": "tool_call", "toolCallId": "c1", "title": "Compact conversation", "kind": "think", "status": "in_progress"])
        XCTAssertEqual(store.entries.count, 1)
        store.ingest(seq: 2, update: [
            "sessionUpdate": "notice", "notice": "contextCompacted", "severity": "info",
            "compaction": ["cause": "idle", "at": 1_797_299_500_000, "beforeTokens": 372_000, "afterTokens": 19_000, "toolCallId": "c1"],
        ])
        XCTAssertEqual(store.entries.count, 1)
        guard case .notice(let n)? = store.entries.first else { return XCTFail("no notice") }
        XCTAssertEqual(n.compaction?.cause, .idle)
        XCTAssertNotNil(n.detail)
    }
}
