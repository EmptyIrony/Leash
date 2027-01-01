package dev.leash.personal.desktop.app

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import java.awt.Component
import java.awt.Container
import java.awt.Frame
import java.awt.event.ComponentAdapter
import java.awt.event.ComponentEvent
import java.awt.event.WindowAdapter
import java.awt.event.WindowEvent
import javax.swing.JFrame
import org.jetbrains.skia.Canvas
import org.jetbrains.skia.Picture
import org.jetbrains.skia.PictureRecorder
import org.jetbrains.skia.Rect
import org.jetbrains.skiko.SkiaLayer
import org.jetbrains.skiko.SkikoRenderDelegate

/**
 * Windows lets a minimized window go on drawing: whatever moves in it would be drawn for nobody, at the full frame rate.
 * Meanwhile Compose gets no frames, so animations stand still and go on from there, as in a window in the tray. The window
 * keeps its last picture, which is what it shows when it comes back, until the next frame is drawn.
 */
@Composable
fun RestWhileMinimized(window: JFrame) {
    DisposableEffect(window) {
        val layer = skiaLayer(window.contentPane)
        val real = layer?.renderDelegate
        if (layer == null || real == null) return@DisposableEffect onDispose {}
        val rest = MinimizedRest(real) { window.extendedState and Frame.ICONIFIED != 0 }
        fun look() {
            if (!rest.look()) layer.needRender()
        }
        val state = object : WindowAdapter() {
            override fun windowStateChanged(e: WindowEvent) = look()
        }
        // closed into the tray while minimized and shown again: no change of the state is told then
        val shown = object : ComponentAdapter() {
            override fun componentShown(e: ComponentEvent) = look()
        }
        layer.renderDelegate = rest
        window.addWindowStateListener(state)
        window.addComponentListener(shown)
        onDispose {
            window.removeWindowStateListener(state)
            window.removeComponentListener(shown)
            if (layer.renderDelegate === rest) layer.renderDelegate = real
            rest.close()
        }
    }
}

internal fun skiaLayer(c: Component): SkiaLayer? =
    c as? SkiaLayer ?: (c as? Container)?.components?.firstNotNullOfOrNull(::skiaLayer)

/** Draws with [real], but while the window is [minimized] only the picture [real] drew last. */
internal class MinimizedRest(private val real: SkikoRenderDelegate, private val minimized: () -> Boolean) : SkikoRenderDelegate, AutoCloseable {
    private var resting = false
    private var picture: Picture? = null
    private var width = 0
    private var height = 0

    /** To be called when the window may have been minimized or come back. Returns whether it rests now. */
    fun look(): Boolean {
        resting = minimized()
        if (!resting) close()
        return resting
    }

    override fun onRender(canvas: Canvas, width: Int, height: Int, nanoTime: Long) {
        // asked again only while resting, so that a window that came back unnoticed does not stay still
        if (!resting || !look()) return real.onRender(canvas, width, height, nanoTime)
        val last = picture?.takeIf { this.width == width && this.height == height } ?: record(width, height, nanoTime)
        canvas.drawPicture(last)
    }

    private fun record(width: Int, height: Int, nanoTime: Long): Picture {
        close()
        this.width = width
        this.height = height
        return PictureRecorder().use { r ->
            real.onRender(r.beginRecording(Rect.makeWH(width.toFloat(), height.toFloat())), width, height, nanoTime)
            r.finishRecordingAsPicture()
        }.also { picture = it }
    }

    override fun close() {
        picture?.close()
        picture = null
    }
}
