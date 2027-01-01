package dev.leash.personal.desktop.app

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import com.sun.jna.Function
import com.sun.jna.Pointer
import javax.swing.JFrame
import javax.swing.Timer
import org.jetbrains.skia.Canvas
import org.jetbrains.skiko.GraphicsApi
import org.jetbrains.skiko.SkiaLayer
import org.jetbrains.skiko.SkikoRenderDelegate

/**
 * Windows can take the graphics card away from a running app: a driver is installed or hangs, the card is restarted. skiko
 * (0.150.2, and 0.158.0 still) does not look: the window keeps its last picture, and at the next change of its size the swap
 * chain has no buffers, which skiko reads all the same, and the process ends. So every frame asks the device first, and a lost
 * one is replaced before anything is drawn with it. To be used after [RestWhileMinimized], whose frames count too.
 */
@Composable
fun SurviveLostGpu(window: JFrame) {
    DisposableEffect(window) {
        val layer = skiaLayer(window.contentPane)
        val real = layer?.renderDelegate
        val gpu = layer?.let { SkikoGpu.of(it) }
        if (real == null || gpu == null) return@DisposableEffect onDispose {}
        val guard = LostGpuGuard(real, gpu) { ms, retry ->
            val timer = Timer(ms) { retry() }.apply { isRepeats = false; start() }
            AutoCloseable { timer.stop() }
        }
        layer.renderDelegate = guard
        onDispose {
            if (layer.renderDelegate === guard) layer.renderDelegate = real
            guard.close()
        }
    }
}

/** What a window draws with. */
internal interface WindowGpu {
    /** It draws through Direct3D, not in software. */
    val direct3d: Boolean
    /** Its Direct3D device is gone for good. */
    fun lost(): Boolean
    /** Starts anew, through Direct3D if that is wanted and there is a card, else in software; then draws a frame. */
    fun renew(direct3d: Boolean)
}

/**
 * Draws with [real], after a look at [gpu]. While there is no card the window draws in software, and [later] (milliseconds) tries
 * Direct3D again, ever more rarely. So it does when a new device is lost within [SETTLED_MS]: nothing is renewed frame by frame.
 */
internal class LostGpuGuard(
    private val real: SkikoRenderDelegate,
    private val gpu: WindowGpu,
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
    private val later: (ms: Int, retry: () -> Unit) -> AutoCloseable,
) : SkikoRenderDelegate, AutoCloseable {
    private var renewedAt: Long? = null
    private var pause = FIRST_PAUSE_MS
    private var waiting: AutoCloseable? = null

    override fun onRender(canvas: Canvas, width: Int, height: Int, nanoTime: Long) {
        if (waiting == null) {
            if (gpu.lost()) {
                val settled = renewedAt.let { it == null || now() - it >= SETTLED_MS }
                if (settled) pause = FIRST_PAUSE_MS
                System.err.println("Leash: the graphics device is lost")
                renew(direct3d = settled)
            } else if (renewedAt != null && !gpu.direct3d) {
                // skiko gave the new device up at its first frame
                tryLater()
            }
        }
        real.onRender(canvas, width, height, nanoTime)
    }

    private fun renew(direct3d: Boolean) {
        renewedAt = now()
        gpu.renew(direct3d)
        if (!gpu.direct3d) tryLater()
    }

    private fun tryLater() {
        waiting = later(pause) {
            waiting = null
            renew(direct3d = true)
        }
        pause = minOf(pause * 2, LAST_PAUSE_MS)
    }

    override fun close() {
        waiting?.close()
        waiting = null
    }

    internal companion object {
        const val FIRST_PAUSE_MS = 1_000
        const val LAST_PAUSE_MS = 60_000
        const val SETTLED_MS = 10_000L
    }
}

/**
 * skiko's own renderer behind [layer]. skiko keeps it to itself, so it is reached by name, and its device at the place it has in
 * skiko's native `DirectXDevice` (the window, the adapter, the device). `SurviveLostGpuTest` holds both to the skiko in use.
 */
internal class SkikoGpu private constructor(private val layer: SkiaLayer) : WindowGpu {
    private val manager = SkiaLayer::class.java.getDeclaredField("redrawerManager").apply { isAccessible = true }.get(layer)
    private val redrawer = manager.javaClass.getMethod("getRedrawer")
    private val start = manager.javaClass.getMethod("findNextWorkingRenderApi", Boolean::class.javaPrimitiveType)
    @Suppress("UNCHECKED_CAST")
    private val next = manager.javaClass.getDeclaredField("fallbackRenderApiQueue").apply { isAccessible = true }.get(manager) as MutableList<GraphicsApi>
    private val direct3dRedrawer = Class.forName("org.jetbrains.skiko.redrawer.Direct3DRedrawer")
    private val nativeDevice = direct3dRedrawer.getDeclaredField("device").apply { isAccessible = true }

    /** The renderer [device] and [removedReason] belong to. */
    private var known: Any? = null
    private var removedReason: Function? = null
    /** Its ID3D12Device. */
    var device: Pointer? = null
        private set

    override val direct3d: Boolean get() = direct3dRedrawer.isInstance(redrawer.invoke(manager))

    override fun lost(): Boolean {
        val current = redrawer.invoke(manager)
        if (current !== known) look(current)
        return (removedReason ?: return false).invokeInt(arrayOf(device)) < 0
    }

    private fun look(current: Any?) {
        known = current
        device = null
        removedReason = null
        if (!direct3dRedrawer.isInstance(current)) return
        val native = nativeDevice.getLong(current)
        if (native == 0L) return
        val p = Pointer(native)
        if (p.getLong(0) != layer.contentHandle) {
            System.err.println("Leash: skiko's graphics device is not where it was, a lost one goes unnoticed")
            return
        }
        device = p.getPointer(DEVICE_OFFSET)
        removedReason = Function.getFunction(device!!.getPointer(0).getPointer(GET_DEVICE_REMOVED_REASON * Long.SIZE_BYTES))
    }

    override fun renew(direct3d: Boolean) {
        // a window that is gone has no renderer either
        if (!layer.isDisplayable) return
        next.clear()
        if (direct3d) next += GraphicsApi.SOFTWARE_FAST
        next += GraphicsApi.SOFTWARE_COMPAT
        layer.renderApi = if (direct3d) GraphicsApi.DIRECT3D else GraphicsApi.SOFTWARE_FAST
        // as skiko itself does for a window that is shown again: the old renderer goes, then the first one that works starts
        try {
            start.invoke(manager, true)
        } catch (e: java.lang.reflect.InvocationTargetException) {
            System.err.println("Leash: nothing to draw with: " + e.cause)
            return
        }
        System.err.println("Leash: drawing anew with " + layer.renderApi)
        layer.needRender()
    }

    companion object {
        private const val DEVICE_OFFSET = 16L
        private const val GET_DEVICE_REMOVED_REASON = 37L

        /** Null when the window does not start with Direct3D, or skiko is not built as expected. */
        fun of(layer: SkiaLayer): SkikoGpu? = try {
            if (layer.renderApi == GraphicsApi.DIRECT3D) SkikoGpu(layer) else null
        } catch (e: ReflectiveOperationException) {
            System.err.println("Leash: skiko has changed, a lost graphics device goes unnoticed: " + e)
            null
        }
    }
}
