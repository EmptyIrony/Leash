package dev.leash.personal.core

import java.text.DateFormat
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.round
import kotlin.math.roundToInt
import kotlin.math.roundToLong

enum class QuotaCapSource(val wire: String) {
    Custom("custom"),
    Observed("observed"),
    Baseline("baseline");

    companion object {
        fun fromWire(raw: String?): QuotaCapSource = entries.firstOrNull { it.wire == raw } ?: Baseline
    }
}

sealed interface QuotaBudgetAdjustment {
    data object Auto : QuotaBudgetAdjustment
    data class Custom(val usd: Double) : QuotaBudgetAdjustment
}

enum class QuotaForecastSeverity {
    Healthy,
    Caution,
    Warning,
    Critical,
    Neutral,
}

sealed interface QuotaForecastOutcome {
    /** Burning faster than sustainable: will hit 0% before the window resets. */
    data class Depleting(val atMs: Long, val inSeconds: Double, val drySeconds: Double) : QuotaForecastOutcome
    /** Burning at or below sustainable pace: will have remaining capacity at reset. */
    data class Surviving(val remainingFraction: Double, val remainingUsd: Double) : QuotaForecastOutcome
    /** Already depleted (<= 0.5% remaining). */
    data class Exhausted(val resetInSeconds: Double?) : QuotaForecastOutcome
    /** 100% remaining (idle or untouched in current window). */
    data class Idle(val hasReset: Boolean) : QuotaForecastOutcome
    /** Window just started (< minimum warm-up elapsed), too early for a reliable ETA. */
    data class WarmingUp(val usedFraction: Double) : QuotaForecastOutcome
    /** Reset timestamp is in the past; awaiting reset roll-over. */
    data object Resetting : QuotaForecastOutcome
    /** Harness has no live quota feed (e.g. Codex); computed from rolling ledger spend vs reference budget. */
    data class LedgerOnly(val windowSpendUsd: Double, val capUsd: Double, val runwaySeconds: Double?) : QuotaForecastOutcome
}

data class QuotaWindowForecast(
    val id: String, // "<agent>:<poolId>:<window>"
    val agent: String,
    val agentLabel: String,
    val poolId: String,
    val poolLabel: String,
    val planTier: String?,
    val window: String, // 5h | weekly | daily | monthly
    val windowDurationSeconds: Double,
    val hasLiveQuota: Boolean,
    val remainingFraction: Double?,
    val usedFraction: Double,
    val elapsedFraction: Double?,
    val resetAtMs: Long?,
    val timeRemainingSeconds: Double?,
    val timeElapsedSeconds: Double?,
    val capUsd: Double,
    val capSource: QuotaCapSource,
    val baselineCapUsd: Double,
    val impliedCapUsd: Double?,
    val observedCapUsd: Double?,
    val observedSamples: Int,
    val remainingUsd: Double,
    val usedUsd: Double,
    val windowSpendUsd: Double,
    val windowTokens: Int,
    val windowTurns: Int,
    /** usedFraction / elapsedFraction (> 1.0 means burning faster than window allows). */
    val paceRatio: Double?,
    val projectedEndUsedFraction: Double?,
    /** Burn velocity in window-native units ($/h for 5h/daily, $/d for weekly/monthly). */
    val burnUsdPerUnit: Double?,
    val burnPctPerUnit: Double?,
    val isDailyUnit: Boolean,
    val outcome: QuotaForecastOutcome,
    val severity: QuotaForecastSeverity,
) {
    val calibrationPresets: List<Double>
        get() = when (window) {
            "5h" -> listOf(10.0, 20.0, 35.0, 50.0, 100.0)
            "daily" -> listOf(20.0, 40.0, 80.0, 120.0, 200.0)
            "monthly" -> listOf(200.0, 400.0, 600.0, 1000.0, 2000.0)
            else -> listOf(50.0, 100.0, 150.0, 250.0, 500.0)
        }

    val sliderBounds: ClosedFloatingPointRange<Float>
        get() {
            val baseMax = when (window) {
                "5h" -> 150.0
                "daily" -> 300.0
                "monthly" -> 2500.0
                else -> 600.0
            }
            val upper = max(baseMax, ceil(max(capUsd, impliedCapUsd ?: 0.0) * 1.6))
            val lower = if (window == "5h") 2.0 else 10.0
            return lower.toFloat()..upper.toFloat()
        }
}

