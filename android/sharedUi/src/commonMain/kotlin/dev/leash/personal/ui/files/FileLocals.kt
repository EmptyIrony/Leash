package dev.leash.personal.ui.files

import androidx.compose.runtime.staticCompositionLocalOf

/** Opens an image the transcript holds in memory (a photo in a message) in the viewer. */
val LocalOpenImage = staticCompositionLocalOf<(String, ByteArray) -> Unit> { { _, _ -> } }
