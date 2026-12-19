package dev.leash.personal.ui.quota

import dev.leash.personal.core.protocol.UsageAgentRow
import dev.leash.personal.core.protocol.UsageBucket
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.core.protocol.UsageTotals
import kotlin.math.max
import kotlin.math.roundToInt

// What the usage cards and charts decide before they draw (ios UsageViews / UsageBarChart / DailyReceiptCard): which columns get
// an axis label, the column under a finger, the stack order, which provenance line a total gets, the debrief's MVP and mix.

/** The columns of a usage chart that get an x-axis label: every one of up to 5, else about 5 spread evenly, always the last. */
fun usageChartTicks(count: Int): List<Int> {
    if (count <= 5) return (0 until count).toList()
    val stride = max(1, (count - 1) / 4)
    val ticks = mutableListOf<Int>()
    var i = 0
    while (i < count - 1) {
        ticks += i
        i += stride
    }
    if (ticks.lastOrNull() != count - 1) ticks += count - 1
    return ticks
}

/** The column under [x] of a chart [width] wide with [count] equal columns, clamped to the chart; -1 for an empty chart. */
fun usageChartColumn(x: Float, width: Float, count: Int): Int {
    if (count <= 0) return -1
    if (width <= 0f) return 0
    return ((x / width) * count).toInt().coerceIn(0, count - 1)
}

/** The order the agents stack in a column: the report's order, else the agents the buckets name, else agy alone. */
fun usageChartAgents(agentOrder: List<String>, buckets: List<UsageBucket>): List<String> =
    agentOrder.ifEmpty { buckets.flatMap { it.byAgent.keys }.distinct() }.ifEmpty { listOf("agy") }

/** Where a period's total comes from, for the line under it. */
enum class UsageProvenance {
    /** Includes turns run in the agents' own CLIs. */
    ExternalCli,

    /** Part reported by the SDKs, part estimated from token prices. */
    ExactAndEstimated,

    /** All of it priced from per-model token rates. */
    ApiEquivalent,
}

val UsageTotals.provenance: UsageProvenance
    get() = when {
        externalTurns > 0 -> UsageProvenance.ExternalCli
        reportedCostUsd > 0.001 && estimatedCostUsd > 0.001 -> UsageProvenance.ExactAndEstimated
        else -> UsageProvenance.ApiEquivalent
    }

/** The period the debrief opens on from the usage dashboard: today for today, else the last 7 days. */
val UsagePeriod.debriefPeriod: UsagePeriod get() = if (this == UsagePeriod.Today) UsagePeriod.Today else UsagePeriod.Days7

/** A calendar day, as the device's calendar reads it. */
data class CivilDate(val year: Int, val month: Int, val day: Int)

/** The numbers and labels of the orbit debrief card (ios IOSDailyReceiptCard). */
object OrbitDebrief {
    private val months = listOf("JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC")

    /** The agent that cost the most, whose colours the card takes. */
    fun mvp(report: UsageReport?): UsageAgentRow? = report?.byAgent?.maxByOrNull { it.costUsd }

    /** The MVP's share of the period's cost, 0..100. */
    fun sharePercent(mvpCostUsd: Double, totalCostUsd: Double): Int =
        ((mvpCostUsd / totalCostUsd.coerceAtLeast(0.0001)) * 100.0).roundToInt().coerceIn(0, 100)

    /** Up to four agents that did anything, for the energy mix bar. */
    fun mix(report: UsageReport?): List<UsageAgentRow> = report?.byAgent.orEmpty().filter { it.turns > 0 || it.costUsd > 0.0 }.take(4)

    /** A mix segment's weight: its cost, or its tokens when nothing was priced. */
    fun mixWeight(row: UsageAgentRow): Double = if (row.costUsd > 0) row.costUsd else row.totalTokens.toDouble()

    /** The model that cost the most, or null without models. */
    fun topModel(report: UsageReport?): String? = report?.byModel?.maxByOrNull { it.costUsd }?.model

    /** "ORB-261219·D1" for today, "ORB-261219·7D" for the week. */
    fun missionCode(period: UsagePeriod, today: CivilDate): String {
        val date = pad(today.year % 100) + pad(today.month) + pad(today.day)
        return "ORB-$date·" + if (period == UsagePeriod.Today) "D1" else "7D"
    }

    /** "DEC 19, 2026 · 24H" for today, "DEC 13 – DEC 19, 2026 · 7D" for the week that started on [weekStart]. */
    fun dateWindow(period: UsagePeriod, today: CivilDate, weekStart: CivilDate): String {
        val end = "${monthDay(today)}, ${today.year}"
        return if (period == UsagePeriod.Today) "$end · 24H" else "${monthDay(weekStart)} – $end · 7D"
    }

    private fun monthDay(d: CivilDate): String = "${months[(d.month - 1).coerceIn(0, 11)]} ${d.day}"

    private fun pad(n: Int): String = n.toString().padStart(2, '0')
}
