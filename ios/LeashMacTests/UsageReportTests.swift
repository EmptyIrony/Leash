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
            "externalCostUsd": 0.014514,
            "externalTokens": 21107,
            "externalTurns": 1,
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
              "externalCostUsd": 0.05,
              "externalTokens": 5000,
              "externalTurns": 1,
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
              "externalTurns": 1,
              "inputTokens": 2,
              "cachedReadTokens": 0,
              "cachedWriteTokens": 24567,
              "outputTokens": 119,
              "thoughtTokens": 0,
              "totalTokens": 24688
            }
          ],
          "quotaWindows": [],
          "pricing": {
            "cacheSyncedAt": 1797300000000,
            "cachedModels": 42
          }
        }
        """
        let json = try JSONDecoder().decode(JSON.self, from: Data(raw.utf8))
        let report = try json.decoded(as: UsageReport.self, what: "usage report")

        XCTAssertEqual(report.period, .days7)
        XCTAssertEqual(report.granularity, .day)
        XCTAssertEqual(report.totals.turns, 3)
        XCTAssertEqual(report.totals.costUsd, 0.220263, accuracy: 1e-6)
        XCTAssertEqual(report.totals.reportedCostUsd, 0.199051, accuracy: 1e-6)
        XCTAssertEqual(report.totals.estimatedCostUsd, 0.021212, accuracy: 1e-6)
        XCTAssertEqual(report.totals.externalCostUsd, 0.014514, accuracy: 1e-6)
        XCTAssertEqual(report.totals.externalTokens, 21107)
        XCTAssertEqual(report.totals.externalTurns, 1)
        XCTAssertEqual(report.totals.totalTokens, 56929)
        XCTAssertEqual(report.buckets.count, 2)
        XCTAssertEqual(report.buckets[1].byAgent["claude"] ?? 0, 0.199051, accuracy: 1e-6)
        XCTAssertEqual(report.buckets[1].byAgent["codex"] ?? 0, 0.014514, accuracy: 1e-6)
        XCTAssertEqual(report.byAgent.first?.label, "Claude Code")
        XCTAssertEqual(report.byAgent.first?.externalTurns, 1)
        XCTAssertEqual(report.byModel.first?.costSource, .reported)
        XCTAssertEqual(report.byModel.first?.externalTurns, 1)
        XCTAssertEqual(report.pricing.cachedModels, 42)
        XCTAssertNotNil(report.pricing.cacheSyncedDate)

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

    func testAppModelHandlesUsageChangedAndReadyFlag() throws {
        let model = AppModel(persisting: false)
        XCTAssertFalse(model.usageSupported)
        XCTAssertEqual(model.usageVersion, 0)

        model.handle(try BridgeFrames.ready(usage: true))
        XCTAssertTrue(model.usageSupported)

        model.handle(["op": "usage_changed"])
        XCTAssertEqual(model.usageVersion, 1)
    }

    func testChatStoreSessionTelemetryAndLiveSpeed() throws {
        let store = ChatStore(sessionId: "s-telemetry")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        store.turnStartedAt = t0
        store.running = true

        // Active streaming chunks -> sliding-window tok/s & 6-bar waveform
        store.recordLiveChunk(["type": "text", "text": .string(String(repeating: "hello ", count: 35))], at: t0.addingTimeInterval(0.5))
        store.recordLiveChunk(["type": "text", "text": .string(String(repeating: "world ", count: 35))], at: t0.addingTimeInterval(1.5))
        let snapStreaming = store.liveTelemetrySnapshot(at: t0.addingTimeInterval(1.7))
        XCTAssertEqual(snapStreaming.phase, .streaming)
        XCTAssertGreaterThan(try XCTUnwrap(snapStreaming.instantTps), 25.0)
        XCTAssertEqual(snapStreaming.bars.count, 6)
        XCTAssertGreaterThan(snapStreaming.outputTokens, 100)
        XCTAssertTrue(snapStreaming.outputIsEstimated)
        XCTAssertEqual(try XCTUnwrap(snapStreaming.ttftSeconds), 0.5, accuracy: 1e-6)

        // Mid-turn usage_update surfaces real cache hit & cost BEFORE turn ends
        store.ingest(seq: 1, update: [
            "sessionUpdate": "usage_update",
            "used": 18000,
            "size": 200000,
            "cost": ["amount": 0.042, "currency": "USD"],
            "_meta": [
                "antigravity": [
                    "turnUsage": [
                        "inputTokens": 2000,
                        "cachedReadTokens": 18000,
                        "cachedWriteTokens": 0,
                        "outputTokens": 150,
                        "thoughtTokens": 40,
                    ]
                ]
            ]
        ], live: true)
        // Tool starts executing and streaming pauses -> phase becomes .tools, last burst speed preserved
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "tc-1",
            "title": "Run command",
            "status": "in_progress",
        ], live: true)
        let snapTools = store.liveTelemetrySnapshot(at: t0.addingTimeInterval(5.0))
        XCTAssertEqual(snapTools.phase, .tools)
        XCTAssertNil(snapTools.instantTps)
        XCTAssertGreaterThan(try XCTUnwrap(snapTools.displayTps), 25.0)
        XCTAssertEqual(try XCTUnwrap(snapTools.cacheHitRate), 0.9, accuracy: 1e-6)
        XCTAssertFalse(snapTools.cacheFromSession)
        XCTAssertEqual(snapTools.inputTokens, 2000)
        XCTAssertEqual(snapTools.outputTokens, 150)
        XCTAssertFalse(snapTools.outputIsEstimated)
        XCTAssertEqual(try XCTUnwrap(snapTools.costUsd), 0.042, accuracy: 1e-6)

        // Turn completes
        store.ingest(seq: 3, update: [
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

    /// Text of `bytes` in `n` chunks spread over `seconds` from `from` after `t0`; reads the speed at 4 Hz as the HUD does.
    private func stream(_ store: ChatStore, t0: Date, from: Double, seconds: Double, n: Int, bytes: Int) -> [Double] {
        var seen: [Double] = []
        var read = from
        for i in 0..<n {
            let at = from + seconds * Double(i) / Double(n - 1)
            while read < at {
                if let v = store.liveTokensPerSecond(at: t0.addingTimeInterval(read)) { seen.append(v) }
                read += 0.25
            }
            store.recordLiveChunk(["type": "text", "text": .string(String(repeating: "a", count: bytes / n))], at: t0.addingTimeInterval(at))
        }
        return seen
    }

    private func runningStore(_ t0: Date) -> ChatStore {
        let store = ChatStore(sessionId: "s-live-speed")
        store.turnStartedAt = t0
        store.running = true
        return store
    }

    /// The running turn's speed must come from text that arrives as it is written (Kotlin LiveSpeedTest).
    func testLiveSpeedOfASmoothStream() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let store = runningStore(t0)
        let seen = stream(store, t0: t0, from: 1, seconds: 10, n: 200, bytes: 4_000)
        XCTAssertEqual(try XCTUnwrap(seen.last), 100, accuracy: 6)
        let snap = store.liveTelemetrySnapshot(at: t0.addingTimeInterval(11.1))
        XCTAssertLessThan(try XCTUnwrap(snap.peakTps), 130)
        XCTAssertEqual(try XCTUnwrap(snap.ttftSeconds), 1, accuracy: 1e-6)
    }

    func testAReplyDeliveredInOneBurstShowsNoSpeedAndNoPeak() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for chunks in [60, 3] {
            let store = runningStore(t0)
            _ = stream(store, t0: t0, from: 21, seconds: 0.56, n: chunks, bytes: 6_000)
            for at in [21.6, 21.9, 22.5] { XCTAssertNil(store.liveTokensPerSecond(at: t0.addingTimeInterval(at))) }
            let snap = store.liveTelemetrySnapshot(at: t0.addingTimeInterval(22.5))
            XCTAssertNil(snap.displayTps)
            XCTAssertNil(snap.peakTps)
            XCTAssertNil(snap.ttftSeconds)
            XCTAssertEqual(snap.outputTokens, 1_500)
        }
    }

    func testTextThatStreamsOnAfterAHeldBackLotIsMeasuredAlone() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let store = runningStore(t0)
        _ = stream(store, t0: t0, from: 5, seconds: 0.01, n: 20, bytes: 4_000)
        let seen = stream(store, t0: t0, from: 5.1, seconds: 5, n: 100, bytes: 2_000)
        XCTAssertEqual(try XCTUnwrap(seen.last), 100, accuracy: 6)
        XCTAssertLessThan(try XCTUnwrap(store.liveTelemetrySnapshot(at: t0.addingTimeInterval(10.2)).peakTps), 200)
    }

    func testLiveEstimateUsesBridgeBytesPerToken() throws {
        XCTAssertEqual(LiveTurnTelemetry.bytesPerToken(from: nil), 4.0, accuracy: 1e-9)
        XCTAssertEqual(LiveTurnTelemetry.bytesPerToken(from: .number(0)), 4.0, accuracy: 1e-9)
        XCTAssertEqual(LiveTurnTelemetry.bytesPerToken(from: .number(5.0)), 5.0, accuracy: 1e-9)

        let store = ChatStore(sessionId: "s-bpt")
        store.liveTelemetry.bytesPerToken = 5.0
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        store.turnStartedAt = t0
        // a new turn keeps the bridge-sent ratio
        store.running = true
        XCTAssertEqual(store.liveBytesPerToken, 5.0, accuracy: 1e-9)
        store.recordLiveChunk(["type": "text", "text": .string(String(repeating: "a", count: 500))], at: t0.addingTimeInterval(0.5))
        let snap = store.liveTelemetrySnapshot(at: t0.addingTimeInterval(0.6))
        XCTAssertEqual(snap.outputTokens, 100)
    }

    func testCompactNumberFormatsBillionsAtFiveDigitMThreshold() {
        XCTAssertEqual(compactNumber(0), "0")
        XCTAssertEqual(compactNumber(999), "999")
        XCTAssertEqual(compactNumber(12_400), "12k")
        XCTAssertEqual(compactNumber(226_000), "226k")
        XCTAssertEqual(compactNumber(1_200_000), "1.2M")
        XCTAssertEqual(compactNumber(9_999_000_000), "9999M")
        XCTAssertEqual(compactNumber(9_999_499_999), "9999M")
        XCTAssertEqual(compactNumber(9_999_500_000), "10.0B")
        XCTAssertEqual(compactNumber(13_794_000_000), "13.8B")
        XCTAssertEqual(compactNumber(99_949_999_999), "99.9B")
        XCTAssertEqual(compactNumber(99_950_000_000), "100B")
        XCTAssertEqual(compactNumber(124_000_000_000), "124B")
    }
}
