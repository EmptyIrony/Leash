package dev.leash.personal.desktop.ambient

import dev.leash.personal.desktop.app.DesktopPrefs
import java.nio.file.Files
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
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

    /** On Windows the calls bind and answer (a mis-bound function would read as "present" silently). */
    @Test fun presenceSignalsAnswerOnWindows() {
        if (!DeskPresence.isWindows) return
        assertNotNull(DeskPresence.signals())
    }

    /** Windows answers the display registration at once with the state as it is now (PowerSettingRegisterNotification). */
    @Test fun theDisplayStateArrivesOnRegistrationOnWindows() {
        if (!DeskPresence.isWindows) return
        val first = ArrayBlockingQueue<Int>(4)
        val watch = DeskPresence.DisplayWatch.register { first.offer(it) }
        assertNotNull("registration refused", watch)
        try {
            val state = first.poll(5, TimeUnit.SECONDS)
            println("session display state on registration: $state")
            assertNotNull("no initial display state", state)
            assertTrue("MONITOR_DISPLAY_STATE: $state", state in 0..2)
        } finally {
            watch?.unregister()
        }
    }

    @Test fun presenceChecksLockThenUserThenDisplayThenScreenSaver() {
        fun signals(locked: Boolean = false, connected: Boolean = true, displayOff: Boolean = false, saver: Boolean = false) =
            DeskPresence.Signals(locked = locked, sessionConnected = connected, displayOff = displayOff, screenSaverRunning = saver)
        assertNull(DeskPresence.decide(signals()))
        assertEquals(DeskPresence.Away.Locked, DeskPresence.decide(signals(locked = true, connected = false, displayOff = true, saver = true)))
        assertEquals(DeskPresence.Away.AnotherUser, DeskPresence.decide(signals(connected = false, displayOff = true, saver = true)))
        assertEquals(DeskPresence.Away.DisplayAsleep, DeskPresence.decide(signals(displayOff = true, saver = true)))
        assertEquals(DeskPresence.Away.ScreenSaver, DeskPresence.decide(signals(saver = true)))
    }
}
