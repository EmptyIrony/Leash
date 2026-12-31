package dev.leash.personal.desktop.app

import androidx.compose.ui.input.key.Key
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The command table behind the window's shortcuts, the "…" menu and the quick switcher. */
class ShellCommandTest {
    /** Every command with a shortcut, as (key, Shift); Ctrl is always held. */
    private val shortcuts = ShellCommand.entries.mapNotNull { c -> c.key?.let { c to (it to c.shift) } }

    @Test fun noTwoCommandsShareAShortcut() {
        val clashes = shortcuts.groupBy({ it.second }, { it.first }).filterValues { it.size > 1 }
        assertTrue("shortcuts used twice: $clashes", clashes.isEmpty())
    }

    /**
     * Ctrl+Alt is AltGr on Windows: on Polish, German, French… layouts it types letters into the composer. The table has no
     * Alt flag; this keeps it that way.
     */
    @Test fun noShortcutHoldsAlt() {
        for (c in ShellCommand.entries) assertFalse("$c: ${c.shortcutLabel}", "Alt" in c.shortcutLabel.orEmpty())
    }

    /**
     * Keys that already mean something while typing (text editing, the composer's own keys, the Debrief's Ctrl+C / Ctrl+S
     * with or without Shift), that type a control character (Ctrl+H / I / J / M), or that Windows keeps for itself
     * (Ctrl+Shift+0 switches keyboard layouts; Microsoft Pinyin, an IME, takes Ctrl+Shift+F for simplified/traditional).
     */
    @Test fun noShortcutTakesAKeyThatTypingOrWindowsUses() {
        val taken = buildList {
            for (key in listOf(Key.A, Key.C, Key.V, Key.X, Key.Z, Key.Y, Key.H, Key.I, Key.J, Key.M, Key.S, Key.Enter, Key.Spacebar,
                Key.Period, Key.Backspace, Key.Delete, Key.Insert, Key.MoveHome, Key.MoveEnd, Key.DirectionLeft, Key.DirectionRight,
                Key.DirectionUp, Key.DirectionDown)) add(key to false)
            for (key in listOf(Key.Z, Key.V, Key.C, Key.S, Key.Zero, Key.F, Key.Enter, Key.DirectionLeft, Key.DirectionRight, Key.MoveHome,
                Key.MoveEnd)) add(key to true)
        }
        for ((c, s) in shortcuts) assertFalse("$c: ${c.shortcutLabel}", s in taken)
    }

    @Test fun shortcutsAreWrittenTheWindowsWay() {
        assertEquals("Ctrl+K", ShellCommand.QuickJump.shortcutLabel)
        assertEquals("Ctrl+Shift+E", ShellCommand.ParallelRace.shortcutLabel)
        assertEquals("Ctrl+B", ShellCommand.ToggleSidebar.shortcutLabel)
        assertEquals("Ctrl+Shift+B", ShellCommand.ToggleInspector.shortcutLabel)
        assertEquals(null, ShellCommand.Home.shortcutLabel)
        for (c in ShellCommand.entries) c.shortcutLabel?.let { assertTrue("$c: $it", it.startsWith("Ctrl+") && "⌘" !in it) }
    }

    @Test fun quitIsCtrlQAndQuotaTakesShift() {
        assertEquals("Ctrl+Q", ShellCommand.Quit.shortcutLabel)
        assertEquals("Ctrl+Shift+Q", ShellCommand.Quota.shortcutLabel)
        assertTrue(ShellCommand.entries.all { (it.key == null) == (it.shortcut == null) })
    }

    @Test fun aKeyFindsItsCommandWithCtrlAndNeverWithAlt() {
        assertEquals(ShellCommand.BrowseFiles, ShellCommand.forShortcut(Key.P, ctrl = true, shift = false, alt = false))
        assertEquals(ShellCommand.ToggleInspector, ShellCommand.forShortcut(Key.B, ctrl = true, shift = true, alt = false))
        assertEquals(null, ShellCommand.forShortcut(Key.P, ctrl = true, shift = true, alt = false))
        assertEquals(null, ShellCommand.forShortcut(Key.P, ctrl = false, shift = false, alt = false))
        // AltGr arrives as Ctrl+Alt
        assertEquals(null, ShellCommand.forShortcut(Key.P, ctrl = true, shift = false, alt = true))
        for (c in ShellCommand.entries) c.key?.let { assertEquals(c, ShellCommand.forShortcut(it, ctrl = true, shift = c.shift, alt = false)) }
    }
}
