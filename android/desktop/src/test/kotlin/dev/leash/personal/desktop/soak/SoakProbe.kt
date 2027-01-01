package dev.leash.personal.desktop.soak

import com.sun.jna.platform.win32.Kernel32
import com.sun.jna.platform.win32.WinNT
import com.sun.jna.ptr.IntByReference
import com.sun.jna.win32.StdCallLibrary
import com.sun.management.OperatingSystemMXBean
import androidx.compose.runtime.snapshots.Snapshot
import java.awt.Component
import java.lang.management.BufferPoolMXBean
import java.lang.management.ManagementFactory
import java.util.Locale
import javax.management.ObjectName
import kotlinx.coroutines.Job
import org.jetbrains.skia.Canvas
import org.jetbrains.skia.Graphics
import org.jetbrains.skiko.SkiaLayer
import org.jetbrains.skiko.SkikoRenderDelegate

/** What this process holds and spends, seen from inside. */
object SoakProbe {
    private val os = ManagementFactory.getOperatingSystemMXBean() as OperatingSystemMXBean
    private val memory = ManagementFactory.getMemoryMXBean()
    private val threads = ManagementFactory.getThreadMXBean()
    private val server = ManagementFactory.getPlatformMBeanServer()
    private val diagnostic = ObjectName("com.sun.management:type=DiagnosticCommand")

    @Suppress("FunctionName")
    private interface Gui : StdCallLibrary {
        fun GetGuiResources(process: WinNT.HANDLE, kind: Int): Int
    }
    @Suppress("FunctionName")
    private interface Handles : StdCallLibrary {
        fun GetProcessHandleCount(process: WinNT.HANDLE, count: IntByReference): Boolean
    }
    private val gui by lazy { com.sun.jna.Native.load("user32", Gui::class.java) }
    private val handles by lazy { com.sun.jna.Native.load("kernel32", Handles::class.java) }

    fun command(name: String, vararg args: String): String =
        server.invoke(diagnostic, name, arrayOf<Any>(args.toList().toTypedArray()), arrayOf(Array<String>::class.java.name)) as String

    fun collect() { repeat(3) { System.gc(); Thread.sleep(120) } }

    fun mb(bytes: Long) = String.format(Locale.ROOT, "%.1f", bytes / 1048576.0)

    fun cpuNanos(): Long = os.processCpuTime
    fun privateBytes(): Long = os.committedVirtualMemorySize

    /** Class name to (instances, bytes), of what is reachable: this collects first. */
    fun histogram(): Map<String, Pair<Long, Long>> = command("gcClassHistogram").lineSequence().mapNotNull { line ->
        val f = line.trim().split(Regex("\\s+"))
        if (f.size < 4 || !f[0].endsWith(":")) null else f[3] to ((f[1].toLongOrNull() ?: return@mapNotNull null) to (f[2].toLongOrNull() ?: return@mapNotNull null))
    }.toMap()

    fun line(jobs: Job): String {
        val heap = memory.heapMemoryUsage
        val process = Kernel32.INSTANCE.GetCurrentProcess()
        val open = IntByReference().also { handles.GetProcessHandleCount(process, it) }.value
        val direct = ManagementFactory.getPlatformMXBeans(BufferPoolMXBean::class.java).filter { it.name == "direct" }.sumOf { it.memoryUsed }
        val native = Regex("Total: reserved=\\d+KB, committed=(\\d+)KB").find(runCatching { command("vmNativeMemory", "summary") }.getOrDefault(""))?.groupValues?.get(1)?.toLong()
        return listOf(
            "heap" to mb(heap.used), "heapCommitted" to mb(heap.committed), "nonHeap" to mb(memory.nonHeapMemoryUsage.used), "direct" to mb(direct),
            "jvm" to (native?.let { mb(it * 1024) } ?: "-"), "private" to mb(privateBytes()), "threads" to threads.threadCount, "handles" to open,
            "gdi" to gui.GetGuiResources(process, 0), "user" to gui.GetGuiResources(process, 1), "jobs" to count(jobs),
            "skFont" to mb(Graphics.fontCacheUsed.toLong()), "skRes" to mb(Graphics.resourceCacheTotalUsed.toLong()),
        ).joinToString(" ") { (k, v) -> "$k=$v" }
    }

