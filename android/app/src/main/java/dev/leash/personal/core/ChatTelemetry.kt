package dev.leash.personal.core

import kotlinx.serialization.json.JsonElement
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Phase of a currently running turn, used to keep live HUD honest during tool calls vs active token streaming. */
enum class LiveTelemetryPhase { Thinking, Streaming, Tools }

/** Exact mid-turn token/cost counters captured from ACP `usage_update` notifications before a turn finishes. */
data class LiveTurnUsage(
    val inputTokens: Int = 0,
    val cachedReadTokens: Int = 0,
    val cachedWriteTokens: Int = 0,
    val outputTokens: Int = 0,
    val thoughtTokens: Int = 0,
    val costUsd: Double? = null,
    val outputBytesAtUpdate: Int = 0,
) {
    val totalPromptTokens: Int get() = inputTokens + cachedReadTokens + cachedWriteTokens
    val cacheHitRate: Double?
        get() = if (totalPromptTokens > 0) cachedReadTokens.toDouble() / totalPromptTokens.toDouble() else null
    val hasTokens: Boolean get() = totalPromptTokens > 0 || outputTokens > 0
}

/**
 * Self-calibrating per-model/agent EMA estimator for UTF-8 bytes per output token.
 * Calibrates from exact ACP-reported outputTokens on pure text/thought turns.
 */
class TelemetryCalibrator {
    private val table = mutableMapOf<String, Double>()

    fun bytesPerToken(model: String?, agent: String): Double {
        modelKey(model)?.let { k -> table[k]?.let { return it } }
        table["agent:${agent.lowercase()}"]?.let { return it }
        return DEFAULT_BYTES_PER_TOKEN
    }

    fun calibrate(model: String?, agent: String, observedBytes: Int, exactOutputTokens: Int) {
        if (observedBytes < 140 || exactOutputTokens < 30) return
        val ratio = observedBytes.toDouble() / exactOutputTokens.toDouble()
        if (ratio !in 1.8..7.0) return

        modelKey(model)?.let { mKey ->
            val cur = table[mKey] ?: bytesPerToken(null, agent)
            table[mKey] = clamp(cur * (1.0 - EMA_WEIGHT) + ratio * EMA_WEIGHT)
        }
        val aKey = "agent:${agent.lowercase()}"
        val curAgent = table[aKey] ?: DEFAULT_BYTES_PER_TOKEN
        table[aKey] = clamp(curAgent * (1.0 - EMA_WEIGHT) + ratio * EMA_WEIGHT)
    }

    private fun modelKey(raw: String?): String? {
        val trimmed = raw?.trim()?.lowercase() ?: return null
        return if (trimmed.isEmpty()) null else "model:$trimmed"
    }

    private fun clamp(v: Double): Double = min(MAX_BPT, max(MIN_BPT, v))

    companion object {
        val shared = TelemetryCalibrator()
        const val DEFAULT_BYTES_PER_TOKEN = 4.0
        private const val MIN_BPT = 2.0
        private const val MAX_BPT = 6.5
        private const val EMA_WEIGHT = 0.35
    }
}

/** Mutable, unobserved telemetry buffer for the active turn; read on a calm UI timer (~4Hz). */
class LiveTurnTelemetry {
    data class Sample(val atMs: Long, val bytes: Int)

    var totalOutputBytes: Int = 0
    var firstOutputAtMs: Long? = null
    var lastChunkAtMs: Long? = null
    val samples = mutableListOf<Sample>()
    var lastBurstTps: Double? = null
    var peakTps: Double? = null
    var hadToolCall: Boolean = false
    val history = DoubleArray(6) { 0.0 }
    var lastHistorySampleAtMs: Long? = null
    var turnUsage: LiveTurnUsage? = null
    var lastSessionCostUsd: Double? = null
    var turnStartCostUsd: Double? = null
    var burstStartedAtMs: Long? = null

    fun resetForNewTurn() {
        totalOutputBytes = 0
        firstOutputAtMs = null
        lastChunkAtMs = null
        samples.clear()
        lastBurstTps = null
        peakTps = null
        hadToolCall = false
        history.fill(0.0)
        lastHistorySampleAtMs = null
        turnUsage = null
        turnStartCostUsd = lastSessionCostUsd
        burstStartedAtMs = null
    }
}

