package dev.leash.personal.desktop.app

import com.sun.jna.CallbackReference
import com.sun.jna.Memory
import com.sun.jna.Native
import com.sun.jna.Platform
import com.sun.jna.Pointer
import com.sun.jna.WString
import com.sun.jna.platform.win32.Advapi32Util
import com.sun.jna.platform.win32.WinReg
import com.sun.jna.win32.StdCallLibrary
import java.awt.Window
import java.awt.event.HierarchyEvent
import java.awt.event.HierarchyListener
import java.util.concurrent.ConcurrentHashMap
import javax.swing.SwingUtilities

/**
 * Takes the caption off [window] and gives its room to the content, while it stays an ordinary Windows window: the frame,
 * shadow, rounded corners, snapping and animations are still the system's. It stands in front of the window's own procedure
 * and answers two questions differently: how large the content is (WM_NCCALCSIZE: up to the top edge), and what is under the
 * pointer (WM_NCHITTEST: [windowPartAt] on what [bar] says of the top row). From the answers Windows drags, resizes, snaps and
 * shows its snap layouts by itself; only the three buttons are drawn and pressed here.
 *
 * Compose draws in child windows, which are asked first: in the frame's parts they answer "look behind me".
 *
 * Messages come on AWT's native thread, which must never wait for the Swing thread.
 */
internal class NativeTitleBar private constructor(private val window: Window, private val bar: TitleBar) {
    @Volatile private var hwnd = 0L
    private val children = HashSet<Long>()
    private var hovered: WindowButton? = null
    private var pressed: WindowButton? = null

    private val onPeer = HierarchyListener { e ->
        if (e.changeFlags and HierarchyEvent.DISPLAYABILITY_CHANGED.toLong() != 0L) {
            if (window.isDisplayable) attach() else detach()
        }
    }

