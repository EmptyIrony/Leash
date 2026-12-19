package dev.leash.personal.ui.design

import androidx.compose.runtime.Composable
import dev.leash.personal.core.Haptic

/** A desktop has no haptic engine to play on. */
private object NoHaptics : HapticsPlayer {
    override fun touch(h: Haptic) {}
    override fun toggle(on: Boolean) {}
    override fun impact(intensity: Float) {}
    override fun event(h: Haptic) {}
}

@Composable
actual fun rememberHaptics(): HapticsPlayer = NoHaptics
