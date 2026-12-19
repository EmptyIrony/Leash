package dev.leash.personal.ui.files

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.unit.Dp
import dev.leash.personal.ui.markdown.decodeImageBitmap
import java.io.File

// Skia renders no PDF and there is no PDF library on the desktop: a PDF loads as a file to open with another app
internal actual val pdfPagesSupported: Boolean get() = false

@Composable
actual fun PdfPages(file: File, top: Dp, modifier: Modifier) {}

internal actual fun decodeImageFileBitmap(file: File, maxPx: Int): ImageBitmap? = decodeImageBitmap(file.readBytes(), maxPx)
