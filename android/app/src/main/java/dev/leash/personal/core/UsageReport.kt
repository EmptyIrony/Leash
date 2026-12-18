package dev.leash.personal.core

import java.util.Locale
import kotlinx.serialization.json.JsonElement
import kotlin.math.roundToInt

enum class UsagePeriod(val wire: String) {
    Today("today"),
    Days7("7d"),
    Days30("30d"),
    Month("month"),
    All("all");

    companion object {
        fun fromWire(raw: String?): UsagePeriod = entries.firstOrNull { it.wire == raw } ?: Days7
    }
}

data class UsageTotals(
    val turns: Int,
    val costUsd: Double,
    val reportedCostUsd: Double,
    val estimatedCostUsd: Double,
    val externalCostUsd: Double,
    val externalTokens: Int,
    val externalTurns: Int,
    val inputTokens: Int,
    val cachedReadTokens: Int,
    val cachedWriteTokens: Int,
    val outputTokens: Int,
    val thoughtTokens: Int,
    val totalTokens: Int,
    val unpricedModels: List<String>,
) {
    /** Share of prompt input served from prompt cache (0..1), or null when there is no input. */
    val cacheHitRate: Double?
        get() {
            val promptTotal = inputTokens + cachedReadTokens + cachedWriteTokens
            if (promptTotal <= 0) return null
            return cachedReadTokens.toDouble() / promptTotal.toDouble()
        }

    companion object {
        fun parse(j: JsonElement?): UsageTotals = UsageTotals(
            turns = j["turns"].int ?: 0,
            costUsd = j["costUsd"].double ?: 0.0,
            reportedCostUsd = j["reportedCostUsd"].double ?: 0.0,
            estimatedCostUsd = j["estimatedCostUsd"].double ?: 0.0,
            externalCostUsd = j["externalCostUsd"].double ?: 0.0,
            externalTokens = j["externalTokens"].int ?: 0,
            externalTurns = j["externalTurns"].int ?: 0,
            inputTokens = j["inputTokens"].int ?: 0,
            cachedReadTokens = j["cachedReadTokens"].int ?: 0,
            cachedWriteTokens = j["cachedWriteTokens"].int ?: 0,
            outputTokens = j["outputTokens"].int ?: 0,
            thoughtTokens = j["thoughtTokens"].int ?: 0,
            totalTokens = j["totalTokens"].int ?: 0,
            unpricedModels = (j["unpricedModels"].array ?: emptyList()).mapNotNull { it.string },
        )
    }
}

data class UsagePrevious(
    val costUsd: Double,
    val totalTokens: Int,
    val turns: Int,
) {
    companion object {
        fun parse(j: JsonElement?): UsagePrevious? {
            if (j == null || j.isJsonNull) return null
            return UsagePrevious(
                costUsd = j["costUsd"].double ?: 0.0,
                totalTokens = j["totalTokens"].int ?: 0,
                turns = j["turns"].int ?: 0,
            )
        }
    }
}

data class UsageBucket(
    val id: String,
    val label: String,
    val startMs: Double,
    val endMs: Double,
    val costUsd: Double,
    val inputTokens: Int,
    val cachedReadTokens: Int,
    val cachedWriteTokens: Int,
    val outputTokens: Int,
    val thoughtTokens: Int,
    val totalTokens: Int,
    val turns: Int,
    val byAgent: Map<String, Double>,
) {
    companion object {
        fun parse(j: JsonElement): UsageBucket? {
            val key = j["key"].string ?: return null
            val map = buildMap {
                for ((k, v) in j["byAgent"].obj.orEmpty()) {
                    v.double?.let { put(k, it) }
                }
            }
            return UsageBucket(
                id = key,
                label = j["label"].string ?: key,
                startMs = j["startMs"].double ?: 0.0,
                endMs = j["endMs"].double ?: 0.0,
                costUsd = j["costUsd"].double ?: 0.0,
                inputTokens = j["inputTokens"].int ?: 0,
                cachedReadTokens = j["cachedReadTokens"].int ?: 0,
                cachedWriteTokens = j["cachedWriteTokens"].int ?: 0,
                outputTokens = j["outputTokens"].int ?: 0,
                thoughtTokens = j["thoughtTokens"].int ?: 0,
                totalTokens = j["totalTokens"].int ?: 0,
                turns = j["turns"].int ?: 0,
                byAgent = map,
            )
        }
    }
}

