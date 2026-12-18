import Foundation
import XCTest
@testable import Leash

@MainActor
final class QuotaForecastTests: XCTestCase {
    func testDecodesQuotaWindowsFromUsageReport() throws {
        let raw = """
        {
          "period": "7d",
          "granularity": "day",
          "timezone": "Asia/Shanghai",
          "generatedAt": 1797310000000,
          "totals": { "turns": 2, "costUsd": 6.0, "totalTokens": 10000 },
          "buckets": [],
          "byAgent": [],
          "byModel": [],
          "quotaWindows": [
            {
              "key": "claude:claude:5h",
              "agent": "claude",
              "agentLabel": "Claude Code",
              "poolId": "claude",
              "poolLabel": "Claude",
              "planTier": "Max",
              "window": "5h",
              "windowDurationMs": 18000000,
              "windowStartMs": 1797299200000,
              "hasLiveQuota": true,
              "remainingFraction": 0.7,
              "resetTime": "2026-12-15T14:00:00Z",
              "windowSpendUsd": 6.0,
              "windowTokens": 10000,
              "windowTurns": 2,
              "estimatedCapUsd": 20.0,
              "baselineCapUsd": 20.0,
              "capSource": "observed",
              "impliedCapUsd": 20.0,
              "observedCapUsd": 20.0,
              "observedSamples": 1
            }
          ]
        }
        """
        let json = try JSONDecoder().decode(JSON.self, from: Data(raw.utf8))
        let report = try XCTUnwrap(UsageReport(json))
        XCTAssertEqual(report.quotaWindows.count, 1)
        let w = try XCTUnwrap(report.quotaWindows.first)
        XCTAssertEqual(w.id, "claude:claude:5h")
        XCTAssertEqual(w.estimatedCapUsd, 20.0, accuracy: 1e-6)
        XCTAssertEqual(w.capSource, "observed")
        XCTAssertEqual(w.windowSpendUsd, 6.0, accuracy: 1e-6)
        XCTAssertTrue(w.hasLiveQuota)
        XCTAssertNotNil(w.resetDate)
    }

    func testSurvivingAndDepletingPaceMath() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 5-hour window: 2.5h elapsed (50%), 2.5h remaining, 70% left (30% used) => pace = 0.60x => 40% left at reset!
        let fSurviving = QuotaForecastEngine.evaluateWindow(
            key: "claude:claude:5h",
            agent: "claude",
            agentLabel: "Claude Code",
            poolId: "claude",
            poolLabel: "Claude",
            planTier: "Max",
            window: "5h",
            hasLiveQuota: true,
            remainingFraction: 0.70,
            resetDate: now.addingTimeInterval(2.5 * 3600),
            telemetry: nil,
            baselineCapUsd: 20,
            draft: .custom(20.0),
            now: now
        )
        XCTAssertEqual(fSurviving.capUsd, 20.0, accuracy: 1e-6)
        XCTAssertEqual(fSurviving.remainingUsd, 14.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(fSurviving.paceRatio), 0.60, accuracy: 1e-4)
        // Burn rate: 30% in 2.5h = 12%/h = $2.40/h
        XCTAssertEqual(try XCTUnwrap(fSurviving.burnPctPerUnit), 12.0, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(fSurviving.burnUsdPerUnit), 2.40, accuracy: 1e-3)
        if case .surviving(let remFrac, let remUsd) = fSurviving.outcome {
            XCTAssertEqual(remFrac, 0.40, accuracy: 1e-4)
            XCTAssertEqual(remUsd, 8.0, accuracy: 1e-3)
        } else {
            XCTFail("Expected surviving outcome, got \(fSurviving.outcome)")
        }