    private fun attach() {
        val h = Pointer.nativeValue(Native.getWindowPointer(window) ?: return)
        if (h == 0L || h == hwnd) return
        detach()
        hwnd = h
        try {
            hook(h, ::giveUp, ::onFrameMessage)
            user.SetWindowPos(h, 0, 0, 0, 0, 0, SWP_FRAMECHANGED or SWP_NOSIZE or SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
            val frame = frame()
            check(frame.maximized || frame.client.top == frame.outer.top) { "the caption is still there: " + frame }
            hookChildren()
            bar.fused = true
            bar.maximized = frame.maximized
            bar.act = { b -> press(b) }
        } catch (e: Throwable) {
            giveUp(e)
        }
    }

    /** The window goes back to its native title bar, which always works. */
    private fun giveUp(why: Throwable) {
        System.err.println("Leash: native title bar kept: " + why)
        val h = hwnd
        detach()
        if (h != 0L) runCatching { user.SetWindowPos(h, 0, 0, 0, 0, 0, SWP_FRAMECHANGED or SWP_NOSIZE or SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE) }
    }

    private fun detach() {
        children.forEach(::unhook)
        children.clear()
        if (hwnd != 0L) unhook(hwnd)
        hwnd = 0L
        bar.fused = false
        bar.hovered = null
        bar.pressed = null
    }

    /** Compose's drawing surface, and whatever else AWT puts into the window. */
    private fun hookChildren() {
        if (hwnd == 0L) return
        user.EnumChildWindows(hwnd, object : EnumProc {
            override fun callback(hwnd: Long, data: Long): Boolean {
                if (children.add(hwnd)) hook(hwnd, ::giveUp, ::onChildMessage)
                return true
            }
        }, 0)
    }

    private fun onChildMessage(h: Long, msg: Int, w: Long, l: Long, next: () -> Long): Long {
        if (msg == WM_NCHITTEST && partAt(l) != WindowPart.Client) return HTTRANSPARENT
        return next()
    }

    private fun onFrameMessage(h: Long, msg: Int, w: Long, l: Long, next: () -> Long): Long = when (msg) {
        WM_NCCALCSIZE -> contentSize(h, w, l)
        WM_NCHITTEST -> {
            val part = partAt(l)
            if (part == WindowPart.Client) next() else part.code.toLong()
        }
        WM_NCMOUSEMOVE -> {
            val button = WindowPart.of(w.toInt())?.button
            if (pressed != null && user.GetKeyState(VK_LBUTTON) >= 0) pressed = null // let go outside the window's frame
            if (button != null && hovered == null) trackLeave(h)
            show(button, pressed)
            next()
        }
        WM_NCMOUSELEAVE -> {
            show(null, pressed)
            next()
        }
        WM_NCLBUTTONDOWN, WM_NCLBUTTONDBLCLK -> {
            val button = WindowPart.of(w.toInt())?.button
            if (button == null) {
                if (w.toInt() == WindowPart.Caption.code) SwingUtilities.invokeLater { bar.onDragAreaPressed() }
                next()
            } else {
                // Windows would draw and track its own classic buttons here
                show(button, button)
                0
            }
        }
        WM_NCLBUTTONUP -> {
            val button = WindowPart.of(w.toInt())?.button
            val clicked = button != null && button == pressed
            show(hovered, null)
            if (clicked) press(button)
            if (button != null) 0 else next()
        }
        // the system menu: Windows opens it only from a caption of its own, or on being asked (as the taskbar asks)
        WM_NCRBUTTONDOWN -> if (ofTopRow(w)) 0 else next()
        WM_NCRBUTTONUP -> if (ofTopRow(w)) { user.PostMessageW(h, WM_POPUPSYSTEMMENU, 0, l); 0 } else next()
        WM_SIZE -> next().also {
            val max = w == SIZE_MAXIMIZED
            if (w == SIZE_MAXIMIZED || w == SIZE_RESTORED) SwingUtilities.invokeLater { bar.maximized = max }
            // minimized or restored by its button: the pointer is no longer over it, and no message says so
            show(null, null)
        }
        WM_PARENTNOTIFY -> next().also { if (w and 0xFFFF == WM_CREATE) SwingUtilities.invokeLater(::hookChildren) }
        else -> next()
    }

    private fun ofTopRow(hit: Long) = WindowPart.of(hit.toInt()).let { it == WindowPart.Caption || it?.button != null }

    private fun show(hover: WindowButton?, press: WindowButton?) {
        if (hover == hovered && press == pressed) return
        hovered = hover
        pressed = press
        SwingUtilities.invokeLater { bar.hovered = hover; bar.pressed = press }
    }

    private fun press(button: WindowButton) {
        val command = when (button) {
            WindowButton.Minimize -> SC_MINIMIZE
            WindowButton.Maximize -> if (user.IsZoomed(hwnd)) SC_RESTORE else SC_MAXIMIZE
            WindowButton.Close -> SC_CLOSE
        }
        user.PostMessageW(hwnd, WM_SYSCOMMAND, command, 0)
    }

    private fun partAt(l: Long): WindowPart {
        // behind a modal dialog the window takes no clicks: AWT answers them (and does not let it be moved)
        if (Pointer.nativeValue(user.GetPropW(hwnd, MODAL_BLOCKER)) != 0L) return WindowPart.Client
        return windowPartAt(l.toShort().toInt(), (l shr 16).toShort().toInt(), frame(), bar.regions, bar.contentTakesClicks)
    }

    private fun frame(): WindowFrame {
        val r = Memory(16)
        user.GetWindowRect(hwnd, r)
        val outer = r.rect()
        user.GetClientRect(hwnd, r)
        user.MapWindowPoints(hwnd, 0, r, 2)
        return WindowFrame(outer, r.rect(), user.IsZoomed(hwnd), user.GetWindowLongPtrW(hwnd, GWL_STYLE) and WS_THICKFRAME != 0L)
    }

    /** AWT learns its insets from the result, so the content's size and the saved window size stay right. */
    private fun contentSize(h: Long, w: Long, l: Long): Long {
        val r = Pointer(l)
        val proposed = r.rect()
        val result = user.DefWindowProcW(h, WM_NCCALCSIZE, w, l)
        val max = user.IsZoomed(h)
        val standard = r.rect()
        val content = contentBounds(proposed, standard, max, if (max) hiddenTaskbar(h, contentBounds(proposed, standard, true, null)) else null)
        r.write(0, intArrayOf(content.left, content.top, content.right, content.bottom), 0, 4)
        return result
    }

    /** The side where a taskbar hides itself, if [content] covers the window's whole screen and so would keep it away. */
    private fun hiddenTaskbar(h: Long, content: PxRect): ScreenEdge? {
        val info = Memory(40).apply { clear(); setInt(0, 40) }
        if (!user.GetMonitorInfoW(user.MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), info)) return null
        val screen = info.getIntArray(4, 4)
        if (content.left > screen[0] || content.top > screen[1] || content.right < screen[2] || content.bottom < screen[3]) return null
        return ScreenEdge.entries.firstOrNull { edge ->
            // APPBARDATA: size, window, message, edge, rectangle, parameter
            val data = Memory(48).apply { clear(); setInt(0, 48); setInt(20, edge.code); write(24, screen, 0, 4) }
            shell.SHAppBarMessage(ABM_GETAUTOHIDEBAREX, data) != 0L
        }
    }