data class QuotaPoolForecast(
    val id: String,
    val poolId: String,
    val label: String,
    val windows: List<QuotaWindowForecast>,
    val countsInSummary: Boolean,
) {
    val fiveHour: QuotaWindowForecast? get() = windows.firstOrNull { it.window == "5h" }
    val weekly: QuotaWindowForecast? get() = windows.firstOrNull { it.window == "weekly" }
    val primaryWindows: List<QuotaWindowForecast>
        get() {
            val order = listOf("5h", "daily", "weekly", "monthly")
            return windows.sortedBy { order.indexOf(it.window).let { idx -> if (idx < 0) 9 else idx } }
        }
}

data class QuotaHarnessForecast(
    val id: String,
    val label: String,
    val planTier: String?,
    val hasLiveQuota: Boolean,
    val pools: List<QuotaPoolForecast>,
)

data class QuotaRunwaySummary(
    val fiveHourRemainingUsd: Double,
    val fiveHourCapUsd: Double,
    val hasFiveHour: Boolean,
    val weeklyRemainingUsd: Double,
    val weeklyCapUsd: Double,
    val hasWeekly: Boolean,
)

object ForecastFormat {
    /** Compact financial USD formatting for quota caps & runway ($20, $12.4, $4.85, $150). */
    fun capUsd(amount: Double): String {
        if (!amount.isFinite() || amount <= 0.0) return "$0"
        if (amount < 1.0) return String.format(Locale.US, "$%.2f", amount)
        if (amount < 100.0) {
            val rounded = round(amount * 10.0) / 10.0
            return if (rounded % 1.0 == 0.0) String.format(Locale.US, "$%.0f", rounded)
            else String.format(Locale.US, "$%.1f", rounded)
        }
        return String.format(Locale.US, "$%.0f", round(amount))
    }

    /** Multi-unit duration parts supporting days for weekly windows (2d 4h, 1h 32m, 45m). */
    fun durationParts(seconds: Double): List<DurationPart> {
        val s = max(0L, seconds.roundToLong())
        return when {
            s >= 86_400L -> {
                val d = s / 86_400L
                val h = (s % 86_400L) / 3600L
                if (h > 0) listOf(DurationPart(DurationUnit.Day, d), DurationPart(DurationUnit.Hour, h))
                else listOf(DurationPart(DurationUnit.Day, d))
            }
            s >= 3600L -> {
                val h = s / 3600L
                val m = (s % 3600L) / 60L
                if (m > 0) listOf(DurationPart(DurationUnit.Hour, h), DurationPart(DurationUnit.Minute, m))
                else listOf(DurationPart(DurationUnit.Hour, h))
            }
            s >= 60L -> listOf(DurationPart(DurationUnit.Minute, s / 60L))
            else -> listOf(DurationPart(DurationUnit.Second, s))
        }
    }

    fun isSameDay(aMs: Long, bMs: Long, calendar: Calendar = Calendar.getInstance()): Boolean {
        calendar.timeInMillis = aMs
        val y1 = calendar.get(Calendar.YEAR)
        val d1 = calendar.get(Calendar.DAY_OF_YEAR)
        calendar.timeInMillis = bMs
        return y1 == calendar.get(Calendar.YEAR) && d1 == calendar.get(Calendar.DAY_OF_YEAR)
    }

    fun isTomorrow(targetMs: Long, nowMs: Long, calendar: Calendar = Calendar.getInstance()): Boolean {
        calendar.timeInMillis = nowMs
        calendar.add(Calendar.DAY_OF_YEAR, 1)
        val ty = calendar.get(Calendar.YEAR)
        val td = calendar.get(Calendar.DAY_OF_YEAR)
        calendar.timeInMillis = targetMs
        return ty == calendar.get(Calendar.YEAR) && td == calendar.get(Calendar.DAY_OF_YEAR)
    }

    fun shortTime(ms: Long, locale: Locale = Locale.getDefault()): String =
        DateFormat.getTimeInstance(DateFormat.SHORT, locale).format(Date(ms))

    fun weekdayTime(ms: Long, locale: Locale = Locale.getDefault()): String =
        SimpleDateFormat("EEE HH:mm", locale).format(Date(ms))

    fun pctRate(pctPerUnit: Double, unitSuffix: String): String =
        if (pctPerUnit >= 10.0) "${pctPerUnit.roundToInt()}%$unitSuffix"
        else String.format(Locale.US, "%.1f%%%s", pctPerUnit, unitSuffix)

    fun pace(ratio: Double): String = String.format(Locale.US, "%.2f×", ratio)
}
