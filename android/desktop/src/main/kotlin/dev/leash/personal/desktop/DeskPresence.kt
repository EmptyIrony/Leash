package dev.leash.personal.desktop

import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.Structure
import com.sun.jna.platform.win32.Guid
import com.sun.jna.platform.win32.WinNT
import com.sun.jna.ptr.IntByReference
import com.sun.jna.ptr.PointerByReference
import com.sun.jna.win32.StdCallLibrary

/**
 * Whether someone is at this PC to see what Leash shows (Windows counterpart to ios DeskPresence): the session is unlocked,
 * this login is the one connected (not switched away from or a disconnected remote session), its display is on, no screen
 * saver runs, and the Windows session has received keyboard or mouse input within [IDLE_TIMEOUT_MS] (5 minutes; Windows-only
 * rule, counting input anywhere in Windows). Every check except the display asks Windows on demand (`GetLastInputInfo` +
 * `GetTickCount` as unsigned 32-bit); the display's state comes as Windows announces it ([start]). Off Windows (or when a
 * call fails) it counts as present rather than holding alerts back.
 */
object DeskPresence {
    /** How long without keyboard or mouse input in this Windows session before nobody counts as at the PC. */
    const val IDLE_TIMEOUT_MS = 5 * 60_000L

    /** Poll cadence while active (or locked/asleep) when the idle timeout is still farther away. */
    const val ACTIVE_POLL_MS = 15_000L

    /** Poll cadence while idle so the first input marks the user back within ~1-2 s. */
    const val IDLE_POLL_MS = 1_000L

    /** Small overshoot past the idle timeout edge so timer jitter does not wake 1 ms early. */
    private const val EDGE_GRACE_MS = 100L

    /** Why nobody counts as here (null: someone is). For logs only; the bridge and app never match on it. */
    enum class Away(val log: String) {
        Locked("locked"),
        AnotherUser("another user"),
        DisplayAsleep("display asleep"),
        ScreenSaver("screen saver"),
        Idle("idle"),
    }

    /** What Windows says right now ([idleMs] null when input age could not be read). */
    data class Signals(
        val locked: Boolean,
        val sessionConnected: Boolean,
        val displayOff: Boolean,
        val screenSaverRunning: Boolean,
        val idleMs: Long? = null,
    )

    /** One presence reading together with how long the poller should wait before checking again. */
    data class Sample(val away: Away?, val nextCheckDelayMs: Long)

    /** Platform queries injected in tests; production reads real Win32 APIs. */
    internal class Probe(
        val locked: () -> Boolean,
        val sessionConnected: () -> Boolean,
        val displayOff: () -> Boolean,
        val screenSaverRunning: () -> Boolean,
        val lastInputTick: () -> Int?,
        val nowTick: () -> Int,
    )

    val isPresent: Boolean get() = reasonAway() == null

    fun reasonAway(): Away? = signals()?.let(::decide)

    /** Reads presence once and computes the next poll delay (sleeps until the idle edge; ~1 s poll only while idle). */
    fun sample(idleTimeoutMs: Long = IDLE_TIMEOUT_MS): Sample {
        val s = signals()
        val away = s?.let { decide(it, idleTimeoutMs) }
        return Sample(away, nextCheckDelayMs(away, s, idleTimeoutMs))
    }

    /** Same as [sample], driven by a fake [probe] in unit tests. */
    internal fun sample(probe: Probe, idleTimeoutMs: Long = IDLE_TIMEOUT_MS): Sample {
        val s = signals(probe)
        val away = s?.let { decide(it, idleTimeoutMs) }
        return Sample(away, nextCheckDelayMs(away, s, idleTimeoutMs))
    }

    /**
     * Unsigned 32-bit difference between [nowTick] (`GetTickCount`) and [lastInputTick] (`LASTINPUTINFO.dwTime`),
     * handling the 49.7-day wraparound accurately.
     */
    internal fun idleMs(nowTick: Int, lastInputTick: Int): Long = (nowTick - lastInputTick).toUInt().toLong()

    /** Lock first, then another user at the console, a display asleep, the screen saver, and finally input idle. */
    fun decide(s: Signals, idleTimeoutMs: Long = IDLE_TIMEOUT_MS): Away? = when {
        s.locked -> Away.Locked
        !s.sessionConnected -> Away.AnotherUser
        s.displayOff -> Away.DisplayAsleep
        s.screenSaverRunning -> Away.ScreenSaver
        s.idleMs != null && s.idleMs >= idleTimeoutMs -> Away.Idle
        else -> null
    }

    /**
     * Adaptive poll delay:
     * - While [Away.Idle]: poll every [IDLE_POLL_MS] (~1 s) so the first input marks the user back promptly.
     * - While away for another reason (locked, display off, etc.): [ACTIVE_POLL_MS] (15 s).
     * - While present: sleep until the idle timeout can run out (capped at [ACTIVE_POLL_MS] so lock/screen saver
     *   still get noticed without fast polling).
     */
    fun nextCheckDelayMs(away: Away?, signals: Signals?, idleTimeoutMs: Long = IDLE_TIMEOUT_MS): Long = when {
        away == Away.Idle -> IDLE_POLL_MS
        away != null -> ACTIVE_POLL_MS
        signals?.idleMs != null -> minOf((idleTimeoutMs - signals.idleMs).coerceAtLeast(0L) + EDGE_GRACE_MS, ACTIVE_POLL_MS)
        else -> ACTIVE_POLL_MS
    }

