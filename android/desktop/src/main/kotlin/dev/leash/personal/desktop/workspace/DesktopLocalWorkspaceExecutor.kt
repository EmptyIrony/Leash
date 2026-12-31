package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.protocol.FileChunk
import dev.leash.personal.core.protocol.FileData
import dev.leash.personal.core.protocol.FileText
import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import dev.leash.personal.core.protocol.WorkspaceRequestKind
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import dev.leash.personal.core.protocol.WorkspaceResponseFrame
import dev.leash.personal.core.protocol.toProtocolJson
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put

/**
 * Executes strictly path-confined workspace tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`),
 * local MCP calls, `ReadSkill`, Inspector file ops (`Browse`, `ReadFile`, `ReadFileChunk`), and `!` shell
 * commands on this desktop PC.
 */
class DesktopLocalWorkspaceExecutor(worktreesBase: File = DesktopLocalWorktree.defaultBaseDir()) {
    private val json = Json { ignoreUnknownKeys = true }
    private val worktrees = DesktopLocalWorktree(worktreesBase)
    private val jobs = DesktopLocalJobs()
    private val pathLocks = ConcurrentHashMap<Path, Any>()

    /** Registers a request before its work starts, so that a cancel arriving in between is not lost. */
    fun open(req: WorkspaceRequestPush): DesktopLocalJobs.Job = jobs.open(req.id)
    fun cancel(id: String) = jobs.cancel(id)
    fun running(): List<DesktopLocalJobs.Job> = jobs.running()

