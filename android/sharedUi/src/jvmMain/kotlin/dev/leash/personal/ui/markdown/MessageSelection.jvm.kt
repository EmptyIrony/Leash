package dev.leash.personal.ui.markdown

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusTarget
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.isPrimaryPressed
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.isShiftPressed
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.node.CompositionLocalConsumerModifierNode
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.currentValueOf
import androidx.compose.ui.node.requireLayoutCoordinates
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.toSize
import dev.leash.personal.ui.design.plainTextClipEntry
import kotlin.math.abs
import kotlin.math.sign
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

/** How far from a text a press may be to start a selection there: beside a line, or in the gap between two blocks. */
private val START_DISTANCE = 24.dp

/** How close to a horizontal scroller's left or right edge a drag must reach to scroll it sideways. */
private val HORIZONTAL_EDGE_ZONE = 8.dp

/** How fast a drag beyond the list's edge scrolls it, in dp per second: for each dp beyond it, at least and at most. */
private const val EDGE_SPEED = 20f
private val EDGE_SPEED_RANGE = 200f..6000f

/** A horizontally scrollable card (table, code block) registered with its enclosing [TranscriptSelection]. */
internal class HorizontalScrollHost(val scroll: ScrollState) {
    var coordinates: LayoutCoordinates? = null
}

internal val LocalTranscriptSelection = staticCompositionLocalOf<TranscriptSelection?> { null }

/** The mouse's selection in a list of messages: [modifier] is the list's, and each row goes in a [SelectableRow]. */
class TranscriptSelection internal constructor(internal val texts: TextSelection) {
    var modifier: Modifier = Modifier
        internal set

    internal var area: LayoutCoordinates? = null
    internal var bottomInset = 0f
    internal val horizontalScrollers = LinkedHashSet<HorizontalScrollHost>()

    internal var pressed by mutableStateOf(false)
    internal var dragging by mutableStateOf(false)
    private var pointer = Offset.Zero
    private var clicks = 0
    private var lastPress = 0L

    /** Whether the list may have the keyboard focus: only while something is selected. */
    internal var takesFocus = false

    /** Whether the list itself has it. */
    internal var focused = false

    private var clicked = false
    internal val clickedText: String? get() = if (clicked) texts.text() else null

    private class Hit(val text: SelectableTextNode, val layout: TextLayoutResult, val at: Offset, val bounds: Rect, val distance: Offset) {
        val inside get() = distance == Offset.Zero
        val offset = when {
            at.y < 0 -> 0
            at.y > bounds.height -> text.written(layout.layoutInput.text.length)
            else -> text.written(layout.getOffsetForPosition(at))
        }
    }

    /** The text at [at], or the nearest one the list shows: first by height, then along the line. */
    private fun hit(at: Offset): Hit? {
        val area = area?.takeIf { it.isAttached } ?: return null
        val bottom = area.size.height - bottomInset
        val y = at.y.coerceIn(0f, maxOf(0f, bottom - 1))
        var best: Hit? = null
        for (text in texts.drawn) {
            val node = (text as SelectableTextNode).takeIf { it.isAttached } ?: continue
            val layout = node.layout.value ?: continue
            val coordinates = node.requireLayoutCoordinates().takeIf { it.isAttached } ?: continue
            val raw = Rect(area.localPositionOf(coordinates), coordinates.size.toSize())
            val clipped = area.localBoundingBoxOf(coordinates, clipBounds = true)
            if (clipped.width <= 0f || clipped.height <= 0f || clipped.bottom <= 0 || clipped.top >= bottom) continue
            val distance = Offset(maxOf(clipped.left - at.x, at.x - clipped.right, 0f), maxOf(clipped.top - y, y - clipped.bottom, 0f))
            val b = best?.distance
            if (b == null || distance.y < b.y || (distance.y == b.y && distance.x < b.x)) {
                best = Hit(node, layout, Offset(at.x.coerceIn(clipped.left, clipped.right), y) - raw.topLeft, raw, distance)
            }
        }
        return best
    }

