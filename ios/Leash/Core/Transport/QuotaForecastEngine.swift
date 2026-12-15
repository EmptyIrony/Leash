import Foundation

enum QuotaForecastEngine {
    static let fiveHourSeconds: TimeInterval = 5 * 3600
    static let dailySeconds: TimeInterval = 24 * 3600
    static let weeklySeconds: TimeInterval = 7 * 24 * 3600
    static let monthlySeconds: TimeInterval = 30 * 24 * 3600

    static func duration(for window: String) -> TimeInterval {
        switch window {
        case "5h": return fiveHourSeconds
        case "daily": return dailySeconds
        case "weekly": return weeklySeconds
        case "monthly": return monthlySeconds
        default: return fiveHourSeconds
        }
    }

    static func minWarmupSeconds(for window: String) -> TimeInterval {
        switch window {
        case "5h": return 5 * 60
        case "daily": return 20 * 60
        case "weekly": return 60 * 60
        case "monthly": return 4 * 3600
        default: return 5 * 60
        }
    }

    static func baselineCap(agent: String, poolId: String, window: String, planTier: String?) -> Double {
        let tier = (planTier ?? "").lowercased()
        let high = tier.contains("20x") || tier.contains("ultra") || tier.contains("enterprise")
        switch (agent, window) {
        case ("claude", "5h"): return high ? 40 : 20
        case ("claude", "weekly"): return high ? 300 : 150
        case ("agy", "5h"):
            if poolId.hasPrefix("3p") { return high ? 25 : 15 }
            return high ? 30 : 20
        case ("agy", "weekly"):
            if poolId.hasPrefix("3p") { return high ? 180 : 100 }
            return high ? 220 : 140
        case ("codex", "5h"): return 15
        case ("codex", "weekly"): return 100
        case (_, "5h"): return 20
        case (_, "daily"): return 40
        case (_, "weekly"): return 140
        case (_, "monthly"): return 500
        default: return 20
        }
    }

