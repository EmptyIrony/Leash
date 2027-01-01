package dev.leash.personal.desktop.notify

import java.awt.Frame
import java.awt.Window
import javax.swing.Timer

/**
 * Brings [window] before the others with the keyboard. It may still be coming back from the tray or the taskbar, so this
 * keeps at it for half a second. Windows lets a program take the front only right after input meant for it; where it
 * refuses, being on top of all for a moment still leaves the window in sight.
 */
internal fun bringToFront(window: Window) {
    var tries = 0
    var asked = false
    val timer = Timer(RETRY_MS, null)
    timer.addActionListener {
        val shown = window.isShowing && (window as? Frame)?.state != Frame.ICONIFIED
        if ((shown && window.isActive) || ++tries > MAX_TRIES) {
            timer.stop()
        } else if (shown) {
            if (asked && !window.isAlwaysOnTop) {
                window.isAlwaysOnTop = true
                window.isAlwaysOnTop = false
            }
            window.toFront()
            // not the window itself: that would take the keyboard from the field that had it
            (window.mostRecentFocusOwner ?: window).requestFocus()
            asked = true
        }
    }
    timer.initialDelay = 0
    timer.start()
}

private const val RETRY_MS = 50
private const val MAX_TRIES = 10