    /** What [clicks] take at [hit]: a place between two letters, a word or a paragraph. */
    private fun unit(hit: Hit): TextPart {
        val range = when (clicks) {
            1 -> TextRange(hit.offset)
            2 -> hit.layout.getWordBoundary(hit.layout.charAt(hit.at) ?: hit.layout.getOffsetForPosition(hit.at)).let { TextRange(hit.text.written(it.start), hit.text.written(it.end)) }
            else -> {
                val text = hit.text.text
                val start = text.lastIndexOf('\n', hit.offset - 1) + 1
                TextRange(start, text.indexOf('\n', hit.offset).takeIf { it >= 0 } ?: text.length)
            }
        }
        return TextPart(TextPoint(hit.text.place, range.start), TextPoint(hit.text.place, range.end))
    }

    /** The selection goes to where the pointer is, also when the list moved under it. */
    internal fun follow() {
        texts.extend(unit(hit(pointer) ?: return))
    }

    /** How far the pointer is above (negative) or below the part of the list one sees. */
    internal fun beyondEdge(): Float {
        val bottom = (area?.takeIf { it.isAttached } ?: return 0f).size.height - bottomInset
        return if (pointer.y < 0) pointer.y else maxOf(pointer.y - bottom, 0f)
    }

    /** Scrolls a horizontal scroller (table, code block) under the drag when the pointer reaches its left or right edge. */
    internal fun scrollHorizontally(dt: Float, density: Density) {
        if (dt <= 0f) return
        val area = area?.takeIf { it.isAttached } ?: return
        val edge = with(density) { HORIZONTAL_EDGE_ZONE.toPx() }
        for (host in horizontalScrollers) {
            val scroll = host.scroll
            if (scroll.maxValue == Int.MAX_VALUE || scroll.maxValue <= 0) continue
            val coords = host.coordinates?.takeIf { it.isAttached } ?: continue
            val bounds = Rect(area.localPositionOf(coords), coords.size.toSize())
            if (pointer.y !in bounds.top..bounds.bottom) continue
            val beyond = when {
                pointer.x >= bounds.right - edge && scroll.canScrollForward ->
                    (pointer.x - (bounds.right - edge)).coerceAtLeast(1f)
                pointer.x <= bounds.left + edge && scroll.canScrollBackward ->
                    (pointer.x - (bounds.left + edge)).coerceAtMost(-1f)
                else -> 0f
            }
            if (beyond != 0f) {
                scroll.dispatchRawDelta(edgeSpeed(beyond, density) * dt)
                break
            }
        }
    }

    private fun end() {
        pressed = false
        dragging = false
    }

    /**
     * Sees every event before the rows do. It leaves a press to them, so that a click on a link or a row still works, and takes the
     * moves and the release once the mouse was dragged.
     */
    internal suspend fun AwaitPointerEventScope.listen() {
        val slop = LINK_CLICK_SLOP.toPx()
        var from: Offset? = null   // where a drag would start
        try {
            while (true) {
                val ev = awaitPointerEvent(PointerEventPass.Initial)
                val change = ev.changes.firstOrNull() ?: continue
                val primary = ev.buttons.isPrimaryPressed
                when {
                    ev.type == PointerEventType.Scroll -> Unit
                    ev.type == PointerEventType.Press && ev.buttons.isSecondaryPressed && !primary ->
                        clicked = hit(change.position)?.let { TextPoint(it.text.place, it.offset) in texts } == true
                    ev.type == PointerEventType.Press && primary && !pressed -> {
                        from = if (press(ev, change, slop)) change.position else null
                    }
                    pressed && !primary -> {
                        if (dragging) change.consume()
                        end()
                    }
                    pressed -> {
                        pointer = change.position
                        val start = from
                        if (!dragging && start != null && (pointer - start).getDistance() > slop) dragging = true
                        if (dragging) {
                            change.consume()
                            follow()
                        }
                    }
                }
            }
        } finally {
            end()
        }
    }

    /** True when a drag may start here. */
    private suspend fun AwaitPointerEventScope.press(ev: PointerEvent, change: PointerInputChange, slop: Float): Boolean {
        pressed = true
        shown?.takeIf { it !== texts }?.clear()
        shown = texts
        val at = change.position
        val hit = hit(at)
        val again = change.uptimeMillis - lastPress < viewConfiguration.doubleTapTimeoutMillis && (at - pointer).getDistance() < slop
        clicks = if (again && hit?.inside == true) clicks + 1 else 1
        lastPress = change.uptimeMillis
        pointer = at
        if (hit == null || hit.distance.y > START_DISTANCE.toPx() || (!hit.inside && takenByAnother())) {
            texts.clear()
            return false
        }
        if (ev.keyboardModifiers.isShiftPressed && texts.anchored) {
            change.consume()
            clicks = 1
            texts.extend(unit(hit))
            dragging = true
        } else {
            texts.start(unit(hit))
            if (clicks > 1) {
                change.consume()
                dragging = true
            }
        }
        return true
    }

