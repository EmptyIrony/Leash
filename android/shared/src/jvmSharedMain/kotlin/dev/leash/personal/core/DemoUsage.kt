package dev.leash.personal.core

import dev.leash.personal.core.protocol.QuotaCapSource
import dev.leash.personal.core.protocol.QuotaWindowTelemetry
import dev.leash.personal.core.protocol.UsageAgentRow
import dev.leash.personal.core.protocol.UsageBucket
import dev.leash.personal.core.protocol.UsageCostSource
import dev.leash.personal.core.protocol.UsageGranularity
import dev.leash.personal.core.protocol.UsageModelRow
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsagePrevious
import dev.leash.personal.core.protocol.UsagePricingStatus
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.core.protocol.UsageTotals
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import kotlin.math.roundToLong

/**
 * The demo bridge's usage ledger (bridge/usage): Antigravity and Claude Code turns spread over the last 90 days with a quiet
 * weekend rhythm, a little Claude Code spend from its own CLI, one model the bridge has no price for, and the quota windows the
 * runway card forecasts (Codex as a ledger-only harness). Deterministic per day, so screenshots of a day look the same.
 */
internal object DemoUsage {
    private class Model(val agent: String, val name: String, val source: UsageCostSource, val share: Double)

    private val labels = mapOf("agy" to "Antigravity", "claude" to "Claude Code")
    private val models = listOf(
        Model("agy", "gemini-3-pro", UsageCostSource.Estimated, 0.62),
        Model("agy", "gemini-3-flash", UsageCostSource.Estimated, 0.38),
        Model("agy", "gpt-oss-120b", UsageCostSource.Unpriced, 0.0),
        Model("claude", "claude-sonnet-4-5", UsageCostSource.Reported, 0.55),
        Model("claude", "claude-opus-4-5", UsageCostSource.Mixed, 0.45),
    )

    /** One agent's spend in [from, to): cost, turns, external (CLI) cost and turns. */
    private class Slice(var cost: Double = 0.0, var turns: Long = 0, var extCost: Double = 0.0, var extTurns: Long = 0)

    /** USD per day an agent spends, by how many days ago (0 = today), before the hours of today are cut. */
    private fun daily(agent: String, daysAgo: Long, date: LocalDate): Double {
        val seed = (date.toEpochDay() * 31 + agent.hashCode()).let { (it xor (it ushr 7)) and 0xFFFF }
        val wave = (seed % 100) / 100.0
        val weekend = date.dayOfWeek.value >= 6
        val base = if (agent == "claude") 7.5 + wave * 9.0 else 3.2 + wave * 5.5
        val quiet = if (weekend) 0.35 else 1.0
        // the newer weeks are busier
        val trend = 1.0 + (30 - daysAgo.coerceAtMost(30)) / 60.0
        return base * quiet * trend
    }

    /** How the day's spend is spread over its hours: a working day, 8:00 to 23:00. */
    private fun hourWeight(hour: Int): Double = when (hour) {
        in 0..7 -> 0.0
        in 8..11 -> 0.9 + hour * 0.02
        in 12..13 -> 0.5
        in 14..18 -> 1.2
        else -> 0.7
    }

    private const val TOKENS_PER_USD = 210_000.0
    private const val TURNS_PER_USD = 0.85
    private const val CLAUDE_EXTERNAL = 0.12