    internal val isWindows = System.getProperty("os.name").orEmpty().startsWith("Windows")

    private val systemProbe = Probe(
        locked = ::inputDesktopLocked,
        sessionConnected = ::sessionConnected,
        displayOff = { sessionDisplay == DISPLAY_OFF },
        screenSaverRunning = ::screenSaverRunning,
        lastInputTick = ::lastInputTick,
        nowTick = { Kernel32Ex.INSTANCE.GetTickCount() },
    )

    /** The checks now; null off Windows or when a call fails. */
    internal fun signals(): Signals? = if (!isWindows) null else signals(systemProbe)

    internal fun signals(probe: Probe): Signals? = try {
        // Read GetLastInputInfo BEFORE GetTickCount so an input event between the two calls cannot push dwTime
        // ahead of nowTick and wrap unsigned 32-bit subtraction to ~49.7 days.
        val idle = try {
            probe.lastInputTick()?.let { idleMs(probe.nowTick(), it) }
        } catch (_: Throwable) {
            null
        }
        Signals(
            locked = probe.locked(),
            sessionConnected = probe.sessionConnected(),
            displayOff = probe.displayOff(),
            screenSaverRunning = probe.screenSaverRunning(),
            idleMs = idle,
        )
    } catch (_: Throwable) {
        // no JNA natives, a denied call: count as present rather than hold every alert back
        null
    }

    /**
     * Hear about this session's display turning off and on (`changed` runs on Windows' thread after each); the first call
     * brings the state as it is now. Once per process; off Windows, or when Windows refuses, the display counts as on.
     */
    fun start(changed: () -> Unit) {
        if (!isWindows || displayWatch != null) return
        displayWatch = DisplayWatch.register { state ->
            sessionDisplay = state
            changed()
        }
    }

    /** This session's display as Windows last said (MONITOR_DISPLAY_STATE: off, on, dimmed); null before it said anything. */
    @Volatile private var sessionDisplay: Int? = null
    private var displayWatch: DisplayWatch? = null

    /**
     * A GUID_SESSION_DISPLAY_STATUS registration through a callback (PowerSettingRegisterNotification with
     * DEVICE_NOTIFY_CALLBACK), so no window and no message hook: Windows calls [onState] at once with the current state and
     * after every change. Holds the callback for as long as it is registered (JNA must not lose it).
     */
    internal class DisplayWatch private constructor(private val params: SubscribeParameters, private val handle: Pointer) {
        fun unregister() {
            PowrProf.INSTANCE.PowerSettingUnregisterNotification(handle)
        }

        companion object {
            /** Registered, or null when Windows (or JNA) refuses. */
            fun register(onState: (Int) -> Unit): DisplayWatch? = try {
                val callback = object : NotifyCallback {
                    override fun invoke(context: Pointer?, type: Int, setting: Pointer?): Int {
                        // POWERBROADCAST_SETTING: the setting's GUID (16 bytes), the data's length, then the DWORD
                        if (type == PBT_POWERSETTINGCHANGE && setting != null && setting.getInt(16) >= 4) onState(setting.getInt(20))
                        return 0
                    }
                }
                val params = SubscribeParameters().apply {
                    Callback = callback
                    write()
                }
                val handle = PointerByReference()
                val err = PowrProf.INSTANCE.PowerSettingRegisterNotification(GUID_SESSION_DISPLAY_STATUS, DEVICE_NOTIFY_CALLBACK, params.pointer, handle)
                if (err != 0 || handle.value == null) null else DisplayWatch(params, handle.value)
            } catch (_: Throwable) {
                null
            }
        }
    }

    /** The input desktop is the secure one (Winlogon) while locked: opening it from this session fails. */
    private fun inputDesktopLocked(): Boolean {
        val desk = User32Ex.INSTANCE.OpenInputDesktop(0, false, DESKTOP_SWITCHDESKTOP) ?: return true
        User32Ex.INSTANCE.CloseDesktop(desk)
        return false
    }

    /** This session is the active one (console or a connected remote session), not one switched away from. */
    private fun sessionConnected(): Boolean {
        val buf = PointerByReference()
        val len = IntByReference()
        if (!Wtsapi32Ex.INSTANCE.WTSQuerySessionInformationW(null, WTS_CURRENT_SESSION, WTS_CONNECT_STATE, buf, len)) return true
        val state = buf.value?.getInt(0)
        buf.value?.let(Wtsapi32Ex.INSTANCE::WTSFreeMemory)
        return state == null || state == WTS_ACTIVE
    }

