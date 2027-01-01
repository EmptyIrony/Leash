package dev.leash.personal.desktop.app

// What Windows is told about a point of a window whose caption is gone (WM_NCHITTEST). Whole pixels, no window here: see
// TitleBarHitTestTest. NativeTitleBar asks it on AWT's native thread.

/** A pixel rectangle; [right] and [bottom] are the first column and row outside. */
internal data class PxRect(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    fun contains(x: Int, y: Int) = x in left until right && y in top until bottom
}

/** The window's own buttons, leading to trailing. */
enum class WindowButton { Minimize, Maximize, Close }

/** The part of a window under a point, with Windows' number for it (HT...). */
internal enum class WindowPart(val code: Int) {
    Client(1), Caption(2), Minimize(8), Maximize(9), Close(20),
    Left(10), Right(11), Top(12), TopLeft(13), TopRight(14), Bottom(15), BottomLeft(16), BottomRight(17);

    val button: WindowButton?
        get() = when (this) {
            Minimize -> WindowButton.Minimize
            Maximize -> WindowButton.Maximize
            Close -> WindowButton.Close
            else -> null
        }

    companion object {
        fun of(button: WindowButton) = when (button) {
            WindowButton.Minimize -> Minimize
            WindowButton.Maximize -> Maximize
            WindowButton.Close -> Close
        }

        fun of(code: Int) = entries.firstOrNull { it.code == code }
    }
}

/**
 * Where the content put its top row, in pixels from the content's top left corner: [areas] drag the window wherever no
 * control of [controls] is, [buttons] are the window's own.
 */
internal data class TitleBarRegions(
    val areas: List<PxRect> = emptyList(),
    val controls: List<PxRect> = emptyList(),
    val buttons: Map<WindowButton, PxRect> = emptyMap(),
)

/**
 * The window on the screen: its outer bounds, and its content inside them. Left, right and bottom the frame Windows keeps
 * (invisible, for resizing) lies between the two; at the top the content reaches the edge.
 */
internal data class WindowFrame(val outer: PxRect, val client: PxRect, val maximized: Boolean, val resizable: Boolean)

/**
 * The part of the window at the screen point [x], [y]. With [contentTakesClicks] (a menu is open: a click anywhere closes it)
 * the drag areas are the content's.
 */
internal fun windowPartAt(x: Int, y: Int, frame: WindowFrame, regions: TitleBarRegions, contentTakesClicks: Boolean = false): WindowPart {
    val outer = frame.outer
    val client = frame.client
    val cx = x - client.left
    val cy = y - client.top
    val button = regions.buttons.entries.firstOrNull { it.value.contains(cx, cy) }?.key
    if (frame.resizable && !frame.maximized) {
        val edge = (outer.bottom - client.bottom).coerceAtLeast(MIN_EDGE)
        // over the window's buttons the edge is half as high, so they keep most of their height
        val top = y < client.top + if (button != null) edge / 2 else edge
        val left = x < client.left
        val right = x >= client.right
        val bottom = y >= client.bottom
        if (top || left || right || bottom) {
            // a corner reaches twice the frame's width along both sides
            val nearLeft = x < outer.left + 2 * edge
            val nearRight = x >= outer.right - 2 * edge
            val nearTop = y < outer.top + 2 * edge
            val nearBottom = y >= outer.bottom - 2 * edge
            return when {
                (top && nearLeft) || (left && nearTop) -> WindowPart.TopLeft
                (top && nearRight) || (right && nearTop) -> WindowPart.TopRight
                (bottom && nearLeft) || (left && nearBottom) -> WindowPart.BottomLeft
                (bottom && nearRight) || (right && nearBottom) -> WindowPart.BottomRight
                top -> WindowPart.Top
                left -> WindowPart.Left
                right -> WindowPart.Right
                else -> WindowPart.Bottom
            }
        }
    }
    return when {
        button != null -> WindowPart.of(button)
        contentTakesClicks -> WindowPart.Client
        regions.areas.any { it.contains(cx, cy) } && regions.controls.none { it.contains(cx, cy) } -> WindowPart.Caption
        else -> WindowPart.Client
    }
}

/** Where the content goes when Windows would put it at [standard] (below a caption) in a window of [proposed] bounds. */
internal fun contentBounds(proposed: PxRect, standard: PxRect, maximized: Boolean, hiddenTaskbar: ScreenEdge?): PxRect {
    // a maximized window hangs over the screen by its frame on every side: the content starts where the screen does
    val frame = proposed.bottom - standard.bottom
    val full = standard.copy(top = if (maximized) proposed.top + frame else proposed.top)
    // content over the whole screen counts as full screen, and a taskbar that hides itself would not come up over it
    return when (hiddenTaskbar.takeIf { maximized }) {
        null -> full
        ScreenEdge.Left -> full.copy(left = full.left + TASKBAR_STRIP)
        ScreenEdge.Top -> full.copy(top = full.top + TASKBAR_STRIP)
        ScreenEdge.Right -> full.copy(right = full.right - TASKBAR_STRIP)
        ScreenEdge.Bottom -> full.copy(bottom = full.bottom - TASKBAR_STRIP)
    }
}

/** A screen's sides, with Windows' numbers for them (ABE_...). */
internal enum class ScreenEdge(val code: Int) { Left(0), Top(1), Right(2), Bottom(3) }

private const val MIN_EDGE = 4
private const val TASKBAR_STRIP = 2
