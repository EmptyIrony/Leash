package dev.leash.personal.desktop.ambient

import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.platform.win32.WinNT
import com.sun.jna.ptr.IntByReference
import com.sun.jna.ptr.PointerByReference
import com.sun.jna.win32.StdCallLibrary

/**
 * Whether someone is at this PC to see what Leash shows (ios DeskPresence): the session is unlocked, this login is the one
 * connected (not switched away from or a disconnected remote session) and no screen saver runs. Idle input doesn't count:
 * someone reading a long reply is still there. Every check asks Windows as it is now; the window asks every 15 s and on
 * focus changes. Off Windows (or when a call fails) it says present, as the Mac did before it could tell.
 */
object DeskPresence {
    /** Why nobody counts as here (null: someone is). For logs; the app words nothing from it. */
    enum class Away(val log: String) { Locked("locked"), AnotherUser("another user"), ScreenSaver("screen saver") }

    /** What Windows says right now. */
    data class Signals(val locked: Boolean, val sessionConnected: Boolean, val screenSaverRunning: Boolean)

    val isPresent: Boolean get() = reasonAway() == null

    fun reasonAway(): Away? = signals()?.let(::decide)

    /** The Mac's order: a lock first, then another user at the console, then the screen saver. */
    fun decide(s: Signals): Away? = when {
        s.locked -> Away.Locked
        !s.sessionConnected -> Away.AnotherUser
        s.screenSaverRunning -> Away.ScreenSaver
        else -> null
    }

    internal val isWindows = System.getProperty("os.name").orEmpty().startsWith("Windows")

    /** The three checks now; null off Windows or when a call fails. */
    internal fun signals(): Signals? {
        if (!isWindows) return null
        return try {
            Signals(locked = inputDesktopLocked(), sessionConnected = sessionConnected(), screenSaverRunning = screenSaverRunning())
        } catch (e: Throwable) {
            // no JNA natives, a denied call: count as present rather than hold every alert back
            null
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

    @Suppress("FunctionName")
    internal interface Wtsapi32Ex : StdCallLibrary {
        fun WTSQuerySessionInformationW(server: WinNT.HANDLE?, session: Int, infoClass: Int, buffer: PointerByReference, bytes: IntByReference): Boolean
        fun WTSFreeMemory(memory: Pointer)

        companion object {
            val INSTANCE: Wtsapi32Ex = Native.load("wtsapi32", Wtsapi32Ex::class.java)
        }
    }
}