    private fun trackLeave(h: Long) {
        val t = Memory(24).apply { clear(); setInt(0, 24); setInt(4, TME_LEAVE or TME_NONCLIENT); setLong(8, h) }
        user.TrackMouseEvent(t)
    }

    companion object {
        /**
         * Gives [window]'s caption to its content, now or as soon as the native window exists, which is before it is first
         * shown. Where that does not work, or with the environment variable LEASH_TITLE_BAR=native, [bar] stays not fused and the
         * native title bar stays. Windows 11 only: Windows 10
         * draws no top border and no rounded corners around such a window, and nobody tried it there.
         */
        fun install(window: Window, bar: TitleBar): AutoCloseable? {
            if (!supported || System.getenv(SWITCH) == "native") return null
            val native = NativeTitleBar(window, bar)
            window.addHierarchyListener(native.onPeer)
            if (window.isDisplayable) native.attach()
            return AutoCloseable {
                window.removeHierarchyListener(native.onPeer)
                native.detach()
            }
        }

        private val supported: Boolean by lazy {
            Platform.isWindows() && Native.POINTER_SIZE == 8 && runCatching { build() >= WINDOWS_11 && lib.isSuccess }.getOrDefault(false)
        }

        private fun build(): Int = Advapi32Util.registryGetStringValue(
            WinReg.HKEY_LOCAL_MACHINE, "SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion", "CurrentBuildNumber",
        ).toInt()

        private class Hook(val next: Long, val failed: (Throwable) -> Unit, val handle: (Long, Int, Long, Long, () -> Long) -> Long)

        private val hooks = ConcurrentHashMap<Long, Hook>()

        /** One procedure for every window, held here for good: a call may still be under way when a window goes. */
        private val procedure = object : WindowProcedure {
            override fun callback(hwnd: Long, msg: Int, w: Long, l: Long): Long {
                val hook = hooks[hwnd] ?: return user.DefWindowProcW(hwnd, msg, w, l)
                var passed = false
                val next = { passed = true; user.CallWindowProcW(hook.next, hwnd, msg, w, l) }
                return try {
                    hook.handle(hwnd, msg, w, l, next)
                } catch (e: Throwable) {
                    SwingUtilities.invokeLater { hook.failed(e) }
                    if (passed) 0 else next()
                }
            }
        }

        private fun hook(h: Long, failed: (Throwable) -> Unit, handle: (Long, Int, Long, Long, () -> Long) -> Long) {
            // the entry is there before the first message comes
            hooks[h] = Hook(user.GetWindowLongPtrW(h, GWLP_WNDPROC), failed, handle)
            if (user.SetWindowLongPtrW(h, GWLP_WNDPROC, procedureAddress) == 0L) {
                hooks.remove(h)
                error("SetWindowLongPtr: " + Native.getLastError())
            }
        }

        private fun unhook(h: Long) {
            val hook = hooks[h] ?: return
            // a window that is gone needs nothing; one that AWT took back already has AWT's procedure again
            if (user.IsWindow(h) && user.GetWindowLongPtrW(h, GWLP_WNDPROC) == procedureAddress) user.SetWindowLongPtrW(h, GWLP_WNDPROC, hook.next)
            hooks.remove(h)
        }

        private val procedureAddress: Long by lazy { Pointer.nativeValue(CallbackReference.getFunctionPointer(procedure)) }

        private val lib = runCatching { Native.load("user32", TitleBarUser32::class.java) to Native.load("shell32", TitleBarShell32::class.java) }
        private val user get() = lib.getOrThrow().first
        private val shell get() = lib.getOrThrow().second
    }
}

