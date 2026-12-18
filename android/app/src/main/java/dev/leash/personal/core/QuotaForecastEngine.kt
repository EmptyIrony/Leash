package dev.leash.personal.core

import kotlin.math.max
import kotlin.math.min

object QuotaForecastEngine {
    const val FIVE_HOUR_SECONDS = 5.0 * 3600.0
    const val DAILY_SECONDS = 24.0 * 3600.0
    const val WEEKLY_SECONDS = 7.0 * 24.0 * 3600.0
    const val MONTHLY_SECONDS = 30.0 * 24.0 * 3600.0

    fun durationSeconds(window: String): Double = when (window) {
        "5h" -> FIVE_HOUR_SECONDS
        "daily" -> DAILY_SECONDS
        "weekly" -> WEEKLY_SECONDS
        "monthly" -> MONTHLY_SECONDS
        else -> FIVE_HOUR_SECONDS
    }

    fun minWarmupSeconds(window: String): Double = when (window) {
        "5h" -> 5.0 * 60.0
        "daily" -> 20.0 * 60.0
        "weekly" -> 60.0 * 60.0
        "monthly" -> 4.0 * 3600.0
        else -> 5.0 * 60.0
    }

    fun baselineCap(agent: String, poolId: String, window: String, planTier: String?): Double {
        val tier = (planTier ?: "").lowercase()
        val high = "20x" in tier || "ultra" in tier || "enterprise" in tier
        return when {
            agent == "claude" && window == "5h" -> if (high) 40.0 else 20.0
            agent == "claude" && window == "weekly" -> if (high) 300.0 else 150.0
            agent == "agy" && window == "5h" -> if (poolId.startsWith("3p")) (if (high) 25.0 else 15.0) else (if (high) 30.0 else 20.0)
            agent == "agy" && window == "weekly" -> if (poolId.startsWith("3p")) (if (high) 180.0 else 100.0) else (if (high) 220.0 else 140.0)
            agent == "codex" && window == "5h" -> 15.0
            agent == "codex" && window == "weekly" -> 100.0
            window == "5h" -> 20.0
            window == "daily" -> 40.0
            window == "weekly" -> 140.0
            window == "monthly" -> 500.0
            else -> 20.0
        }
    }

