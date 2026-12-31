package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import kotlin.concurrent.thread
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject

/**
 * One exchange with a stdio MCP server: starts it, asks, and ends it together with everything it started. Its pipes are
 * served by threads of their own, so a server that never answers, floods stderr or quits at once cannot hold the caller
 * longer than `timeoutMs`.
 */
internal class DesktopLocalMcpProcess(
    private val config: DesktopLocalMcpServerConfig,
    private val timeoutMs: Long,
    private val job: DesktopLocalJobs.Job,
) {
    private val json = Json { ignoreUnknownKeys = true }

    /** Sends `messages` and returns the server's answer to request `id`. */
    fun ask(messages: List<String>, id: Int, method: String): JsonObject {
        val command = config.command.trim()
        if (command.isEmpty()) error("MCP server '${config.name}' has no command")
        val builder = ProcessBuilder(commandLine(command, config.args))
        builder.environment().putAll(config.env)
        val proc = builder.start()
        val tree = ProcessTree(proc)
        return job.during(tree::kill) {
            try {
                converse(proc, tree, messages, id, method)
            } finally {
                tree.kill()
            }
        }
    }

    private fun converse(proc: Process, tree: ProcessTree, messages: List<String>, id: Int, method: String): JsonObject {
        val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        val answer = CompletableFuture<JsonObject?>()
        val complaint = Tail(4096)
        val errors = thread(isDaemon = true, name = "mcp-stderr") { complaint.drain(proc.errorStream) }
        thread(isDaemon = true, name = "mcp-stdout") {
            try {
                eachLine(proc.inputStream) { line -> answerIn(line, id)?.let { answer.complete(it) } != null }
            } catch (_: IOException) {
                // The process was ended: there is no answer.
            } finally {
                answer.complete(null)
            }
        }
        // stdin stays open until the answer is there: some servers quit when it closes.
        thread(isDaemon = true, name = "mcp-stdin") {
            try {
                val out = proc.outputStream
                messages.forEach { out.write((it + "\n").toByteArray(Charsets.UTF_8)) }
                out.flush()
            } catch (_: IOException) {
                // It quit without reading: the reader notices.
            }
        }
        var pause = 100L
        while (true) {
            tree.look()
            val left = TimeUnit.NANOSECONDS.toMillis(until - System.nanoTime())
            if (left <= 0) error("MCP server '${config.name}' did not answer $method within ${timeoutMs / 1000} s")
            // When all its processes are gone, only what is still in the pipe can come.
            val ended = !tree.anyAlive()
            val found = try {
                answer.get(minOf(left, pause), TimeUnit.MILLISECONDS)
            } catch (_: TimeoutException) {
                if (!ended) {
                    pause = minOf(pause * 2, 2_000L)
                    continue
                }
                null
            }
            if (found != null) return found
            errors.join(500)
            error(complaint.text().trim().takeLast(300).ifEmpty { "MCP server '${config.name}' quit without answering $method" })
        }
    }

    private fun answerIn(line: String, id: Int): JsonObject? {
        val trimmed = line.trim()
        if (!trimmed.startsWith("{")) return null
        val message = runCatching { json.parseToJsonElement(trimmed).jsonObject }.getOrNull() ?: return null
        return message.takeIf { (it["id"] as? JsonPrimitive)?.intOrNull == id }
    }

    /** Hands over line after line until `done` says so or the stream ends. A line beyond any sensible answer is dropped, not collected. */
    private fun eachLine(input: InputStream, done: (String) -> Boolean) {
        val reader = input.reader(Charsets.UTF_8)
        val chunk = CharArray(8192)
        val line = StringBuilder()
        var overlong = false
        while (true) {
            val n = reader.read(chunk)
            if (n < 0) {
                if (line.isNotEmpty() && !overlong) done(line.toString())
                return
            }
            for (i in 0 until n) {
                val ch = chunk[i]
                if (ch == '\n') {
                    if (!overlong && done(line.toString())) return
                    line.setLength(0)
                    overlong = false
                } else if (!overlong) {
                    line.append(ch)
                    if (line.length > MAX_LINE_CHARS) {
                        overlong = true
                        line.setLength(0)
                    }
                }
            }
        }
    }

    private fun commandLine(command: String, args: List<String>): List<String> {
        val isWin = DesktopLocalWorkspaceConfig.detectPlatform() == WorkspacePeerPlatform.Windows
        if (isWin && !command.endsWith(".exe", ignoreCase = true) && !command.contains('\\') && !command.contains('/')) {
            return listOf("cmd.exe", "/c", command) + args
        }
        return listOf(DesktopLocalWorkspaceConfig.expandHome(command)) + args
    }

    /** Reads a stream to its end and keeps only the last `limit` bytes. */
    private class Tail(private val limit: Int) {
        private val kept = ArrayDeque<Byte>()

        fun drain(input: InputStream) {
            val chunk = ByteArray(8192)
            try {
                while (true) {
                    val n = input.read(chunk)
                    if (n < 0) return
                    synchronized(kept) {
                        for (i in maxOf(0, n - limit) until n) kept.addLast(chunk[i])
                        while (kept.size > limit) kept.removeFirst()
                    }
                }
            } catch (_: IOException) {
                // The process was ended.
            }
        }

        fun text(): String = synchronized(kept) { String(kept.toByteArray(), Charsets.UTF_8) }
    }

    private companion object {
        const val MAX_LINE_CHARS = 32 * 1024 * 1024
    }
}
