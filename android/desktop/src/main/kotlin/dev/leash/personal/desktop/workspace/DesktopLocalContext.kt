package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceContext
import dev.leash.personal.core.protocol.WorkspaceContextArgs
import dev.leash.personal.core.protocol.WorkspaceGitState
import dev.leash.personal.core.protocol.WorkspaceInstructionFile
import dev.leash.personal.core.protocol.WorkspaceInstructionScope
import dev.leash.personal.core.protocol.WorkspaceInstructionSet
import dev.leash.personal.core.protocol.WorkspaceShellKind
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * What an agent sees of a project beside it, for a conversation that is opened on the bridge: the instruction files, the
 * repository, the system and the shell. `leash-bridge workspace` does the same (bridge-rs/src/workspace/context.rs).
 */
internal object DesktopLocalContext {
    private const val MAX_STATUS_LINES = 40
    private const val MAX_COMMIT_CHARS = 200
    private const val GIT_TIMEOUT_MS = 4_000L

    fun gather(root: Path, home: Path, shell: DesktopLocalShell.Shell, args: WorkspaceContextArgs): WorkspaceContext {
        val found = InstructionFinder(home, args).also { it.find(root) }
        return WorkspaceContext(
            root = root.toString(),
            system = listOf("os.name", "os.version").joinToString(" ") { System.getProperty(it).orEmpty() }.trim(),
            shell = when (shell.kind) {
                DesktopLocalShell.Kind.Posix -> WorkspaceShellKind.Posix
                DesktopLocalShell.Kind.PowerShell -> WorkspaceShellKind.PowerShell
                DesktopLocalShell.Kind.Cmd -> WorkspaceShellKind.Cmd
            },
            shellProgram = shell.program,
            git = gitState(root),
            files = found.files,
            omitted = found.omitted,
        )
    }

    fun gitState(root: Path): WorkspaceGitState? {
        if (folders(root).none { Files.exists(it.resolve(".git")) }) return null
        val status = git(root, "status", "--short", "--untracked-files=normal")?.nonEmptyLines()
        return WorkspaceGitState(
            branch = git(root, "symbolic-ref", "--short", "-q", "HEAD")?.trim()?.ifEmpty { null },
            status = status?.take(MAX_STATUS_LINES),
            moreStatus = ((status?.size ?: 0) - MAX_STATUS_LINES).coerceAtLeast(0).toLong(),
            commits = git(root, "log", "-5", "--no-show-signature", "--format=%h %s").orEmpty().nonEmptyLines().map { it.take(MAX_COMMIT_CHARS) },
        )
    }

    /** From `dir` up to the top of the disk. */
    fun folders(dir: Path): List<Path> = generateSequence(dir) { it.parent }.toList()

    private fun String.nonEmptyLines() = lines().filter { it.isNotBlank() }

    /** git that only looks: it takes no lock, starts no file watcher and asks nothing. Null when it fails or takes too long. */
    private fun git(root: Path, vararg args: String): String? = runCatching {
        val safe = listOf("--no-optional-locks", "--no-pager", "-c", "core.fsmonitor=false", "-c", "core.quotepath=off", "-c", "color.ui=false")
        val process = ProcessBuilder(listOf("git") + safe + args).directory(root.toFile())
            .redirectError(ProcessBuilder.Redirect.DISCARD).apply { environment()["GIT_TERMINAL_PROMPT"] = "0" }.start()
        process.outputStream.close()
        val output = CapturedOutput(2 * 1024 * 1024)
        val reading = thread(isDaemon = true) { runCatching { process.inputStream.use(output::drain) } }
        if (!process.waitFor(GIT_TIMEOUT_MS, TimeUnit.MILLISECONDS)) {
            process.destroyForcibly()
            return@runCatching null
        }
        reading.join(1000)
        output.result(process.exitValue(), timedOut = false).output.takeIf { process.exitValue() == 0 }
    }.getOrNull()
}

/**
 * Finds the instruction files an agent would read. A repository decides what its files say, so they may not lead anywhere:
 * a link or an import has to stay in the folder of the file, the user's own files in the user's home folder.
 */
private class InstructionFinder(home: Path, private val args: WorkspaceContextArgs) {
    val files = mutableListOf<WorkspaceInstructionFile>()
    val omitted = mutableListOf<String>()
    private val home = runCatching { home.toRealPath() }.getOrDefault(home)
    private val seen = mutableSetOf<Path>()
    private var left = args.maxChars.toInt()

    fun find(root: Path) {
        val folders = DesktopLocalContext.folders(root)
        when (args.instructions) {
            WorkspaceInstructionSet.Claude -> claude(folders.reversed())
            WorkspaceInstructionSet.Agents -> agents(inRepository(folders))
            WorkspaceInstructionSet.Codex -> {
                take(home.resolve(".codex/AGENTS.md"), WorkspaceInstructionScope.User, home, imports = false)
                agents(inRepository(folders), override = "AGENTS.override.md")
            }
        }
    }

    private fun claude(folders: List<Path>) {
        take(home.resolve(".claude/CLAUDE.md"), WorkspaceInstructionScope.User, home)
        rules(home.resolve(".claude/rules"), WorkspaceInstructionScope.User, home)
        for (dir in folders) {
            val own = listOf("CLAUDE.md", ".claude/CLAUDE.md").count { take(dir.resolve(it), WorkspaceInstructionScope.Project, dir) }
            if (own == 0) take(dir.resolve("AGENTS.md"), WorkspaceInstructionScope.Project, dir)
            rules(dir.resolve(".claude/rules"), WorkspaceInstructionScope.Project, dir)
            take(dir.resolve("CLAUDE.local.md"), WorkspaceInstructionScope.Local, dir)
        }
    }

