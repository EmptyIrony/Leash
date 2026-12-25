package dev.leash.personal.core

import dev.leash.personal.core.protocol.LinkPathKind
import dev.leash.personal.core.protocol.LinkPathPush
import kotlin.math.roundToInt

/**
 * Smooths WebSocket ping-to-pong round-trip times with an exponential moving average so the displayed ms does not
 * flicker on single-packet jitter while still following direct <-> DERP transitions within a few pings.
 */
class LinkLatency {
    private var smoothedMs: Double? = null

    /** Records a measured round-trip sample in milliseconds and returns the rounded display value, or null if invalid. */
    fun record(sampleMs: Double): Int? {
        if (!sampleMs.isFinite() || sampleMs < 0.0) return null
        val clamped = sampleMs.coerceAtMost(MAX_DISPLAY_MS)
        val prev = smoothedMs
        smoothedMs = if (prev == null) clamped else prev * (1.0 - ALPHA) + clamped * ALPHA
        return roundedMs
    }

    val roundedMs: Int?
        get() = smoothedMs?.roundToInt()

    fun reset() {
        smoothedMs = null
    }

    companion object {
        const val ALPHA: Double = 0.35
        const val MAX_DISPLAY_MS: Double = 60_000.0
    }
}

/** Pure formatting and shortening for the bridge connection path (direct / DERP relay) and ping latency. */
object LinkPathFormat {
    val KNOWN_DERP_CODES: Set<String> = setOf(
        "nyc", "sfo", "sin", "fra", "syd", "tok", "lhr", "dfw", "ord", "sea",
        "iad", "lax", "mia", "hkg", "den", "tor", "ams", "par", "mad", "waw",
        "nue", "hel", "sao", "bom", "blr", "dbi", "jnb", "nai", "hnl", "zrh",
    )

    fun normalizeRelayCode(code: String?): String? {
        val trimmed = code?.trim()?.lowercase()
        return trimmed?.takeIf { it.isNotEmpty() }
    }

    fun isRelayed(path: LinkPathPush?): Boolean = path?.kind == LinkPathKind.Relayed

    /**
     * Formats the short path + latency badge:
     * - Direct: `"Direct · 24 ms"` / `"直连 · 24 ms"` (or `"Direct"` / `"直连"` before first pong)
     * - Relayed: `"Relayed · Tokyo · 180 ms"` / `"中转 · 东京 · 180 ms"`
     * - Local / Unknown / null: `"24 ms"` if latency is known, else null
     */
    fun badgeText(
        path: LinkPathPush?,
        latencyMs: Int?,
        directLabel: String,
        relayedLabel: String,
        relayRegionName: String?,
    ): String? {
        val ms = latencyMs?.let { "$it ms" }
        return when (path?.kind) {
            LinkPathKind.Direct -> if (ms != null) "$directLabel · $ms" else directLabel
            LinkPathKind.Relayed -> buildList {
                add(relayedLabel)
                relayRegionName?.trim()?.takeIf { it.isNotEmpty() }?.let(::add)
                ms?.let(::add)
            }.joinToString(" · ")
            LinkPathKind.Local, LinkPathKind.Unknown, null -> ms
        }
    }

    /**
     * Single-line status string with deterministic shortening:
     * 1. Full: `<bridge> · <path> · <agents>` (or `<bridge> · <agents>` when no path badge).
     * 2. When [maxUnits] is exceeded, the agents count gives way first so `<path>` stays intact.
     * 3. If `<bridge> · <path>` still exceeds [maxUnits], `<bridge>` truncates with `…` while `<path>` is kept whole.
     */
    fun statusLine(bridge: String, pathBadge: String?, agents: String, maxUnits: Int? = null): String {
        val name = bridge.ifEmpty { "Bridge" }
        if (pathBadge.isNullOrEmpty()) {
            val full = "$name · $agents"
            if (maxUnits == null || displayUnits(full) <= maxUnits) return full
            val suffix = " · $agents"
            val budget = (maxUnits - displayUnits(suffix)).coerceAtLeast(1)
            return truncate(name, budget) + suffix
        }
        val full = "$name · $pathBadge · $agents"
        if (maxUnits == null || displayUnits(full) <= maxUnits) return full
        val withoutAgents = "$name · $pathBadge"
        if (displayUnits(withoutAgents) <= maxUnits) return withoutAgents
        val suffix = " · $pathBadge"
        val budget = maxUnits - displayUnits(suffix)
        if (budget <= 1) return pathBadge
        return truncate(name, budget) + suffix
    }

    fun displayUnits(text: String): Int {
        var total = 0
        for (ch in text) {
            total += if (isWide(ch.code)) 2 else 1
        }
        return total
    }

    private fun isWide(cp: Int): Boolean =
        cp in 0x1100..0x115F || cp in 0x2E80..0xA4CF || cp in 0xAC00..0xD7A3 ||
            cp in 0xF900..0xFAFF || cp in 0xFE10..0xFE6F || cp in 0xFF00..0xFF60

    private fun truncate(text: String, budget: Int): String {
        if (budget <= 1) return "…"
        var used = 0
        val sb = StringBuilder()
        for (ch in text) {
            val w = if (isWide(ch.code)) 2 else 1
            if (used + w > budget - 1) break
            sb.append(ch)
            used += w
        }
        return sb.append('…').toString()
    }
}
