package dev.leash.personal.ui.markdown

import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Backlog-smoothed streaming reveal pacer (ported from iOS `StreamPacer.swift`).
 * Keeps character reveal flowing evenly across uneven network token bursts, settles the trailing
 * soft edge even during mid-turn pauses while [streaming] is true, resumes smoothly from the end
 * without re-dimming already-settled text, drains quickly when a stream ends, and supports instant
 * settle on reattach or reduced motion.
 */
class StreamPacer(
    private val coastCharsPerSec: Double = 92.0,
    private val maxCharsPerSec: Double = 460.0,
    private val drainTargetSec: Double = 0.28,
    val edgeWidth: Double = 10.0,
) {
    /** Total distance behind the front before both opacity and accent tint settle completely. */
    val settleSpan: Double
        get() = edgeWidth * TINT_SPAN_MULTIPLIER

    /** Fractional reveal frontier in characters, always in [0, target]. */
    var front: Double = 0.0
        private set

    /** Total available characters from the stream. */
    var target: Int = 0
        private set

    /** Whether the upstream stream is still delivering chunks. */
    var streaming: Boolean = false
        private set

    private var lastFrameSec: Double = -1.0
    private var smoothedRate: Double = coastCharsPerSec

    /** All characters at indices `< settledThrough` are permanently settled (full opacity, no tint). */
    private var settledThrough: Int = 0

    /**
     * Effective settle distance for each visible, not-yet-settled character in `[settledThrough, shownCount)`.
     * Strictly decreasing from oldest to newest, so settled characters retire from the front in O(1).
     */
    private val activeDist = ArrayDeque<Double>()

    /** Number of visible characters (at least 0, at most [target]). */
    val shownCount: Int
        get() = min(target, max(0, ceil(front).toInt()))

    /** Number of trailing visible characters still animating their soft edge. */
    val activeEdgeCount: Int
        get() = activeDist.size

    /** True once every character up to [target] is visible and its soft-edge opacity and tint have settled. */
    val isSettled: Boolean
        get() = shownCount >= target && activeDist.isEmpty()

    fun seedSettled(length: Int, live: Boolean) {
        val next = length.coerceAtLeast(0)
        target = next
        streaming = live
        front = next.toDouble()
        settledThrough = next
        activeDist.clear()
        smoothedRate = coastCharsPerSec
        lastFrameSec = -1.0
    }

    fun startEntrance(length: Int) {
        target = length.coerceAtLeast(0)
        streaming = false
        front = 0.0
        settledThrough = 0
        activeDist.clear()
        smoothedRate = max(coastCharsPerSec, target / 0.45)
        lastFrameSec = -1.0
    }

    fun updateTarget(length: Int, live: Boolean, reducedMotion: Boolean) {
        val next = length.coerceAtLeast(0)
        if (reducedMotion) {
            seedSettled(next, live)
            return
        }
        if (next < target) {
            front = min(front, next.toDouble())
            val clampedShown = min(next, max(0, ceil(front).toInt()))
            if (settledThrough > clampedShown) {
                settledThrough = clampedShown
            }
            val keep = (clampedShown - settledThrough).coerceAtLeast(0)
            while (activeDist.size > keep) {
                activeDist.removeLast()
            }
        }
        target = next
        streaming = live
    }

    /** Advances [front] and active soft-edge distances for one display frame; returns true while animation should keep ticking. */
    fun tick(nowSec: Double, reducedMotion: Boolean): Boolean {
        if (reducedMotion) {
            seedSettled(target, streaming)
            return false
        }
        if (isSettled) {
            lastFrameSec = -1.0
            smoothedRate = coastCharsPerSec
            return false
        }
        if (lastFrameSec < 0.0) {
            lastFrameSec = nowSec
            return true
        }
        val dt = (nowSec - lastFrameSec).coerceIn(0.0, 0.05)
        lastFrameSec = nowSec

        val prevShown = shownCount
        val revealBacklog = (target.toDouble() - front).coerceAtLeast(0.0)
        if (revealBacklog <= 0.001) {
            front = target.toDouble()
        } else {
            val desiredRate = if (!streaming) {
                max(coastCharsPerSec * 1.4, (revealBacklog + settleSpan) / drainTargetSec)
            } else {
                val catchup = revealBacklog / 0.32
                min(maxCharsPerSec, max(coastCharsPerSec, catchup))
            }
            smoothedRate += (desiredRate - smoothedRate) * min(1.0, dt * 10.0)
            front = min(target.toDouble(), front + smoothedRate * dt)
        }

        val newShown = shownCount
        val minSettleRate = settleSpan / drainTargetSec
        val settleRate = if (!streaming) {
            max(coastCharsPerSec * 1.4, minSettleRate)
        } else {
            max(coastCharsPerSec, minSettleRate)
        }

        for (k in activeDist.indices) {
            val charIndex = settledThrough + k
            val aged = activeDist[k] + settleRate * dt
            val byFront = (front - charIndex.toDouble()).coerceAtLeast(0.0)
            activeDist[k] = max(aged, byFront)
        }

        for (charIndex in prevShown until newShown) {
            activeDist.addLast((front - charIndex.toDouble()).coerceAtLeast(0.0))
        }

        while (activeDist.isNotEmpty() && activeDist.first() >= settleSpan) {
            activeDist.removeFirst()
            settledThrough++
        }

        if (isSettled) {
            lastFrameSec = -1.0
            smoothedRate = coastCharsPerSec
            return false
        }
        return true
    }

    private fun effectiveDistance(globalCharIndex: Int): Double {
        if (globalCharIndex < settledThrough) return Double.POSITIVE_INFINITY
        val offset = globalCharIndex - settledThrough
        if (offset >= activeDist.size) return 0.0
        return activeDist[offset]
    }

    /** Soft-edge opacity in [0, 1] for a character at [globalCharIndex]. */
    fun alphaForChar(globalCharIndex: Int): Float {
        val dist = effectiveDistance(globalCharIndex)
        if (dist <= 0.0) return 0f
        if (dist >= edgeWidth) return 1f
        return (dist / edgeWidth).toFloat().coerceIn(0f, 1f)
    }

    /** Soft-edge accent tint factor in [0, 1] (brightest right at the frontier, fading to 0 once settled). */
    fun tintWeightForChar(globalCharIndex: Int): Float {
        val dist = effectiveDistance(globalCharIndex)
        val span = settleSpan
        if (dist <= 0.0 || dist >= span) return 0f
        val u = (dist / span).coerceIn(0.0, 1.0)
        return (0.42 * (1.0 - u * u)).toFloat()
    }

    private companion object {
        const val TINT_SPAN_MULTIPLIER = 1.8
    }
}