    fun execute(
        req: WorkspaceRequestPush,
        config: DesktopLocalWorkspaceConfig,
        mcp: DesktopLocalMcpManager,
        job: DesktopLocalJobs.Job = open(req),
    ): WorkspaceResponseFrame {
        val roots = DesktopLocalRoots(config, worktrees)
        return try {
            job.check()
            val payloadObj = runCatching { json.parseToJsonElement(req.payload).jsonObject }.getOrElse { JsonObject(emptyMap()) }
            val resultJson = when (req.kind) {
                WorkspaceRequestKind.McpListTools -> {
                    val allow = (payloadObj["servers"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content }
                    mcp.listToolsJson(allow)
                }
                WorkspaceRequestKind.McpCallTool -> {
                    val serverId = (payloadObj["serverId"] as? JsonPrimitive)?.content ?: error("missing serverId")
                    val tool = (payloadObj["tool"] as? JsonPrimitive)?.content ?: error("missing tool")
                    val args = (payloadObj["arguments"] as? JsonObject) ?: JsonObject(emptyMap())
                    mcp.callTool(serverId, tool, args, job)
                }
                WorkspaceRequestKind.ReadSkill -> {
                    val name = (payloadObj["name"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: error("missing skill name")
                    val rel = (payloadObj["file"] as? JsonPrimitive)?.content
                    val text = DesktopLocalSkillScanner.readSkill(
                        name = name,
                        relativeFile = rel,
                        skillPaths = config.skillPaths,
                        disabledSkills = config.disabledSkills.toSet(),
                        // The user's own skills need no project; a project's skills are read only from a permitted folder.
                        projectRoot = roots.validatedOrNull(req.root)?.toString(),
                    )
                    textResultJson(text)
                }
                WorkspaceRequestKind.WorkspaceTool -> {
                    val root = roots.validated(req.root)
                    val tool = (payloadObj["tool"] as? JsonPrimitive)?.content ?: error("missing tool")
                    val args = (payloadObj["arguments"] as? JsonObject) ?: JsonObject(emptyMap())
                    textResultJson(runWorkspaceTool(job, tool, args, root, config.shellPreference))
                }
                WorkspaceRequestKind.Browse -> {
                    val root = roots.validated(req.root)
                    val target = (payloadObj["path"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: root.toString()
                    runBrowse(target, root).toProtocolJson().toString()
                }
                WorkspaceRequestKind.ReadFile -> {
                    val root = roots.validated(req.root)
                    runReadFile(payloadObj, root)
                }
                WorkspaceRequestKind.ReadFileChunk -> {
                    val root = roots.validated(req.root)
                    runReadFileChunk(payloadObj, root).toProtocolJson().toString()
                }
                WorkspaceRequestKind.Shell -> {
                    val root = roots.validated(req.root)
                    val cmd = (payloadObj["command"] as? JsonPrimitive)?.content.orEmpty()
                    runShellJson(job, cmd, root, 120_000L, config.shellPreference).toString()
                }
                WorkspaceRequestKind.Worktree -> {
                    // Once started, git runs to its end (its own limits apply): killed halfway it leaves locks and half a merge.
                    worktrees.execute(payloadObj, roots)
                }
            }
            WorkspaceResponseFrame(id = req.id, ok = true, payload = resultJson, error = null)
        } catch (e: Exception) {
            WorkspaceResponseFrame(id = req.id, ok = false, payload = null, error = e.message ?: e.javaClass.simpleName)
        } finally {
            jobs.close(req.id, job)
        }
    }

    // MARK: - Path Confinement

    internal fun confinedPath(raw: String, root: Path, mustExist: Boolean): Path {
        if (raw.isEmpty() || '\u0000' in raw) error("invalid path")
        val p = File(raw).toPath()
        val candidate = (if (p.isAbsolute) p else root.resolve(p)).normalize()
        val resolved = if (mustExist) {
            if (!Files.exists(candidate)) error("file not found: $raw")
            candidate.toRealPath()
        } else {
            // Walk up from candidate itself (using NOFOLLOW_LINKS) to the deepest existing node so existing
            // symlinks and dangling symlinks at the target path are resolved and rejected if they escape root.
            var probe: Path? = candidate
            val missing = ArrayDeque<Path>()
            while (probe != null && !Files.exists(probe, LinkOption.NOFOLLOW_LINKS)) {
                probe.fileName?.let { missing.addFirst(it) }
                probe = probe.parent
            }
            val existing = probe ?: error("invalid parent path: $raw")
            val canonical = try {
                existing.toRealPath()
            } catch (e: Exception) {
                error("cannot resolve path '$raw': ${e.message ?: e.javaClass.simpleName}")
            }
            if (!canonical.startsWith(root)) error("path '$raw' escapes workspace root")
            var out = canonical
            for (seg in missing) out = out.resolve(seg)
            out.normalize()
        }
        if (!resolved.startsWith(root)) error("path '$raw' escapes workspace root")
        return resolved
    }

    private fun <T> withPathLock(path: Path, block: () -> T): T {
        val key = path.toAbsolutePath().normalize()
        val monitor = pathLocks.computeIfAbsent(key) { Any() }
        return synchronized(monitor) { block() }
    }

    private fun atomicWriteBytes(target: Path, bytes: ByteArray) {
        if (Files.isDirectory(target, LinkOption.NOFOLLOW_LINKS)) {
            error("cannot write to a directory: $target")
        }
        val parent = target.parent ?: error("cannot write $target: no parent directory")
        Files.createDirectories(parent)
        val tmp = Files.createTempFile(parent, ".leash-", ".tmp")
        var moved = false
        try {
            FileChannel.open(tmp, StandardOpenOption.WRITE, StandardOpenOption.TRUNCATE_EXISTING).use { ch ->
                val buf = ByteBuffer.wrap(bytes)
                while (buf.hasRemaining()) ch.write(buf)
                ch.force(true)
            }
            try {
                Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING)
            }
            moved = true
        } finally {
            if (!moved) runCatching { Files.deleteIfExists(tmp) }
        }
    }

    // MARK: - Workspace Tools

    private fun runWorkspaceTool(job: DesktopLocalJobs.Job, tool: String, args: JsonObject, root: Path, shellPref: String): String {
        return when (tool) {
            "Read" -> {
                val p = (args["path"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: error("path required")
                val offset = ((args["offset"] as? JsonPrimitive)?.intOrNull ?: 1).coerceAtLeast(1)
                val limit = ((args["limit"] as? JsonPrimitive)?.intOrNull ?: 2000).coerceIn(1, 2000)
                DesktopLocalFileTools.read(confinedPath(p, root, mustExist = true).toFile(), p, offset, limit)
            }
            "Write" -> {
                val p = (args["path"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: error("path required")
                val content = (args["content"] as? JsonPrimitive)?.content.orEmpty()
                val initial = confinedPath(p, root, mustExist = false)
                withPathLock(initial) {
                    // Re-resolve inside the lock to defeat concurrent symlink swaps.
                    val target = confinedPath(p, root, mustExist = false)
                    if (Files.isDirectory(target, LinkOption.NOFOLLOW_LINKS)) error("cannot write to a directory: $p")
                    target.parent?.let { Files.createDirectories(it) }
                    val finalTarget = confinedPath(p, root, mustExist = false)
                    val bytes = content.toByteArray(Charsets.UTF_8)
                    atomicWriteBytes(finalTarget, bytes)
                    "Wrote ${bytes.size} bytes to $p"
                }
            }
            "Edit" -> {
                val p = (args["path"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: error("path required")
                val oldStr = (args["old_string"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: error("old_string required")
                val newStr = (args["new_string"] as? JsonPrimitive)?.content ?: error("new_string required")
                val replaceAll = (args["replace_all"] as? JsonPrimitive)?.booleanOrNull ?: false
                val initial = confinedPath(p, root, mustExist = true)
                withPathLock(initial) {
                    val target = confinedPath(p, root, mustExist = true)
                    val original = Files.readString(target, Charsets.UTF_8)
                    val usesCrlf = "\r\n" in original
                    val effOld = if (usesCrlf && "\r\n" !in oldStr && '\n' in oldStr) oldStr.replace("\n", "\r\n") else oldStr
                    val effNew = if (usesCrlf && "\r\n" !in newStr && '\n' in newStr) newStr.replace("\n", "\r\n") else newStr
                    var count = 0
                    var idx = original.indexOf(effOld)
                    while (idx >= 0) {
                        count++
                        idx = original.indexOf(effOld, idx + effOld.length)
                    }
                    if (count == 0) error("old_string not found in $p")
                    if (!replaceAll && count > 1) error("old_string matched $count times in $p; set replace_all or provide more context")
                    val updated = if (replaceAll) original.replace(effOld, effNew) else original.replaceFirst(effOld, effNew)
                    atomicWriteBytes(target, updated.toByteArray(Charsets.UTF_8))
                    val n = if (replaceAll) count else 1
                    "Updated $p ($n replacement${if (n > 1) "s" else ""})"
                }
            }
            "Glob" -> {
                val pattern = (args["pattern"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: "*"
                val baseArg = (args["path"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() }
                val start = if (baseArg != null) confinedPath(baseArg, root, mustExist = true) else root
                DesktopLocalFileTools.glob(start, root, pattern, job::check)
            }
            "Grep" -> {
                val pattern = (args["pattern"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: error("pattern required")
                val baseArg = (args["path"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() }
                val globPat = (args["glob"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() }
                val start = if (baseArg != null) confinedPath(baseArg, root, mustExist = true) else root
                DesktopLocalFileTools.grep(start, root, Regex(pattern), globPat, job::check)
            }
            "Bash" -> {
                val cmd = (args["command"] as? JsonPrimitive)?.content.orEmpty()
                val timeoutMs = ((args["timeout_ms"] as? JsonPrimitive)?.longOrNull ?: 120_000L).coerceIn(5_000L, 600_000L)
                val r = runShellJson(job, cmd, root, timeoutMs, shellPref)
                val stdout = (r["stdout"] as? JsonPrimitive)?.content.orEmpty()
                val stderr = (r["stderr"] as? JsonPrimitive)?.content.orEmpty()
                val code = (r["exitCode"] as? JsonPrimitive)?.intOrNull ?: 0
                val sb = StringBuilder(stdout)
                if (stderr.isNotEmpty()) {
                    if (sb.isNotEmpty()) sb.append('\n')
                    sb.append(stderr)
                }
                if (code != 0) {
                    if (sb.isNotEmpty()) sb.append('\n')
                    sb.append("[exit code ").append(code).append(']')
                }
                sb.toString().ifEmpty { "(no output)" }
            }
            else -> error("unknown workspace tool: $tool")
        }
    }

    private fun runShellJson(job: DesktopLocalJobs.Job, command: String, root: Path, timeoutMs: Long, shellPref: String): JsonObject {
        job.check()
        val proc = ProcessBuilder(shellCommand(command, shellPref)).directory(root.toFile()).start()
        val tree = ProcessTree(proc)
        return job.during(tree::kill) {
            try {
                val outBuf = ByteArrayOutputStreamCapped(256 * 1024)
                val errBuf = ByteArrayOutputStreamCapped(256 * 1024)
                val tOut = Thread { proc.inputStream.use { outBuf.drain(it) } }.apply { isDaemon = true; start() }
                val tErr = Thread { proc.errorStream.use { errBuf.drain(it) } }.apply { isDaemon = true; start() }
                val timedOut = !proc.waitFor(timeoutMs, TimeUnit.MILLISECONDS)
                if (timedOut) tree.kill()
                tOut.join(2000)
                tErr.join(2000)
                val exitCode = if (timedOut) -1 else proc.exitValue()
                buildJsonObject {
                    put("stdout", outBuf.text())
                    put("stderr", errBuf.text())
                    put("exitCode", exitCode)
                    put("timedOut", timedOut)
                    put("truncated", outBuf.truncated || errBuf.truncated)
                }
            } finally {
                if (proc.isAlive) tree.kill()
            }
        }
    }

    private fun shellCommand(command: String, pref: String): List<String> {
        val platform = DesktopLocalWorkspaceConfig.detectPlatform()
        if (platform == WorkspacePeerPlatform.Windows) {
            val psScript = "[Console]::OutputEncoding=[Text.Encoding]::UTF8; \$OutputEncoding=[Text.Encoding]::UTF8\n$command"
            return when (pref) {
                "git-bash" -> {
                    val gitBash = findGitBash()
                    if (gitBash != null) listOf(gitBash, "-lc", command) else listOf("cmd.exe", "/S", "/C", command)
                }
                "powershell" -> listOf("powershell.exe", "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", psScript)
                "cmd" -> listOf("cmd.exe", "/S", "/C", command)
                else -> {
                    val gitBash = findGitBash()
                    if (gitBash != null) listOf(gitBash, "-lc", command)
                    else listOf("powershell.exe", "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", psScript)
                }
            }
        }
        val sh = when (pref) {
            "bash" -> "/bin/bash"
            "zsh" -> "/bin/zsh"
            else -> if (File("/bin/zsh").canExecute()) "/bin/zsh" else "/bin/bash"
        }
        return listOf(if (File(sh).canExecute()) sh else "/bin/sh", "-lc", command)
    }

    private fun findGitBash(): String? {
        val candidates = listOf(
            "C:\\Program Files\\Git\\bin\\bash.exe",
            "C:\\Program Files (x86)\\Git\\bin\\bash.exe",
        )
        return candidates.firstOrNull { File(it).isFile }
    }

    // MARK: - Inspector Browse & Read

    private fun runBrowse(path: String, root: Path): BrowseResult {
        val dir = confinedPath(path, root, mustExist = true).toFile()
        if (!dir.isDirectory) error("not a directory: $path")
        val entries = dir.listFiles().orEmpty()
        val dirs = mutableListOf<String>()
        val files = mutableListOf<String>()
        for (e in entries) {
            if (e.name.startsWith(".")) continue
            if (e.isDirectory) dirs += e.name else if (e.isFile) files += e.name
        }
        dirs.sortWith(String.CASE_INSENSITIVE_ORDER)
        files.sortWith(String.CASE_INSENSITIVE_ORDER)
        val isGit = File(dir, ".git").exists()
        val parent = if (dir.toPath().toRealPath() == root) null else dir.parentFile?.path
        return BrowseResult(path = dir.path, parent = parent, isGit = isGit, dirs = dirs, files = files.take(500))
    }

    private fun runReadFile(payload: JsonObject, root: Path): String {
        val p = (payload["path"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: error("path required")
        val file = confinedPath(p, root, mustExist = true).toFile()
        if (!file.isFile) error("not a file: $p")
        val size = file.length()
        if ((payload["mode"] as? JsonPrimitive)?.content == "base64") {
            val cap = ((payload["maxBytes"] as? JsonPrimitive)?.longOrNull ?: (32L * 1024 * 1024)).coerceIn(1L, 32L * 1024 * 1024)
            if (size > cap) error("file exceeds size limit")
            val bytes = file.readBytes()
            return FileData(
                path = file.path,
                size = bytes.size.toLong(),
                mimeType = mimeType(file.path),
                binary = isBinary(bytes),
                data = Base64.getEncoder().encodeToString(bytes),
            ).toProtocolJson().toString()
        }
        val cap = ((payload["maxBytes"] as? JsonPrimitive)?.longOrNull ?: (512L * 1024)).coerceIn(1L, 4L * 1024 * 1024).toInt()
        val bytes = readBounded(file, cap)
        val binary = isBinary(bytes)
        return FileText(
            path = file.path,
            size = size,
            truncated = size > bytes.size.toLong(),
            binary = binary,
            text = if (binary) null else String(bytes, Charsets.UTF_8),
        ).toProtocolJson().toString()
    }

    private fun runReadFileChunk(payload: JsonObject, root: Path): FileChunk {
        val p = (payload["path"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: error("path required")
        val file = confinedPath(p, root, mustExist = true).toFile()
        if (!file.isFile) error("not a file: $p")
        val size = file.length()
        val offset = ((payload["offset"] as? JsonPrimitive)?.longOrNull ?: 0L).coerceAtLeast(0L)
        val length = ((payload["length"] as? JsonPrimitive)?.longOrNull ?: (1024L * 1024)).coerceIn(1L, 4L * 1024 * 1024).toInt()
        val toRead = (size - offset).coerceIn(0L, length.toLong()).toInt()
        val buf = ByteArray(toRead)
        var got = 0
        if (toRead > 0) {
            RandomAccessFile(file, "r").use { raf ->
                raf.seek(offset)
                while (got < toRead) {
                    val n = raf.read(buf, got, toRead - got)
                    if (n <= 0) break
                    got += n
                }
            }
        }
        val slice = if (got == buf.size) buf else buf.copyOf(got)
        return FileChunk(
            path = file.path,
            size = size,
            offset = offset,
            bytes = got.toLong(),
            eof = offset + got >= size || got == 0,
            mimeType = mimeType(file.path),
            binary = offset == 0L && isBinary(slice),
            data = Base64.getEncoder().encodeToString(slice),
        )
    }

    private fun readBounded(file: File, cap: Int): ByteArray {
        val len = file.length().coerceAtMost(cap.toLong()).toInt()
        val buf = ByteArray(len)
        var got = 0
        file.inputStream().use { input ->
            while (got < len) {
                val n = input.read(buf, got, len - got)
                if (n <= 0) break
                got += n
            }
        }
        return if (got == buf.size) buf else buf.copyOf(got)
    }

    private fun isBinary(bytes: ByteArray): Boolean {
        val n = bytes.size.coerceAtMost(8000)
        for (i in 0 until n) if (bytes[i] == 0.toByte()) return true
        return false
    }

    private fun textResultJson(text: String): String = buildJsonObject {
        put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", text) }) })
    }.toString()

    private fun mimeType(path: String): String = when (path.substringAfterLast('.', "").lowercase()) {
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "pdf" -> "application/pdf"
        "json" -> "application/json"
        "md" -> "text/markdown"
        else -> "application/octet-stream"
    }

    private class ByteArrayOutputStreamCapped(private val cap: Int) {
        private val out = java.io.ByteArrayOutputStream()
        @Volatile var truncated = false

        fun drain(input: java.io.InputStream) {
            val buf = ByteArray(4096)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                val room = cap - out.size()
                if (room > 0) out.write(buf, 0, n.coerceAtMost(room))
                if (n > room) truncated = true
            }
        }

        fun text(): String = out.toString(Charsets.UTF_8)
    }
}