data class UsageAgentRow(
    val id: String,
    val label: String,
    val costUsd: Double,
    val reportedCostUsd: Double,
    val estimatedCostUsd: Double,
    val externalCostUsd: Double,
    val externalTokens: Int,
    val externalTurns: Int,
    val turns: Int,
    val inputTokens: Int,
    val cachedReadTokens: Int,
    val cachedWriteTokens: Int,
    val outputTokens: Int,
    val thoughtTokens: Int,
    val totalTokens: Int,
) {
    companion object {
        fun parse(j: JsonElement): UsageAgentRow? {
            val agent = j["agent"].string ?: return null
            return UsageAgentRow(
                id = agent,
                label = j["label"].string ?: agent,
                costUsd = j["costUsd"].double ?: 0.0,
                reportedCostUsd = j["reportedCostUsd"].double ?: 0.0,
                estimatedCostUsd = j["estimatedCostUsd"].double ?: 0.0,
                externalCostUsd = j["externalCostUsd"].double ?: 0.0,
                externalTokens = j["externalTokens"].int ?: 0,
                externalTurns = j["externalTurns"].int ?: 0,
                turns = j["turns"].int ?: 0,
                inputTokens = j["inputTokens"].int ?: 0,
                cachedReadTokens = j["cachedReadTokens"].int ?: 0,
                cachedWriteTokens = j["cachedWriteTokens"].int ?: 0,
                outputTokens = j["outputTokens"].int ?: 0,
                thoughtTokens = j["thoughtTokens"].int ?: 0,
                totalTokens = j["totalTokens"].int ?: 0,
            )
        }
    }
}

data class UsageModelRow(
    val id: String,
    val model: String,
    val agent: String,
    val costUsd: Double,
    val costSource: String, // reported | estimated | mixed | unpriced
    val turns: Int,
    val externalTurns: Int,
    val inputTokens: Int,
    val cachedReadTokens: Int,
    val cachedWriteTokens: Int,
    val outputTokens: Int,
    val thoughtTokens: Int,
    val totalTokens: Int,
) {
    companion object {
        fun parse(j: JsonElement): UsageModelRow? {
            val m = j["model"].string ?: return null
            val a = j["agent"].string ?: return null
            return UsageModelRow(
                id = "$a:$m",
                model = m,
                agent = a,
                costUsd = j["costUsd"].double ?: 0.0,
                costSource = j["costSource"].string ?: "estimated",
                turns = j["turns"].int ?: 0,
                externalTurns = j["externalTurns"].int ?: 0,
                inputTokens = j["inputTokens"].int ?: 0,
                cachedReadTokens = j["cachedReadTokens"].int ?: 0,
                cachedWriteTokens = j["cachedWriteTokens"].int ?: 0,
                outputTokens = j["outputTokens"].int ?: 0,
                thoughtTokens = j["thoughtTokens"].int ?: 0,
                totalTokens = j["totalTokens"].int ?: 0,
            )
        }
    }
}