    /** Fuse bridge SQLite window telemetry with the latest live [QuotaInfo] readings and optimistic UI slider drafts. */
    fun build(
        report: UsageReport?,
        quotas: Map<String, QuotaInfo>,
        agents: List<AgentInfo>,
        drafts: Map<String, QuotaBudgetAdjustment>,
        selectedAgent: String?,
        nowMs: Long = Clock.now(),
    ): Pair<List<QuotaHarnessForecast>, QuotaRunwaySummary> {
        val telemetryList = report?.quotaWindows ?: emptyList()
        val telemetryByKey = telemetryList.associateBy { it.id }

        val orderedAgentIds = mutableListOf<String>()
        val labels = mutableMapOf<String, String>()
        for (a in agents) {
            if (a.id !in orderedAgentIds) orderedAgentIds += a.id
            labels[a.id] = a.label
        }
        for (w in telemetryList) {
            if (w.agent !in orderedAgentIds) orderedAgentIds += w.agent
            if (w.agent !in labels) labels[w.agent] = w.agentLabel
        }
        for (id in quotas.keys.sorted()) {
            if (id !in orderedAgentIds) orderedAgentIds += id
        }
        val filteredAgentIds = if (selectedAgent != null) orderedAgentIds.filter { it == selectedAgent } else orderedAgentIds

        val harnesses = mutableListOf<QuotaHarnessForecast>()

        for (agentId in filteredAgentIds) {
            val label = labels[agentId] ?: when (agentId) {
                "claude" -> "Claude Code"
                "codex" -> "Codex"
                else -> "Antigravity"
            }
            val liveQuota = quotas[agentId]
            val agentTelemetry = telemetryList.filter { it.agent == agentId }
            val planTier = liveQuota?.planTier ?: agentTelemetry.firstNotNullOfOrNull { it.planTier }

            val pools = mutableListOf<QuotaPoolForecast>()

            if (liveQuota != null && liveQuota.pools.isNotEmpty()) {
                for (pool in liveQuota.pools) {
                    val windowForecasts = mutableListOf<QuotaWindowForecast>()
                    for (b in pool.buckets) {
                        if (b.window !in listOf("5h", "weekly", "daily", "monthly")) continue
                        val key = "$agentId:${pool.id}:${b.window}"
                        windowForecasts += evaluateWindow(
                            key = key,
                            agent = agentId,
                            agentLabel = label,
                            poolId = pool.id,
                            poolLabel = pool.label,
                            planTier = planTier,
                            window = b.window,
                            hasLiveQuota = true,
                            remainingFraction = b.fraction,
                            resetAtMs = b.resetAtMs,
                            telemetry = telemetryByKey[key],
                            draft = drafts[key],
                            nowMs = nowMs,
                        )
                    }
                    if (windowForecasts.isNotEmpty()) {
                        pools += QuotaPoolForecast("$agentId:${pool.id}", pool.id, pool.label, windowForecasts)
                    }
                }
            } else if (agentTelemetry.isNotEmpty()) {
                val poolOrder = mutableListOf<String>()
                val byPool = mutableMapOf<String, MutableList<QuotaWindowTelemetry>>()
                for (w in agentTelemetry) {
                    if (w.poolId !in poolOrder) poolOrder += w.poolId
                    byPool.getOrPut(w.poolId) { mutableListOf() } += w
                }
                for (pid in poolOrder) {
                    val items = byPool[pid].orEmpty()
                    val plabel = items.firstOrNull()?.poolLabel ?: label
                    val windowForecasts = items.map { tel ->
                        evaluateWindow(
                            key = tel.id,
                            agent = agentId,
                            agentLabel = label,
                            poolId = tel.poolId,
                            poolLabel = tel.poolLabel,
                            planTier = tel.planTier ?: planTier,
                            window = tel.window,
                            hasLiveQuota = tel.hasLiveQuota,
                            remainingFraction = tel.remainingFraction,
                            resetAtMs = tel.resetAtMs,
                            telemetry = tel,
                            draft = drafts[tel.id],
                            nowMs = nowMs,
                        )
                    }
                    if (windowForecasts.isNotEmpty()) {
                        pools += QuotaPoolForecast("$agentId:$pid", pid, plabel, windowForecasts)
                    }
                }
            }

            if (pools.isNotEmpty()) {
                val anyLive = pools.any { p -> p.windows.any { it.hasLiveQuota } }
                harnesses += QuotaHarnessForecast(agentId, label, planTier, anyLive, pools)
            }
        }

        // Skip model-scoped Claude sub-pools when general "claude" pool exists so totals aren't double-counted.
        var sum5hRem = 0.0
        var sum5hCap = 0.0
        var has5h = false
        var sumWkRem = 0.0
        var sumWkCap = 0.0
        var hasWk = false
        for (h in harnesses) {
            val hasGeneralClaude = h.id == "claude" && h.pools.any { it.poolId == "claude" }
            val countablePools = h.pools.filter { p -> !(hasGeneralClaude && p.poolId != "claude") }
            for (p in countablePools) {
                p.fiveHour?.let { w ->
                    sum5hRem += w.remainingUsd
                    sum5hCap += w.capUsd
                    has5h = true
                }
                p.weekly?.let { w ->
                    sumWkRem += w.remainingUsd
                    sumWkCap += w.capUsd
                    hasWk = true
                }
            }
        }
        return harnesses to QuotaRunwaySummary(sum5hRem, sum5hCap, has5h, sumWkRem, sumWkCap, hasWk)
    }