    /** What the graphics driver holds for this process (MB): its own memory and the computer's. Slow, a PowerShell each time. */
    fun gpu(): String = runCatching {
        val script = "(Get-Counter '\\GPU Process Memory(pid_" + ProcessHandle.current().pid() + "_*)\\*').CounterSamples | % { \$_.Path.Split('\\')[-1].Replace(' ', '') + '=' + [int](\$_.CookedValue/1MB) }"
        val p = ProcessBuilder("powershell", "-NoProfile", "-Command", script).redirectErrorStream(true).start()
        "gpu: " + p.inputStream.bufferedReader().readText().trim().lines().joinToString(" ") { it.trim() }
    }.getOrDefault("gpu: -")

    private fun count(job: Job): Int = job.children.sumOf { 1 + count(it) }

    private fun cpuByThread(): Map<String, Long> = threads.allThreadIds.toList().mapNotNull { id ->
        val info = threads.getThreadInfo(id) ?: return@mapNotNull null
        (info.threadName + "#" + id) to threads.getThreadCpuTime(id).coerceAtLeast(0)
    }.toMap()

    /** Counts the frames of a window and times what each one costs on the event thread. */
    class Frames(layer: SkiaLayer) {
        private val starts = ArrayList<Long>()
        private val costs = ArrayList<Long>()

        init {
            val real = layer.renderDelegate!!
            layer.renderDelegate = object : SkikoRenderDelegate {
                override fun onRender(canvas: Canvas, width: Int, height: Int, nanoTime: Long) {
                    val t = System.nanoTime()
                    real.onRender(canvas, width, height, nanoTime)
                    synchronized(starts) { starts += t; costs += System.nanoTime() - t }
                }
            }
        }

        fun take(): Pair<List<Long>, List<Long>> = synchronized(starts) { (starts.toList() to costs.toList()).also { starts.clear(); costs.clear() } }
    }

    fun layer(root: Component): SkiaLayer? = findComponent(root) { it is SkiaLayer } as SkiaLayer?

    private fun List<Long>.at(p: Double) = if (isEmpty()) "-" else String.format(Locale.ROOT, "%.1f", sorted()[((size - 1) * p).toInt()] / 1e6)

    /** Which state changes by itself within [ms]: type and last value, most often first. Something on screen follows each. */
    suspend fun restless(ms: Long): String {
        val seen = HashMap<Any, Int>()
        val stop = Snapshot.registerApplyObserver { changed, _ -> synchronized(seen) { changed.forEach { seen.merge(it, 1, Int::plus) } } }
        kotlinx.coroutines.delay(ms)
        stop.dispose()
        return synchronized(seen) { seen.entries.sortedByDescending { it.value }.take(8).joinToString("; ") { (k, n) -> "$n x " + k.toString().take(110) } }.ifEmpty { "nothing" }
    }

    fun picture(layer: SkiaLayer, to: java.io.File) {
        val bitmap = layer.screenshot() ?: return
        to.writeBytes(org.jetbrains.skia.Image.makeFromBitmap(bitmap).encodeToData()!!.bytes)
    }

    /** CPU, frames and the busiest threads while [block] runs. */
    suspend fun measure(name: String, frames: Frames, block: suspend () -> Unit): String {
        frames.take()
        val cpu = cpuNanos()
        val before = cpuByThread()
        val gc = ManagementFactory.getGarbageCollectorMXBeans().let { b -> b.sumOf { it.collectionCount } to b.sumOf { it.collectionTime } }
        val t = System.nanoTime()
        block()
        val took = (System.nanoTime() - t).toDouble()
        val used = cpuNanos() - cpu
        val (starts, costs) = frames.take()
        val gaps = starts.zipWithNext { a, b -> b - a }
        val busiest = cpuByThread().mapValues { (k, v) -> v - (before[k] ?: 0) }.entries.sortedByDescending { it.value }.take(4).filter { it.value > 0 }
        val gcs = ManagementFactory.getGarbageCollectorMXBeans().let { b -> b.sumOf { it.collectionCount } - gc.first to b.sumOf { it.collectionTime } - gc.second }
        return String.format(Locale.ROOT, "%-26s cpu=%5.1f%% of a core  fps=%5.1f  gap p50/p95/p99/max=%s/%s/%s/%s ms  record p50/p95/p99=%s/%s/%s ms  gc=%d (%d ms)  %s", name, used / took * 100,
            starts.size / (took / 1e9), gaps.at(.5), gaps.at(.95), gaps.at(.99), gaps.at(1.0), costs.at(.5), costs.at(.95), costs.at(.99), gcs.first, gcs.second,
            busiest.joinToString { String.format(Locale.ROOT, "%s %.1f%%", it.key.substringBefore('#'), it.value / took * 100) })
    }
}