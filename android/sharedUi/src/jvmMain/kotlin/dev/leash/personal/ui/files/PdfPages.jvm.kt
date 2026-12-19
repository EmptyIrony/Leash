package dev.leash.personal.ui.files

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.markdown.decodeImageBitmap
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.pdf_page
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.apache.pdfbox.Loader
import org.apache.pdfbox.pdmodel.PDDocument
import org.apache.pdfbox.rendering.ImageType
import org.apache.pdfbox.rendering.PDFRenderer
import org.jetbrains.compose.resources.stringResource

// Apache PDFBox draws the pages (Skia has no PDF reader)
internal actual val pdfPagesSupported: Boolean get() = true

/** Each page is rendered when it scrolls into view, one at a time (a PDFRenderer is not thread-safe), as wide as the view. */
@Composable
actual fun PdfPages(file: File, top: Dp, modifier: Modifier) {
    val doc = remember(file) { runCatching { Loader.loadPDF(file) }.getOrNull() }
    DisposableEffect(doc) { onDispose { runCatching { doc?.close() } } }
    if (doc == null) return
    val renderer = remember(doc) { PDFRenderer(doc) }
    val lock = remember(doc) { Mutex() }
    val total = doc.numberOfPages
    BoxWithConstraints(modifier.fillMaxSize()) {
        val widthPx = with(LocalDensity.current) { maxWidth.roundToPx() }
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(top = top, bottom = 32.dp, start = 12.dp, end = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            items((0 until total).toList(), key = { it }) { i ->
                val pageDesc = stringResource(Res.string.pdf_page, i + 1, total)
                val page by produceState<ImageBitmap?>(null, renderer, i, widthPx) {
                    value = withContext(Dispatchers.IO) { lock.withLock { renderPage(doc, renderer, i, widthPx) } }
                }
                val b = page
                val shape = RoundedCornerShape(4.dp)
                if (b != null) Image(b, pageDesc, Modifier.fillMaxWidth().aspectRatio(b.width.toFloat() / b.height).clip(shape), contentScale = ContentScale.FillWidth)
                else Box(Modifier.fillMaxWidth().aspectRatio(0.72f).clip(shape).background(Color.White.copy(alpha = 0.08f)))
            }
        }
    }
}

/** Page [index] at [widthPx] wide (at most 1600 px), on white; null when PDFBox can't draw it. */
private fun renderPage(doc: PDDocument, renderer: PDFRenderer, index: Int, widthPx: Int): ImageBitmap? = runCatching {
    val box = doc.getPage(index).cropBox
    val rotated = doc.getPage(index).rotation % 180 != 0
    val pageWidthPt = if (rotated) box.height else box.width
    val w = widthPx.coerceIn(1, 1600)
    // PDF points are 1/72 inch
    val scale = w / pageWidthPt.coerceAtLeast(1f)
    renderer.renderImage(index, scale, ImageType.RGB).toComposeImageBitmap()
}.getOrNull()

internal actual fun decodeImageFileBitmap(file: File, maxPx: Int): ImageBitmap? = decodeImageBitmap(file.readBytes(), maxPx)
