package dev.leash.personal.ui.markdown

import androidx.compose.runtime.Composable

@Composable
internal actual fun OwnSelection(blocks: () -> List<MessageBlocks>, content: @Composable () -> Unit) = content()