    private fun agents(folders: List<Path>, override: String? = null) {
        for (dir in folders) {
            if (override != null && take(dir.resolve(override), WorkspaceInstructionScope.Project, dir, imports = false)) continue
            take(dir.resolve("AGENTS.md"), WorkspaceInstructionScope.Project, dir, imports = false)
        }
    }

    /** From the top of the repository down; outside of one only the folder itself. */
    private fun inRepository(folders: List<Path>): List<Path> {
        val top = folders.indexOfFirst { Files.exists(it.resolve(".git")) }
        return folders.take(top.coerceAtLeast(0) + 1).reversed()
    }

    /** Adds the file at `path`, which must really be inside `within`, and what it imports. False when there is none. */
    private fun take(path: Path, scope: WorkspaceInstructionScope, within: Path, depth: Int = 0, imports: Boolean = true, rule: Boolean = false): Boolean {
        // a broken link counts as found: someone meant it to be there
        if (!Files.exists(path, LinkOption.NOFOLLOW_LINKS)) return false
        val bounds = runCatching { within.toRealPath() }.getOrDefault(within)
        val real = runCatching { path.toRealPath() }.getOrNull()?.takeIf { it.startsWith(bounds) && Files.isRegularFile(it) }
        if (real != null && real in seen) return true
        val whole = real?.takeIf { left > 0 && files.size < MAX_FILES }?.let(::read)
        if (whole == null) {
            omitted.add(path.toString())
            return true
        }
        seen.add(real)
        val (onlyFor, body) = if (rule) withoutFrontMatter(whole) else null to whole
        val text = shortened(body.trim(), minOf(args.maxFileChars.toInt(), left))
        left -= text.length
        if (text.isNotEmpty()) files.add(WorkspaceInstructionFile(path.toString(), scope, text, cut = text.length < body.trim().length, onlyFor = onlyFor))
        if (imports && depth < MAX_DEPTH) {
            for (name in importsOf(body)) {
                val target = runCatching { if (name.startsWith("~/")) home.resolve(name.drop(2)) else path.resolveSibling(name).normalize() }.getOrNull()
                if (target != null) take(target, scope, bounds, depth + 1)
            }
        }
        return true
    }

    /** Every `.md` under a rules folder. */
    private fun rules(dir: Path, scope: WorkspaceInstructionScope, within: Path, depth: Int = 0) {
        val entries = runCatching { Files.list(dir).use { it.sorted().limit(MAX_FILES.toLong()).toList() } }.getOrDefault(emptyList())
        for (entry in entries) {
            // a linked folder is not entered: links to a parent go round in circles
            val folder = Files.isDirectory(entry, LinkOption.NOFOLLOW_LINKS)
            if (folder && depth < MAX_DEPTH) rules(entry, scope, within, depth + 1)
            else if (!folder && entry.toString().endsWith(".md")) take(entry, scope, within, rule = true)
        }
    }

    /** The text of a file, somewhat more than is shown of it at most. Null for what is not text. */
    private fun read(file: Path): String? = runCatching {
        val bytes = Files.newInputStream(file).use { it.readNBytes(args.maxFileChars.toInt() * 4 + 4) }
        if (bytes.any { it == 0.toByte() }) null else String(bytes, Charsets.UTF_8).removePrefix("\uFEFF").replace("\r\n", "\n")
    }.getOrNull()

    /** At most `max` characters, whole lines where there are any. */
    private fun shortened(text: String, max: Int): String {
        if (text.length <= max) return text
        val part = text.take(if (text[max - 1].isHighSurrogate()) max - 1 else max)
        return part.substringBeforeLast('\n', part)
    }

    /** The `paths:` of a rule's front matter as written there, and the rule without its front matter. */
    private fun withoutFrontMatter(text: String): Pair<String?, String> {
        val lines = text.lines()
        val end = if (lines.first() == "---") lines.drop(1).indexOfFirst { it.trimEnd() == "---" } + 1 else 0
        if (end == 0) return null to text
        val paths = mutableListOf<String>()
        var inside = false
        for (line in lines.subList(1, end)) {
            if (line.startsWith("paths:")) {
                inside = true
                paths.add(line.removePrefix("paths:").trim())
            } else if (inside && line.firstOrNull() in setOf(' ', '\t', '-')) {
                paths.add(line.trim().trimStart('-').trim())
            } else {
                inside = false
            }
        }
        return paths.filter { it.isNotEmpty() }.joinToString(", ").ifEmpty { null } to lines.drop(end + 1).joinToString("\n")
    }

    /** The `@path` words of a text outside of code. */
    private fun importsOf(text: String): List<String> {
        val found = mutableListOf<String>()
        var fence = false
        for (line in text.lineSequence()) {
            if (line.trimStart().startsWith("```") || line.trimStart().startsWith("~~~")) fence = !fence
            else if (!fence) line.split('`').filterIndexed { i, _ -> i % 2 == 0 }.forEach { prose ->
                prose.split(' ', '\t').filter { it.startsWith("@") }.mapTo(found) { it.drop(1).substringBefore('#').trimEnd(',', ';', ':', ')', '.', '!', '?') }
            }
        }
        return found.filter { it.isNotEmpty() && (it[0].isLetterOrDigit() || it[0] in "./~_") }.take(MAX_FILES)
    }

    private companion object {
        const val MAX_FILES = 100
        /** Files that import files, as deep as Claude Code goes. */
        const val MAX_DEPTH = 5
    }
}