data class LiveTelemetrySnapshot(
    val phase: LiveTelemetryPhase,
    val instantTps: Double?,
    val displayTps: Double?,
    val peakTps: Double?,
    /** 6 normalized bar heights in 0.0..1.0 for the mini speed waveform. */
    val bars: List<Double>,
    val outputTokens: Int,
    val outputIsEstimated: Boolean,
    val inputTokens: Int?,
    val cachedReadTokens: Int?,
    val cachedWriteTokens: Int?,
    val cacheHitRate: Double?,
    val cacheFromSession: Boolean,
    val elapsedSeconds: Double,
    val ttftSeconds: Double?,
    val costUsd: Double?,
    val costIsSessionTotal: Boolean,
)

data class SessionTelemetrySummary(
    val turns: Int,
    val inputTokens: Int,
    val cachedReadTokens: Int,
    val cachedWriteTokens: Int,
    val outputTokens: Int,
    val thoughtTokens: Int,
    val costUsd: Double,
) {
    val totalPromptTokens: Int get() = inputTokens + cachedReadTokens + cachedWriteTokens
    val cacheHitRate: Double?
        get() = if (totalPromptTokens > 0) cachedReadTokens.toDouble() / totalPromptTokens.toDouble() else null
    val totalTokens: Int get() = totalPromptTokens + outputTokens
}

private const val SLIDING_WINDOW_MS = 2200L
private const val ACTIVE_STREAM_TIMEOUT_MS = 1600L

val ChatStore.liveBytesPerToken: Double
    get() = TelemetryCalibrator.shared.bytesPerToken(
        modelOption?.current?.string ?: modelOption?.currentName,
        agent,
    )

fun ChatStore.resetLiveTelemetry() {
    liveTelemetry.resetForNewTurn()
}

fun ChatStore.recordLiveToolCall() {
    liveTelemetry.hadToolCall = true
}

fun ChatStore.calibrateFromTurnStats(stats: TurnStats, calibrator: TelemetryCalibrator = TelemetryCalibrator.shared) {
    if (liveTelemetry.hadToolCall) return
    val exactOut = stats.outputTokens ?: return
    if (exactOut < 30) return
    calibrator.calibrate(
        model = stats.model ?: modelOption?.current?.string ?: modelOption?.currentName,
        agent = agent,
        observedBytes = liveTelemetry.totalOutputBytes,
        exactOutputTokens = exactOut,
    )
}

fun ChatStore.recordLiveChunk(content: JsonElement?, nowMs: Long = Clock.now()) {
    val text = content["text"].string ?: return
    if (text.isEmpty()) return
    val bytes = text.toByteArray(Charsets.UTF_8).size
    if (bytes <= 0) return

    if (liveTelemetry.firstOutputAtMs == null) liveTelemetry.firstOutputAtMs = nowMs
    val prev = liveTelemetry.lastChunkAtMs
    if (prev != null) {
        if (nowMs - prev > ACTIVE_STREAM_TIMEOUT_MS) {
            liveTelemetry.burstStartedAtMs = nowMs
            liveTelemetry.samples.clear()
        }
    } else {
        liveTelemetry.burstStartedAtMs = nowMs
    }
    liveTelemetry.lastChunkAtMs = nowMs
    liveTelemetry.totalOutputBytes += bytes
    liveTelemetry.samples += LiveTurnTelemetry.Sample(nowMs, bytes)

    val cutoff = nowMs - 3500L
    if (liveTelemetry.samples.size > 128) {
        liveTelemetry.samples.removeAll { it.atMs < cutoff }
    }
}

