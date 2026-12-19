package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.components.TrayShell as DesignTrayShell

/** A glass tray above the composer (the design system's TrayShell with the chat's padding parameter). */
@Composable
fun TrayShell(modifier: Modifier = Modifier, contentPadding: PaddingValues = PaddingValues(14.dp), content: @Composable () -> Unit) =
    DesignTrayShell(modifier, contentPadding) { content() }
