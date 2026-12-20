package dev.leash.personal.desktop.ambient

import dev.leash.personal.desktop.app.DesktopPrefs
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The floating pill's rules without a window (ios MacAmbientPillController), and the presence decision (ios DeskPresence). */
class AmbientPillTest {
    @Test fun autoShowsOnlyWithActivityAndTheMainWindowAway() {
        assertFalse("nothing happening", DesktopAmbientPill.shouldShow(enabled = true, alwaysShow = false, activity = false, mainWindowActive = false))
        assertFalse("the window shows it already", DesktopAmbientPill.shouldShow(true, false, activity = true, mainWindowActive = true))
        assertTrue(DesktopAmbientPill.shouldShow(true, false, activity = true, mainWindowActive = false))
        assertTrue("pinned", DesktopAmbientPill.shouldShow(true, alwaysShow = true, activity = false, mainWindowActive = true))
        assertFalse("off", DesktopAmbientPill.shouldShow(enabled = false, alwaysShow = true, activity = true, mainWindowActive = false))
    }

    @Test fun togglePinnedTurnsADisabledPillOnPinnedAndRemembers() {
        val file = Files.createTempDirectory("pill").resolve("desktop.json")
        val pill = DesktopAmbientPill(DesktopPrefs(file))
        assertTrue("on by default", pill.isEnabled)
        assertFalse(pill.alwaysShow)
        pill.isEnabled = false
        assertTrue(pill.togglePinned())
        assertTrue(pill.isEnabled)
        assertTrue(pill.alwaysShow)
        val again = DesktopAmbientPill(DesktopPrefs(file))
        assertTrue(again.isEnabled)
        assertTrue(again.alwaysShow)
        assertFalse(again.togglePinned())
        assertFalse(DesktopAmbientPill(DesktopPrefs(file)).alwaysShow)
    }

    @Test fun panelSizesFollowTheMac() {
        assertEquals(264 to 54, DesktopAmbientPill.panelSize(expanded = false, pending = true))
        assertEquals(364 to 138, DesktopAmbientPill.panelSize(expanded = true, pending = false))
        assertEquals(364 to 178, DesktopAmbientPill.panelSize(expanded = true, pending = true))
    }

    /** On Windows the three calls bind and answer (a mis-bound function would read as "present" silently). */
    @Test fun presenceSignalsAnswerOnWindows() {
        if (!DeskPresence.isWindows) return
        assertNotNull(DeskPresence.signals())
    }

    @Test fun presenceChecksLockThenUserThenScreenSaver() {
        assertNull(DeskPresence.decide(DeskPresence.Signals(locked = false, sessionConnected = true, screenSaverRunning = false)))
        assertEquals(DeskPresence.Away.Locked, DeskPresence.decide(DeskPresence.Signals(locked = true, sessionConnected = false, screenSaverRunning = true)))
        assertEquals(DeskPresence.Away.AnotherUser, DeskPresence.decide(DeskPresence.Signals(locked = false, sessionConnected = false, screenSaverRunning = true)))
        assertEquals(DeskPresence.Away.ScreenSaver, DeskPresence.decide(DeskPresence.Signals(locked = false, sessionConnected = true, screenSaverRunning = true)))
    }
}
