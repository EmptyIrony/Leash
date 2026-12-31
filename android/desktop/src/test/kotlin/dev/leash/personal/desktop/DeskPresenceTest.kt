package dev.leash.personal.desktop

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The presence decision (Windows DeskPresence, including idle input timeout) and its Windows bindings. */
class DeskPresenceTest {
    /** On Windows the calls bind and answer (including GetLastInputInfo + GetTickCount). */
    @Test fun presenceSignalsAnswerOnWindows() {
        if (!DeskPresence.isWindows) return
        val s = DeskPresence.signals()
        assertNotNull(s)
        assertNotNull("GetLastInputInfo should return idle age", s!!.idleMs)
        assertTrue("idle age must be non-negative: ${s.idleMs}", s.idleMs!! >= 0L)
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

    @Test fun presenceChecksLockThenUserThenDisplayThenScreenSaverThenIdle() {
        fun signals(
            locked: Boolean = false,
            connected: Boolean = true,
            displayOff: Boolean = false,
            saver: Boolean = false,
            idleMs: Long? = 0L,
        ) = DeskPresence.Signals(locked = locked, sessionConnected = connected, displayOff = displayOff, screenSaverRunning = saver, idleMs = idleMs)
        assertNull(DeskPresence.decide(signals()))
        assertEquals(DeskPresence.Away.Locked, DeskPresence.decide(signals(locked = true, connected = false, displayOff = true, saver = true, idleMs = DeskPresence.IDLE_TIMEOUT_MS)))
        assertEquals(DeskPresence.Away.AnotherUser, DeskPresence.decide(signals(connected = false, displayOff = true, saver = true, idleMs = DeskPresence.IDLE_TIMEOUT_MS)))
        assertEquals(DeskPresence.Away.DisplayAsleep, DeskPresence.decide(signals(displayOff = true, saver = true, idleMs = DeskPresence.IDLE_TIMEOUT_MS)))
        assertEquals(DeskPresence.Away.ScreenSaver, DeskPresence.decide(signals(saver = true, idleMs = DeskPresence.IDLE_TIMEOUT_MS)))
        assertEquals(DeskPresence.Away.Idle, DeskPresence.decide(signals(idleMs = DeskPresence.IDLE_TIMEOUT_MS)))
        assertEquals("idle", DeskPresence.Away.Idle.log)
    }

    @Test fun idleTimeoutTransitionsActiveBeforeAfterAndBackWithAdaptivePolling() {
        var now = 1_000_000
        var lastInput: Int? = 1_000_000
        var locked = false
        val probe = DeskPresence.Probe(
            locked = { locked },
            sessionConnected = { true },
            displayOff = { false },
            screenSaverRunning = { false },
            lastInputTick = { lastInput },
            nowTick = { now },
        )

        // Freshly active: present, sleeps at ACTIVE_POLL_MS (15 s) instead of polling fast.
        val active = DeskPresence.sample(probe)
        assertNull(active.away)
        assertEquals(DeskPresence.ACTIVE_POLL_MS, active.nextCheckDelayMs)

        // 10 s before timeout: still present, sleeps only until right past the timeout edge.
        now = 1_000_000 + (DeskPresence.IDLE_TIMEOUT_MS - 10_000L).toInt()
        val approaching = DeskPresence.sample(probe)
        assertNull(approaching.away)
        assertTrue("should sleep until timeout edge: ${approaching.nextCheckDelayMs}", approaching.nextCheckDelayMs in 10_000L..10_500L)

        // 1 ms before timeout: still present.
        now = 1_000_000 + (DeskPresence.IDLE_TIMEOUT_MS - 1L).toInt()
        assertNull(DeskPresence.sample(probe).away)

        // At timeout: away (idle), switches to ~1 s polling to detect return promptly.
        now = 1_000_000 + DeskPresence.IDLE_TIMEOUT_MS.toInt()
        val atTimeout = DeskPresence.sample(probe)
        assertEquals(DeskPresence.Away.Idle, atTimeout.away)
        assertEquals(DeskPresence.IDLE_POLL_MS, atTimeout.nextCheckDelayMs)

        // Past timeout: stays idle.
        now += 30_000
        assertEquals(DeskPresence.Away.Idle, DeskPresence.sample(probe).away)

        // New input anywhere in Windows: back to present immediately, returns to slow polling.
        lastInput = now - 200
        val back = DeskPresence.sample(probe)
        assertNull(back.away)
        assertEquals(DeskPresence.ACTIVE_POLL_MS, back.nextCheckDelayMs)

        // Locked while actively typing: away immediately as Locked (not Idle), slow polling.
        locked = true
        lastInput = now
        val lockedNow = DeskPresence.sample(probe)
        assertEquals(DeskPresence.Away.Locked, lockedNow.away)
        assertEquals(DeskPresence.ACTIVE_POLL_MS, lockedNow.nextCheckDelayMs)
    }

    @Test fun tickCountUnsignedWrapAt49DaysAndSignedBoundaryAreHandledAccurately() {
        // 49.7-day unsigned 32-bit wrap: last input 8,192 ms before 0xFFFFFFFF -> 0x00000000.
        val beforeWrap = 0xFFFF_E000.toInt()
        var now = 0x0000_1000 // 12,288 ms elapsed across wrap
        val probe = DeskPresence.Probe(
            locked = { false },
            sessionConnected = { true },
            displayOff = { false },
            screenSaverRunning = { false },
            lastInputTick = { beforeWrap },
            nowTick = { now },
        )
        assertEquals(12_288L, DeskPresence.idleMs(now, beforeWrap))
        assertNull(DeskPresence.sample(probe).away)

        // 1 ms before 5 min across wrap -> still present.
        now = beforeWrap + (DeskPresence.IDLE_TIMEOUT_MS - 1L).toInt()
        assertEquals(DeskPresence.IDLE_TIMEOUT_MS - 1L, DeskPresence.idleMs(now, beforeWrap))
        assertNull(DeskPresence.sample(probe).away)

        // Exactly 5 min across wrap -> Idle.
        now = beforeWrap + DeskPresence.IDLE_TIMEOUT_MS.toInt()
        assertEquals(DeskPresence.IDLE_TIMEOUT_MS, DeskPresence.idleMs(now, beforeWrap))
        assertEquals(DeskPresence.Away.Idle, DeskPresence.sample(probe).away)

        // 24.85-day signed Int.MAX_VALUE boundary.
        val nearSignedMax = 0x7FFF_F000
        val pastSignedMax = 0x8000_1000.toInt()
        assertEquals(8_192L, DeskPresence.idleMs(pastSignedMax, nearSignedMax))
    }

    @Test fun failedApiCallsCountAsPresentWithoutBreakingLockDetection() {
        // GetLastInputInfo returns null -> counts as present while unlocked.
        val nullInput = DeskPresence.Probe(
            locked = { false },
            sessionConnected = { true },
            displayOff = { false },
            screenSaverRunning = { false },
            lastInputTick = { null },
            nowTick = { 1000 },
        )
        assertNull(DeskPresence.sample(nullInput).away)
        assertEquals(DeskPresence.ACTIVE_POLL_MS, DeskPresence.sample(nullInput).nextCheckDelayMs)

        // GetLastInputInfo throws -> still counts as present while unlocked, still detects Locked.
        var locked = false
        val throwingInput = DeskPresence.Probe(
            locked = { locked },
            sessionConnected = { true },
            displayOff = { false },
            screenSaverRunning = { false },
            lastInputTick = { error("denied") },
            nowTick = { 1000 },
        )
        assertNull(DeskPresence.sample(throwingInput).away)
        locked = true
        assertEquals(DeskPresence.Away.Locked, DeskPresence.sample(throwingInput).away)

        // Core lock/session probe throws -> counts as present (same as before).
        val throwingAll = DeskPresence.Probe(
            locked = { error("no jna") },
            sessionConnected = { true },
            displayOff = { false },
            screenSaverRunning = { false },
            lastInputTick = { 0 },
            nowTick = { DeskPresence.IDLE_TIMEOUT_MS.toInt() + 1000 },
        )
        assertNull(DeskPresence.sample(throwingAll).away)
    }

    @Test fun presenceDispatcherOnlyFiresActivityAndDeskWhenResultsChange() {
        val activities = mutableListOf<Pair<Boolean, Boolean>>()
        val desks = mutableListOf<Pair<Boolean, String?>>()
        val dispatcher = PresenceDispatcher(
            initialDesk = true to null,
            onActivity = { appActive, inView -> activities += appActive to inView },
            onDesk = { attended, why -> desks += attended to why },
        )

        // Window loses focus while user is active and tray works: activity changes, desk stays (true, null) so no refire.
        dispatcher.update(appActive = false, mainShown = true, away = null, canAlert = true, noAlertsWhy = "notifications off")
        assertEquals(listOf(false to false), activities)
        assertTrue(desks.isEmpty())

        // Repeated identical poll does not refire either callback.
        dispatcher.update(appActive = false, mainShown = true, away = null, canAlert = true, noAlertsWhy = "notifications off")
        assertEquals(1, activities.size)
        assertTrue(desks.isEmpty())

        // User goes idle while backgrounded: desk changes to (false, "idle"), activity stays (false, false) so no refire.
        dispatcher.update(appActive = false, mainShown = true, away = DeskPresence.Away.Idle, canAlert = true, noAlertsWhy = "notifications off")
        assertEquals(1, activities.size)
        assertEquals(listOf(false to "idle"), desks)

        // Repeated idle ticks do not refire.
        dispatcher.update(appActive = false, mainShown = true, away = DeskPresence.Away.Idle, canAlert = true, noAlertsWhy = "notifications off")
        assertEquals(1, activities.size)
        assertEquals(1, desks.size)

        // User moves mouse: back to (true, null) once.
        dispatcher.update(appActive = false, mainShown = true, away = null, canAlert = true, noAlertsWhy = "notifications off")
        assertEquals(1, activities.size)
        assertEquals(listOf(false to "idle", true to null), desks)

        // Leash comes to front while active: activity becomes (true, true); desk stays (true, null).
        dispatcher.update(appActive = true, mainShown = true, away = null, canAlert = true, noAlertsWhy = "notifications off")
        assertEquals(listOf(false to false, true to true), activities)
        assertEquals(2, desks.size)

        // User goes idle with Leash left in front: inView flips to false AND desk flips to (false, "idle").
        dispatcher.update(appActive = true, mainShown = true, away = DeskPresence.Away.Idle, canAlert = true, noAlertsWhy = "notifications off")
        assertEquals(listOf(false to false, true to true, true to false), activities)
        assertEquals(listOf(false to "idle", true to null, false to "idle"), desks)
    }

    @Test fun withNotificationsOffThePhonesAlertUnlessLeashIsInFront() {
        val desks = mutableListOf<Pair<Boolean, String?>>()
        val dispatcher = PresenceDispatcher(initialDesk = true to null, onActivity = { _, _ -> }, onDesk = { attended, why -> desks += attended to why })
        fun update(inFront: Boolean, canAlert: Boolean, away: DeskPresence.Away? = null) =
            dispatcher.update(appActive = inFront, mainShown = true, away = away, canAlert = canAlert, noAlertsWhy = "notifications off")

        // switched off in Windows while Leash is behind another window: nobody here would hear of anything
        update(inFront = false, canAlert = true)
        update(inFront = false, canAlert = false)
        assertEquals(listOf<Pair<Boolean, String?>>(false to "notifications off"), desks)
        // in front, Leash itself shows it
        update(inFront = true, canAlert = false)
        assertEquals(true to null, desks.last())
        // away says more than the switch
        update(inFront = true, canAlert = false, away = DeskPresence.Away.Locked)
        assertEquals(false to "locked", desks.last())
        update(inFront = false, canAlert = false)
        assertEquals(false to "notifications off", desks.last())
        // switched on again
        update(inFront = false, canAlert = true)
        assertEquals(true to null, desks.last())
        assertEquals(5, desks.size)
    }
}
