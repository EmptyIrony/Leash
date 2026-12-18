package dev.leash.personal.core

import dev.leash.personal.core.protocol.QuotaWindowTelemetry
import dev.leash.personal.core.protocol.UsageAgentRow
import dev.leash.personal.core.protocol.UsageBucket
import dev.leash.personal.core.protocol.UsageModelRow
import dev.leash.personal.core.protocol.UsagePricingStatus
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.core.protocol.UsageTotals
import java.util.Locale
import kotlin.math.roundToInt

// The usage report is the bridge's UsageReport (core/protocol); what the app reads off it is here.

/** Share of prompt input served from prompt cache (0..1), or null when there is no input. */
val UsageTotals.cacheHitRate: Double?
    get() {
        val promptTotal = inputTokens + cachedReadTokens + cachedWriteTokens
        if (promptTotal <= 0L) return null
        return cachedReadTokens.toDouble() / promptTotal.toDouble()
    }

val UsageBucket.id: String get() = key
val UsageAgentRow.id: String get() = agent
val UsageModelRow.id: String get() = "$agent:$model"

/** `<agent>:<poolId>:<window>`, also the bridge/usageBudget key. */
val QuotaWindowTelemetry.id: String get() = key
val QuotaWindowTelemetry.resetAtMs: Long? get() = resetMs

val UsageReport.generatedAtMs: Long get() = generatedAt
val UsagePricingStatus.cacheSyncedAtMs: Long? get() = cacheSyncedAt

object UsageFormat {
    fun usd(amount: Double): String {
        if (!amount.isFinite() || amount <= 0.0) return "$0.00"
        if (amount < 0.001) return "<$0.001"
        if (amount < 0.10) return String.format(Locale.US, "$%.3f", amount)
        if (amount < 100.0) return String.format(Locale.US, "$%.2f", amount)
        return String.format(Locale.US, "$%.1f", amount)
    }

    fun delta(current: Double, previous: Double?): Pair<String, Boolean>? {
        if (previous == null || previous <= 0.0001) return null
        val pct = ((current - previous) / previous) * 100.0
        val rounded = pct.roundToInt()
        if (rounded == 0) return "0%" to false
        return if (rounded > 0) ("+$rounded%" to true) else ("$rounded%" to false)
    }

    fun compactTokens(n: Int): String = compactTokens(n.toLong())

    fun compactTokens(n: Long): String = when {
        n >= 1_000_000 -> String.format(Locale.US, "%.1fM", n / 1_000_000.0)
        n >= 1_000 -> String.format(Locale.US, "%.1fk", n / 1_000.0)
        else -> n.toString()
    }
}
