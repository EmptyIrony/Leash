package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceBashArgs
import dev.leash.personal.core.protocol.WorkspaceBashResult
import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.file.Path
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** Commands in the shell the user chose for this computer. */
internal object DesktopLocalShell {
    /** Runs `args.command` in `folder` to its end, to its time limit or to a cancel of `job`. */
    fun run(job: DesktopLocalJobs.Job, args: WorkspaceBashArgs, folder: Path, shellPref: String): WorkspaceBashResult {
        job.check()
        val process = start(args.command, folder, shellPref)
        val tree = ProcessTree(process)
        return job.during(tree::kill) {
            try {
                val output = CapturedOutput(args.maxBytes.coerceIn(1, 4L * 1024 * 1024).toInt())
                val reading = thread(isDaemon = true) { runCatching { process.inputStream.use(output::drain) } }
                val timedOut = !process.waitFor(args.timeoutMs, TimeUnit.MILLISECONDS)
                if (timedOut) tree.kill()
                // something the command left running may hold the pipe open: its later output is not waited for
                reading.join(2000)
                output.result(exitCode = if (timedOut) null else process.exitValue(), timedOut = timedOut)
            } finally {
                if (process.isAlive) tree.kill()
            }
        }
    }

    /** stdout and stderr come out as one stream, in the order they were written; there is nothing to type into it. */
    fun start(command: String, folder: Path, shellPref: String): Process {
        val process = ProcessBuilder(line(command, shellPref)).directory(folder.toFile()).redirectErrorStream(true).start()
        runCatching { process.outputStream.close() }
        return process
    }

    fun line(command: String, pref: String): List<String> {
        val shell = shell(pref)
        return when (shell.kind) {
            Kind.Posix -> listOf(shell.program, "-lc", command)
            Kind.PowerShell -> listOf(
                shell.program, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command",
                "[Console]::OutputEncoding=[Text.Encoding]::UTF8; \$OutputEncoding=[Text.Encoding]::UTF8\n$command",
            )
            Kind.Cmd -> listOf(shell.program, "/S", "/C", command)
        }
    }

    enum class Kind { Posix, PowerShell, Cmd }
    data class Shell(val kind: Kind, val program: String)

    fun shell(pref: String): Shell {
        if (DesktopLocalWorkspaceConfig.detectPlatform() == WorkspacePeerPlatform.Windows) {
            val powerShell = Shell(Kind.PowerShell, "powershell.exe")
            val cmd = Shell(Kind.Cmd, "cmd.exe")
            val gitBash = gitBash()?.let { Shell(Kind.Posix, it) }
            return when (pref) {
                "git-bash" -> gitBash ?: cmd
                "powershell" -> powerShell
                "cmd" -> cmd
                else -> gitBash ?: powerShell
            }
        }
        val program = when (pref) {
            "bash" -> "/bin/bash"
            "zsh" -> "/bin/zsh"
            else -> if (File("/bin/zsh").canExecute()) "/bin/zsh" else "/bin/bash"
        }
        return Shell(Kind.Posix, if (File(program).canExecute()) program else "/bin/sh")
    }

    private fun gitBash(): String? =
        listOf("C:\\Program Files\\Git\\bin\\bash.exe", "C:\\Program Files (x86)\\Git\\bin\\bash.exe").firstOrNull { File(it).isFile }
}

/** The start and the end of what a command writes, at most `cap` bytes in all, while it is still being read. */
internal class CapturedOutput(cap: Int) {
    private val head = ByteArray((cap / 2).coerceAtLeast(1))
    private val tail = ByteArray((cap - cap / 2).coerceAtLeast(1))
    private var headSize = 0
    /** Bytes that came after the head; the last of them are in `tail`, which is written round and round. */
    private var afterHead = 0L

    fun drain(input: InputStream) {
        val chunk = ByteArray(8192)
        while (true) {
            val n = input.read(chunk)
            if (n < 0) return
            add(chunk, n)
        }
    }

    @Synchronized
    fun add(bytes: ByteArray, count: Int) {
        val first = (head.size - headSize).coerceAtMost(count)
        bytes.copyInto(head, headSize, 0, first)
        headSize += first
        for (i in first until count) {
            tail[(afterHead % tail.size).toInt()] = bytes[i]
            afterHead++
        }
    }

    @Synchronized
    fun result(exitCode: Int?, timedOut: Boolean): WorkspaceBashResult {
        val kept = afterHead.coerceAtMost(tail.size.toLong()).toInt()
        val from = afterHead - kept
        val start = head.copyOf(headSize)
        val end = ByteArray(kept) { tail[((from + it) % tail.size).toInt()] }
        if (from == 0L) {
            return WorkspaceBashResult(output = ShellText.decode(start + end), leftOut = 0, exitCode = exitCode, timedOut = timedOut)
        }
        // a character cut in two at either end of the gap is left out whole
        val torn = end.take(3).takeWhile { it.toInt() and 0xC0 == 0x80 }.size
        val whole = start.size - ShellText.unfinished(start)
        val shownStart = start.copyOf(whole)
        val shownEnd = end.copyOfRange(torn, end.size)
        val charset = ShellText.charsetOf(shownStart, shownEnd)
        return WorkspaceBashResult(
            output = String(shownStart, charset),
            tail = String(shownEnd, charset),
            leftOut = from + (start.size - whole) + torn,
            exitCode = exitCode,
            timedOut = timedOut,
        )
    }
}

/** What a program wrote is UTF-8 or, on Windows, often the system's own code page (GBK on a Chinese one). */
internal object ShellText {
    private val native: Charset = runCatching { Charset.forName(System.getProperty("native.encoding")) }.getOrDefault(Charsets.UTF_8)

    fun decode(bytes: ByteArray): String = String(bytes, charsetOf(bytes))

    fun charsetOf(vararg parts: ByteArray, other: Charset = native): Charset = if (parts.all(::isUtf8)) Charsets.UTF_8 else other

    private fun isUtf8(bytes: ByteArray): Boolean = try {
        Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes))
        true
    } catch (_: CharacterCodingException) {
        false
    }

    /** How many bytes at the end begin a UTF-8 character that is not complete. */
    fun unfinished(bytes: ByteArray): Int {
        for (back in 1..minOf(3, bytes.size)) {
            val b = bytes[bytes.size - back].toInt() and 0xFF
            if (b and 0xC0 == 0x80) continue
            val length = when { b >= 0xF0 -> 4; b >= 0xE0 -> 3; b >= 0xC0 -> 2; else -> 1 }
            return if (length > back) back else 0
        }
        return 0
    }
}