    fun report(period: UsagePeriod, agent: String?, nowMs: Long, budgets: Map<String, Double>): UsageReport {
        val zone = ZoneId.systemDefault()
        val now = Instant.ofEpochMilli(nowMs).atZone(zone)
        val today = now.toLocalDate()
        val agents = listOf("agy", "claude").filter { agent == null || it == agent }

        val buckets = mutableListOf<UsageBucket>()
        val granularity: UsageGranularity
        val from: ZonedDateTime
        if (period == UsagePeriod.Today) {
            granularity = UsageGranularity.Hour
            from = today.atStartOfDay(zone)
            for (h in 0..23) {
                val start = from.plusHours(h.toLong())
                val byAgent = agents.associateWith { a -> if (h > now.hour) 0.0 else hourCost(a, today, h, now) }
                buckets += bucket("%02d:00".format(h), "%02d".format(h), start, start.plusHours(1), byAgent)
            }
        } else {
            granularity = UsageGranularity.Day
            val days = when (period) {
                UsagePeriod.Days7 -> 7L
                UsagePeriod.Days30 -> 30L
                UsagePeriod.Month -> today.dayOfMonth.toLong()
                else -> 60L
            }
            from = today.minusDays(days - 1).atStartOfDay(zone)
            for (i in days - 1 downTo 0) {
                val date = today.minusDays(i)
                val start = date.atStartOfDay(zone)
                val byAgent = agents.associateWith { a -> dayCost(a, date, i, now) }
                buckets += bucket(date.toString(), "%02d/%02d".format(date.monthValue, date.dayOfMonth), start, start.plusDays(1), byAgent)
            }
        }

        val slices = agents.associateWith { a ->
            val cost = buckets.sumOf { it.byAgent[a] ?: 0.0 }
            val ext = if (a == "claude") cost * CLAUDE_EXTERNAL else 0.0
            Slice(cost, turns(cost), ext, turns(ext))
        }
        val byAgent = agents.map { a -> agentRow(a, slices.getValue(a)) }.filter { it.turns > 0 }.sortedByDescending { it.costUsd }
        val byModel = models.filter { it.agent in agents }.mapNotNull { m ->
            val s = slices.getValue(m.agent)
            if (m.source == UsageCostSource.Unpriced) {
                if (s.turns == 0L) null else modelRow(m, 0.0, (s.turns / 12).coerceAtLeast(1), 0)
            } else modelRow(m, s.cost * m.share, (s.turns * m.share).roundToLong(), (s.extTurns * m.share).roundToLong())
        }.sortedByDescending { it.costUsd }
        val totals = totals(byAgent, byModel)
        val previous = if (period == UsagePeriod.All) null else {
            val span = ChronoUnit.DAYS.between(from.toLocalDate(), today) + 1
            val cost = agents.sumOf { a -> (0 until span).sumOf { i -> daily(a, span + i, today.minusDays(span + i)) } } * 0.86
            UsagePrevious(costUsd = round2(cost), totalTokens = (cost * TOKENS_PER_USD).roundToLong(), turns = turns(cost))
        }
        return UsageReport(
            period = period,
            fromMs = from.toInstant().toEpochMilli(),
            toMs = nowMs,
            timezone = zone.id,
            granularity = granularity,
            generatedAt = nowMs - 40_000L,
            totals = totals,
            previous = previous,
            buckets = buckets,
            byAgent = byAgent,
            byModel = byModel,
            quotaWindows = windows(nowMs, budgets).filter { agent == null || it.agent == agent },
            pricing = UsagePricingStatus(cacheSyncedAt = nowMs - 3 * 3_600_000L, cachedModels = 1_284),
        )
    }

    private fun dayCost(agent: String, date: LocalDate, daysAgo: Long, now: ZonedDateTime): Double =
        if (daysAgo == 0L) (0..now.hour).sumOf { hourCost(agent, date, it, now) } else round2(daily(agent, daysAgo, date))

    private fun hourCost(agent: String, date: LocalDate, hour: Int, now: ZonedDateTime): Double {
        val total = (0..23).sumOf { hourWeight(it) }
        val wiggle = 0.75 + ((date.toEpochDay() + hour * 7 + agent.length) % 5) / 10.0
        // today runs a little hotter than an average day, so the morning already shows bars
        val c = daily(agent, 0, date) * 1.6 * hourWeight(hour) / total * wiggle
        return round2(if (hour == now.hour) c * (now.minute + 1) / 60.0 else c)
    }

    private fun bucket(key: String, label: String, start: ZonedDateTime, end: ZonedDateTime, byAgent: Map<String, Double>): UsageBucket {
        val cost = byAgent.values.sum()
        val tokens = (cost * TOKENS_PER_USD).roundToLong()
        return UsageBucket(
            key = key, label = label, startMs = start.toInstant().toEpochMilli(), endMs = end.toInstant().toEpochMilli(),
            costUsd = round2(cost),
            inputTokens = tokens * 12 / 100, cachedReadTokens = tokens * 78 / 100, cachedWriteTokens = tokens * 6 / 100,
            outputTokens = tokens * 4 / 100, thoughtTokens = tokens / 100, totalTokens = tokens,
            turns = turns(cost),
            byAgent = HashMap(byAgent.filterValues { it > 0.0 }),
        )
    }

    private fun turns(cost: Double): Long = if (cost <= 0.0) 0 else (cost * TURNS_PER_USD).roundToLong().coerceAtLeast(1)

    private fun agentRow(agent: String, s: Slice): UsageAgentRow {
        val tokens = (s.cost * TOKENS_PER_USD).roundToLong()
        val reported = if (agent == "claude") s.cost * 0.55 else 0.0
        return UsageAgentRow(
            agent = agent, label = labels.getValue(agent), costUsd = round2(s.cost),
            reportedCostUsd = round2(reported), estimatedCostUsd = round2(s.cost - reported),
            externalCostUsd = round2(s.extCost), externalTokens = (s.extCost * TOKENS_PER_USD).roundToLong(), externalTurns = s.extTurns,
            turns = s.turns,
            inputTokens = tokens * 12 / 100, cachedReadTokens = tokens * 78 / 100, cachedWriteTokens = tokens * 6 / 100,
            outputTokens = tokens * 4 / 100, thoughtTokens = tokens / 100, totalTokens = tokens,
        )
    }

    private fun modelRow(m: Model, cost: Double, turns: Long, externalTurns: Long): UsageModelRow {
        val tokens = if (cost > 0) (cost * TOKENS_PER_USD).roundToLong() else turns * 18_000
        return UsageModelRow(
            model = m.name, agent = m.agent, costUsd = round2(cost), costSource = m.source, turns = turns, externalTurns = externalTurns,
            inputTokens = tokens * 12 / 100, cachedReadTokens = tokens * 78 / 100, cachedWriteTokens = tokens * 6 / 100,
            outputTokens = tokens * 4 / 100, thoughtTokens = tokens / 100, totalTokens = tokens,
        )
    }