        // 5-hour window: 2h elapsed (40%), 3h remaining, 40% left (60% used) => pace = 1.50x => depletes in 1h 20m (before 3h reset!)
        let fDepleting = QuotaForecastEngine.evaluateWindow(
            key: "agy:gemini:5h",
            agent: "agy",
            agentLabel: "Antigravity",
            poolId: "gemini",
            poolLabel: "Gemini",
            planTier: "Ultra",
            window: "5h",
            hasLiveQuota: true,
            remainingFraction: 0.40,
            resetDate: now.addingTimeInterval(3.0 * 3600),
            telemetry: nil,
            baselineCapUsd: 20,
            draft: .custom(30.0),
            now: now
        )
        XCTAssertEqual(try XCTUnwrap(fDepleting.paceRatio), 1.50, accuracy: 1e-4)
        // 60% in 2h = 30%/h = $9.00/h; 40% left => 40/30 = 4/3 h = 4800s
        XCTAssertEqual(try XCTUnwrap(fDepleting.burnUsdPerUnit), 9.0, accuracy: 1e-3)
        if case .depleting(let at, let inSec, let drySec) = fDepleting.outcome {
            XCTAssertEqual(inSec, 4800, accuracy: 1.0)
            XCTAssertEqual(drySec, 3 * 3600 - 4800, accuracy: 1.0)
            XCTAssertEqual(at.timeIntervalSince(now), 4800, accuracy: 1.0)
        } else {
            XCTFail("Expected depleting outcome, got \(fDepleting.outcome)")
        }
        XCTAssertEqual(fDepleting.severity, .critical)
    }

    func testWeeklyWindowUsesDailyUnitsAndLiveDraftOverrides() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Weekly window: 2 days elapsed, 5 days remaining, 60% left (40% used) => 20%/day => 3 days left (depletes 2 days early)
        let reset = now.addingTimeInterval(5 * 86_400)
        let quota = QuotaInfo([
            "planTier": "Pro",
            "fetchedAt": .number(now.timeIntervalSince1970 * 1000),
            "pools": [
                [
                    "id": "claude",
                    "label": "Claude",
                    "buckets": [
                        [
                            "id": "wk",
                            "window": "weekly",
                            "remainingFraction": 0.60,
                            "resetTime": .string(ISO8601DateFormatter().string(from: reset)),
                            "baselineCapUsd": 150,
                        ]
                    ],
                ]
            ],
        ])!

        let built = QuotaForecastEngine.build(
            report: nil,
            quotas: ["claude": quota],
            agents: [],
            drafts: ["claude:claude:weekly": .custom(200)],
            selectedAgent: nil,
            now: now
        )
        XCTAssertEqual(built.harnesses.count, 1)
        let wk = try XCTUnwrap(built.harnesses[0].pools[0].weekly)
        XCTAssertTrue(wk.isDailyUnit)
        XCTAssertEqual(wk.capUsd, 200, accuracy: 1e-6)
        XCTAssertEqual(wk.capSource, .custom)
        XCTAssertEqual(wk.remainingUsd, 120, accuracy: 1e-4)
        // 40% over 2d = 20%/d = $40/d
        XCTAssertEqual(try XCTUnwrap(wk.burnPctPerUnit), 20.0, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(wk.burnUsdPerUnit), 40.0, accuracy: 0.2)
        if case .depleting(_, let inSec, let drySec) = wk.outcome {
            XCTAssertEqual(inSec, 3 * 86_400, accuracy: 120)
            XCTAssertEqual(drySec, 2 * 86_400, accuracy: 120)
        } else {
            XCTFail("Expected weekly depleting outcome, got \(wk.outcome)")
        }
        XCTAssertTrue(built.summary.hasWeekly)
        XCTAssertEqual(built.summary.weeklyRemainingUsd, 120, accuracy: 1e-4)
        XCTAssertEqual(built.summary.weeklyCapUsd, 200, accuracy: 1e-4)
    }

    func testEdgeCasesWarmupExhaustedIdleAndLedgerOnly() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Warming up: 2 minutes elapsed in 5h window
        let warm = QuotaForecastEngine.evaluateWindow(
            key: "claude:claude:5h", agent: "claude", agentLabel: "Claude", poolId: "claude", poolLabel: "Claude",
            planTier: nil, window: "5h", hasLiveQuota: true,
            remainingFraction: 0.96, resetDate: now.addingTimeInterval(5 * 3600 - 120),
            telemetry: nil, baselineCapUsd: 20, draft: nil, now: now
        )
        if case .warmingUp = warm.outcome {} else { XCTFail("Expected warmingUp, got \(warm.outcome)") }

        // Exhausted: 0% left
        let empty = QuotaForecastEngine.evaluateWindow(
            key: "claude:claude:5h", agent: "claude", agentLabel: "Claude", poolId: "claude", poolLabel: "Claude",
            planTier: nil, window: "5h", hasLiveQuota: true,
            remainingFraction: 0.0, resetDate: now.addingTimeInterval(3600),
            telemetry: nil, baselineCapUsd: 20, draft: nil, now: now
        )
        if case .exhausted(let r) = empty.outcome {
            XCTAssertEqual(try XCTUnwrap(r), 3600, accuracy: 1)
        } else {
            XCTFail("Expected exhausted, got \(empty.outcome)")
        }

        // Idle: 100% left
        let idle = QuotaForecastEngine.evaluateWindow(
            key: "agy:gemini:5h", agent: "agy", agentLabel: "Antigravity", poolId: "gemini", poolLabel: "Gemini",
            planTier: nil, window: "5h", hasLiveQuota: true,
            remainingFraction: 1.0, resetDate: nil,
            telemetry: nil, baselineCapUsd: 20, draft: nil, now: now
        )
        if case .idle(let hasReset) = idle.outcome {
            XCTAssertFalse(hasReset)
        } else {
            XCTFail("Expected idle, got \(idle.outcome)")
        }

        // Ledger-only (Codex): $5 spent in 5h window against $20 custom reference cap => $1/h burn, $15 left => 15h runway
        let codexJson: JSON = [
            "key": "codex:codex:5h",
            "agent": "codex",
            "agentLabel": "Codex",
            "poolId": "codex",
            "poolLabel": "Codex",
            "window": "5h",
            "windowDurationMs": 18_000_000,
            "hasLiveQuota": false,
            "windowSpendUsd": 5.0,
            "windowTokens": 50_000,
            "windowTurns": 4,
            "estimatedCapUsd": 20.0,
            "baselineCapUsd": 15.0,
            "capSource": "custom",
            "customCapUsd": 20.0,
        ]
        let tel = try XCTUnwrap(QuotaWindowTelemetry(codexJson))
        let codex = QuotaForecastEngine.evaluateWindow(
            key: tel.id, agent: tel.agent, agentLabel: tel.agentLabel, poolId: tel.poolId, poolLabel: tel.poolLabel,
            planTier: nil, window: tel.window, hasLiveQuota: false,
            remainingFraction: nil, resetDate: nil, telemetry: tel, baselineCapUsd: tel.baselineCapUsd, draft: nil, now: now
        )
        XCTAssertEqual(codex.remainingUsd, 15.0, accuracy: 1e-6)
        if case .ledgerOnly(let spend, let cap, let runway) = codex.outcome {
            XCTAssertEqual(spend, 5.0, accuracy: 1e-6)
            XCTAssertEqual(cap, 20.0, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(runway), 15 * 3600, accuracy: 1.0)
        } else {
            XCTFail("Expected ledgerOnly, got \(codex.outcome)")
        }
    }

    func testLiveQuotaUsesBridgeBaselineAndSummaryFlag() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(4 * 86_400)
        let resetIso: JSON = .string(ISO8601DateFormatter().string(from: reset))
        let quota = QuotaInfo([
            "pools": [
                [
                    "id": "claude",
                    "label": "Claude",
                    "countsInSummary": true,
                    "buckets": [
                        ["id": "weekly_all", "window": "weekly", "remainingFraction": 0.5, "resetTime": resetIso, "baselineCapUsd": 150],
                        ["id": "x", "window": "other", "remainingFraction": 0.9],
                    ],
                ],
                [
                    "id": "claude-fable",
                    "label": "Claude · Fable",
                    "model": "Fable",
                    "countsInSummary": false,
                    "buckets": [
                        ["id": "weekly:Fable", "window": "weekly", "remainingFraction": 0.2, "resetTime": resetIso, "baselineCapUsd": 150],
                    ],
                ],
            ],
        ])!

        // No usage report yet: the bridge-priced baseline on each bucket is the cap.
        let built = QuotaForecastEngine.build(
            report: nil,
            quotas: ["claude": quota],
            agents: [],
            drafts: [:],
            selectedAgent: nil,
            now: now
        )
        let h = try XCTUnwrap(built.harnesses.first)
        XCTAssertEqual(h.label, "claude")
        XCTAssertEqual(h.pools.count, 2)
        XCTAssertEqual(h.pools[0].windows.count, 1, "the unpriced 'other' bucket is not forecast")
        let wk = try XCTUnwrap(h.pools[0].weekly)
        XCTAssertEqual(wk.capUsd, 150, accuracy: 1e-6)
        XCTAssertEqual(wk.capSource, .baseline)
        XCTAssertFalse(h.pools[1].countsInSummary)
        XCTAssertEqual(built.summary.weeklyCapUsd, 150, accuracy: 1e-6)
        XCTAssertEqual(built.summary.weeklyRemainingUsd, 75, accuracy: 1e-6)
    }
}
