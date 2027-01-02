package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.protocol.FileChunk
import dev.leash.personal.core.protocol.FileData
import dev.leash.personal.core.protocol.FileText
import dev.leash.personal.core.protocol.WorkspaceChangeResult
import dev.leash.personal.core.protocol.WorkspaceEditArgs
import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import dev.leash.personal.core.protocol.WorkspaceRequestKind
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import dev.leash.personal.core.protocol.WorkspaceResponseFrame
import dev.leash.personal.core.protocol.WorkspaceToolKind
import dev.leash.personal.core.protocol.WorkspaceToolPayload
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.core.protocol.toProtocolJson
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.charset.CharacterCodingException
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
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put

/**
 * Executes strictly path-confined workspace tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`),
 * local MCP calls, `ReadSkill`, Inspector file ops (`Browse`, `ReadFile`, `ReadFileChunk`), and `!` shell
 * commands on this desktop PC.
 */
class DesktopLocalWorkspaceExecutor(
    worktreesBase: File = DesktopLocalWorktree.defaultBaseDir(),
    private val commands: DesktopLocalCommands = DesktopLocalCommands(),
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val worktrees = DesktopLocalWorktree(worktreesBase, commands::runningIn)
    private val jobs = DesktopLocalJobs()
    /** A path always gets the same one; two paths that share one only wait for each other. */
    private val pathLocks = List(64) { Any() }

    private companion object {
        const val MAX_EDIT_BYTES = 16L * 1024 * 1024
    }

    /** Registers a request before its work starts, so that a cancel arriving in between is not lost. */
    fun open(req: WorkspaceRequestPush): DesktopLocalJobs.Job = jobs.open(req.id)
    fun cancel(id: String) = jobs.cancel(id)
    fun running(): List<DesktopLocalJobs.Job> = jobs.running()

    /** Ends every command in the background. */
    fun stopCommands() = commands.stopAll()
    /** Ends those in a folder that `config` does not permit any more. */
    fun stopCommandsOutside(config: DesktopLocalWorkspaceConfig) {
        val roots = DesktopLocalRoots(config, worktrees)
        commands.stopWhere { roots.validatedOrNull(it.toString()) == null }
    }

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
                    runWorkspaceTool(job, decodeResult(payloadObj, "workspace tool call"), root, config.shellPreference)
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
                WorkspaceRequestKind.ProjectContext -> {
                    val root = roots.validated(req.root)
                    val home = File(DesktopLocalWorkspaceConfig.homeDir()).toPath()
                    DesktopLocalContext.gather(root, home, DesktopLocalShell.shell(config.shellPreference), decodeResult(payloadObj, "project context"))
                        .toProtocolJson().toString()
                }
                WorkspaceRequestKind.Worktree -> {
                    // Once started, git runs to its end (its own limits apply): killed halfway it leaves locks and half a merge.
                    worktrees.execute(payloadObj, roots)
                }
                WorkspaceRequestKind.SameComputer -> error("sameComputer is not supported on this computer")
            }
            WorkspaceResponseFrame(id = req.id, ok = true, payload = resultJson, error = null)
        } catch (e: Exception) {
            WorkspaceResponseFrame(id = req.id, ok = false, payload = null, error = e.message ?: e.javaClass.simpleName)
        } finally {
            jobs.close(req.id, job)
        }
    }

    /**
     * What `raw` names in the workspace folder `folder`, for the user to open on this computer. Null when nothing is there,
     * when the way leads out of the folder (see [DesktopLocalPaths]) or when agents may not work in it.
     */
    fun find(raw: String, folder: String, config: DesktopLocalWorkspaceConfig): File? = runCatching {
        val root = DesktopLocalRoots(config, worktrees).validatedOrNull(folder) ?: return null
        val written = File(DesktopLocalWorkspaceConfig.expandHome(folder)).toPath()
        val steps = DesktopLocalPaths.below(nativeDrive(raw) ?: raw, emptyList(), root, alias = written) ?: return null
        DesktopLocalPaths.find(steps, root, alias = written).file?.toFile()
    }.getOrNull()

    // MARK: - Path Confinement

    internal fun confinedPath(raw: String, root: Path, mustExist: Boolean): Path {
        if (raw.isEmpty() || '\u0000' in raw) error("invalid path")
        val p = File(nativeDrive(raw) ?: raw).toPath()
        val named = (if (p.isAbsolute) p else root.resolve(p)).normalize()
        // \\server\share: only looking at such a path already sends this user's Windows sign-in there, also through a link
        if (isNetwork(named) && !isNetwork(root)) error("path '$raw' escapes workspace root")
        val candidate = DesktopLocalPaths.withoutLinks(named) ?: error("path '$raw' escapes workspace root: a link in it leads to another computer or nowhere")
        val resolved = if (mustExist) {
            if (!Files.exists(candidate)) error("File does not exist: $raw")
            candidate.toRealPath()
        } else {
            // Up to the deepest existing folder: what is missing below it has no real path yet.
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

    private fun isNetwork(path: Path): Boolean = path.root?.toString()?.startsWith("\\\\") == true

    /** `/d/work` and `/cygdrive/d/work`, as Git Bash writes a Windows path. */
    private fun nativeDrive(raw: String): String? {
        if (DesktopLocalWorkspaceConfig.detectPlatform() != WorkspacePeerPlatform.Windows) return null
        val (drive, rest) = Regex("/(?:cygdrive/)?([A-Za-z])(/.*)?").matchEntire(raw)?.destructured ?: return null
        return "$drive:" + rest.ifEmpty { "/" }
    }

    private fun <T> withPathLock(path: Path, block: () -> T): T {
        val key = path.toAbsolutePath().normalize()
        return synchronized(pathLocks[Math.floorMod(key.hashCode(), pathLocks.size)]) { block() }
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

    private fun runWorkspaceTool(job: DesktopLocalJobs.Job, call: WorkspaceToolPayload, root: Path, shellPref: String): String = when (call.tool) {
        WorkspaceToolKind.Read -> given(call.read).let {
            val file = commands.fileOf(call.conversation, it.filePath) ?: confinedPath(it.filePath, root, mustExist = true).toFile()
            DesktopLocalFileTools.read(file, it)
        }.toProtocolJson()
        WorkspaceToolKind.Write -> given(call.write).let { write(it.filePath, it.content, root) }.toProtocolJson()
        WorkspaceToolKind.Edit -> edit(given(call.edit), root).toProtocolJson()
        WorkspaceToolKind.Glob -> given(call.glob).let { DesktopLocalFileTools.glob(searchStart(it.path, root), root, it, job::check) }.toProtocolJson()
        WorkspaceToolKind.Grep -> given(call.grep).let { DesktopLocalFileTools.grep(searchStart(it.path, root), root, it, job::check) }.toProtocolJson()
        WorkspaceToolKind.Bash -> given(call.bash).let {
            if (it.background) commands.start(job, call.conversation, it, root, shellPref).toProtocolJson() else DesktopLocalShell.run(job, it, root, shellPref).toProtocolJson()
        }
        WorkspaceToolKind.CommandOutput -> commands.look(job, call.conversation, given(call.command)).toProtocolJson()
        WorkspaceToolKind.StopCommand -> commands.stop(call.conversation, given(call.command)).toProtocolJson()
    }.toString()

    private fun <T : Any> given(args: T?): T = args ?: error("the call has no arguments")

    private fun searchStart(path: String?, root: Path): Path = path?.let { confinedPath(it, root, mustExist = true) } ?: root

    private fun write(raw: String, content: String, root: Path): WorkspaceChangeResult =
        withPathLock(confinedPath(raw, root, mustExist = false)) {
            // Re-resolve inside the lock to defeat concurrent symlink swaps.
            val target = confinedPath(raw, root, mustExist = false)
            if (Files.isDirectory(target, LinkOption.NOFOLLOW_LINKS)) error("Cannot write to a directory: $raw")
            val created = !Files.exists(target)
            target.parent?.let { Files.createDirectories(it) }
            atomicWriteBytes(confinedPath(raw, root, mustExist = false), content.toByteArray(Charsets.UTF_8))
            WorkspaceChangeResult(created = created, replaced = 0)
        }

    private fun edit(args: WorkspaceEditArgs, root: Path): WorkspaceChangeResult {
        val raw = args.filePath
        if (args.oldString.isEmpty()) {
            val target = confinedPath(raw, root, mustExist = false).toFile()
            if (target.isDirectory || target.length() > 0) error("Cannot create new file - file already exists.")
            return write(raw, args.newString, root)
        }
        return withPathLock(confinedPath(raw, root, mustExist = true)) {
            val target = confinedPath(raw, root, mustExist = true)
            if (Files.isDirectory(target)) error("Cannot edit directory as file: $raw")
            if (Files.size(target) > MAX_EDIT_BYTES) error("Cannot edit $raw: file is too large (${Files.size(target)} bytes; limit $MAX_EDIT_BYTES bytes)")
            val original = try {
                Files.readString(target, Charsets.UTF_8)
            } catch (_: CharacterCodingException) {
                error("Cannot edit $raw: it is not UTF-8 text")
            }
            // Read shows a CRLF file's lines without the \r, so an edit written from that output says \n: such a break
            // matches either kind, only the exact places are replaced, and the new text gets the file's own line ends.
            val crlf = "\r\n" in original
            val literal = Regex(Regex.escape(args.oldString))
            val wanted = if (!crlf || literal.containsMatchIn(original)) literal else {
                Regex(args.oldString.replace("\r\n", "\n").split('\n').joinToString("\\r?\\n") { Regex.escape(it) })
            }
            val places = wanted.findAll(original).map { it.range }.toList()
            if (places.isEmpty()) error("String to replace not found in file.\nString: ${args.oldString}")
            if (places.size > 1 && !args.replaceAll) {
                error(
                    "Found ${places.size} matches of the string to replace, but replace_all is false. To replace all occurrences, set replace_all to true. " +
                        "To replace only one occurrence, please provide more context to uniquely identify the instance.\nString: ${args.oldString}",
                )
            }
            val new = if (crlf) args.newString.replace("\r\n", "\n").replace("\n", "\r\n") else args.newString
            val updated = buildString {
                var from = 0
                for (place in places) {
                    append(original, from, place.first).append(new)
                    from = place.last + 1
                }
                append(original, from, original.length)
            }
            atomicWriteBytes(target, updated.toByteArray(Charsets.UTF_8))
            WorkspaceChangeResult(created = false, replaced = places.size.toLong())
        }
    }

    private fun runShellJson(job: DesktopLocalJobs.Job, command: String, root: Path, timeoutMs: Long, shellPref: String): JsonObject {
        job.check()
        val proc = DesktopLocalShell.start(command, root, shellPref, apart = true)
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

    // MARK: - Inspector Browse & Read

    private fun runBrowse(path: String, root: Path): BrowseResult {
        val dir = confinedPath(path, root, mustExist = true).toFile()
        if (!dir.isDirectory) error("not a directory: $path")
        val entries = dir.listFiles().orEmpty()
        val dirs = mutableListOf<String>()
        val files = mutableListOf<String>()
        for (e in entries) {
            if (e.name.startsWith(".")) continue
            val at = DesktopLocalPaths.withoutLinks(e.toPath())?.toFile() ?: continue
            if (at.isDirectory) dirs += e.name else if (at.isFile) files += e.name
        }
        dirs.sortWith(String.CASE_INSENSITIVE_ORDER)
        files.sortWith(String.CASE_INSENSITIVE_ORDER)
        val isGit = Files.exists(dir.toPath().resolve(".git"), LinkOption.NOFOLLOW_LINKS)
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
