package dev.leash.personal.desktop.ambient

import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.Structure
import com.sun.jna.platform.win32.Guid
import com.sun.jna.platform.win32.WinNT
import com.sun.jna.ptr.IntByReference
import com.sun.jna.ptr.PointerByReference
import com.sun.jna.win32.StdCallLibrary

/**
 * Whether someone is at this PC to see what Leash shows (ios DeskPresence): the session is unlocked, this login is the one
 * connected (not switched away from or a disconnected remote session), its display is on and no screen saver runs. Idle
 * input doesn't count: someone reading a long reply is still there. Every check but the display asks Windows as it is now
 * (the window asks every 15 s and on focus changes); the display's state comes as Windows announces it ([start]). Off
 * Windows (or when a call fails) it says present, as the Mac did before it could tell.
 */
object DeskPresence {
    /** Why nobody counts as here (null: someone is). For logs; the app words nothing from it. */
    enum class Away(val log: String) {
        Locked("locked"), AnotherUser("another user"), DisplayAsleep("display asleep"), ScreenSaver("screen saver"),
    }

    /** What Windows says right now. */
    data class Signals(val locked: Boolean, val sessionConnected: Boolean, val displayOff: Boolean, val screenSaverRunning: Boolean)

    val isPresent: Boolean get() = reasonAway() == null

    fun reasonAway(): Away? = signals()?.let(::decide)

    /** The Mac's order: a lock first, then another user at the console, a display asleep, the screen saver. */
    fun decide(s: Signals): Away? = when {
        s.locked -> Away.Locked
        !s.sessionConnected -> Away.AnotherUser
        s.displayOff -> Away.DisplayAsleep
        s.screenSaverRunning -> Away.ScreenSaver
        else -> null
    }

    internal val isWindows = System.getProperty("os.name").orEmpty().startsWith("Windows")

    /** The checks now; null off Windows or when a call fails. */
    internal fun signals(): Signals? {
        if (!isWindows) return null
        return try {
            Signals(
                locked = inputDesktopLocked(),
                sessionConnected = sessionConnected(),
                displayOff = sessionDisplay == DISPLAY_OFF,
                screenSaverRunning = screenSaverRunning(),
            )
        } catch (e: Throwable) {
            // no JNA natives, a denied call: count as present rather than hold every alert back
            null
        }
    }

    /**
     * Hear about this session's display turning off and on (`changed` runs on Windows' thread after each, so post to the UI
     * thread); the first call brings the state as it is now. Once per process; off Windows, or when Windows refuses, the
     * display counts as on.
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
            } catch (e: Throwable) {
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

    private const val DISPLAY_OFF = 0
    private const val DEVICE_NOTIFY_CALLBACK = 2
    private const val PBT_POWERSETTINGCHANGE = 0x8013
    private val GUID_SESSION_DISPLAY_STATUS = Guid.GUID("{2B84C20E-AD23-4DDF-93DB-05FFBD7EFCA5}")
    private const val DESKTOP_SWITCHDESKTOP = 0x0100
    private const val SPI_GETSCREENSAVERRUNNING = 0x0072
    private const val WTS_CURRENT_SESSION = -1
    private const val WTS_CONNECT_STATE = 8
    private const val WTS_ACTIVE = 0

    @Suppress("FunctionName")
    internal interface User32Ex : StdCallLibrary {
        fun OpenInputDesktop(flags: Int, inherit: Boolean, access: Int): WinNT.HANDLE?
        fun CloseDesktop(desk: WinNT.HANDLE): Boolean
        fun SystemParametersInfoW(action: Int, param: Int, out: Pointer, winIni: Int): Boolean

        companion object {
            val INSTANCE: User32Ex = Native.load("user32", User32Ex::class.java)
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
