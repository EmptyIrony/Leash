package dev.leash.personal.core

import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool

// An agent's live quota is the bridge's QuotaInfo (core/protocol); what the app reads off it is here.

/** What is left, 0..1. */
val QuotaBucket.fraction: Double? get() = remainingFraction
val QuotaBucket.resetAtMs: Long? get() = resetMs

val QuotaPool.fiveHour: QuotaBucket? get() = buckets.firstOrNull { it.window == "5h" }
val QuotaPool.weekly: QuotaBucket? get() = buckets.firstOrNull { it.window == "weekly" }
val QuotaPool.minFraction: Double? get() = buckets.mapNotNull { it.fraction }.minOrNull()

/** The bucket that limits you first (lowest remaining). */
val QuotaPool.tightest: QuotaBucket? get() = buckets.filter { it.fraction != null }.minByOrNull { it.fraction ?: 1.0 }

val QuotaInfo.fetchedAtMs: Long get() = fetchedAt

/** The pool a model draws from: Claude/GPT share "3p", Argon has its own weekly pool, the rest is Gemini. */
fun QuotaInfo.poolForModel(value: String?): QuotaPool? {
    val v = (value ?: "").lowercase()
    fun byId(ids: List<String>): QuotaPool? {
        for (id in ids) pools.firstOrNull { it.id == id }?.let { return it }
        return null
    }
    if ("claude" in v || "gpt" in v || "oss" in v) return byId(listOf("3p")) ?: pools.firstOrNull { it.id.startsWith("3p") }
    if ("argon" in v) return byId(listOf("gemini-argon-wtu", "gemini-argon")) ?: byId(listOf("gemini"))
    return byId(listOf("gemini")) ?: pools.firstOrNull()
}

/**
 * The limiting (pool, bucket) for a model on a given agent. Claude and Codex: the general pools plus any model-scoped
 * pool matching the chosen model (e.g. Fable); Antigravity: the pool the model draws from.
 */
fun QuotaInfo.limiting(value: String?, agent: String): Pair<QuotaPool, QuotaBucket>? {
    val candidates: List<QuotaPool> = if (agent == "claude" || agent == "codex") {
        val v = (value ?: "").lowercase()
        pools.filter { p -> p.model.let { it == null || v.contains(it.lowercase()) } }
    } else listOfNotNull(poolForModel(value))
    var best: Pair<QuotaPool, QuotaBucket>? = null
    for (p in candidates) {
        val b = p.tightest ?: continue
        if (best == null || (b.fraction ?: 1.0) < (best.second.fraction ?: 1.0)) best = p to b
    }
    return best
}

/** The pool closest to running out. */
val QuotaInfo.mostConstrained: QuotaPool? get() = pools.minByOrNull { it.minFraction ?: 1.0 }
