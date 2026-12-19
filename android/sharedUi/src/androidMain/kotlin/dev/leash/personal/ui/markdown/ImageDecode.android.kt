package dev.leash.personal.ui.markdown

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import dev.leash.personal.ui.chat.decodeImage

internal actual fun decodeImageBitmap(bytes: ByteArray, maxPx: Int): ImageBitmap? = decodeImage(bytes, maxPx)?.asImageBitmap()
