package dev.leash.personal.ui.design

import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import dev.leash.personal.core.Haptic

/** The app's Haptics setting (Settings > Haptics); the system setting applies on top. */
val LocalHapticsEnabled = staticCompositionLocalOf { true }

/**
 * Plays Leash haptics (DESIGN.md §9); every call is a no-op when haptics are off ([LocalHapticsEnabled]) or the platform has
 * none (the desktop).
 */
interface HapticsPlayer {
    /** The user just did something. */
    fun touch(h: Haptic)
    fun toggle(on: Boolean)
    fun impact(intensity: Float)
    /** The agent just did something (needs you, long task finished, async failure). */
    fun event(h: Haptic)
}

/** The haptics of the current window: the view's on Android, none on the desktop. */
@Composable
expect fun rememberHaptics(): HapticsPlayer
