package dev.leash.personal.desktop.app

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.awt.ComposeWindow
import androidx.compose.ui.awt.SwingWindow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.window.launchApplication
import dev.leash.personal.desktop.soak.findComponent
import java.awt.Component
import java.awt.DefaultKeyboardFocusManager
import java.awt.KeyboardFocusManager
import java.awt.Toolkit
import java.awt.Window
import java.awt.event.FocusEvent
import java.awt.event.KeyEvent
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assume.assumeFalse
import org.junit.Test

/** A real window, far off the screen. It never takes the keyboard: that it has it is only said to AWT, in this process. */
class KeepFieldWhileHiddenTest {
    private class Keyboard : DefaultKeyboardFocusManager() {
        fun give(to: Component) {
            setGlobalPermanentFocusOwner(to)
            setGlobalFocusOwner(to)
        }

        /**
         * Hiding a window that has the keyboard comes here. Windows says that none has it, so the event that
         * sun.awt.KeyboardFocusManagerPeerImpl would send is sent here.
         */
        override fun clearGlobalFocusOwner() {
            val owner = focusOwner ?: return
            super.clearGlobalFocusOwner()
            Toolkit.getDefaultToolkit().systemEventQueue.postEvent(
                FocusEvent(owner, FocusEvent.FOCUS_LOST, false, null, FocusEvent.Cause.CLEAR_GLOBAL_FOCUS_OWNER),
            )
        }

        fun takeAway() {
            setGlobalFocusOwner(null)
            setGlobalPermanentFocusOwner(null)
        }
    }

    private val keyboard = Keyboard()
    private val window = arrayOfNulls<ComposeWindow>(1)
    private val frame get() = window[0]!!
    /** What takes the keys of the whole content. */
    private val content by lazy { findComponent(frame) { it.focusListeners.isNotEmpty() }!! }
    private val fields = List(2) { FocusRequester() }
    private val texts = List(2) { mutableStateOf("") }
    private var focused: Int? = null
    private var visible by mutableStateOf(true)

    private suspend fun until(what: () -> Boolean) = withTimeout(10_000) { while (!what()) delay(10) }

    private fun inWindow(test: suspend () -> Unit) {
        assumeFalse(java.awt.GraphicsEnvironment.isHeadless())
        val before = KeyboardFocusManager.getCurrentKeyboardFocusManager()
        runBlocking(Dispatchers.Swing) {
            KeyboardFocusManager.setCurrentKeyboardFocusManager(keyboard)
            val app = launchApplication {
                SwingWindow(
                    visible = visible,
                    create = {
                        ComposeWindow().apply {
                            type = Window.Type.UTILITY
                            focusableWindowState = false   // whatever asks for it: the user of this PC keeps the keyboard
                            setBounds(-6000, 100, 300, 200)
                            window[0] = this
                        }
                    },
                    dispose = { it.dispose() },
                ) {
                    KeepFieldWhileHidden(frame)
                    Column {
                        for (i in fields.indices) {
                            BasicTextField(
                                texts[i].value, { texts[i].value = it },
                                Modifier.focusRequester(fields[i]).onFocusChanged { if (it.isFocused) focused = i else if (focused == i) focused = null },
                            )
                        }
                    }
                }
            }
            try {
                until { window[0]?.isShowing == true && runCatching { fields[1].requestFocus() }.isSuccess && focused == 1 }
                keyboard.give(content)
                test()
            } finally {
                keyboard.takeAway()
                app.cancel()
                frame.dispose()
                KeyboardFocusManager.setCurrentKeyboardFocusManager(before)
            }
        }
    }

    private suspend fun hide() {
        visible = false
        until { !frame.isVisible && keyboard.focusOwner == null }
    }

    /** Shows it again and says it has the keyboard, as Windows does; then a key. */
    private suspend fun showAndType(c: Char) {
        visible = true
        until { frame.isShowing }
        keyboard.give(content)
        for (l in content.focusListeners) l.focusGained(FocusEvent(content, FocusEvent.FOCUS_GAINED, false, null, FocusEvent.Cause.ACTIVATION))
        delay(100)
        for (l in content.keyListeners) l.keyTyped(KeyEvent(content, KeyEvent.KEY_TYPED, System.currentTimeMillis(), 0, KeyEvent.VK_UNDEFINED, c))
        delay(100)
    }

    @Test fun theFieldThatHadTheKeyboardHasItAgainAfterTheTray() = inWindow {
        for ((n, field) in listOf(1, 0, 0).withIndex()) {
            fields[field].requestFocus()
            until { focused == field }
            val text = texts[field].value
            hide()
            showAndType('a' + n)
            assertEquals(field, focused)
            assertEquals(text + ('a' + n), texts[field].value)
        }
        assertEquals(listOf("bc", "a"), texts.map { it.value })
    }

    // the window is there, and its content has lost the keyboard for good: to no field, as before
    @Test fun inAWindowThatIsShownTheFieldLosesIt() = inWindow {
        keyboard.clearGlobalFocusOwner()
        until { keyboard.focusOwner == null }
        delay(100)
        assertNull(focused)
    }
}
