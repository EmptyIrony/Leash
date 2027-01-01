package dev.leash.personal.desktop.workspace

import com.sun.jna.Platform
import com.sun.jna.platform.win32.Kernel32
import com.sun.jna.platform.win32.Tlhelp32
import com.sun.jna.platform.win32.WinBase
import com.sun.jna.platform.win32.WinDef
import java.util.concurrent.CancellationException
import java.util.concurrent.ConcurrentHashMap

/**
 * The requests this computer is working on, so that a cancel, switching Local Workspace off or losing the bridge stops
 * what they started. A job is opened before its work begins: a cancel that comes early still counts.
 */
class DesktopLocalJobs {
    private val jobs = ConcurrentHashMap<String, Job>()

    fun open(id: String): Job = Job().also { jobs[id] = it }
    fun close(id: String, job: Job) { jobs.remove(id, job) }
    fun cancel(id: String) { jobs[id]?.cancel() }
    fun running(): List<Job> = jobs.values.toList()

    class Job {
        private val lock = Any()
        private val stops = LinkedHashSet<() -> Unit>()
        private var cancelled = false

        fun cancel() {
            val running = synchronized(lock) {
                cancelled = true
                stops.toList()
            }
            running.forEach { stop -> runCatching { stop() } }
        }

        fun check() {
            if (synchronized(lock) { cancelled }) throw CancellationException("cancelled")
        }

        /** Runs `block`; a cancel meanwhile (or before) calls `stop`, which must make `block` return soon. */
        fun <T> during(stop: () -> Unit, block: () -> T): T {
            val late = synchronized(lock) {
                if (!cancelled) stops.add(stop)
                cancelled
            }
            if (late) {
                runCatching { stop() }
                throw CancellationException("cancelled")
            }
            val result = try {
                block()
            } catch (e: Exception) {
                check()
                throw e
            } finally {
                synchronized(lock) { stops.remove(stop) }
            }
            check()
            return result
        }
    }
}

/**
 * A process and what it started. Children are noted while it runs: they stay findable when the process quits before them.
 * Going through all processes of the computer takes milliseconds, so a [look] does it once, however many there are to ask about,
 * and a build that starts hundreds of short ones leaves none of them behind here.
 */
internal class ProcessTree(root: ProcessHandle, private val processes: Processes = Processes.System) {
    constructor(process: Process) : this(process.toHandle())

    /** What [ProcessTree] asks the system. */
    interface Processes {
        /** The numbers of the processes that run, by the number of the one that started them. */
        fun byStarter(): Map<Long, List<Long>>
        fun find(pid: Long): ProcessHandle?

        object System : Processes {
            override fun byStarter() = if (Platform.isWindows()) WindowsProcesses.byStarter() else
                ProcessHandle.allProcesses().toList().groupBy({ it.parent().map(ProcessHandle::pid).orElse(0) }, { it.pid() })
            override fun find(pid: Long): ProcessHandle? = ProcessHandle.of(pid).orElse(null)
        }
    }

    /** The process and those it started, as far as they run or ended since the last [look]. */
    private val known = linkedSetOf(root)
    /** How many of them there are. */
    internal val size: Int get() = synchronized(known) { known.size }

    fun look() = synchronized(known) {
        // before the list is made: one that ends after this is looked at once more
        val ended = known.filter { !it.isAlive }
        val byStarter = runCatching { processes.byStarter() }.getOrNull() ?: return@synchronized
        val open = ArrayDeque(known)
        while (open.isNotEmpty()) {
            val starter = open.removeFirst()
            val started = byStarter[starter.pid()] ?: continue
            // what an ended one left behind still names it, unless another process has its number by now
            if (!starter.isAlive && processes.find(starter.pid())?.isAlive == true) continue
            for (pid in started) {
                val process = processes.find(pid) ?: continue
                if (process !in known && process.isNoOlderThan(starter)) {
                    known += process
                    open += process
                }
            }
        }
        // they start nothing more
        known -= ended.toSet()
    }

    /** An older one was started by another process that had the same number before. */
    private fun ProcessHandle.isNoOlderThan(starter: ProcessHandle): Boolean {
        val own = info().startInstant().orElse(null) ?: return true
        return starter.info().startInstant().map { own >= it }.orElse(true)
    }

    fun anyAlive(): Boolean = synchronized(known) { known.any { it.isAlive } }

    fun kill() {
        look()
        end()
        // Again after the root is gone: it may have started one more in between.
        look()
        end()
    }

    private fun end() = synchronized(known) { known.forEach { runCatching { it.destroyForcibly() } } }
}

private object WindowsProcesses {
    fun byStarter(): Map<Long, List<Long>> {
        val list = Kernel32.INSTANCE.CreateToolhelp32Snapshot(Tlhelp32.TH32CS_SNAPPROCESS, WinDef.DWORD(0))
        if (list == WinBase.INVALID_HANDLE_VALUE) return emptyMap()
        try {
            val found = HashMap<Long, MutableList<Long>>()
            val entry = Tlhelp32.PROCESSENTRY32()
            var more = Kernel32.INSTANCE.Process32First(list, entry)
            while (more) {
                found.getOrPut(entry.th32ParentProcessID.toLong()) { ArrayList() } += entry.th32ProcessID.toLong()
                more = Kernel32.INSTANCE.Process32Next(list, entry)
            }
            return found
        } finally {
            Kernel32.INSTANCE.CloseHandle(list)
        }
    }
}
