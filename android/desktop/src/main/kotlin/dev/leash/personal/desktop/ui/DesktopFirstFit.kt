package dev.leash.personal.desktop.ui

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.SubcomposeLayout
import androidx.compose.ui.unit.Constraints

/**
 * Lays out the first of [count] variants of [content], widest first, whose natural width fits the width it is given (the
 * last one regardless), like SwiftUI's `ViewThatFits`: a control loses a whole label rather than get cut mid-word. The
 * candidates are measured off-screen and never placed; the chosen one is composed once more with `fill` set, to fill
 * the width if it wants to.
 */
@Composable
fun FirstFit(count: Int, modifier: Modifier = Modifier, content: @Composable (variant: Int, fill: Boolean) -> Unit) {
    SubcomposeLayout(modifier) { constraints ->
        val natural = constraints.copy(minWidth = 0, maxWidth = Constraints.Infinity)
        val variant = (0 until count - 1).firstOrNull { i ->
            subcompose(i) { content(i, false) }.maxOfOrNull { it.measure(natural).width }.let { (it ?: 0) <= constraints.maxWidth }
        } ?: (count - 1)
        val placeables = subcompose(CHOSEN) { content(variant, true) }.map { it.measure(constraints) }
        val width = (placeables.maxOfOrNull { it.width } ?: 0).coerceIn(constraints.minWidth, constraints.maxWidth)
        val height = (placeables.maxOfOrNull { it.height } ?: 0).coerceIn(constraints.minHeight, constraints.maxHeight)
        layout(width, height) { placeables.forEach { it.place(0, (height - it.height) / 2) } }
    }
}

private const val CHOSEN = "chosen"
