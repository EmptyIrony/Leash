package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceBashArgs
import dev.leash.personal.core.protocol.WorkspaceCommandArgs
import dev.leash.personal.core.protocol.WorkspaceCommandState
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.PosixFilePermissions
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * Commands that run in the background. A command belongs to the conversation that started it and outlives the request and
 * the turn. It also outlives a lost connection to the bridge: a long build must not die of a short network fault, and the
 * agent finds it again by its id. It ends at its time limit, when the agent stops it, when the user switches Local
 * Workspace off or takes the folder back, and when the app quits.
 *
 * Its output goes to a file outside the workspace, which `read` opens for that conversation alone, by exactly the path the
 * agent was told. `leash-bridge workspace` does the same (bridge-rs/src/workspace/commands.rs).
 */
class DesktopLocalCommands(private val dir: File = File(DesktopLocalWorkspaceConfig.homeDir(), ".leash/commands")) {
    private val all = mutableListOf<Command>()

    /** `job` is the call that asks for it: once that is cancelled nobody hears of the command, so it does not stay. */
    fun start(job: DesktopLocalJobs.Job, conversation: String?, args: WorkspaceBashArgs, folder: Path, shellPref: String): WorkspaceCommandState {
        if (conversation.isNullOrEmpty()) error("a command can only stay in the background of a conversation, and this call names none")
        val command = synchronized(all) {
            val running = all.count { it.running }
            val own = all.count { it.running && it.conversation == conversation }
            if (own >= MAX_RUNNING_PER_CONVERSATION || running >= MAX_RUNNING) {
                error("Too many commands are running in the background ($own of this conversation, $running on this computer). Wait for one or stop one with KillShell.")
            }
            if (all.isEmpty()) removeOldFiles()
            while (all.count { !it.running } >= MAX_FINISHED) {
                val oldest = all.firstOrNull { !it.alive } ?: all.first { !it.running }
                all.remove(oldest)
                runCatching { oldest.file.delete() }
            }
            val id = UUID.randomUUID().toString().replace("-", "").take(16)
            val file = File(dir, "$id.txt")
            val out = try {
                createPrivate(file)
            } catch (e: Exception) {
                error("cannot create the output file ${file.path}: ${e.message ?: e.javaClass.simpleName}")
            }
            val process = try {
                DesktopLocalShell.start(args.command, folder, shellPref)
            } catch (e: Exception) {
                out.close()
                file.delete()
                throw e
            }
            Command(id, conversation, args.command, file, folder, process, args.timeoutMs, OutputFile(out)).also { all += it }
        }
        command.follow()
        return job.during(command::stop) { command.state(0) }
    }

    /** How a command stands, once it is over or `waitMs` have passed. */
    fun look(job: DesktopLocalJobs.Job, conversation: String?, args: WorkspaceCommandArgs): WorkspaceCommandState {
        val command = find(conversation, args.id)
        command.wait(args.waitMs, job::check)
        return command.state(args.maxBytes)
    }

    fun stop(conversation: String?, args: WorkspaceCommandArgs): WorkspaceCommandState {
        val command = find(conversation, args.id)
        command.stop()
        command.wait(10_000) {}
        // what it started was ended with it, but may take a moment to be gone: until then its folder counts as in use
        val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
        while (command.alive && System.nanoTime() < until) Thread.sleep(20)
        return command.state(args.maxBytes)
    }

    /** The output file `path` names, when it is one of this conversation's. */
    fun fileOf(conversation: String?, path: String): File? {
        val file = synchronized(all) { all.firstOrNull { it.conversation == conversation && same(it.file.path, path) } }?.file ?: return null
        // only the file itself: a link put in its place would lead anywhere
        return file.takeIf { Files.isRegularFile(it.toPath(), LinkOption.NOFOLLOW_LINKS) }
    }

    private fun same(own: String, asked: String): Boolean =
        if (File.separatorChar == '\\') own.replace('\\', '/').equals(asked.replace('\\', '/'), ignoreCase = true) else own == asked

    fun stopAll() = stopWhere { true }