    internal fun leave() {
        if (shown === texts) shown = null
    }

    /** Whether something under the press (a button, a row that opens) took it; a text in such a row can still be selected. */
    private suspend fun AwaitPointerEventScope.takenByAnother(): Boolean = awaitPointerEvent(PointerEventPass.Main).changes.any { it.isConsumed }

    private companion object {
        /** There is one keyboard focus, so there is one selection, also with two conversations side by side. */
        var shown: TextSelection? = null
    }
}

/**
 * One selection over the messages of a list, for as long as [key] is the same. [list] scrolls by [scrollBy] when a drag goes beyond
 * its edge ([bottomInset] is what covers its end). The rows need not be composed: what is copied comes from [rows].
 */
@Composable
fun rememberTranscriptSelection(
    key: Any?,
    rows: TranscriptRows,
    list: LazyListState?,
    bottomInset: Dp = 0.dp,
    scrollBy: (Float) -> Unit = { list?.dispatchRawDelta(it) },
): TranscriptSelection {
    val s = remember(key) { TranscriptSelection(TextSelection(rows)) }
    val density = LocalDensity.current
    SideEffect {
        s.texts.rows = rows
        s.bottomInset = with(density) { bottomInset.toPx() }
    }
    val focus = remember(key) { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val returnFocus by rememberUpdatedState(LocalReturnFocus.current)
    val clipboard by rememberUpdatedState(LocalClipboard.current)
    val scope = rememberCoroutineScope()

    // The focus follows the selection once the button is up: Ctrl+C goes to the list while something is selected in it, and back to
    // the composer afterwards. A press that selects nothing never takes it from the composer.
    LaunchedEffect(s) {
        snapshotFlow { s.texts.any to s.pressed }.collect { (any, pressed) ->
            if (pressed || any == s.takesFocus) return@collect
            if (any) {
                s.takesFocus = true
                focus.requestFocus()
            } else {
                if (s.focused) returnFocus?.invoke() ?: focusManager.clearFocus()
                s.takesFocus = false
            }
        }
    }

    DisposableEffect(s) { onDispose { s.leave() } }

    // While the mouse is dragged: the list may move under it (the wheel, a growing answer, the edge), and beyond an edge it scrolls.
    val currentScrollBy by rememberUpdatedState(scrollBy)
    LaunchedEffect(s, density) {
        snapshotFlow { s.dragging }.collectLatest { dragging ->
            if (!dragging) return@collectLatest
            var last = withFrameNanos { it }
            while (true) withFrameNanos { now ->
                val dt = (now - last) / 1_000_000_000f
                s.follow()
                val beyond = s.beyondEdge()
                if (beyond != 0f) currentScrollBy(edgeSpeed(beyond, density) * dt)
                s.scrollHorizontally(dt, density)
                last = now
            }
        }
    }

    s.modifier = remember(s) {
        Modifier
            .onPlaced { s.area = it }
            .pointerInput(s) { awaitPointerEventScope { with(s) { listen() } } }
            .onPreviewKeyEvent { e ->
                val copies = (e.key == Key.C && e.isCtrlPressed) || e.key == Key.Copy
                val all = e.key == Key.A && e.isCtrlPressed
                if (!(copies || all) || !s.texts.any) return@onPreviewKeyEvent false
                if (e.type == KeyEventType.KeyDown) {
                    if (all) s.texts.selectAll()
                    else s.texts.text()?.let { scope.launch { clipboard.setClipEntry(plainTextClipEntry("message", it)) } }
                }
                true
            }
            .focusRequester(focus)
            .onFocusChanged {
                // the list's own focus: a button or a command's output in it may have it instead
                val lost = s.focused && !it.isFocused
                s.focused = it.isFocused
                if (lost) s.texts.clear()
            }
            .focusProperties { canFocus = s.takesFocus }
            .focusTarget()
    }
    return s
}

private fun edgeSpeed(beyond: Float, density: Density): Float = with(density) {
    (abs(beyond.toDp().value) * EDGE_SPEED).coerceIn(EDGE_SPEED_RANGE).dp.toPx() * sign(beyond)
}

/** A row of a list with [selection]; [key] is the one the row has in its [TranscriptRows]. */
@Composable
fun SelectableRow(selection: TranscriptSelection, key: Any, content: @Composable () -> Unit) {
    val row = remember(selection, key) { Row(selection, key) }
    CompositionLocalProvider(LocalSelectionRow provides row, LocalTranscriptSelection provides selection, content = content)
}

private class Row(private val selection: TranscriptSelection, private val key: Any) : SelectionRow {
    override var unfolded: Boolean
        get() = key in selection.texts.unfolded
        set(value) { if (value) selection.texts.unfolded += key else selection.texts.unfolded -= key }

    override fun message(number: Int): SelectableMessage = object : SelectableMessage {
        override val clickedText get() = selection.clickedText

        override fun text(index: Long, text: String, layout: State<TextLayoutResult?>, drawn: DrawnWords?): Modifier =
            Modifier.pointerHoverIcon(PointerIcon.Text).then(SelectableTextElement(selection.texts, TextPlace(key, number, index), text, layout, drawn))
    }
}

@Composable
internal actual fun OwnSelection(blocks: () -> List<MessageBlocks>, content: @Composable () -> Unit) {
    val current by rememberUpdatedState(blocks)
    val rows = remember { TranscriptRows(1, { Unit }) { _, _ -> current() } }
    val selection = rememberTranscriptSelection(Unit, rows, list = null)
    Box(selection.modifier, propagateMinConstraints = true) { SelectableRow(selection, Unit, content) }
}

private data class SelectableTextElement(
    val selection: TextSelection, val place: TextPlace, val text: String, val layout: State<TextLayoutResult?>, val drawn: DrawnWords?,
) : ModifierNodeElement<SelectableTextNode>() {
    override fun create() = SelectableTextNode(selection, place, text, layout, drawn)

    override fun update(node: SelectableTextNode) = node.update(selection, place, text, layout, drawn)
}

/** A text on screen: found by the pointer, and painted under its letters where it is selected. */
private class SelectableTextNode(
    private var selection: TextSelection, var place: TextPlace, text: String, var layout: State<TextLayoutResult?>, private var drawn: DrawnWords?,
) : Modifier.Node(), DrawModifierNode, CompositionLocalConsumerModifierNode, DrawnText {
    private var selected: TextRange? by mutableStateOf(null)

    var text: String = text
        private set

    /** The place in [text] for one in its [layout]. */
    fun written(offset: Int): Int = (drawn?.written(offset) ?: offset).coerceAtMost(text.length)

    override fun onAttach() {
        selection.drawn += this
        selectionChanged()
    }

    override fun onDetach() {
        selection.drawn -= this
    }

    fun update(selection: TextSelection, place: TextPlace, text: String, layout: State<TextLayoutResult?>, drawn: DrawnWords?) {
        if (selection !== this.selection) {
            this.selection.drawn -= this
            selection.drawn += this
        }
        val old = this.text
        val stays = selection === this.selection && place == this.place
        this.selection = selection
        this.place = place
        this.text = text
        this.layout = layout
        this.drawn = drawn
        if (stays && old != text) selection.textChanged(place, old, text)
        selectionChanged()
    }

    override fun selectionChanged() {
        selected = selection.of(place)
    }

    override fun ContentDrawScope.draw() {
        val range = selected
        val l = layout.value
        if (range != null && l != null) {
            val length = l.layoutInput.text.length
            val start = drawn?.drawn(range.start) ?: range.start
            val end = drawn?.drawn(range.end, end = true) ?: range.end
            val path = l.getPathForRange(start.coerceAtMost(length), end.coerceAtMost(length))
            val color = currentValueOf(LocalTextSelectionColors).backgroundColor
            if (l.hasVisualOverflow) clipRect { drawPath(path, color) } else drawPath(path, color)
        }
        drawContent()
    }
}
