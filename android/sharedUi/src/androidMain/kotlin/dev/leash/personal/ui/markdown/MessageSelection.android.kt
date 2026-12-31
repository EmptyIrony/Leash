package dev.leash.personal.ui.markdown

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier

internal actual val pointerSelectsText: Boolean = false

@Composable
internal actual fun rememberMessageSelection(): MessageSelection? = null

@Composable
internal actual fun SelectableMessage(selection: MessageSelection?, content: @Composable () -> Unit) = content()

actual fun Modifier.messageSelectionArea(): Modifier = this