data class QuotaWindowTelemetry(
    val id: String, // "<agent>:<poolId>:<window>"
    val agent: String,
    val agentLabel: String,
    val poolId: String,
    val poolLabel: String,
    val poolModel: String?,
    val planTier: String?,
    val window: String, // 5h | weekly | daily | monthly
    val windowDurationMs: Double,
    val windowStartMs: Double,
    val hasLiveQuota: Boolean,
    val remainingFraction: Double?,
    val resetAtMs: Long?,
    val windowSpendUsd: Double,
    val windowTokens: Int,
    val windowTurns: Int,
    val estimatedCapUsd: Double,
    val baselineCapUsd: Double,
    val capSource: String, // custom | observed | baseline
    val impliedCapUsd: Double?,
    val observedCapUsd: Double?,
    val observedSamples: Int,
    val customCapUsd: Double?,
    val countsInSummary: Boolean,
) {
    companion object {
        fun parse(j: JsonElement): QuotaWindowTelemetry? {
            val key = j["key"].string ?: return null
            val agent = j["agent"].string ?: return null
            val window = j["window"].string ?: return null
            val agentLabel = j["agentLabel"].string ?: agent
            val est = j["estimatedCapUsd"].double ?: 20.0
            val resetMs = j["resetMs"].double?.toLong() ?: parseIsoMillis(j["resetTime"].string)
            return QuotaWindowTelemetry(
                id = key,
                agent = agent,
                agentLabel = agentLabel,
                poolId = j["poolId"].string ?: agent,
                poolLabel = j["poolLabel"].string ?: agentLabel,
                poolModel = j["poolModel"].string,
                planTier = j["planTier"].string,
                window = window,
                windowDurationMs = j["windowDurationMs"].double ?: if (window == "weekly") 604_800_000.0 else 18_000_000.0,
                windowStartMs = j["windowStartMs"].double ?: 0.0,
                hasLiveQuota = j["hasLiveQuota"].bool ?: false,
                remainingFraction = j["remainingFraction"].double,
                resetAtMs = resetMs,
                windowSpendUsd = j["windowSpendUsd"].double ?: 0.0,
                windowTokens = j["windowTokens"].int ?: 0,
                windowTurns = j["windowTurns"].int ?: 0,
                estimatedCapUsd = est,
                baselineCapUsd = j["baselineCapUsd"].double ?: est,
                capSource = j["capSource"].string ?: "baseline",
                impliedCapUsd = j["impliedCapUsd"].double,
                observedCapUsd = j["observedCapUsd"].double,
                observedSamples = j["observedSamples"].int ?: 0,
                customCapUsd = j["customCapUsd"].double,
                countsInSummary = j["countsInSummary"].bool ?: true,
            )
        }
    }
}

data class UsagePricingStatus(
    val cacheSyncedAtMs: Long?,
    val cachedModels: Int,
) {
    companion object {
        fun parse(j: JsonElement?): UsagePricingStatus? {
            if (j == null || j.isJsonNull) return null
            return UsagePricingStatus(
                cacheSyncedAtMs = j["cacheSyncedAt"].double?.toLong(),
                cachedModels = j["cachedModels"].int ?: 0,
            )
        }
    }
}

data class UsageReport(
    val period: UsagePeriod,
    val granularity: String,
    val timezone: String,
    val generatedAtMs: Long,
    val totals: UsageTotals,
    val previous: UsagePrevious?,
    val buckets: List<UsageBucket>,
    val byAgent: List<UsageAgentRow>,
    val byModel: List<UsageModelRow>,
    val quotaWindows: List<QuotaWindowTelemetry>,
    val pricing: UsagePricingStatus?,
) {
    companion object {
        fun parse(j: JsonElement?): UsageReport? {
            if (j == null || j.isJsonNull || j["totals"] == null) return null
            return UsageReport(
                period = UsagePeriod.fromWire(j["period"].string),
                granularity = j["granularity"].string ?: "day",
                timezone = j["timezone"].string ?: "",
                generatedAtMs = j["generatedAt"].double?.toLong() ?: Clock.now(),
                totals = UsageTotals.parse(j["totals"]),
                previous = UsagePrevious.parse(j["previous"]),
                buckets = (j["buckets"].array ?: emptyList()).mapNotNull(UsageBucket::parse),
                byAgent = (j["byAgent"].array ?: emptyList()).mapNotNull(UsageAgentRow::parse),
                byModel = (j["byModel"].array ?: emptyList()).mapNotNull(UsageModelRow::parse),
                quotaWindows = (j["quotaWindows"].array ?: emptyList()).mapNotNull(QuotaWindowTelemetry::parse),
                pricing = UsagePricingStatus.parse(j["pricing"]),
            )
        }
    }
}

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

    fun compactTokens(n: Int): String = when {
        n >= 1_000_000 -> String.format(Locale.US, "%.1fM", n / 1_000_000.0)
        n >= 1_000 -> String.format(Locale.US, "%.1fk", n / 1_000.0)
        else -> n.toString()
    }
}