    /** Stops those whose folder `fits`, and what they left running. */
    fun stopWhere(fits: (Path) -> Boolean) {
        val chosen = synchronized(all) { all.toList() }.filter { it.alive && fits(it.folder) }
        chosen.forEach { it.stop() }
    }

    /** One that was started in `dir` or below it, by its text: it runs, or something it left running does. */
    fun runningIn(dir: Path): String? =
        synchronized(all) { all.toList() }.firstOrNull { it.folder.startsWith(dir) && it.alive }?.text

    private fun find(conversation: String?, id: String): Command =
        synchronized(all) { all.firstOrNull { it.id == id && it.conversation == conversation } }
            ?: error("No command $id in the background of this conversation. Commands end when Leash quits on this computer, and old ones are forgotten.")

    private fun createPrivate(file: File): OutputStream {
        val folder = file.parentFile.toPath()
        if ("posix" in folder.fileSystem.supportedFileAttributeViews()) {
            Files.createDirectories(folder, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")))
            Files.createFile(file.toPath(), PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
        } else {
            Files.createDirectories(folder)
            Files.createFile(file.toPath())
        }
        return Files.newOutputStream(file.toPath(), StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS)
    }

    /** Files of an earlier run of the app. */
    private fun removeOldFiles() {
        val old = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
        dir.listFiles().orEmpty().filter { it.isFile && it.name.endsWith(".txt") && it.lastModified() < old }.forEach { runCatching { it.delete() } }
    }

    private class Command(
        val id: String,
        val conversation: String,
        val text: String,
        val file: File,
        val folder: Path,
        private val process: Process,
        private val timeoutMs: Long,
        private val output: OutputFile,
    ) {
        private class End(val exitCode: Int?, val timedOut: Boolean, val stopped: Boolean, val runMs: Long)

        private val tree = ProcessTree(process)
        private val started = System.nanoTime()
        private val lock = Object()
        private var end: End? = null
        @Volatile private var stopping = false
        @Volatile private var reading: Thread? = null

        val running: Boolean get() = synchronized(lock) { end == null }
        /** Also when only what it started goes on, as after `npm run watch &`: what holds its output open counts, seen or not. */
        val alive: Boolean get() = running || tree.anyAlive() || !stopping && reading?.isAlive == true
        private val runMs: Long get() = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started)

        fun follow() {
            val reading = thread(isDaemon = true, name = "command-output") { runCatching { process.inputStream.use(output::drain) } }
            this.reading = reading
            thread(isDaemon = true, name = "command") {
                var timedOut = false
                var pause = 20L
                while (!process.waitFor(pause, TimeUnit.MILLISECONDS)) {
                    // often at first: a shell that only starts something is soon gone
                    pause = (pause * 2).coerceAtMost(LOOK_EVERY_MS)
                    // what it starts is noted while it runs: a child stays findable after its parent is gone
                    tree.look()
                    if (stopping) break
                    if (runMs >= timeoutMs) {
                        timedOut = true
                        tree.kill()
                        break
                    }
                }
                process.waitFor(5, TimeUnit.SECONDS)
                // something the command left running may hold the pipe open: its later output is not waited for
                reading.join(1000)
                output.finish()
                val cut = timedOut || stopping
                synchronized(lock) {
                    end = End(if (cut || process.isAlive) null else process.exitValue(), timedOut, stopping && !timedOut, runMs)
                    lock.notifyAll()
                }
            }
        }

        fun stop() {
            if (!alive) return
            stopping = true
            tree.kill()
        }

        fun wait(ms: Long, check: () -> Unit) {
            val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(ms)
            while (true) {
                check()
                synchronized(lock) {
                    val left = TimeUnit.NANOSECONDS.toMillis(until - System.nanoTime())
                    if (end != null || left <= 0) return
                    lock.wait(left.coerceAtMost(200))
                }
            }
        }

        fun state(maxBytes: Long): WorkspaceCommandState = synchronized(lock) {
            val e = end
            WorkspaceCommandState(
                id = id,
                outputFile = file.path,
                running = e == null,
                exitCode = e?.exitCode,
                timedOut = e?.timedOut == true,
                stopped = e?.stopped == true,
                runMs = e?.runMs ?: runMs,
                lines = output.lines,
                tail = output.end(maxBytes.coerceIn(0, RECENT_BYTES.toLong()).toInt()),
                leftOut = output.leftOut,
            )
        }
    }

    /** The output file while it grows: whole lines in UTF-8, from the start up to a limit, and at the end what came last. */
    internal class OutputFile(private val out: OutputStream, private val limit: Long = MAX_FILE_BYTES) {
        private var written = 0L
        /** The line that is not complete yet. */
        private var pending = ByteArrayOutputStream()
        private var recent = ByteArray(0)
        /** Bytes that came after the file was full. */
        private var skipped = 0L
        private var finished = false
        @get:Synchronized var lines = 0L
            private set
        @get:Synchronized var leftOut = 0L
            private set

        fun drain(input: java.io.InputStream) {
            val chunk = ByteArray(8192)
            while (true) {
                val n = input.read(chunk)
                if (n < 0) return
                add(chunk, n)
            }
        }

        @Synchronized
        fun add(bytes: ByteArray, count: Int) {
            if (finished) return
            pending.write(bytes, 0, count)
            val all = pending.toByteArray()
            val lineEnd = all.lastIndexOf('\n'.code.toByte()) + 1
            // a line without an end: whole characters of it
            val whole = if (lineEnd > 0) lineEnd else if (all.size > 8192) all.size - ShellText.unfinished(all) else return
            pending = ByteArrayOutputStream().apply { write(all, whole, all.size - whole) }
            put(text(all.copyOf(whole)))
        }

        /** Read takes text without NUL; a CR before the LF only gets in the way. */
        private fun text(bytes: ByteArray): String = ShellText.decode(bytes).replace('\u0000'.toString(), "").replace("\r\n", "\n")

        private fun put(text: String) {
            val bytes = text.toByteArray()
            recent = lastOf(recent + bytes, RECENT_BYTES)
            if (skipped > 0 || written + bytes.size > limit) skipped += bytes.size else write(bytes)
        }

        private fun write(bytes: ByteArray) {
            // a full disk must not stop the command
            if (runCatching { out.write(bytes) }.isFailure) return
            written += bytes.size
            lines += bytes.count { it == '\n'.code.toByte() }
        }

        @Synchronized
        fun finish() {
            if (finished) return
            val rest = pending.toByteArray()
            pending = ByteArrayOutputStream()
            if (rest.isNotEmpty()) put(text(rest))
            if (skipped > 0) {
                val end = end(skipped.coerceAtMost(RECENT_BYTES.toLong()).toInt())
                leftOut = (skipped - end.toByteArray().size).coerceAtLeast(0)
                write("\n... [$leftOut bytes left out] ...\n\n$end".toByteArray())
            }
            finished = true
            runCatching { out.close() }
        }

        /** The last lines, at most `max` bytes. */
        @Synchronized
        fun end(max: Int): String {
            val all = recent + text(pending.toByteArray()).toByteArray()
            if (all.size <= max) return String(all)
            val last = lastOf(all, max)
            val lineEnd = last.indexOf('\n'.code.toByte())
            return String(if (lineEnd in 0..<last.size - 1) last.copyOfRange(lineEnd + 1, last.size) else last)
        }

        private fun lastOf(bytes: ByteArray, max: Int): ByteArray {
            if (bytes.size <= max) return bytes
            var from = bytes.size - max
            while (from < bytes.size && bytes[from].toInt() and 0xC0 == 0x80) from++
            return bytes.copyOfRange(from, bytes.size)
        }
    }

    private companion object {
        const val MAX_RUNNING = 16
        const val MAX_RUNNING_PER_CONVERSATION = 8
        /** Finished commands that can still be asked about; the oldest goes first, with its file. */
        const val MAX_FINISHED = 40
        const val LOOK_EVERY_MS = 500L
        /** The file takes this much from the start. Of what comes later it gets the end, when the command is over. */
        const val MAX_FILE_BYTES = 8L * 1024 * 1024
        const val RECENT_BYTES = 64 * 1024
    }
}
