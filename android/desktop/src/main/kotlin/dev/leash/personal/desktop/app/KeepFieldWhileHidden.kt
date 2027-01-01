package dev.leash.personal.desktop.app

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import java.awt.Component
import java.awt.Container
import java.awt.event.FocusEvent
import java.awt.event.FocusListener
import javax.swing.JFrame

/**
 * A window closed into the tray while it has the keyboard has lost it for good, as AWT tells it, where a minimized one only
 * lends it: Compose then forgets which field had it. Here it is not told, so the field has the keyboard again when the window
 * is shown and gets it, as after minimizing. Nothing is given the keyboard, so none is taken from another field or a sheet.
 */
@Composable
fun KeepFieldWhileHidden(window: JFrame) {
    DisposableEffect(window) {
        val kept = listening(window.contentPane).flatMap { c -> c.focusListeners.map { Triple(c, it, WhileShown(window, it)) } }
        for ((component, real, ours) in kept) {
            component.removeFocusListener(real)
            component.addFocusListener(ours)
        }
        onDispose {
            for ((component, real, ours) in kept) {
                component.removeFocusListener(ours)
                component.addFocusListener(real)
            }
        }
    }
}

/** Tells [real] what happens to the keyboard, but not that the window lost it by being hidden. */
private class WhileShown(private val window: JFrame, private val real: FocusListener) : FocusListener {
    override fun focusGained(e: FocusEvent) = real.focusGained(e)
    override fun focusLost(e: FocusEvent) {
        if (window.isVisible) real.focusLost(e)
    }
}

/** The components of the content that are told about the keyboard. */
private fun listening(c: Component): List<Component> =
    (if (c.focusListeners.isNotEmpty()) listOf(c) else emptyList()) + (c as? Container)?.components.orEmpty().flatMap(::listening)
