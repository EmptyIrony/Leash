package dev.leash.personal.ui.design.components

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

/**
 * Whether a horizontal [ScrollState] is wider than its room, once measured. Before the first layout
 * [ScrollState.maxValue] is [Int.MAX_VALUE] ("not known", see `ScrollState.goesOn`).
 */
internal val ScrollState.canScrollSideways: Boolean
    get() = maxValue != Int.MAX_VALUE && maxValue > 0

/**
 * Wraps a horizontally scrollable block (table, code block, diff, output) inside a card.
 *
 * On Android, passes `Modifier.horizontalScroll(scroll)` straight to [content] with no extra chrome (touch scrolls).
 * On the desktop, places an always-visible horizontal scrollbar strip at the lower edge below [content] whenever
 * [scroll] overflows its room, handles Shift+wheel and sideways wheel, isolates scrollbar presses from text selection,
 * and registers the scroller so dragging a selection to its left or right edge scrolls it along.
 */
@Composable
internal expect fun HorizontalScrollBox(
    scroll: ScrollState,
    modifier: Modifier = Modifier,
    barPadding: PaddingValues = DEFAULT_HORIZONTAL_SCROLLBAR_PADDING,
    content: @Composable (scrollModifier: Modifier) -> Unit,
)

internal val DEFAULT_HORIZONTAL_SCROLLBAR_PADDING = PaddingValues(start = 10.dp, end = 10.dp, top = 2.dp, bottom = 4.dp)
