import Foundation
import XCTest
@testable import Leash

@MainActor
final class QuotaForecastTests: XCTestCase {
    func testDecodesQuotaWindowsFromUsageReport() throws {
        let report = try TestFixtures.protocolSample(UsageReport.self)
        XCTAssertEqual(report.quotaWindows.count, 2)
        let w = try XCTUnwrap(report.quotaWindows.first)
        XCTAssertEqual(w.id, "claude:claude:5h")
        XCTAssertEqual(w.estimatedCapUsd, 20.83, accuracy: 1e-6)
        XCTAssertEqual(w.capSource, .observed)
        XCTAssertEqual(w.windowSpendUsd, 6.25, accuracy: 1e-6)
        XCTAssertTrue(w.hasLiveQuota)
        XCTAssertEqual(w.resetDate, Date(timeIntervalSince1970: 1_797_307_200))
        let ledger = report.quotaWindows[1]
        XCTAssertEqual(ledger.capSource, .custom)
        XCTAssertFalse(ledger.hasLiveQuota)
        XCTAssertNil(ledger.resetDate)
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
        let quota = QuotaInfo(
            planTier: "Pro",
            pools: [
                QuotaPool(id: "claude", label: "Claude", model: nil, buckets: [
                    QuotaBucket(id: "wk", window: "weekly", remainingFraction: 0.60,
                                resetMs: reset.timeIntervalSince1970 * 1000, baselineCapUsd: 150),
                ], countsInSummary: true),
            ],
            fetchedAt: now.timeIntervalSince1970 * 1000
        )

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
            "windowStartMs": 1_799_982_000_000,
            "hasLiveQuota": false,
            "windowSpendUsd": 5.0,
            "windowTokens": 50_000,
            "windowTurns": 4,
            "estimatedCapUsd": 20.0,
            "baselineCapUsd": 15.0,
            "capSource": "custom",
            "countsInSummary": true,
            "customCapUsd": 20.0,
        ]
        let tel = try codexJson.decoded(as: QuotaWindowTelemetry.self, what: "quota window")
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
        let resetMs = reset.timeIntervalSince1970 * 1000
        let quota = QuotaInfo(
            planTier: nil,
            pools: [
                QuotaPool(id: "claude", label: "Claude", model: nil, buckets: [
                    QuotaBucket(id: "weekly_all", window: "weekly", remainingFraction: 0.5, resetMs: resetMs, baselineCapUsd: 150),
                    QuotaBucket(id: "x", window: "other", remainingFraction: 0.9, resetMs: nil, baselineCapUsd: nil),
                ], countsInSummary: true),
                QuotaPool(id: "claude-fable", label: "Claude · Fable", model: "Fable", buckets: [
                    QuotaBucket(id: "weekly:Fable", window: "weekly", remainingFraction: 0.2, resetMs: resetMs, baselineCapUsd: 150),
                ], countsInSummary: false),
            ],
            fetchedAt: now.timeIntervalSince1970 * 1000
        )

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

    func testLimitingForCodexClaudeAndAgy() throws {
        // Codex: general pool + optional model-scoped pool; tightest wins, even for gpt-* models.
        let codexQuota = QuotaInfo(
            planTier: "Pro",
            pools: [
                QuotaPool(id: "codex", label: "Codex", model: nil, buckets: [
                    QuotaBucket(id: "codex-weekly", window: "weekly", remainingFraction: 0.94, resetMs: 1_799_376_274_000, baselineCapUsd: 100),
                ], countsInSummary: true),
                QuotaPool(id: "codex_spark", label: "GPT-5.3-Codex-Spark", model: "gpt-5.3-codex-spark", buckets: [
                    QuotaBucket(id: "codex_spark-5h", window: "5h", remainingFraction: 0.25, resetMs: nil, baselineCapUsd: 15),
                ], countsInSummary: false),
            ],
            fetchedAt: 1_800_000_000_000
        )
        let gptLimit = try XCTUnwrap(codexQuota.limiting(forModel: "gpt-5.4", agent: "codex"))
        XCTAssertEqual(gptLimit.pool.id, "codex")
        XCTAssertEqual(gptLimit.bucket.window, "weekly")
        XCTAssertEqual(try XCTUnwrap(gptLimit.bucket.fraction), 0.94, accuracy: 1e-6)

        let sparkLimit = try XCTUnwrap(codexQuota.limiting(forModel: "gpt-5.3-codex-spark", agent: "codex"))
        XCTAssertEqual(sparkLimit.pool.id, "codex_spark")
        XCTAssertEqual(sparkLimit.bucket.window, "5h")
        XCTAssertEqual(try XCTUnwrap(sparkLimit.bucket.fraction), 0.25, accuracy: 1e-6)

        // Claude: unchanged general + model-scoped matching.
        let claudeQuota = QuotaInfo(
            planTier: nil,
            pools: [
                QuotaPool(id: "claude", label: "Claude", model: nil, buckets: [
                    QuotaBucket(id: "c-5h", window: "5h", remainingFraction: 0.80, resetMs: nil, baselineCapUsd: 20),
                ], countsInSummary: true),
                QuotaPool(id: "claude-fable", label: "Claude · Fable", model: "Fable", buckets: [
                    QuotaBucket(id: "c-fable-wk", window: "weekly", remainingFraction: 0.30, resetMs: nil, baselineCapUsd: 150),
                ], countsInSummary: false),
            ],
            fetchedAt: 1_800_000_000_000
        )
        XCTAssertEqual(claudeQuota.limiting(forModel: "claude-opus", agent: "claude")?.pool.id, "claude")
        XCTAssertEqual(claudeQuota.limiting(forModel: "claude-fable-5", agent: "claude")?.pool.id, "claude-fable")

        // Antigravity (agy): unchanged 3p / argon / gemini routing.
        let agyQuota = QuotaInfo(
            planTier: "Ultra",
            pools: [
                QuotaPool(id: "gemini", label: "Gemini", model: nil, buckets: [
                    QuotaBucket(id: "g-5h", window: "5h", remainingFraction: 0.70, resetMs: nil, baselineCapUsd: 20),
                ], countsInSummary: true),
                QuotaPool(id: "3p", label: "Claude & GPT", model: nil, buckets: [
                    QuotaBucket(id: "3p-5h", window: "5h", remainingFraction: 0.50, resetMs: nil, baselineCapUsd: 15),
                ], countsInSummary: true),
                QuotaPool(id: "gemini-argon", label: "Argon", model: nil, buckets: [
                    QuotaBucket(id: "a-wk", window: "weekly", remainingFraction: 0.40, resetMs: nil, baselineCapUsd: 140),
                ], countsInSummary: true),
            ],
            fetchedAt: 1_800_000_000_000
        )
        XCTAssertEqual(agyQuota.limiting(forModel: "gpt-5.4", agent: "agy")?.pool.id, "3p")
        XCTAssertEqual(agyQuota.limiting(forModel: "claude-sonnet", agent: "agy")?.pool.id, "3p")
        XCTAssertEqual(agyQuota.limiting(forModel: "gemini-argon-pro", agent: "agy")?.pool.id, "gemini-argon")
        XCTAssertEqual(agyQuota.limiting(forModel: "gemini-pro", agent: "agy")?.pool.id, "gemini")
    }
}
