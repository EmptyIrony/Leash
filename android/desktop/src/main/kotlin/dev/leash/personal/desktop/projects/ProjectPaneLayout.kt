package dev.leash.personal.desktop.projects

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Width rules for the Windows project side pane, matching `ios/LeashMac/Projects/MacProjectLayout.swift`.
 * Windows has no stacked layout, so in a workspace narrower than 760 dp the pane stays at [PANE_MIN] (300 dp).
 */
internal object ProjectPaneLayout {
    const val PANE_DEFAULT = 360f
    const val PANE_MIN = 300f
    const val PANE_MAX = 560f
    const val COORDINATOR_MIN = 460f

    /**
     * Clamps [target] to [[PANE_MIN], [PANE_MAX]] while leaving at least [COORDINATOR_MIN] for the coordinator.
     * In a workspace narrower than `COORDINATOR_MIN + PANE_MIN` (760 dp), keeps the pane at [PANE_MIN].
     */
    fun clampedPaneWidth(target: Float, available: Float): Float {
        val ceiling = min(PANE_MAX, max(0f, available - COORDINATOR_MIN))
        val effectiveCeiling = max(PANE_MIN, ceiling)
        return min(max(target, PANE_MIN), effectiveCeiling).roundToInt().toFloat()
    }

    /** Resolved pane width for [available] workspace dp given an optional saved [preferred] width (null = [PANE_DEFAULT]). */
    fun resolvedPaneWidth(preferred: Float?, available: Float): Float =
        clampedPaneWidth(preferred ?: PANE_DEFAULT, available)

    /**
     * Pane width while dragging the divider horizontally by cumulative [dragDeltaDp] (negative drags left and widens
     * the pane), starting from [dragStartWidth] (the displayed, already-clamped width when the drag began).
     */
    fun draggedPaneWidth(dragStartWidth: Float, dragDeltaDp: Float, available: Float): Float =
        clampedPaneWidth(dragStartWidth - dragDeltaDp, available)
}
