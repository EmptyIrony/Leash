import Foundation
import XCTest
@testable import Leash

@MainActor
final class UsageReportTests: XCTestCase {
    func testDecodesBridgeUsagePayload() throws {
        let raw = """
        {
          "period": "7d",
          "fromMs": 1796745600000,
          "toMs": 1797350400000,
          "timezone": "Asia/Shanghai",
          "granularity": "day",
          "generatedAt": 1797310000000,
          "totals": {
            "turns": 3,
            "costUsd": 0.220263,
            "reportedCostUsd": 0.199051,
            "estimatedCostUsd": 0.021212,
            "inputTokens": 10494,
            "cachedReadTokens": 21706,
            "cachedWriteTokens": 24567,
            "outputTokens": 162,
            "thoughtTokens": 24,
            "totalTokens": 56929,
            "unpricedModels": []
          },
          "previous": {
            "costUsd": 0.15,
            "totalTokens": 40000,
            "turns": 2
          },
          "buckets": [
            {
              "key": "2026-12-14",
              "label": "12/14",
              "startMs": 1797177600000,
              "endMs": 1797264000000,
              "costUsd": 0.006698,
              "inputTokens": 2315,
              "cachedReadTokens": 8778,
              "cachedWriteTokens": 0,
              "outputTokens": 26,
              "thoughtTokens": 24,
              "totalTokens": 11119,
              "turns": 1,
              "byAgent": { "agy": 0.006698 }
            },
            {
              "key": "2026-12-15",
              "label": "12/15",
              "startMs": 1797264000000,
              "endMs": 1797350400000,
              "costUsd": 0.213565,
              "inputTokens": 8179,
              "cachedReadTokens": 12928,
              "cachedWriteTokens": 24567,
              "outputTokens": 136,
              "thoughtTokens": 0,
              "totalTokens": 45810,
              "turns": 2,
              "byAgent": { "claude": 0.199051, "codex": 0.014514 }
            }
          ],
          "byAgent": [
            {
              "agent": "claude",
              "label": "Claude Code",
              "costUsd": 0.199051,
              "reportedCostUsd": 0.199051,
              "estimatedCostUsd": 0.0,
              "turns": 1,
              "inputTokens": 1211,
              "cachedReadTokens": 0,
              "cachedWriteTokens": 24567,
              "outputTokens": 131,
              "thoughtTokens": 0,
              "totalTokens": 25909
            }
          ],
          "byModel": [
            {
              "model": "claude-opus-5-5",
              "agent": "claude",
              "costUsd": 0.198924,
              "costSource": "reported",
              "turns": 1,
              "inputTokens": 2,
              "cachedReadTokens": 0,
              "cachedWriteTokens": 24567,
              "outputTokens": 119,
              "thoughtTokens": 0,
              "totalTokens": 24688
            }
          ]
        }
        """
        let json = try JSONDecoder().decode(JSON.self, from: Data(raw.utf8))
        let report = try XCTUnwrap(UsageReport(json))

        XCTAssertEqual(report.period, .days7)
        XCTAssertEqual(report.granularity, "day")
        XCTAssertEqual(report.totals.turns, 3)
        XCTAssertEqual(report.totals.costUsd, 0.220263, accuracy: 1e-6)
        XCTAssertEqual(report.totals.reportedCostUsd, 0.199051, accuracy: 1e-6)
        XCTAssertEqual(report.totals.estimatedCostUsd, 0.021212, accuracy: 1e-6)
        XCTAssertEqual(report.totals.totalTokens, 56929)
        XCTAssertEqual(report.buckets.count, 2)
        XCTAssertEqual(report.buckets[1].byAgent["claude"] ?? 0, 0.199051, accuracy: 1e-6)
        XCTAssertEqual(report.buckets[1].byAgent["codex"] ?? 0, 0.014514, accuracy: 1e-6)
        XCTAssertEqual(report.byAgent.first?.label, "Claude Code")
        XCTAssertEqual(report.byModel.first?.costSource, "reported")

        let hit = try XCTUnwrap(report.totals.cacheHitRate)
        XCTAssertEqual(hit, 21706.0 / (10494.0 + 21706.0 + 24567.0), accuracy: 1e-6)

        let delta = try XCTUnwrap(UsageFormat.delta(current: report.totals.costUsd, previous: report.previous?.costUsd))
        XCTAssertEqual(delta.text, "+47%")
        XCTAssertTrue(delta.increased)
    }

    func testUsdFormattingAndTurnStatsCost() throws {
        XCTAssertEqual(UsageFormat.usd(0), "$0.00")
        XCTAssertEqual(UsageFormat.usd(0.0004), "<$0.001")
        XCTAssertEqual(UsageFormat.usd(0.0152), "$0.015")
        XCTAssertEqual(UsageFormat.usd(4.823), "$4.82")
        XCTAssertEqual(UsageFormat.usd(128.46), "$128.5")

        let statsJson: JSON = [
            "sessionUpdate": "leash_turn_stats",
            "usage": ["inputTokens": 1000, "outputTokens": 50],
            "costUsd": 0.0145,
        ]
        let stats = TurnStats(statsJson)
        XCTAssertEqual(try XCTUnwrap(stats.costUsd), 0.0145, accuracy: 1e-6)
    }

    func testAppModelHandlesUsageChangedAndReadyFlag() {
        let model = AppModel(persisting: false)
        XCTAssertFalse(model.usageSupported)
        XCTAssertEqual(model.usageVersion, 0)

        model.handle(["op": "ready", "bridge": ["usage": true]])
        XCTAssertTrue(model.usageSupported)

        model.handle(["op": "usage_changed"])
        XCTAssertEqual(model.usageVersion, 1)
    }

    func testChatStoreSessionTelemetryAndLiveSpeed() throws {
        let store = ChatStore(sessionId: "s-telemetry")
        store.running = true
        store.recordLiveChunk(["type": "text", "text": .string(String(repeating: "hello ", count: 35))])
        let firstAt = try XCTUnwrap(store.liveFirstOutputAt)
        let tps = try XCTUnwrap(store.liveTokensPerSecond(at: firstAt.addingTimeInterval(2.0)))
        XCTAssertGreaterThan(tps, 20.0)

        store.ingest(seq: 1, update: [
            "sessionUpdate": "leash_turn_stats",
            "usage": [
                "inputTokens": 1000,
                "cachedReadTokens": 8000,
                "cachedWriteTokens": 1000,
                "outputTokens": 200,
                "thoughtTokens": 50,
            ],
            "tokensPerSecond": 45.0,
            "costUsd": 0.025,
        ])
        store.running = false

        let latest = try XCTUnwrap(store.latestTurnStats)
        XCTAssertEqual(try XCTUnwrap(latest.cacheHitRate), 0.8, accuracy: 1e-6)
        let sess = try XCTUnwrap(store.sessionTelemetry)
        XCTAssertEqual(sess.turns, 1)
        XCTAssertEqual(sess.totalTokens, 10200)
        XCTAssertEqual(sess.costUsd, 0.025, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(sess.cacheHitRate), 0.8, accuracy: 1e-6)
    }
}
