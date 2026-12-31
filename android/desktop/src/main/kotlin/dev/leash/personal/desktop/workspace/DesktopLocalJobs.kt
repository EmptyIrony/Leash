package dev.leash.personal.desktop.workspace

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

/** A process and what it started. Children are noted while it runs: they stay findable when the process quits before them. */
internal class ProcessTree(private val root: Process) {
    private val children: MutableSet<ProcessHandle> = ConcurrentHashMap.newKeySet()

    fun look() {
        runCatching { root.descendants().forEach { children.add(it) } }
        for (child in children.toList()) runCatching { child.descendants().forEach { children.add(it) } }
    }

    fun anyAlive(): Boolean = root.isAlive || children.any { it.isAlive }

    fun kill() {
        look()
        runCatching { root.destroyForcibly() }
        children.toList().forEach { child -> runCatching { child.destroyForcibly() } }
        // Again after the root is gone: it may have started one more in between.
        look()
        children.toList().forEach { child -> runCatching { child.destroyForcibly() } }
    }
}