    fun evaluateWindow(
        key: String,
        agent: String,
        agentLabel: String,
        poolId: String,
        poolLabel: String,
        planTier: String?,
        window: String,
        hasLiveQuota: Boolean,
        remainingFraction: Double?,
        resetAtMs: Long?,
        telemetry: QuotaWindowTelemetry?,
        draft: QuotaBudgetAdjustment?,
        nowMs: Long,
    ): QuotaWindowForecast {
        val dur = durationSeconds(window)
        val isDailyUnit = window == "weekly" || window == "monthly"
        val unitSeconds = if (isDailyUnit) DAILY_SECONDS else 3600.0

        val spendUsd = telemetry?.windowSpendUsd ?: 0.0
        val tokens = telemetry?.windowTokens ?: 0
        val turns = telemetry?.windowTurns ?: 0
        val baseline = telemetry?.baselineCapUsd ?: baselineCap(agent, poolId, window, planTier)

        val liveUsed = remainingFraction?.let { max(0.0, min(1.0, 1.0 - it)) }
        val liveImplied = run {
            if (liveUsed != null && liveUsed >= 0.04 && spendUsd >= 0.01) {
                val c = spendUsd / liveUsed
                if (c.isFinite() && c <= 100_000.0) return@run c
            }
            telemetry?.impliedCapUsd
        }
        val observedCap = telemetry?.observedCapUsd
        val observedSamples = telemetry?.observedSamples ?: 0

        val (capUsd, capSource) = resolveCap(draft, telemetry, liveImplied, observedCap, baseline)

        if (!hasLiveQuota || remainingFraction == null) {
            val usedFrac = if (capUsd > 0.0) min(1.0, max(0.0, spendUsd / capUsd)) else 0.0
            val remFrac = max(0.0, 1.0 - usedFrac)
            val remUsd = max(0.0, capUsd - spendUsd)
            val burnPerSec = spendUsd / dur
            val burnPerUnit = if (spendUsd > 0.0) burnPerSec * unitSeconds else 0.0
            val burnPctPerUnit = if (capUsd > 0.0 && spendUsd > 0.0) (burnPerUnit / capUsd) * 100.0 else 0.0
            val runway = if (spendUsd > 0.001 && remUsd > 0.0) remUsd / burnPerSec else null
            val severity = when {
                spendUsd <= 0.001 -> QuotaForecastSeverity.Neutral
                usedFrac >= 0.95 -> QuotaForecastSeverity.Critical
                usedFrac >= 0.75 -> QuotaForecastSeverity.Warning
                else -> QuotaForecastSeverity.Healthy
            }
            return QuotaWindowForecast(
                id = key, agent = agent, agentLabel = agentLabel, poolId = poolId, poolLabel = poolLabel, planTier = planTier,
                window = window, windowDurationSeconds = dur, hasLiveQuota = false,
                remainingFraction = remFrac, usedFraction = usedFrac, elapsedFraction = null, resetAtMs = null,
                timeRemainingSeconds = null, timeElapsedSeconds = dur,
                capUsd = capUsd, capSource = capSource, baselineCapUsd = baseline,
                impliedCapUsd = null, observedCapUsd = null, observedSamples = 0,
                remainingUsd = remUsd, usedUsd = min(capUsd, spendUsd),
                windowSpendUsd = spendUsd, windowTokens = tokens, windowTurns = turns,
                paceRatio = null, projectedEndUsedFraction = null,
                burnUsdPerUnit = if (spendUsd > 0.0) burnPerUnit else null,
                burnPctPerUnit = if (spendUsd > 0.0) burnPctPerUnit else null,
                isDailyUnit = isDailyUnit,
                outcome = QuotaForecastOutcome.LedgerOnly(spendUsd, capUsd, runway),
                severity = severity,
            )
        }

        val rem = max(0.0, min(1.0, remainingFraction))
        val used = max(0.0, min(1.0, 1.0 - rem))

        val timeRem = resetAtMs?.let { (it - nowMs) / 1000.0 }
        val clampedRem = timeRem?.let { max(0.0, it) }
        val elapsed = clampedRem?.let { max(0.0, min(dur, dur - it)) }
        val elapsedFrac = elapsed?.let { it / dur }

        fun makeLive(
            remFrac: Double = rem,
            usedFrac: Double = used,
            elFrac: Double? = elapsedFrac,
            tRem: Double? = clampedRem,
            tEl: Double? = elapsed,
            pace: Double?,
            projEnd: Double?,
            burnUsd: Double?,
            burnPct: Double?,
            outcome: QuotaForecastOutcome,
            severity: QuotaForecastSeverity,
        ) = QuotaWindowForecast(
            id = key, agent = agent, agentLabel = agentLabel, poolId = poolId, poolLabel = poolLabel, planTier = planTier,
            window = window, windowDurationSeconds = dur, hasLiveQuota = true,
            remainingFraction = remFrac, usedFraction = usedFrac, elapsedFraction = elFrac, resetAtMs = resetAtMs,
            timeRemainingSeconds = tRem, timeElapsedSeconds = tEl,
            capUsd = capUsd, capSource = capSource, baselineCapUsd = baseline,
            impliedCapUsd = liveImplied, observedCapUsd = observedCap, observedSamples = observedSamples,
            remainingUsd = capUsd * remFrac, usedUsd = capUsd * usedFrac,
            windowSpendUsd = spendUsd, windowTokens = tokens, windowTurns = turns,
            paceRatio = pace, projectedEndUsedFraction = projEnd,
            burnUsdPerUnit = burnUsd, burnPctPerUnit = burnPct, isDailyUnit = isDailyUnit,
            outcome = outcome, severity = severity,
        )

        if (timeRem != null && timeRem <= 0.0) {
            return makeLive(
                elFrac = 1.0, tRem = 0.0, tEl = dur,
                pace = null, projEnd = used, burnUsd = null, burnPct = null,
                outcome = QuotaForecastOutcome.Resetting, severity = QuotaForecastSeverity.Neutral,
            )
        }
        if (rem <= 0.005) {
            return makeLive(
                remFrac = 0.0, usedFrac = 1.0,
                pace = elapsedFrac?.takeIf { it > 0.001 }?.let { 1.0 / it },
                projEnd = 1.0,
                burnUsd = elapsed?.takeIf { it > 60.0 }?.let { (capUsd / it) * unitSeconds },
                burnPct = elapsed?.takeIf { it > 60.0 }?.let { (100.0 / it) * unitSeconds },
                outcome = QuotaForecastOutcome.Exhausted(clampedRem),
                severity = QuotaForecastSeverity.Critical,
            )
        }
        if (used < 0.005 || resetAtMs == null) {
            return makeLive(
                elFrac = if (resetAtMs == null) 0.0 else elapsedFrac,
                pace = 0.0, projEnd = used, burnUsd = 0.0, burnPct = 0.0,
                outcome = QuotaForecastOutcome.Idle(resetAtMs != null),
                severity = QuotaForecastSeverity.Healthy,
            )
        }

        val elapsedSec = elapsed ?: 0.0
        val remSec = clampedRem ?: dur
        if (elapsedSec < minWarmupSeconds(window)) {
            return makeLive(
                pace = null, projEnd = used, burnUsd = null, burnPct = null,
                outcome = QuotaForecastOutcome.WarmingUp(used),
                severity = QuotaForecastSeverity.Neutral,
            )
        }

        val burnFracPerSec = used / elapsedSec
        val paceRatio = burnFracPerSec * dur
        val burnUsdPerUnit = burnFracPerSec * unitSeconds * capUsd
        val burnPctPerUnit = burnFracPerSec * unitSeconds * 100.0

        if (paceRatio > 1.001) {
            val secToEmpty = rem / burnFracPerSec
            val emptyAtMs = nowMs + (secToEmpty * 1000.0).toLong()
            val drySec = max(0.0, remSec - secToEmpty)
            val severity = if (rem < 0.15 || paceRatio >= 1.35 || secToEmpty < min(remSec * 0.5, dur * 0.25)) {
                QuotaForecastSeverity.Critical
            } else {
                QuotaForecastSeverity.Warning
            }
            return makeLive(
                pace = paceRatio, projEnd = paceRatio, burnUsd = burnUsdPerUnit, burnPct = burnPctPerUnit,
                outcome = QuotaForecastOutcome.Depleting(emptyAtMs, secToEmpty, drySec),
                severity = severity,
            )
        }

        val projRemFrac = max(0.0, 1.0 - paceRatio)
        val projRemUsd = projRemFrac * capUsd
        return makeLive(
            pace = paceRatio, projEnd = paceRatio, burnUsd = burnUsdPerUnit, burnPct = burnPctPerUnit,
            outcome = QuotaForecastOutcome.Surviving(projRemFrac, projRemUsd),
            severity = if (projRemFrac < 0.15) QuotaForecastSeverity.Caution else QuotaForecastSeverity.Healthy,
        )
    }

    private fun resolveCap(
        draft: QuotaBudgetAdjustment?,
        telemetry: QuotaWindowTelemetry?,
        liveImplied: Double?,
        observedCap: Double?,
        baseline: Double,
    ): Pair<Double, QuotaCapSource> {
        if (draft != null) {
            when (draft) {
                is QuotaBudgetAdjustment.Custom -> if (draft.usd.isFinite() && draft.usd > 0.0) return draft.usd to QuotaCapSource.Custom
                QuotaBudgetAdjustment.Auto -> {
                    if (liveImplied != null) return liveImplied to QuotaCapSource.Observed
                    if (observedCap != null) return observedCap to QuotaCapSource.Observed
                    return baseline to QuotaCapSource.Baseline
                }
            }
        }
        val custom = telemetry?.customCapUsd
        if (custom != null && custom > 0.0) return custom to QuotaCapSource.Custom
        if (liveImplied != null) return liveImplied to QuotaCapSource.Observed
        if (observedCap != null) return observedCap to QuotaCapSource.Observed
        val est = telemetry?.estimatedCapUsd
        if (est != null && est > 0.0) return est to QuotaCapSource.fromWire(telemetry.capSource)
        return baseline to QuotaCapSource.Baseline
    }
}
