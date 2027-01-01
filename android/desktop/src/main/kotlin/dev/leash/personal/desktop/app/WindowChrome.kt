package dev.leash.personal.desktop.app

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.tooling.ComposeToolingApi
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.awt.ComposeWindow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.painter.BitmapPainter
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.toComposeImageBitmap
import com.sun.jna.Native
import com.sun.jna.Platform
import com.sun.jna.Pointer
import com.sun.jna.platform.win32.WinDef
import com.sun.jna.ptr.IntByReference
import com.sun.jna.win32.StdCallLibrary
import java.awt.event.MouseAdapter
import java.awt.event.MouseEvent
import java.awt.image.BufferedImage
import javax.imageio.ImageIO
import javax.swing.Timer

/** Leash's mark (the Mac app icon's sizes): the title bar, the taskbar, Alt+Tab and the tray pick the size they draw. */
object AppIcon {
    val images: List<BufferedImage> = listOf(16, 32, 64, 128, 256).map { n ->
        AppIcon::class.java.getResourceAsStream("/icons/leash-$n.png").use { ImageIO.read(it) }
    }

    /** The tray's mark, scaled down smoothly from the 64 px image. */
    val tray: Painter = BitmapPainter(images[2].toComposeImageBitmap(), filterQuality = FilterQuality.High)
}

/**
 * Gives a window Leash's icon and takes its caption off ([NativeTitleBar], Windows 11), so the content draws the top row with
 * the window's buttons ([bar], [WindowButtons]). The frame stays native: snap layouts, resize edges, the shadow.
 *
 * Where the caption stays, it is painted in [caption] with [text] (DWM), dark or light with the theme, so it runs into the
 * window's own surface instead of the system grey. Windows 10 only takes the dark/light choice; other systems keep their frame.
 */
@Composable
fun WindowChrome(window: ComposeWindow, bar: TitleBar, caption: Color, text: Color, dark: Boolean) {
    DisposableEffect(window, bar) {
        val native = NativeTitleBar.install(window, bar)
        val popups = PopupWatch(window, bar)
        onDispose {
            popups.close()
            native?.close()
        }
    }
    LaunchedEffect(window) { window.iconImages = AppIcon.images }
    LaunchedEffect(window, caption, text, dark) {
        if (!Platform.isWindows()) return@LaunchedEffect
        // the native window exists once the frame is shown
        while (!window.isDisplayable) withFrameNanos { }
        window.background = java.awt.Color(caption.toArgb())
        val dwm = Dwm.lib ?: return@LaunchedEffect
        val hwnd = WinDef.HWND(Native.getWindowPointer(window) ?: return@LaunchedEffect)
        dwm.set(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, if (dark) 1 else 0)
        dwm.set(hwnd, DWMWA_CAPTION_COLOR, colorRef(caption))
        dwm.set(hwnd, DWMWA_TEXT_COLOR, colorRef(text))
    }
}

/**
 * Tells [bar] while a menu or another popup is open in [window]. They open and close after a click, a key or a move of the
 * pointer, so this looks then, and goes on looking while one is open.
 */
@OptIn(ComposeToolingApi::class)
private class PopupWatch(private val window: ComposeWindow, private val bar: TitleBar) : MouseAdapter(), AutoCloseable {
    private val timer = Timer(POPUP_LOOK_MS) { look() }

    init {
        window.addMouseListener(this)
        window.addMouseMotionListener(this)
    }

    // every popup is a layer of its own beside the window's content
    private fun look() {
        bar.contentTakesClicks = window.semanticsOwners.size > 1
        if (bar.contentTakesClicks) timer.start() else timer.stop()
    }

    override fun mouseMoved(e: MouseEvent) = look()
    override fun mousePressed(e: MouseEvent) = look()
    override fun mouseReleased(e: MouseEvent) = timer.start()
    override fun mouseExited(e: MouseEvent) = timer.start()

    override fun close() {
        timer.stop()
        window.removeMouseListener(this)
        window.removeMouseMotionListener(this)
    }

    private companion object {
        const val POPUP_LOOK_MS = 50
    }
}

/** A COLORREF: 0x00BBGGRR. */
private fun colorRef(c: Color): Int {
    val argb = c.toArgb()
    val r = argb shr 16 and 0xFF
    val g = argb shr 8 and 0xFF
    val b = argb and 0xFF
    return (b shl 16) or (g shl 8) or r
}

private const val DWMWA_USE_IMMERSIVE_DARK_MODE = 20
private const val DWMWA_CAPTION_COLOR = 35
private const val DWMWA_TEXT_COLOR = 36

@Suppress("FunctionName")
private interface Dwm : StdCallLibrary {
    fun DwmSetWindowAttribute(hwnd: WinDef.HWND, attribute: Int, value: Pointer, size: Int): Int

    companion object {
        val lib: Dwm? = runCatching { Native.load("dwmapi", Dwm::class.java) }.getOrNull()
    }
}

/** One 32-bit attribute; an unsupported one (an older Windows) returns an error HRESULT and changes nothing. */
private fun Dwm.set(hwnd: WinDef.HWND, attribute: Int, value: Int) {
    DwmSetWindowAttribute(hwnd, attribute, IntByReference(value).pointer, 4)
}
