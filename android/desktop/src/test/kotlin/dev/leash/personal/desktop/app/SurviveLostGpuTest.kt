package dev.leash.personal.desktop.app

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Modifier
import androidx.compose.ui.awt.ComposeWindow
import androidx.compose.ui.awt.SwingWindow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.window.launchApplication
import com.sun.jna.Function
import com.sun.jna.Pointer
import com.sun.jna.platform.win32.Guid
import com.sun.jna.ptr.PointerByReference
import java.awt.Frame
import java.awt.Window
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.Canvas
import org.jetbrains.skiko.GraphicsApi
import org.jetbrains.skiko.SkiaLayer
import org.jetbrains.skiko.SkikoRenderDelegate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeFalse
import org.junit.Assume.assumeTrue
import org.junit.Test

class SurviveLostGpuTest {
    private class FakeGpu : WindowGpu {
        override var direct3d = true
        var gone = false
        /** There is a card to start anew with. */
        var card = true
        val renewed = mutableListOf<Boolean>()
        override fun lost() = direct3d && gone
        override fun renew(direct3d: Boolean) {
            renewed += direct3d
            this.direct3d = direct3d && card
            if (this.direct3d) gone = false
        }
    }

    private val gpu = FakeGpu()
    private var time = 0L
    private var drawn = 0
    private val pauses = mutableListOf<Int>()
    private var retry: (() -> Unit)? = null
    private val guard = LostGpuGuard(
        object : SkikoRenderDelegate {
            override fun onRender(canvas: Canvas, width: Int, height: Int, nanoTime: Long) { drawn++ }
        },
        gpu, { time },
    ) { ms, again ->
        pauses += ms
        retry = again
        AutoCloseable { retry = null }
    }

    private fun frame() = Bitmap().use { b ->
        b.allocN32Pixels(8, 8)
        Canvas(b).use { guard.onRender(it, 8, 8, 0) }
    }

    private fun wake() = retry!!.also { retry = null }()

    @Test fun aLostDeviceIsReplacedBeforeTheFrame() {
        frame()
        assertEquals(emptyList<Boolean>(), gpu.renewed)
        gpu.gone = true
        repeat(3) { frame() }
        assertEquals(listOf(true), gpu.renewed)
        assertEquals(4, drawn)
        assertEquals(null, retry)
    }

    @Test fun withoutACardItDrawsInSoftwareUntilThereIsOne() {
        gpu.gone = true
        gpu.card = false
        repeat(3) { frame() }
        assertEquals(listOf(true), gpu.renewed)
        repeat(8) { wake(); frame() }
        assertEquals(listOf(1_000, 2_000, 4_000, 8_000, 16_000, 32_000, 60_000, 60_000, 60_000), pauses)
        gpu.card = true
        wake()
        repeat(3) { frame() }
        assertTrue(gpu.direct3d)
        assertEquals(null, retry)
        assertEquals(10, gpu.renewed.size)
    }

    @Test fun aDeviceThatIsLostAgainAtOnceIsLeftAloneForAWhile() {
        gpu.gone = true
        frame()
        time += 500
        gpu.gone = true
        repeat(3) { frame() }
        assertEquals(listOf(true, false), gpu.renewed)
        wake()
        assertEquals(listOf(true, false, true), gpu.renewed)
        time += LostGpuGuard.SETTLED_MS
        gpu.gone = true
        frame()
        assertEquals(listOf(true, false, true, true), gpu.renewed)
    }

    @Test fun whatSkikoGivesUpAfterARenewalIsTriedAgain() {
        gpu.direct3d = false
        frame()
        assertEquals("a window that never drew with Direct3D is left as it is", null, retry)
        gpu.direct3d = true
        gpu.gone = true
        frame()
        gpu.direct3d = false
        frame()
        wake()
        assertEquals(listOf(true, true), gpu.renewed)
    }

    @Test fun aClosedWindowTriesNothingMore() {
        gpu.gone = true
        gpu.card = false
        frame()
        guard.close()
        assertEquals(null, retry)
    }

