package dev.leash.personal.ui.markdown

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import dev.leash.personal.ui.chat.decodedSize
import org.jetbrains.skia.Image
import org.jetbrains.skia.Rect
import org.jetbrains.skia.Surface

// Skia decodes what the desktop can show (PNG, JPEG, GIF, WebP, BMP, ICO); a large image is drawn down to maxPx.
internal actual fun decodeImageBitmap(bytes: ByteArray, maxPx: Int): ImageBitmap? {
    val image = try { Image.makeFromEncoded(bytes) } catch (e: IllegalArgumentException) { return null }
    val (w, h) = decodedSize(image.width, image.height, maxPx)
    if (w == image.width && h == image.height) return image.toComposeImageBitmap()
    val surface = Surface.makeRasterN32Premul(w, h)
    surface.canvas.drawImageRect(image, Rect.makeWH(w.toFloat(), h.toFloat()))
    return surface.makeImageSnapshot().toComposeImageBitmap()
}
