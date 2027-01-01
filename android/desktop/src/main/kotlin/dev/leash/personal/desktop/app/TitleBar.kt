package dev.leash.personal.desktop.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.shell_close
import dev.leash.personal.desktop.res.window_maximize
import dev.leash.personal.desktop.res.window_minimize
import dev.leash.personal.desktop.res.window_restore
import dev.leash.personal.desktop.ui.DeskTooltipLabel
import dev.leash.personal.ui.design.Leash
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import org.jetbrains.compose.resources.stringResource

/**
 * One window's top row, where the native title bar is gone (the Mac's unified toolbar): what the content tells Windows about
 * it ([titleBarArea], [titleBarControl]) and what Windows says of the three buttons. The content belongs to the Swing thread;
 * [regions] and [contentTakesClicks] are read on AWT's native thread.
 */
@Stable
class TitleBar {
    /** The content reaches the window's top edge and draws the buttons. False: the native title bar is there. */
    var fused by mutableStateOf(false)
    var maximized by mutableStateOf(false)
    var hovered by mutableStateOf<WindowButton?>(null)
    var pressed by mutableStateOf<WindowButton?>(null)

    /** Does what a click on a button does. */
    var act: (WindowButton) -> Unit = {}

    /** The pointer went down on the drag area: what closes on a click outside closes. */
    var onDragAreaPressed: () -> Unit = {}

    @Volatile internal var regions = TitleBarRegions()
        private set

    /** A menu or another popup is open: the next click is its, also in the drag area. */
    @Volatile internal var contentTakesClicks = false

    private val areas = LinkedHashMap<Any, PxRect>()
    private val controls = LinkedHashMap<Any, PxRect>()
    private val buttons = LinkedHashMap<WindowButton, PxRect>()

    internal fun place(part: Any, kind: Kind, bounds: Rect?) {
        val px = bounds?.let { PxRect(floor(it.left).toInt(), floor(it.top).toInt(), ceil(it.right).toInt(), ceil(it.bottom).toInt()) }
        val changed = when (kind) {
            Kind.Area -> areas.set(part, px)
            Kind.Control -> controls.set(part, px)
            Kind.Button -> buttons.set(part as WindowButton, px)
        }
        if (changed) regions = TitleBarRegions(areas.values.toList(), controls.values.toList(), buttons.toMap())
    }

    private fun <K> LinkedHashMap<K, PxRect>.set(key: K, value: PxRect?): Boolean =
        if (value == null) remove(key) != null else put(key, value) != value

    internal enum class Kind { Area, Control, Button }

    companion object {
        /** Windows 11's own width. */
        val BUTTON_WIDTH = 46.dp
    }
}

/** Null where there is no window of our own around the content (screenshots, tests). */
val LocalTitleBar = staticCompositionLocalOf<TitleBar?> { null }

/** The width the window's buttons take at the end of the top row; nothing beside a native title bar. */
val TitleBar?.buttonsWidth: Dp get() = if (this?.fused == true) TitleBar.BUTTON_WIDTH * WindowButton.entries.size else 0.dp

/** Drags the window (double click: maximize, right click: the system menu) wherever no [titleBarControl] is. */
@Composable
fun Modifier.titleBarArea(): Modifier = placedIn(TitleBar.Kind.Area, remember { Any() })

/** Keeps its clicks inside a [titleBarArea]. */
@Composable
fun Modifier.titleBarControl(): Modifier = placedIn(TitleBar.Kind.Control, remember { Any() })

@Composable
private fun Modifier.placedIn(kind: TitleBar.Kind, part: Any): Modifier {
    val bar = LocalTitleBar.current ?: return this
    DisposableEffect(bar, part) { onDispose { bar.place(part, kind, null) } }
    return onGloballyPositioned { bar.place(part, kind, it.boundsInWindow()) }
}

/**
 * Minimize, maximize or restore, and close, as Windows 11 draws them, at the full height of the top row. The pointer over them
 * is Windows' (that is what opens the snap layouts), so hover and press come from [TitleBar] and not from Compose.
 */
@Composable
fun WindowButtons(bar: TitleBar, modifier: Modifier = Modifier, height: Dp = TOOLBAR_HEIGHT, buttons: List<WindowButton> = WindowButton.entries) {
    if (!bar.fused) return
    Row(modifier.height(height)) { buttons.forEach { WindowButtonView(bar, it) } }
}

