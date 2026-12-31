package dev.leash.personal.desktop

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The presence decision (ios DeskPresence) and its Windows bindings. */
class DeskPresenceTest {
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
