package dev.leash.personal.ui.markdown

import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Backlog-smoothed streaming reveal pacer (ported from iOS `StreamPacer.swift`).
 * Keeps character reveal flowing evenly across uneven network token bursts, drains smoothly when a stream ends,
 * and supports instant settle on reattach or reduced motion.
 */
class StreamPacer(
    private val coastCharsPerSec: Double = 92.0,
    private val maxCharsPerSec: Double = 460.0,
    private val drainTargetSec: Double = 0.28,
    private val edgeWidth: Double = 10.0,
) {
    /** Fractional reveal frontier in characters. */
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

    /** Number of visible characters (at least 0, at most [target]). */
    val shownCount: Int
        get() = min(target, max(0, ceil(front).toInt()))

    /** True once the reveal front + soft-edge tail have completely settled past [target]. */
    val isSettled: Boolean
        get() = !streaming && front >= target.toDouble() + edgeWidth

    fun seedSettled(length: Int, live: Boolean) {
        target = length.coerceAtLeast(0)
        streaming = live
        front = target.toDouble() + edgeWidth
        lastFrameSec = -1.0
    }

    fun startEntrance(length: Int) {
        target = length.coerceAtLeast(0)
        streaming = false
        front = 0.0
        smoothedRate = max(coastCharsPerSec, target / 0.45)
        lastFrameSec = -1.0
    }

    fun updateTarget(length: Int, live: Boolean, reducedMotion: Boolean) {
        val next = length.coerceAtLeast(0)
        if (next < target) {
            front = min(front, next.toDouble())
        }
        target = next
        streaming = live
        if (reducedMotion) {
            front = target.toDouble() + edgeWidth
        }
    }

    /** Advances [front] for one display frame; returns true while animation should keep ticking. */
    fun tick(nowSec: Double, reducedMotion: Boolean): Boolean {
        if (reducedMotion) {
            front = target.toDouble() + edgeWidth
            return false
        }
        if (lastFrameSec < 0.0) {
            lastFrameSec = nowSec
            return !isSettled
        }
        val dt = (nowSec - lastFrameSec).coerceIn(0.0, 0.05)
        lastFrameSec = nowSec
        val goal = if (streaming) target.toDouble() else target.toDouble() + edgeWidth
        val backlog = (goal - front).coerceAtLeast(0.0)
        if (backlog <= 0.001) {
            front = goal
            return streaming
        }
        val desiredRate = if (!streaming) {
            max(coastCharsPerSec * 1.4, backlog / drainTargetSec)
        } else {
            val catchup = backlog / 0.32
            min(maxCharsPerSec, max(coastCharsPerSec, catchup))
        }
        smoothedRate += (desiredRate - smoothedRate) * min(1.0, dt * 10.0)
        front = min(goal, front + smoothedRate * dt)
        return !isSettled
    }

    /** Soft-edge opacity in [0, 1] for a character at [globalCharIndex]. */
    fun alphaForChar(globalCharIndex: Int): Float {
        val dist = front - globalCharIndex.toDouble()
        if (dist <= 0.0) return 0f
        if (dist >= edgeWidth) return 1f
        return (dist / edgeWidth).toFloat().coerceIn(0f, 1f)
    }

    /** Soft-edge accent tint factor in [0, 1] (brightest right at the frontier, fading to 0 once settled). */
    fun tintWeightForChar(globalCharIndex: Int): Float {
        val dist = front - globalCharIndex.toDouble()
        val span = edgeWidth * 1.8
        if (dist <= 0.0 || dist >= span) return 0f
        val u = (dist / span).coerceIn(0.0, 1.0)
        return (0.42 * (1.0 - u * u)).toFloat()
    }
}