fun ChatStore.recordUsageUpdate(u: JsonElement) {
    val reportedCost = u["cost"]["amount"].double
    if (reportedCost != null && reportedCost.isFinite() && reportedCost >= 0.0) {
        if (running) {
            val base = liveTelemetry.turnStartCostUsd ?: 0.0
            val delta = if (reportedCost >= base) reportedCost - base else reportedCost
            val cur = liveTelemetry.turnUsage ?: LiveTurnUsage()
            liveTelemetry.turnUsage = cur.copy(costUsd = if (delta > 0.0) delta else cur.costUsd)
        }
        liveTelemetry.lastSessionCostUsd = reportedCost
    }

    if (!running) return
    val tu = u["_meta"]["antigravity"]["turnUsage"]
    if (tu != null && !tu.isJsonNull) {
        val inp = tu["inputTokens"].int ?: 0
        val cr = tu["cachedReadTokens"].int ?: tu["cachedInputTokens"].int ?: 0
        val cw = tu["cachedWriteTokens"].int ?: tu["cacheWriteInputTokens"].int ?: 0
        val out = tu["outputTokens"].int ?: 0
        val thought = tu["thoughtTokens"].int ?: tu["reasoningOutputTokens"].int ?: 0
        if (inp > 0 || cr > 0 || cw > 0 || out > 0) {
            val cur = liveTelemetry.turnUsage ?: LiveTurnUsage()
            liveTelemetry.turnUsage = cur.copy(
                inputTokens = inp,
                cachedReadTokens = cr,
                cachedWriteTokens = cw,
                outputTokens = out,
                thoughtTokens = thought,
                outputBytesAtUpdate = liveTelemetry.totalOutputBytes,
            )
            if (!liveTelemetry.hadToolCall && liveTelemetry.totalOutputBytes >= 140 && out >= 30) {
                TelemetryCalibrator.shared.calibrate(
                    model = modelOption?.current?.string ?: modelOption?.currentName,
                    agent = agent,
                    observedBytes = liveTelemetry.totalOutputBytes,
                    exactOutputTokens = out,
                )
            }
        }
    }
}

val ChatStore.hasActiveToolsOrSubagents: Boolean
    get() {
        if (runningSubagents.isNotEmpty()) return true
        for (i in entries.indices.reversed()) {
            when (val e = entries[i]) {
                is ChatEntry.Message -> if (e.item.role == MessageItem.Role.User) return false
                is ChatEntry.Stats -> return false
                is ChatEntry.Tool -> {
                    val t = e.item
                    if (!t.isStepsTool && (t.status == "in_progress" || t.status == "pending" || t.status.isEmpty())) return true
                }
                else -> {}
            }
        }
        return false
    }

fun ChatStore.liveTokensPerSecond(nowMs: Long = Clock.now()): Double? {
    if (!running) return null
    val last = liveTelemetry.lastChunkAtMs ?: return null
    if (nowMs - last > ACTIVE_STREAM_TIMEOUT_MS) return null

    val cutoff = nowMs - SLIDING_WINDOW_MS
    var windowBytes = 0
    var earliestInWindow: Long? = null
    for (s in liveTelemetry.samples) {
        if (s.atMs >= cutoff) {
            windowBytes += s.bytes
            if (earliestInWindow == null) earliestInWindow = s.atMs
        }
    }
    if (windowBytes <= 0 || earliestInWindow == null) return null

    val burstAnchor = liveTelemetry.burstStartedAtMs ?: earliestInWindow
    val effectiveStart = max(cutoff, min(earliestInWindow, burstAnchor))
    val spanSeconds = (nowMs - effectiveStart) / 1000.0
    if (spanSeconds < 0.35) return null

    val tps = (windowBytes.toDouble() / liveBytesPerToken) / spanSeconds
    val clamped = max(0.1, tps)
    liveTelemetry.lastBurstTps = clamped
    val peak = liveTelemetry.peakTps
    if (peak == null || clamped > peak) liveTelemetry.peakTps = clamped
    return clamped
}

