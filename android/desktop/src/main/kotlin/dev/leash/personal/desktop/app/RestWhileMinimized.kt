package dev.leash.personal.desktop.app

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import java.awt.Component
import java.awt.Frame
import java.awt.event.ComponentAdapter
import java.awt.event.ComponentEvent
import java.awt.event.WindowAdapter
import java.awt.event.WindowEvent
import javax.swing.JFrame
import javax.swing.Timer

/**
 * Windows lets a minimized window go on drawing: whatever moves in it would be drawn for nobody, at the full frame rate.
 * Its content counts as hidden meanwhile, like that of a window in the tray: animations stand still and go on from there.
 */
@Composable
fun RestWhileMinimized(window: JFrame) {
    DisposableEffect(window) {
        val rest = MinimizedRest(window.contentPane, window::getMostRecentFocusOwner)
        fun look(hasKeyboard: Boolean) = rest.minimized(window.extendedState and Frame.ICONIFIED != 0, hasKeyboard)
        // Windows says the keyboard is gone right after; a window that only believed to have it never hears that
        val late = Timer(KEYBOARD_WAIT_MS) { look(false) }.apply { isRepeats = false }
        val listener = object : WindowAdapter() {
            override fun windowStateChanged(e: WindowEvent) { look(window.isFocused); late.restart() }
            override fun windowLostFocus(e: WindowEvent) = look(false)
        }
        // closed into the tray while minimized and shown again: no change of the state is told then
        val shown = object : ComponentAdapter() {
            override fun componentShown(e: ComponentEvent) = look(window.isFocused)
        }
        window.addWindowStateListener(listener)
        window.addWindowFocusListener(listener)
        window.addComponentListener(shown)
        onDispose {
            late.stop()
            window.removeWindowStateListener(listener)
            window.removeWindowFocusListener(listener)
            window.removeComponentListener(shown)
        }
    }
}

private const val KEYBOARD_WAIT_MS = 500

internal class MinimizedRest(private val content: Component, private val focusOwner: () -> Component?) {
    /** What had the keyboard: the window forgets it with the content hidden. */
    private var focused: Component? = null

    /** While the window still has the keyboard this waits: hidden then, Compose would forget which field had it. */
    fun minimized(on: Boolean, hasKeyboard: Boolean) {
        if (on != content.isVisible || (on && hasKeyboard)) return
        if (on) focused = focusOwner()
        content.isVisible = !on
        if (!on) {
            focused?.requestFocusInWindow()
            focused = null
        }
    }
}
