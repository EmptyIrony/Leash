package dev.leash.personal.desktop.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The command table behind the menu bar and the quick switcher. */
class ShellCommandTest {
    @Test fun noTwoCommandsShareAShortcut() {
        val taken = ShellCommand.entries.filter { it.key != null }.groupBy { Triple(it.key, it.shift, it.alt) }
        val clashes = taken.filterValues { it.size > 1 }
        assertTrue("shortcuts used twice: $clashes", clashes.isEmpty())
    }

    @Test fun shortcutsAreWrittenTheWindowsWay() {
        assertEquals("Ctrl+K", ShellCommand.QuickJump.shortcutLabel)
        assertEquals("Ctrl+Shift+E", ShellCommand.ParallelRace.shortcutLabel)
        assertEquals("Ctrl+Alt+N", ShellCommand.NewSchedule.shortcutLabel)
        assertEquals(null, ShellCommand.Home.shortcutLabel)
        for (c in ShellCommand.entries) c.shortcutLabel?.let { assertTrue("$c: $it", it.startsWith("Ctrl+") && "⌘" !in it) }
    }

    @Test fun quitIsCtrlQAndQuotaTakesShift() {
        assertEquals("Ctrl+Q", ShellCommand.Quit.shortcutLabel)
        assertEquals("Ctrl+Shift+Q", ShellCommand.Quota.shortcutLabel)
        assertTrue(ShellCommand.entries.all { (it.key == null) == (it.shortcut == null) })
    }
}
