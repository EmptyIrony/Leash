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
        rest.minimized(true)
        assertFalse(content.isVisible)
        rest.minimized(true)
        assertEquals(0, asked)
        rest.minimized(false)
        assertTrue(content.isVisible)
        assertEquals(1, asked)
    }

    @Test fun maximizingAShownWindowChangesNothing() {
        rest.minimized(false)
        assertTrue(content.isVisible)
        assertEquals(0, asked)
    }
}