private fun Pointer.rect() = getIntArray(0, 4).let { PxRect(it[0], it[1], it[2], it[3]) }

private interface WindowProcedure : StdCallLibrary.StdCallCallback {
    fun callback(hwnd: Long, msg: Int, w: Long, l: Long): Long
}

private interface EnumProc : StdCallLibrary.StdCallCallback {
    fun callback(hwnd: Long, data: Long): Boolean
}

/** Handles as 64-bit numbers: this runs for every message of the window, and only in a 64-bit Java. */
@Suppress("FunctionName")
private interface TitleBarUser32 : StdCallLibrary {
    fun GetWindowLongPtrW(hwnd: Long, index: Int): Long
    fun SetWindowLongPtrW(hwnd: Long, index: Int, value: Long): Long
    fun CallWindowProcW(procedure: Long, hwnd: Long, msg: Int, w: Long, l: Long): Long
    fun DefWindowProcW(hwnd: Long, msg: Int, w: Long, l: Long): Long
    fun SetWindowPos(hwnd: Long, after: Long, x: Int, y: Int, w: Int, h: Int, flags: Int): Boolean
    fun EnumChildWindows(hwnd: Long, each: EnumProc, data: Long): Boolean
    fun GetWindowRect(hwnd: Long, rect: Pointer): Boolean
    fun GetClientRect(hwnd: Long, rect: Pointer): Boolean
    fun MapWindowPoints(from: Long, to: Long, points: Pointer, count: Int): Int
    fun IsZoomed(hwnd: Long): Boolean
    fun IsWindow(hwnd: Long): Boolean
    fun GetPropW(hwnd: Long, name: WString): Pointer?
    fun GetKeyState(key: Int): Short
    fun PostMessageW(hwnd: Long, msg: Int, w: Long, l: Long): Boolean
    fun TrackMouseEvent(event: Pointer): Boolean
    fun MonitorFromWindow(hwnd: Long, flags: Int): Long
    fun GetMonitorInfoW(monitor: Long, info: Pointer): Boolean
}

@Suppress("FunctionName")
private interface TitleBarShell32 : StdCallLibrary {
    fun SHAppBarMessage(message: Int, data: Pointer): Long
}

/** AWT marks a window behind a modal dialog with this property (awt_Window.cpp). */
private val MODAL_BLOCKER = WString("SunAwtModalBlockerProp")

private const val SWITCH = "LEASH_TITLE_BAR"
private const val WINDOWS_11 = 22000
private const val GWL_STYLE = -16
private const val GWLP_WNDPROC = -4
private const val WS_THICKFRAME = 0x00040000L
private const val SWP_NOSIZE = 0x1
private const val SWP_NOMOVE = 0x2
private const val SWP_NOZORDER = 0x4
private const val SWP_NOACTIVATE = 0x10
private const val SWP_FRAMECHANGED = 0x20
private const val WM_CREATE = 0x1L
private const val WM_SIZE = 0x5
private const val WM_NCCALCSIZE = 0x83
private const val WM_NCHITTEST = 0x84
private const val WM_NCMOUSEMOVE = 0xA0
private const val WM_NCLBUTTONDOWN = 0xA1
private const val WM_NCLBUTTONUP = 0xA2
private const val WM_NCLBUTTONDBLCLK = 0xA3
private const val WM_NCRBUTTONDOWN = 0xA4
private const val WM_NCRBUTTONUP = 0xA5
private const val WM_SYSCOMMAND = 0x112
private const val WM_PARENTNOTIFY = 0x210
private const val WM_NCMOUSELEAVE = 0x2A2
/** Not in Microsoft's documentation, but the same since Windows 95. */
private const val WM_POPUPSYSTEMMENU = 0x313
private const val HTTRANSPARENT = -1L
private const val SIZE_RESTORED = 0L
private const val SIZE_MAXIMIZED = 2L
private const val SC_MINIMIZE = 0xF020L
private const val SC_MAXIMIZE = 0xF030L
private const val SC_CLOSE = 0xF060L
private const val SC_RESTORE = 0xF120L
private const val VK_LBUTTON = 1
private const val TME_LEAVE = 0x2
private const val TME_NONCLIENT = 0x10
private const val MONITOR_DEFAULTTONEAREST = 2
private const val ABM_GETAUTOHIDEBAREX = 11
