package dev.leash.personal.desktop.app

import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.Canvas
import org.jetbrains.skia.Color
import org.jetbrains.skiko.SkikoRenderDelegate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RestWhileMinimizedTest {
    private val colors = listOf(Color.RED, Color.GREEN, Color.BLUE, Color.YELLOW)
    private var drawn = 0
    private var minimized = false
    private val rest = MinimizedRest(object : SkikoRenderDelegate {
        override fun onRender(canvas: Canvas, width: Int, height: Int, nanoTime: Long) { canvas.clear(colors[drawn++]) }
    }) { minimized }

    /** The colour of a frame, drawn on an empty surface as the window's are. */
    private fun frame(size: Int = 8): Int = Bitmap().use { b ->
        b.allocN32Pixels(size, size)
        Canvas(b).use { rest.onRender(it, size, size, 0) }
        b.getColor(size - 1, size - 1)
    }

    @Test fun aMinimizedWindowKeepsItsPictureAndNothingMovesInIt() {
        assertEquals(Color.RED, frame())
        minimized = true
        assertTrue(rest.look())
        repeat(5) { assertEquals(Color.GREEN, frame()) }
        assertEquals(2, drawn)
        minimized = false
        assertFalse(rest.look())
        assertEquals(Color.BLUE, frame())
        assertEquals(Color.YELLOW, frame())
    }

    @Test fun aWindowThatCameBackUnnoticedDrawsAgain() {
        minimized = true
        rest.look()
        repeat(2) { assertEquals(Color.RED, frame()) }
        minimized = false
        assertEquals(Color.GREEN, frame())
    }

    @Test fun aPictureOfAnotherSizeIsDrawnAnew() {
        minimized = true
        rest.look()
        assertEquals(Color.RED, frame())
        assertEquals(Color.GREEN, frame(16))
        assertEquals(Color.GREEN, frame(16))
    }
}