    private fun screenSaverRunning(): Boolean {
        val running = IntByReference()
        if (!User32Ex.INSTANCE.SystemParametersInfoW(SPI_GETSCREENSAVERRUNNING, 0, running.pointer, 0)) return false
        return running.value != 0
    }

    /** Tick count of the last keyboard or mouse input event anywhere in this Windows session; null on API failure. */
    private fun lastInputTick(): Int? {
        val info = LastInputInfo()
        info.cbSize = info.size()
        if (!User32Ex.INSTANCE.GetLastInputInfo(info)) return null
        return info.dwTime
    }

    private const val DISPLAY_OFF = 0
    private const val DEVICE_NOTIFY_CALLBACK = 2
    private const val PBT_POWERSETTINGCHANGE = 0x8013
    private val GUID_SESSION_DISPLAY_STATUS = Guid.GUID("{2B84C20E-AD23-4DDF-93DB-05FFBD7EFCA5}")
    private const val DESKTOP_SWITCHDESKTOP = 0x0100
    private const val SPI_GETSCREENSAVERRUNNING = 0x0072
    private const val WTS_CURRENT_SESSION = -1
    private const val WTS_CONNECT_STATE = 8
    private const val WTS_ACTIVE = 0

    /** LASTINPUTINFO. */
    @Suppress("PropertyName")
    @Structure.FieldOrder("cbSize", "dwTime")
    internal class LastInputInfo : Structure() {
        @JvmField var cbSize: Int = 0
        @JvmField var dwTime: Int = 0
    }

    @Suppress("FunctionName")
    internal interface User32Ex : StdCallLibrary {
        fun OpenInputDesktop(flags: Int, inherit: Boolean, access: Int): WinNT.HANDLE?
        fun CloseDesktop(desk: WinNT.HANDLE): Boolean
        fun SystemParametersInfoW(action: Int, param: Int, out: Pointer, winIni: Int): Boolean
        fun GetLastInputInfo(info: LastInputInfo): Boolean

        companion object {
            val INSTANCE: User32Ex = Native.load("user32", User32Ex::class.java)
        }
    }

    @Suppress("FunctionName")
    internal interface Kernel32Ex : StdCallLibrary {
        fun GetTickCount(): Int

        companion object {
            val INSTANCE: Kernel32Ex = Native.load("kernel32", Kernel32Ex::class.java)
        }
    }

    /** DEVICE_NOTIFY_CALLBACK_ROUTINE. */
    internal interface NotifyCallback : StdCallLibrary.StdCallCallback {
        fun invoke(context: Pointer?, type: Int, setting: Pointer?): Int
    }

    /** DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS. */
    @Suppress("PropertyName")
    @Structure.FieldOrder("Callback", "Context")
    internal class SubscribeParameters : Structure() {
        @JvmField var Callback: NotifyCallback? = null
        @JvmField var Context: Pointer? = null
    }

    @Suppress("FunctionName")
    internal interface PowrProf : StdCallLibrary {
        fun PowerSettingRegisterNotification(setting: Guid.GUID, flags: Int, recipient: Pointer, handle: PointerByReference): Int
        fun PowerSettingUnregisterNotification(handle: Pointer): Int

        companion object {
            val INSTANCE: PowrProf = Native.load("powrprof", PowrProf::class.java)
        }
    }

    @Suppress("FunctionName")
    internal interface Wtsapi32Ex : StdCallLibrary {
        fun WTSQuerySessionInformationW(server: WinNT.HANDLE?, session: Int, infoClass: Int, buffer: PointerByReference, bytes: IntByReference): Boolean
        fun WTSFreeMemory(memory: Pointer)

        companion object {
            val INSTANCE: Wtsapi32Ex = Native.load("wtsapi32", Wtsapi32Ex::class.java)
        }
    }
}

/**
 * Turns window focus + [DeskPresence.Away] into deduplicated `activityChanged` and `deskChanged` calls so unchanged
 * results never refire or flap at the idle edge.
 */
internal class PresenceDispatcher(
    initialDesk: Pair<Boolean, String?>? = null,
    private val onActivity: (appActive: Boolean, inView: Boolean) -> Unit,
    private val onDesk: (attended: Boolean, why: String?) -> Unit,
) {
    private var lastActivity: Pair<Boolean, Boolean>? = null
    private var lastDesk: Pair<Boolean, String?>? = initialDesk

    fun update(appActive: Boolean, mainShown: Boolean, away: DeskPresence.Away?, canAlert: Boolean, noAlertsWhy: String) {
        val inFront = appActive && mainShown
        val nextActivity = appActive to (inFront && away == null)
        if (nextActivity != lastActivity) {
            lastActivity = nextActivity
            onActivity(nextActivity.first, nextActivity.second)
        }
        val attended = away == null && (inFront || canAlert)
        val why = away?.log ?: if (inFront || canAlert) null else noAlertsWhy
        val nextDesk = attended to why
        if (nextDesk != lastDesk) {
            lastDesk = nextDesk
            onDesk(nextDesk.first, nextDesk.second)
        }
    }
}
