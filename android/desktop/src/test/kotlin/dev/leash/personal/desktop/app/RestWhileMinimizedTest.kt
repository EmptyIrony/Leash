package dev.leash.personal.desktop.app

import javax.swing.JPanel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RestWhileMinimizedTest {
    private var asked = 0
    private val field = object : JPanel() {
        override fun requestFocusInWindow(): Boolean { asked++; return true }
    }
    private val content = JPanel().apply { add(field) }
    private val rest = MinimizedRest(content) { field }

    @Test fun aMinimizedWindowHidesItsContentAndGivesTheKeyboardBack() {
        // not before the window has let go of the keyboard
        rest.minimized(true, hasKeyboard = true)
        assertTrue(content.isVisible)
        rest.minimized(true, hasKeyboard = false)
        assertFalse(content.isVisible)
        rest.minimized(true, hasKeyboard = false)
        assertEquals(0, asked)
        rest.minimized(false, hasKeyboard = false)
        assertTrue(content.isVisible)
        assertEquals(1, asked)
    }

    @Test fun maximizingAShownWindowChangesNothing() {
        rest.minimized(false, hasKeyboard = true)
        assertTrue(content.isVisible)
        assertEquals(0, asked)
    }
}
