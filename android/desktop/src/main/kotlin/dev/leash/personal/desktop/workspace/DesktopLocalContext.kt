package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceContext
import dev.leash.personal.core.protocol.WorkspaceContextArgs
import dev.leash.personal.core.protocol.WorkspaceInstructionFile
import dev.leash.personal.core.protocol.WorkspaceInstructionScope
import dev.leash.personal.core.protocol.WorkspaceInstructionSet
import dev.leash.personal.core.protocol.WorkspaceShellKind
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path

/**
 * What an agent sees of a project beside it, for a conversation that is opened on the bridge: the instruction files, the
 * repository, the system and the shell. `leash-bridge workspace` does the same (bridge-rs/src/workspace/context.rs).
 */
internal object DesktopLocalContext {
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
            git = DesktopLocalGitState.read(root, home),
            files = found.files,
            omitted = found.omitted,
        )
    }

    /** From `dir` up to the top of the disk. */
    fun folders(dir: Path): List<Path> = generateSequence(dir) { it.parent }.toList()
}

/**
 * Finds the instruction files an agent would read. A repository decides what its files say, so they may not lead anywhere:
 * a link or an import has to stay in the folder of the file, the user's own files in the user's home folder. See
 * [DesktopLocalPaths] for how that is told.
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
                take(home, ".codex/AGENTS.md", WorkspaceInstructionScope.User, imports = false)
                agents(inRepository(folders), override = "AGENTS.override.md")
            }
        }
    }

    private fun claude(folders: List<Path>) {
        take(home, ".claude/CLAUDE.md", WorkspaceInstructionScope.User)
        rules(home, ".claude/rules", WorkspaceInstructionScope.User)
        for (dir in folders) {
            val own = listOf("CLAUDE.md", ".claude/CLAUDE.md").count { take(dir, it, WorkspaceInstructionScope.Project) }
            if (own == 0) take(dir, "AGENTS.md", WorkspaceInstructionScope.Project)
            rules(dir, ".claude/rules", WorkspaceInstructionScope.Project)
            take(dir, "CLAUDE.local.md", WorkspaceInstructionScope.Local)
        }
    }

    private fun agents(folders: List<Path>, override: String? = null) {
        for (dir in folders) {
            if (override != null && take(dir, override, WorkspaceInstructionScope.Project, imports = false)) continue
            take(dir, "AGENTS.md", WorkspaceInstructionScope.Project, imports = false)
        }
    }

    /** From the top of the repository down; outside of one only the folder itself. */
    private fun inRepository(folders: List<Path>): List<Path> {
        val top = folders.indexOfFirst { Files.exists(it.resolve(".git"), LinkOption.NOFOLLOW_LINKS) }
        return folders.take(top.coerceAtLeast(0) + 1).reversed()
    }

    /** Adds the file `name` of `within`, which must really be in there, and what it imports. False when there is none. */
    private fun take(within: Path, name: String, scope: WorkspaceInstructionScope, depth: Int = 0, imports: Boolean = true, rule: Boolean = false): Boolean {
        val bounds = runCatching { within.toRealPath() }.getOrDefault(within)
        val steps = name.split('/')
        val place = DesktopLocalPaths.find(steps, bounds, alias = within)
        if (!place.there) return false
        val real = place.file?.takeIf { Files.isRegularFile(it) }
        if (real != null && real in seen) return true
        val path = within.resolve(name)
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
            for (written in importsOf(body)) {
                val target = DesktopLocalPaths.below(written, steps.dropLast(1), bounds, home, alias = within)
                if (!target.isNullOrEmpty()) take(within, target.joinToString("/"), scope, depth + 1)
                // words with an @ are often no files: a name, a package
                else if ('.' in written.replace('\\', '/').substringAfterLast('/')) omitted.add(written.take(MAX_NAME))
            }
        }
        return true
    }

    /** Every `.md` under the rules folder `name` of `within`. */
    private fun rules(within: Path, name: String, scope: WorkspaceInstructionScope, depth: Int = 0) {
        val dir = DesktopLocalPaths.find(name.split('/'), runCatching { within.toRealPath() }.getOrDefault(within), alias = within).file ?: return
        val entries = runCatching { Files.list(dir).use { it.sorted().limit(MAX_FILES.toLong()).toList() } }.getOrDefault(emptyList())
        for (entry in entries) {
            // a linked folder is not entered: links to a parent go round in circles
            val folder = Files.isDirectory(entry, LinkOption.NOFOLLOW_LINKS)
            if (folder && depth < MAX_DEPTH) rules(within, "$name/${entry.fileName}", scope, depth + 1)
            else if (!folder && entry.toString().endsWith(".md")) take(within, "$name/${entry.fileName}", scope, rule = true)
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
        const val MAX_NAME = 200
        /** Files that import files, as deep as Claude Code goes. */
        const val MAX_DEPTH = 5
    }
}
