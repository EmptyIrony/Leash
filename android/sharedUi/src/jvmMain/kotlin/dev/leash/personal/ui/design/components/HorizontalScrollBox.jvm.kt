package dev.leash.personal.ui.design.components

import androidx.compose.foundation.HorizontalScrollbar
import androidx.compose.foundation.LocalScrollbarStyle
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.ScrollbarStyle
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollbarAdapter
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isShiftPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.markdown.HorizontalScrollHost
import dev.leash.personal.ui.markdown.LocalTranscriptSelection
import dev.leash.personal.ui.markdown.ownsPresses

private val WHEEL_STEP = 64.dp

@Composable
internal actual fun HorizontalScrollBox(
    scroll: ScrollState,
    modifier: Modifier,
    barPadding: PaddingValues,
    content: @Composable (scrollModifier: Modifier) -> Unit,
) {
    val selection = LocalTranscriptSelection.current
    val host = remember(scroll) { HorizontalScrollHost(scroll) }
    if (selection != null) {
        DisposableEffect(selection, host) {
            selection.horizontalScrollers += host
            onDispose { selection.horizontalScrollers -= host }
        }
    }
    val style = horizontalScrollbarStyle()
    Layout(
        content = {
            Box(propagateMinConstraints = true) {
                content(Modifier.horizontalScroll(scroll))
            }
            Box(Modifier.fillMaxWidth().ownsPresses().padding(barPadding)) {
                HorizontalScrollbar(
                    adapter = rememberScrollbarAdapter(scroll),
                    modifier = Modifier.fillMaxWidth(),
                    style = style,
                )
            }
        },
        modifier = modifier
            .onPlaced { host.coordinates = it }
            .horizontalWheelScroll(scroll),
    ) { measurables, constraints ->
        // Measure the scrollable content first: ScrollNode sets scroll.maxValue synchronously inside measure(),
        // so overflow is already known on the very first frame (no Int.MAX_VALUE flash and no 1-frame height jump).
        val contentPlaceable = measurables[0].measure(constraints.copy(minHeight = 0))
        val width = contentPlaceable.width.coerceIn(constraints.minWidth, constraints.maxWidth)
        if (width <= 0 || !scroll.canScrollSideways) {
            layout(width, contentPlaceable.height) {
                contentPlaceable.placeRelative(0, 0)
            }
        } else {
            val barPlaceable = measurables[1].measure(Constraints.fixedWidth(width))
            layout(width, contentPlaceable.height + barPlaceable.height) {
                contentPlaceable.placeRelative(0, 0)
                barPlaceable.placeRelative(0, contentPlaceable.height)
            }
        }
    }
}

@Composable
private fun horizontalScrollbarStyle(): ScrollbarStyle {
    val base = LocalScrollbarStyle.current
    val c = Leash.colors
    val ink = c.textPrimary
    return remember(base, c.dark, ink) {
        base.copy(
            unhoverColor = ink.copy(alpha = if (c.dark) 0.22f else 0.16f),
            hoverColor = ink.copy(alpha = 0.50f),
        )
    }
}

/**
 * Handles Shift+vertical wheel (when an event arrives with vertical delta + Shift instead of AWT's swapped horizontal
 * delta) and unconsumed horizontal wheel over the scrollbar strip itself. Ordinary vertical wheel is left untouched so
 * the conversation transcript scrolls vertically.
 */
private fun Modifier.horizontalWheelScroll(scroll: ScrollState): Modifier = pointerInput(scroll) {
    val step = WHEEL_STEP.toPx()
    awaitPointerEventScope {
        while (true) {
            val ev = awaitPointerEvent(PointerEventPass.Main)
            if (ev.type != PointerEventType.Scroll) continue
            if (ev.changes.any { it.isConsumed } || !scroll.canScrollSideways) continue
            val delta = ev.changes.fold(Offset.Zero) { acc, c -> acc + c.scrollDelta }
            val dx = when {
                delta.x != 0f -> delta.x
                delta.y != 0f && ev.keyboardModifiers.isShiftPressed -> delta.y
                else -> 0f
            }
            if (dx != 0f) {
                scroll.dispatchRawDelta(dx * step)
                ev.changes.forEach { it.consume() }
            }
        }
    }
}
