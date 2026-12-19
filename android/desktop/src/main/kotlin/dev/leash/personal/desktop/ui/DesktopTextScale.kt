package dev.leash.personal.desktop.ui

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import dev.leash.personal.desktop.app.DesktopPrefs

/**
 * The View menu's text zoom (Ctrl+= / Ctrl+- / Ctrl+0, ios MacTextScale): whole sp added to reading text, -1…3, remembered.
 * Reading text reads [step] (through [DeskType.readingSize]), so a change redraws it.
 */
class DesktopTextScale(private val prefs: DesktopPrefs = DesktopPrefs(null)) {
    var step by mutableIntStateOf((prefs.int(DesktopPrefs.TEXT_ZOOM) ?: 0).coerceIn(RANGE))
        private set

    fun zoomIn() = set(step + 1)
    fun zoomOut() = set(step - 1)
    fun reset() = set(0)

    private fun set(value: Int) {
        val clamped = value.coerceIn(RANGE)
        if (clamped == step) return
        step = clamped
        prefs.set(DesktopPrefs.TEXT_ZOOM, clamped)
    }

    companion object {
        val RANGE = -1..3
    }
}

val LocalTextScale = staticCompositionLocalOf { DesktopTextScale() }