    private fun totals(agents: List<UsageAgentRow>, models: List<UsageModelRow>): UsageTotals = UsageTotals(
        turns = agents.sumOf { it.turns } + models.filter { it.costSource == UsageCostSource.Unpriced }.sumOf { it.turns },
        costUsd = round2(agents.sumOf { it.costUsd }),
        reportedCostUsd = round2(agents.sumOf { it.reportedCostUsd }),
        estimatedCostUsd = round2(agents.sumOf { it.estimatedCostUsd }),
        externalCostUsd = round2(agents.sumOf { it.externalCostUsd }),
        externalTokens = agents.sumOf { it.externalTokens },
        externalTurns = agents.sumOf { it.externalTurns },
        inputTokens = agents.sumOf { it.inputTokens },
        cachedReadTokens = agents.sumOf { it.cachedReadTokens },
        cachedWriteTokens = agents.sumOf { it.cachedWriteTokens },
        outputTokens = agents.sumOf { it.outputTokens },
        thoughtTokens = agents.sumOf { it.thoughtTokens },
        totalTokens = agents.sumOf { it.totalTokens },
        unpricedModels = models.filter { it.costSource == UsageCostSource.Unpriced }.map { it.model }.sorted(),
    )

    /**
     * The windows the runway forecasts: what was spent in each live pool's current window, and Codex, which reports no live
     * quota, from its ledger alone. [budgets] are the windows set by bridge/usageBudget.
     */
    fun windows(nowMs: Long, budgets: Map<String, Double>): List<QuotaWindowTelemetry> {
        fun w(
            agent: String, label: String, pool: String, poolLabel: String, window: String, spend: Double, baseline: Double,
            live: Boolean, remaining: Double?, resetInMs: Long?, tier: String?, counts: Boolean = true, model: String? = null,
        ): QuotaWindowTelemetry {
            val key = "$agent:$pool:$window"
            val dur = if (window == "5h") 5 * 3_600_000L else 7 * 86_400_000L
            val custom = budgets[key]
            val implied = if (remaining != null && remaining < 0.96) spend / (1.0 - remaining) else null
            return QuotaWindowTelemetry(
                key = key, agent = agent, agentLabel = label, poolId = pool, poolLabel = poolLabel, window = window,
                windowDurationMs = dur, windowStartMs = (resetInMs?.let { nowMs + it } ?: nowMs) - dur, hasLiveQuota = live,
                windowSpendUsd = spend, windowTokens = (spend * TOKENS_PER_USD).roundToLong(), windowTurns = turns(spend),
                estimatedCapUsd = custom ?: implied ?: baseline, baselineCapUsd = baseline,
                capSource = when {
                    custom != null -> QuotaCapSource.Custom
                    implied != null -> QuotaCapSource.Observed
                    else -> QuotaCapSource.Baseline
                },
                countsInSummary = counts, planTier = tier, poolModel = model, remainingFraction = remaining,
                resetMs = resetInMs?.let { nowMs + it }, impliedCapUsd = implied?.let(::round2),
                observedCapUsd = implied?.let { round2(it * 0.96) }, observedSamples = if (implied != null) 4 else null,
                customCapUsd = custom, firstTurnMs = if (live) null else nowMs - dur + 3_600_000L,
            )
        }
        return listOf(
            w("agy", "Antigravity", "gemini", "Gemini", "5h", 6.4, 20.0, true, 0.62, AGY_5H_RESET_MS, "demo"),
            w("agy", "Antigravity", "gemini", "Gemini", "weekly", 19.8, 140.0, true, 0.85, AGY_WEEK_RESET_MS, "demo"),
            w("claude", "Claude Code", "claude", "Claude", "5h", 14.2, 20.0, true, 0.38, DemoScript.CLAUDE_5H_RESET_MS, "Max"),
            w("claude", "Claude Code", "claude", "Claude", "weekly", 121.5, 150.0, true, 0.11, DemoScript.CLAUDE_WEEK_RESET_MS, "Max"),
            w("claude", "Claude Code", "fable", "Fable", "5h", 1.6, 20.0, true, 0.9, 4 * 3_600_000L, "Max", counts = false, model = "Fable"),
            w("claude", "Claude Code", "fable", "Fable", "weekly", 48.0, 150.0, true, 0.64, 5 * 86_400_000L, "Max", counts = false, model = "Fable"),
            w("codex", "Codex", "codex", "Codex", "5h", 3.1, 12.0, false, null, null, "Plus"),
            w("codex", "Codex", "codex", "Codex", "weekly", 27.4, 80.0, false, null, null, "Plus"),
        )
    }

    /** When the demo Antigravity windows reset, from now. */
    const val AGY_5H_RESET_MS = 2 * 3_600_000L + 25 * 60_000L
    const val AGY_WEEK_RESET_MS = 4 * 86_400_000L + 6 * 3_600_000L

    private fun round2(v: Double): Double = Math.round(v * 100.0) / 100.0
}