    /** The two as in the window, the guard around the rest: also the kept picture is drawn with a device that is there. */
    @Test fun aDeviceLostWhileMinimizedIsReplacedAndNothingMoves() {
        var minimized = false
        val rest = MinimizedRest(object : SkikoRenderDelegate {
            override fun onRender(canvas: Canvas, width: Int, height: Int, nanoTime: Long) { drawn++ }
        }) { minimized }
        val both = LostGpuGuard(rest, gpu, { time }) { _, _ -> AutoCloseable {} }
        fun frames(n: Int) = Bitmap().use { b ->
            b.allocN32Pixels(8, 8)
            Canvas(b).use { c -> repeat(n) { both.onRender(c, 8, 8, 0) } }
        }
        frames(1)
        minimized = true
        rest.look()
        frames(3)
        assertEquals(2, drawn)
        gpu.gone = true
        frames(3)
        assertEquals(listOf(true), gpu.renewed)
        assertEquals(2, drawn)
        minimized = false
        rest.look()
        frames(2)
        assertEquals(listOf(true), gpu.renewed)
        assertEquals(4, drawn)
    }

    /**
     * A real window, far off the screen, whose own device is removed: for this process only, the card and its driver go on.
     * Without the guard the change of size ends the process.
     */
    @Test fun aWindowWhoseDeviceIsRemovedGoesOnWithANewOne() = inWindow { window, layer ->
        val gpu = SkikoGpu.of(layer)!!
        assertFalse(gpu.lost())
        assertNotNull("skiko's device is not found", gpu.device)
        repeat(2) { n ->
            remove(gpu.device!!)
            assertTrue(gpu.lost())
            window.setSize(400 + 40 * n, 300)
            window.validate()
            // the second is lost soon after the first: software, and a second later Direct3D again
            withTimeout(5_000) { while (gpu.lost() || !gpu.direct3d) delay(20) }
            assertEquals(GraphicsApi.DIRECT3D, layer.renderApi)
            for (w in 500..700 step 50) {
                window.setSize(w, 320)
                window.validate()
                delay(30)
            }
            assertFalse(gpu.lost())
        }
    }

    /** It may draw nothing while it is minimized, so the loss is found when it comes back, here with another size at once. */
    @Test fun aWindowWhoseDeviceIsRemovedWhileMinimizedComesBack() = inWindow { window, layer ->
        val gpu = SkikoGpu.of(layer)!!
        assertFalse(gpu.lost())
        window.extendedState = Frame.ICONIFIED
        withTimeout(5_000) { while (window.extendedState and Frame.ICONIFIED == 0) delay(20) }
        delay(300)
        remove(gpu.device!!)
        delay(300)
        window.extendedState = Frame.NORMAL
        window.setSize(420, 300)
        window.validate()
        withTimeout(5_000) { while (gpu.lost() || !gpu.direct3d) delay(20) }
        for (w in 500..700 step 50) {
            window.setSize(w, 320)
            window.validate()
            delay(30)
        }
        assertFalse(gpu.lost())
        assertEquals(GraphicsApi.DIRECT3D, layer.renderApi)
    }

    private fun inWindow(test: suspend (ComposeWindow, SkiaLayer) -> Unit) {
        assumeFalse(java.awt.GraphicsEnvironment.isHeadless())
        runBlocking(Dispatchers.Swing) {
            var window: ComposeWindow? = null
            val app = launchApplication {
                SwingWindow(
                    visible = true,
                    create = {
                        ComposeWindow().apply {
                            type = Window.Type.UTILITY
                            focusableWindowState = false
                            setBounds(-6000, 100, 300, 200)
                            window = this
                        }
                    },
                    dispose = { it.dispose() },
                ) {
                    RestWhileMinimized(this.window)
                    SurviveLostGpu(this.window)
                    Box(Modifier.fillMaxSize().background(Color.Red))
                }
            }
            try {
                withTimeout(10_000) { while (window?.isShowing != true) delay(10) }
                delay(300)
                val layer = skiaLayer(window!!.contentPane)!!
                assumeTrue("no graphics card for Direct3D 12", layer.renderApi == GraphicsApi.DIRECT3D)
                test(window, layer)
            } finally {
                app.cancel()
                window?.dispose()
            }
        }
    }

    /** ID3D12Device5::RemoveDevice. */
    private fun remove(device: Pointer) {
        fun method(of: Pointer, n: Long) = Function.getFunction(of.getPointer(0).getPointer(n * 8))
        val five = PointerByReference()
        val iid = Guid.GUID("{8b4f173b-2fea-4b80-8f58-4307191ab95d}").apply { write() }
        assertEquals(0, method(device, 0).invokeInt(arrayOf(device, iid.pointer, five)))
        method(five.value, 58).invokeVoid(arrayOf(five.value))
        method(five.value, 2).invokeInt(arrayOf(five.value))
    }
}