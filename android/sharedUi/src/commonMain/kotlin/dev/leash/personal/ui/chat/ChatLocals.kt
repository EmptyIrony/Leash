package dev.leash.personal.ui.chat

import androidx.compose.runtime.staticCompositionLocalOf

/** Opens a file of the agent's host in the viewer (tool paths, links in the markdown, attachments); the app's file host sets it. */
val LocalOpenFile = staticCompositionLocalOf<(String) -> Unit> { {} }
