package dev.leash.personal.ui.quota

import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.protocol.UsageBucket
import dev.leash.personal.core.protocol.UsageTotals
import kotlin.math.ceil
import kotlin.math.max

// What the desktop's usage workspace and quota sheet decide before they draw (ios LeashMac Usage/ and Overlays/MacQuotaSheet):
// the line under the cost, the chart's scale and axis labels, the stacking order, and the quota table's columns.

/** The line under the Equivalent USD figure (ios MacUsageWorkspaceView.costSubline). */
enum class UsageCostLine {
    /** "incl. $3.20 external CLI" */
    ExternalCli,

    /** "Exact $12.10 · Est. $8.40" */
    ExactAndEstimated,

    /** "SDK exact USD" */
    SdkExact,

    /** "API-equivalent estimate" */
    ApiEquivalent,
}

val UsageTotals.costLine: UsageCostLine
    get() = when {
        externalCostUsd > 0.0 -> UsageCostLine.ExternalCli
        reportedCostUsd > 0.0 && estimatedCostUsd > 0.0 -> UsageCostLine.ExactAndEstimated
        reportedCostUsd > 0.0 -> UsageCostLine.SdkExact
        else -> UsageCostLine.ApiEquivalent
    }

/** What the usage chart plots per bar. */
enum class UsageChartMetric { Cost, Tokens }

object UsageDesk {
    /** Average tokens per turn, 0 without turns. */
    fun averagePerTurn(t: UsageTotals): Long = if (t.turns > 0) t.totalTokens / t.turns else 0

    /** A bar's height in the chart's unit. */
    fun value(b: UsageBucket, metric: UsageChartMetric): Double = if (metric == UsageChartMetric.Cost) b.costUsd else b.totalTokens.toDouble()

    /** The top of the chart: the tallest bar, at least $0.001 or 100 tokens so an empty chart still has a scale. */
    fun chartMax(buckets: List<UsageBucket>, metric: UsageChartMetric): Double =
        max(buckets.maxOfOrNull { value(it, metric) } ?: 0.0, if (metric == UsageChartMetric.Cost) 0.001 else 100.0)

    /** The bars that get an x-axis label: the first, the last, and every ceil(count / 8)th. */
    fun showsAxisLabel(index: Int, count: Int): Boolean {
        val stride = max(1, ceil(count / 8.0).toInt())
        return index == 0 || index == count - 1 || index % stride == 0
    }

    /** The agents that spent in a bar, in the workspace's order first, then any other alphabetically. */
    fun orderedAgents(bucket: UsageBucket, agentOrder: List<String>): List<String> {
        val keys = bucket.byAgent.filterValues { it > 0.0 }.keys
        val known = agentOrder.filter { it in keys }
        return known + keys.filter { it !in known }.sorted()
    }

    /** The agents the quota sheet lists: the bridge's, else Antigravity alone. */
    fun quotaAgents(agentIds: List<String>): List<String> = agentIds.ifEmpty { listOf("agy") }

    private val canonicalWindows = listOf("5h", "daily", "weekly", "monthly")

    /**
     * The two windows every quota card shows as columns, so the columns line up down the sheet: the first two of 5-hour, daily,
     * weekly, monthly (then any other) that some agent reports; 5-hour and weekly when nothing is known yet.
     */
    fun primaryWindows(agentIds: List<String>, quotas: Map<String, QuotaInfo>): List<String> {
        val seen = mutableListOf<String>()
        for (id in agentIds) for (pool in quotas[id]?.pools.orEmpty()) for (b in pool.buckets) if (b.window !in seen) seen += b.window
        if (seen.isEmpty()) return listOf("5h", "weekly")
        return (canonicalWindows.filter { it in seen } + seen.filter { it !in canonicalWindows }).take(2)
    }

    /** A pool's buckets that no column shows (a third window, or a second bucket of a shown one). */
    fun extraBuckets(pool: QuotaPool, windows: List<String>): List<QuotaBucket> {
        val shown = windows.mapNotNull { w -> pool.buckets.firstOrNull { it.window == w }?.id }.toSet()
        return pool.buckets.filter { it.id !in shown }
    }
}