    /// Fuse bridge SQLite window telemetry with the latest live `QuotaInfo` readings and optimistic UI slider drafts.
    static func build(
        report: UsageReport?,
        quotas: [String: QuotaInfo],
        agents: [AgentInfo],
        drafts: [String: QuotaBudgetAdjustment],
        selectedAgent: String?,
        now: Date = Date()
    ) -> (harnesses: [QuotaHarnessForecast], summary: QuotaRunwaySummary) {
        let telemetryList = report?.quotaWindows ?? []
        let telemetryByKey = Dictionary(uniqueKeysWithValues: telemetryList.map { ($0.id, $0) })

        var orderedAgentIds: [String] = []
        var labels: [String: String] = [:]
        for a in agents {
            if !orderedAgentIds.contains(a.id) { orderedAgentIds.append(a.id) }
            labels[a.id] = a.label
        }
        for w in telemetryList {
            if !orderedAgentIds.contains(w.agent) { orderedAgentIds.append(w.agent) }
            if labels[w.agent] == nil { labels[w.agent] = w.agentLabel }
        }
        for id in quotas.keys.sorted() {
            if !orderedAgentIds.contains(id) { orderedAgentIds.append(id) }
        }
        if let filter = selectedAgent {
            orderedAgentIds = orderedAgentIds.filter { $0 == filter }
        }

        var harnesses: [QuotaHarnessForecast] = []

        for agentId in orderedAgentIds {
            let label = labels[agentId] ?? (agentId == "claude" ? "Claude Code" : (agentId == "codex" ? "Codex" : "Antigravity"))
            let liveQuota = quotas[agentId]
            let agentTelemetry = telemetryList.filter { $0.agent == agentId }
            let planTier = liveQuota?.planTier ?? agentTelemetry.compactMap(\.planTier).first

            var pools: [QuotaPoolForecast] = []

            if let liveQuota, !liveQuota.pools.isEmpty {
                for pool in liveQuota.pools {
                    var windowForecasts: [QuotaWindowForecast] = []
                    for b in pool.buckets where ["5h", "weekly", "daily", "monthly"].contains(b.window) {
                        let key = "\(agentId):\(pool.id):\(b.window)"
                        let forecast = evaluateWindow(
                            key: key,
                            agent: agentId,
                            agentLabel: label,
                            poolId: pool.id,
                            poolLabel: pool.label,
                            planTier: planTier,
                            window: b.window,
                            hasLiveQuota: true,
                            remainingFraction: b.fraction,
                            resetDate: b.reset,
                            telemetry: telemetryByKey[key],
                            draft: drafts[key],
                            now: now
                        )
                        windowForecasts.append(forecast)
                    }
                    if !windowForecasts.isEmpty {
                        pools.append(QuotaPoolForecast(id: "\(agentId):\(pool.id)", poolId: pool.id, label: pool.label, windows: windowForecasts))
                    }
                }
            } else if !agentTelemetry.isEmpty {
                var poolOrder: [String] = []
                var byPool: [String: [QuotaWindowTelemetry]] = [:]
                for w in agentTelemetry {
                    if !poolOrder.contains(w.poolId) { poolOrder.append(w.poolId) }
                    byPool[w.poolId, default: []].append(w)
                }
                for pid in poolOrder {
                    let items = byPool[pid] ?? []
                    let plabel = items.first?.poolLabel ?? label
                    let windowForecasts = items.map { tel in
                        evaluateWindow(
                            key: tel.id,
                            agent: agentId,
                            agentLabel: label,
                            poolId: tel.poolId,
                            poolLabel: tel.poolLabel,
                            planTier: tel.planTier ?? planTier,
                            window: tel.window,
                            hasLiveQuota: tel.hasLiveQuota,
                            remainingFraction: tel.remainingFraction,
                            resetDate: tel.resetDate,
                            telemetry: tel,
                            draft: drafts[tel.id],
                            now: now
                        )
                    }
                    if !windowForecasts.isEmpty {
                        pools.append(QuotaPoolForecast(id: "\(agentId):\(pid)", poolId: pid, label: plabel, windows: windowForecasts))
                    }
                }
            }

            if !pools.isEmpty {
                let anyLive = pools.contains { $0.windows.contains(where: \.hasLiveQuota) }
                harnesses.append(QuotaHarnessForecast(id: agentId, label: label, planTier: planTier, hasLiveQuota: anyLive, pools: pools))
            }
        }

        // Aggregate summary across visible pools (skip model-scoped sub-pools so Claude's general + Fable pool aren't double-counted).
        var sum5hRem = 0.0, sum5hCap = 0.0, has5h = false
        var sumWkRem = 0.0, sumWkCap = 0.0, hasWk = false
        for h in harnesses {
            let countablePools = h.pools.filter { p in
                !(h.id == "claude" && p.poolId != "claude" && h.pools.contains(where: { $0.poolId == "claude" }))
            }
            for p in countablePools {
                if let w = p.fiveHour {
                    sum5hRem += w.remainingUsd
                    sum5hCap += w.capUsd
                    has5h = true
                }
                if let w = p.weekly {
                    sumWkRem += w.remainingUsd
                    sumWkCap += w.capUsd
                    hasWk = true
                }
            }
        }
        let summary = QuotaRunwaySummary(
            fiveHourRemainingUsd: sum5hRem,
            fiveHourCapUsd: sum5hCap,
            hasFiveHour: has5h,
            weeklyRemainingUsd: sumWkRem,
            weeklyCapUsd: sumWkCap,
            hasWeekly: hasWk
        )
        return (harnesses, summary)
    }