fun ChatStore.liveTelemetrySnapshot(nowMs: Long = Clock.now()): LiveTelemetrySnapshot {
    val instant = liveTokensPerSecond(nowMs)
    val recentChunk = liveTelemetry.lastChunkAtMs?.let { nowMs - it <= ACTIVE_STREAM_TIMEOUT_MS } == true
    val phase = when {
        instant != null || recentChunk -> LiveTelemetryPhase.Streaming
        hasActiveToolsOrSubagents -> LiveTelemetryPhase.Tools
        else -> LiveTelemetryPhase.Thinking
    }

    val shouldPushHistory = liveTelemetry.lastHistorySampleAtMs?.let { nowMs - it >= 220L } ?: true
    if (shouldPushHistory) {
        liveTelemetry.lastHistorySampleAtMs = nowMs
        for (i in 0 until liveTelemetry.history.size - 1) {
            liveTelemetry.history[i] = liveTelemetry.history[i + 1]
        }
        liveTelemetry.history[liveTelemetry.history.size - 1] = instant ?: 0.0
    }

    val scalePeak = max(max(liveTelemetry.peakTps ?: 0.0, liveTelemetry.history.maxOrNull() ?: 0.0), 25.0)
    val bars = liveTelemetry.history.map { v ->
        if (v <= 0.0) 0.14 else min(1.0, max(0.22, v / scalePeak))
    }

    val tu = liveTelemetry.turnUsage
    val bpt = liveBytesPerToken
    val estFromBytes = (liveTelemetry.totalOutputBytes.toDouble() / bpt).roundToInt()
    val outputTokens: Int
    val outputIsEstimated: Boolean
    if (tu != null && tu.outputTokens > 0) {
        val deltaBytes = max(0, liveTelemetry.totalOutputBytes - tu.outputBytesAtUpdate)
        val deltaEst = (deltaBytes.toDouble() / bpt).roundToInt()
        outputTokens = tu.outputTokens + deltaEst
        outputIsEstimated = deltaEst > 0
    } else {
        outputTokens = estFromBytes
        outputIsEstimated = true
    }

    val sess = sessionTelemetry
    val cacheHitRate: Double?
    val cacheFromSession: Boolean
    if (tu?.cacheHitRate != null) {
        cacheHitRate = tu.cacheHitRate
        cacheFromSession = false
    } else if (sess?.cacheHitRate != null) {
        cacheHitRate = sess.cacheHitRate
        cacheFromSession = true
    } else {
        cacheHitRate = null
        cacheFromSession = false
    }

    val elapsed = turnStartedAtMs?.let { max(0.0, (nowMs - it) / 1000.0) } ?: 0.0
    val ttft = run {
        val start = turnStartedAtMs
        val first = liveTelemetry.firstOutputAtMs
        if (start != null && first != null) {
            val d = (first - start) / 1000.0
            if (d >= 0.0) d else null
        } else null
    }

    val costUsd: Double?
    val costIsSessionTotal: Boolean
    if (tu?.costUsd != null && tu.costUsd > 0.0) {
        costUsd = tu.costUsd
        costIsSessionTotal = false
    } else if (sess != null && sess.costUsd > 0.0) {
        costUsd = sess.costUsd
        costIsSessionTotal = true
    } else {
        costUsd = null
        costIsSessionTotal = false
    }

    return LiveTelemetrySnapshot(
        phase = phase,
        instantTps = instant,
        displayTps = instant ?: liveTelemetry.lastBurstTps,
        peakTps = liveTelemetry.peakTps,
        bars = bars,
        outputTokens = outputTokens,
        outputIsEstimated = outputIsEstimated,
        inputTokens = tu?.inputTokens?.takeIf { it > 0 },
        cachedReadTokens = tu?.cachedReadTokens?.takeIf { it > 0 },
        cachedWriteTokens = tu?.cachedWriteTokens?.takeIf { it > 0 },
        cacheHitRate = cacheHitRate,
        cacheFromSession = cacheFromSession,
        elapsedSeconds = elapsed,
        ttftSeconds = ttft,
        costUsd = costUsd,
        costIsSessionTotal = costIsSessionTotal,
    )
}

val ChatStore.latestTurnStats: TurnStats?
    get() {
        for (i in entries.indices.reversed()) {
            val e = entries[i]
            if (e is ChatEntry.Stats) return e.item
        }
        return null
    }

val ChatStore.sessionTelemetry: SessionTelemetrySummary?
    get() {
        var turns = 0
        var inp = 0
        var cr = 0
        var cw = 0
        var out = 0
        var thought = 0
        var cost = 0.0
        for (e in entries) {
            if (e !is ChatEntry.Stats) continue
            val s = e.item
            turns += 1
            inp += s.inputTokens ?: 0
            cr += s.cachedTokens ?: 0
            cw += s.cachedWriteTokens ?: 0
            out += s.outputTokens ?: 0
            thought += s.thoughtTokens ?: 0
            cost += s.costUsd ?: 0.0
        }
        if (turns <= 0) return null
        return SessionTelemetrySummary(turns, inp, cr, cw, out, thought, cost)
    }
