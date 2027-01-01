package dev.leash.personal.desktop.app

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import java.awt.Component
import java.awt.Frame
import java.awt.event.WindowStateListener
import javax.swing.JFrame

/**
 * Windows lets a minimized window go on drawing: whatever moves in it would be drawn for nobody, at the full frame rate.
 * Its content counts as hidden meanwhile, like that of a window in the tray: animations stand still and go on from there.
 */
@Composable
fun RestWhileMinimized(window: JFrame) {
    DisposableEffect(window) {
        val rest = MinimizedRest(window.contentPane, window::getMostRecentFocusOwner)
        val listener = WindowStateListener { rest.minimized(it.newState and Frame.ICONIFIED != 0) }
        window.addWindowStateListener(listener)
        onDispose { window.removeWindowStateListener(listener) }
    }
}

internal class MinimizedRest(private val content: Component, private val focusOwner: () -> Component?) {
    /** What had the keyboard: the window forgets it with the content hidden. */
    private var focused: Component? = null

    fun minimized(on: Boolean) {
        if (on != content.isVisible) return
        if (on) focused = focusOwner()
        content.isVisible = !on
        if (!on) {
            focused?.requestFocusInWindow()
            focused = null
        }
    }
}
