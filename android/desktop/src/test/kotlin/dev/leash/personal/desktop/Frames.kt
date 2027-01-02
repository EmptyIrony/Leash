package dev.leash.personal.desktop

import androidx.compose.ui.ImageComposeScene
import org.jetbrains.skia.Bitmap

/**
 * Draws a frame that nobody looks at. The picture [ImageComposeScene.render] returns is a copy of all its pixels outside the
 * Java heap, and it stays until the next collection, which a small heap hardly ever asks for: unclosed, the pictures of these
 * tests took 12 GB and brought CI's Linux machine down.
 */
internal fun ImageComposeScene.draw(nanoTime: Long) = render(nanoTime).close()

/** The pixels of the next frame; to be closed where there are many. */
internal fun ImageComposeScene.pixels(nanoTime: Long): Bitmap = render(nanoTime).use(Bitmap::makeFromImage)