    static func evaluateWindow(
        key: String,
        agent: String,
        agentLabel: String,
        poolId: String,
        poolLabel: String,
        planTier: String?,
        window: String,
        hasLiveQuota: Bool,
        remainingFraction: Double?,
        resetDate: Date?,
        telemetry: QuotaWindowTelemetry?,
        draft: QuotaBudgetAdjustment?,
        now: Date
    ) -> QuotaWindowForecast {
        let dur = duration(for: window)
        let isDailyUnit = (window == "weekly" || window == "monthly")
        let unitSeconds: TimeInterval = isDailyUnit ? dailySeconds : 3600

        let spendUsd = telemetry?.windowSpendUsd ?? 0
        let tokens = telemetry?.windowTokens ?? 0
        let turns = telemetry?.windowTurns ?? 0
        let baseline = telemetry?.baselineCapUsd ?? baselineCap(agent: agent, poolId: poolId, window: window, planTier: planTier)

        let liveUsed: Double? = remainingFraction.map { max(0, min(1, 1 - $0)) }
        let liveImplied: Double? = {
            if let u = liveUsed, u >= 0.04, spendUsd >= 0.01 {
                let c = spendUsd / u
                if c.isFinite && c <= 100_000 { return c }
            }
            return telemetry?.impliedCapUsd
        }()
        let observedCap = telemetry?.observedCapUsd
        let observedSamples = telemetry?.observedSamples ?? 0

        let (capUsd, capSource) = resolveCap(
            draft: draft,
            telemetry: telemetry,
            liveImplied: liveImplied,
            observedCap: observedCap,
            baseline: baseline
        )

        if !hasLiveQuota || remainingFraction == nil {
            let usedFrac = capUsd > 0 ? min(1, max(0, spendUsd / capUsd)) : 0
            let remFrac = max(0, 1 - usedFrac)
            let remUsd = max(0, capUsd - spendUsd)
            let burnPerSec = spendUsd / dur
            let burnPerUnit = spendUsd > 0 ? burnPerSec * unitSeconds : 0
            let burnPctPerUnit = (capUsd > 0 && spendUsd > 0) ? (burnPerUnit / capUsd) * 100 : 0
            let runway: Double? = (spendUsd > 0.001 && remUsd > 0) ? (remUsd / burnPerSec) : nil
            let severity: QuotaForecastSeverity = spendUsd <= 0.001 ? .neutral : (usedFrac >= 0.95 ? .critical : (usedFrac >= 0.75 ? .warning : .healthy))
            return QuotaWindowForecast(
                id: key, agent: agent, agentLabel: agentLabel, poolId: poolId, poolLabel: poolLabel, planTier: planTier,
                window: window, windowDuration: dur, hasLiveQuota: false,
                remainingFraction: remFrac, usedFraction: usedFrac, elapsedFraction: nil, resetDate: nil,
                timeRemaining: nil, timeElapsed: dur,
                capUsd: capUsd, capSource: capSource, baselineCapUsd: baseline,
                impliedCapUsd: nil, observedCapUsd: nil, observedSamples: 0,
                remainingUsd: remUsd, usedUsd: min(capUsd, spendUsd),
                windowSpendUsd: spendUsd, windowTokens: tokens, windowTurns: turns,
                paceRatio: nil, projectedEndUsedFraction: nil,
                burnUsdPerUnit: spendUsd > 0 ? burnPerUnit : nil,
                burnPctPerUnit: spendUsd > 0 ? burnPctPerUnit : nil,
                isDailyUnit: isDailyUnit,
                outcome: .ledgerOnly(windowSpendUsd: spendUsd, capUsd: capUsd, runwaySeconds: runway),
                severity: severity
            )
        }

        let rem = max(0, min(1, remainingFraction ?? 1))
        let used = max(0, min(1, 1 - rem))
        let remUsd = capUsd * rem
        let usedUsd = capUsd * used

        let timeRem = resetDate.map { $0.timeIntervalSince(now) }
        let clampedRem = timeRem.map { max(0, $0) }
        let elapsed: TimeInterval? = clampedRem.map { max(0, min(dur, dur - $0)) }
        let elapsedFrac: Double? = elapsed.map { $0 / dur }

        func makeLive(
            remFrac: Double = rem,
            usedFrac: Double = used,
            elFrac: Double? = elapsedFrac,
            tRem: TimeInterval? = clampedRem,
            tEl: TimeInterval? = elapsed,
            pace: Double?,
            projEnd: Double?,
            burnUsd: Double?,
            burnPct: Double?,
            outcome: QuotaForecastOutcome,
            severity: QuotaForecastSeverity
        ) -> QuotaWindowForecast {
            QuotaWindowForecast(
                id: key, agent: agent, agentLabel: agentLabel, poolId: poolId, poolLabel: poolLabel, planTier: planTier,
                window: window, windowDuration: dur, hasLiveQuota: true,
                remainingFraction: remFrac, usedFraction: usedFrac, elapsedFraction: elFrac, resetDate: resetDate,
                timeRemaining: tRem, timeElapsed: tEl,
                capUsd: capUsd, capSource: capSource, baselineCapUsd: baseline,
                impliedCapUsd: liveImplied, observedCapUsd: observedCap, observedSamples: observedSamples,
                remainingUsd: capUsd * remFrac, usedUsd: capUsd * usedFrac,
                windowSpendUsd: spendUsd, windowTokens: tokens, windowTurns: turns,
                paceRatio: pace, projectedEndUsedFraction: projEnd,
                burnUsdPerUnit: burnUsd, burnPctPerUnit: burnPct, isDailyUnit: isDailyUnit,
                outcome: outcome, severity: severity
            )
        }

        if let tr = timeRem, tr <= 0 {
            return makeLive(elFrac: 1, tRem: 0, tEl: dur, pace: nil, projEnd: used, burnUsd: nil, burnPct: nil, outcome: .resetting, severity: .neutral)
        }
        if rem <= 0.005 {
            return makeLive(
                remFrac: 0, usedFrac: 1,
                pace: elapsedFrac.flatMap { $0 > 0.001 ? 1.0 / $0 : nil },
                projEnd: 1.0,
                burnUsd: elapsed.flatMap { $0 > 60 ? (capUsd / $0) * unitSeconds : nil },
                burnPct: elapsed.flatMap { $0 > 60 ? (100.0 / $0) * unitSeconds : nil },
                outcome: .exhausted(resetIn: clampedRem), severity: .critical
            )
        }
        if used < 0.005 || resetDate == nil {
            return makeLive(
                elFrac: resetDate == nil ? 0 : elapsedFrac,
                pace: 0, projEnd: used, burnUsd: 0, burnPct: 0,
                outcome: .idle(hasReset: resetDate != nil), severity: .healthy
            )
        }

        let elapsedSec = elapsed ?? 0
        let remSec = clampedRem ?? dur
        if elapsedSec < minWarmupSeconds(for: window) {
            return makeLive(pace: nil, projEnd: used, burnUsd: nil, burnPct: nil, outcome: .warmingUp(usedFraction: used), severity: .neutral)
        }

        let burnFracPerSec = used / elapsedSec
        let paceRatio = burnFracPerSec * dur
        let burnUsdPerUnit = burnFracPerSec * unitSeconds * capUsd
        let burnPctPerUnit = burnFracPerSec * unitSeconds * 100

        if paceRatio > 1.001 {
            let secToEmpty = rem / burnFracPerSec
            let emptyAt = now.addingTimeInterval(secToEmpty)
            let drySec = max(0, remSec - secToEmpty)
            let severity: QuotaForecastSeverity =
                (rem < 0.15 || paceRatio >= 1.35 || secToEmpty < min(remSec * 0.5, dur * 0.25)) ? .critical : .warning
            return makeLive(
                pace: paceRatio, projEnd: paceRatio, burnUsd: burnUsdPerUnit, burnPct: burnPctPerUnit,
                outcome: .depleting(at: emptyAt, inSeconds: secToEmpty, drySeconds: drySec), severity: severity
            )
        }

        let projRemFrac = max(0, 1 - paceRatio)
        let projRemUsd = projRemFrac * capUsd
        return makeLive(
            pace: paceRatio, projEnd: paceRatio, burnUsd: burnUsdPerUnit, burnPct: burnPctPerUnit,
            outcome: .surviving(remainingFraction: projRemFrac, remainingUsd: projRemUsd),
            severity: projRemFrac < 0.15 ? .caution : .healthy
        )
    }

    private static func resolveCap(
        draft: QuotaBudgetAdjustment?,
        telemetry: QuotaWindowTelemetry?,
        liveImplied: Double?,
        observedCap: Double?,
        baseline: Double
    ) -> (Double, QuotaCapSource) {
        if let draft {
            switch draft {
            case .custom(let v) where v.isFinite && v > 0:
                return (v, .custom)
            case .auto:
                if let imp = liveImplied { return (imp, .observed) }
                if let ob = observedCap { return (ob, .observed) }
                return (baseline, .baseline)
            default:
                break
            }
        }
        if let custom = telemetry?.customCapUsd, custom > 0 { return (custom, .custom) }
        if let imp = liveImplied { return (imp, .observed) }
        if let ob = observedCap { return (ob, .observed) }
        if let est = telemetry?.estimatedCapUsd, est > 0 {
            let src = QuotaCapSource(rawValue: telemetry?.capSource ?? "baseline") ?? .baseline
            return (est, src)
        }
        return (baseline, .baseline)
    }
}
