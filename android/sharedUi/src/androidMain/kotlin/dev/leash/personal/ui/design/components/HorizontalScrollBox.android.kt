package dev.leash.personal.ui.design.components

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier

@Composable
internal actual fun HorizontalScrollBox(
    scroll: ScrollState,
    modifier: Modifier,
    barPadding: PaddingValues,
    content: @Composable (scrollModifier: Modifier) -> Unit,
) {
    content(Modifier.horizontalScroll(scroll))
}