@Composable
private fun WindowButtonView(bar: TitleBar, button: WindowButton) {
    val name = stringResource(
        when (button) {
            WindowButton.Minimize -> Res.string.window_minimize
            WindowButton.Maximize -> if (bar.maximized) Res.string.window_restore else Res.string.window_maximize
            WindowButton.Close -> Res.string.shell_close
        },
    )
    val over = bar.hovered == button
    // as in Windows: a button held down looks pressed only while the pointer is on it, and the others stay quiet meanwhile
    val look = when {
        !over || (bar.pressed != null && bar.pressed != button) -> ButtonLook.Rest
        bar.pressed == button -> ButtonLook.Pressed
        else -> ButtonLook.Hover
    }
    val colors = windowButtonColors(button, look, LocalWindowInfo.current.isWindowFocused, Leash.colors.dark)
    Box(
        Modifier.width(TitleBar.BUTTON_WIDTH).fillMaxSize()
            .placedIn(TitleBar.Kind.Button, button)
            .clearAndSetSemantics {
                role = Role.Button
                contentDescription = name
                onClick { bar.act(button); true }
            }
            .background(colors.fill),
    ) {
        Canvas(Modifier.fillMaxSize()) { glyph(button, bar.maximized, colors.ink) }
        if (look == ButtonLook.Hover) WindowButtonTooltip(name)
    }
}

internal enum class ButtonLook { Rest, Hover, Pressed }

internal data class WindowButtonColors(val fill: Color, val ink: Color)

/** Windows 11's caption button colours. An inactive window's buttons are pale until the pointer is on them. */
internal fun windowButtonColors(button: WindowButton, look: ButtonLook, active: Boolean, dark: Boolean): WindowButtonColors {
    val base = if (dark) Color.White else Color.Black
    if (button == WindowButton.Close && look != ButtonLook.Rest) {
        val red = Color(0xFFC42B1C)
        return if (look == ButtonLook.Hover) WindowButtonColors(red, Color.White) else WindowButtonColors(red.copy(alpha = 0.9f), Color.White.copy(alpha = 0.7f))
    }
    return when (look) {
        ButtonLook.Rest -> WindowButtonColors(Color.Transparent, base.copy(alpha = if (active) 0.9f else 0.36f))
        ButtonLook.Hover -> WindowButtonColors(base.copy(alpha = if (dark) 0.08f else 0.06f), base.copy(alpha = 0.9f))
        ButtonLook.Pressed -> WindowButtonColors(base.copy(alpha = if (dark) 0.05f else 0.035f), base.copy(alpha = 0.6f))
    }
}

/** The 10 dp glyph in the middle, its lines on whole pixels so they stay sharp at every scaling. */
private fun DrawScope.glyph(button: WindowButton, maximized: Boolean, ink: Color) {
    val line = density.roundToInt().coerceAtLeast(1).toFloat()
    val side = (10 * density).roundToInt().toFloat()
    val x = ((size.width - side) / 2).roundToInt().toFloat()
    val y = ((size.height - side) / 2).roundToInt().toFloat()
    val stroke = Stroke(line)
    val half = line / 2
    when (button) {
        WindowButton.Minimize -> drawRect(ink, Offset(x, y + ((side - line) / 2).roundToInt()), Size(side, line))
        WindowButton.Maximize -> {
            val round = CornerRadius(1.5f * density)
            if (!maximized) {
                drawRoundRect(ink, Offset(x + half, y + half), Size(side - line, side - line), round, stroke)
            } else {
                // two windows, the one behind showing above and to the right
                val step = (2 * density).roundToInt().toFloat()
                drawRoundRect(ink, Offset(x + half, y + step + half), Size(side - step - line, side - step - line), round, stroke)
                val r = 2.5f * density
                val right = x + side - half
                val top = y + half
                drawPath(
                    Path().apply {
                        moveTo(x + step + half, top)
                        lineTo(right - r, top)
                        quadraticTo(right, top, right, top + r)
                        lineTo(right, y + side - step - half)
                    },
                    ink,
                    style = stroke,
                )
            }
        }
        WindowButton.Close -> {
            drawLine(ink, Offset(x, y), Offset(x + side, y + side), line)
            drawLine(ink, Offset(x, y + side), Offset(x + side, y), line)
        }
    }
}

@Composable
private fun WindowButtonTooltip(text: String) {
    var shown by remember(text) { mutableStateOf(false) }
    LaunchedEffect(text) { delay(TOOLTIP_DELAY_MS); shown = true }
    if (shown) Popup(popupPositionProvider = BelowButton) { DeskTooltipLabel(text) }
}

private object BelowButton : PopupPositionProvider {
    override fun calculatePosition(anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection, popupContentSize: IntSize) = IntOffset(
        (anchorBounds.center.x - popupContentSize.width / 2).coerceIn(0, (windowSize.width - popupContentSize.width).coerceAtLeast(0)),
        anchorBounds.bottom + 2,
    )
}

private const val TOOLTIP_DELAY_MS = 600L
