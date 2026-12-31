package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceGitState
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * The state of a repository, read without running anything the repository names. A clone brings no `.git` along, but a
 * folder that was copied or unpacked does, and an agent can write to it. The same as bridge-rs/src/workspace/gitstate.rs.
 */
internal class DesktopLocalGitState private constructor(private val home: Path) {
    companion object {
        private const val MAX_STATUS_LINES = 40
        private const val MAX_COMMIT_CHARS = 200
        private const val MAX_FILES = 20
        private const val COMMAND_MS = 4_000L
        private const val ALL_MS = 9_000L
        private val PROGRAM = Regex("filter\\..*\\.(clean|process)|lfs\\.extension\\..*", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))
        private val INCLUDE = Regex("include(if\\..*)?\\.path", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))
        private val FILE_KEYS = listOf("core.", "mailmap.", "extensions.")
        private val FILES_OF_STATUS = setOf("core.excludesfile", "core.attributesfile")

        /** Null outside of a repository, and where even git's own files lead to another computer. */
        fun read(root: Path, home: Path): WorkspaceGitState? = runCatching { DesktopLocalGitState(home).state(root) }.getOrNull()
    }

    private val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(ALL_MS)

    /** The repository's files lead somewhere git must not be sent. */
    private class Unsafe : Exception()

    private fun state(root: Path): WorkspaceGitState? {
        // without links in it: git's pointers are followed from here by hand
        val top = DesktopLocalContext.folders(root).firstOrNull { Files.exists(it.resolve(".git"), LinkOption.NOFOLLOW_LINKS) }?.toRealPath() ?: return null
        val runsPrograms = runsPrograms(top)
        val status = if (runsPrograms) null else look(top, "status", "--short", "--untracked-files=normal", "--ignore-submodules=dirty")?.nonEmptyLines()
        val log = look(
            top, "log", "-5", "--format=%h %s", "--no-patch", "--no-ext-diff", "--no-textconv", "--no-show-signature", "--no-mailmap", "--no-notes", "--no-decorate",
        )
        return WorkspaceGitState(
            branch = look(top, "symbolic-ref", "--short", "-q", "HEAD")?.trim()?.ifEmpty { null },
            status = status?.take(MAX_STATUS_LINES),
            moreStatus = ((status?.size ?: 0) - MAX_STATUS_LINES).coerceAtLeast(0).toLong(),
            commits = log.orEmpty().nonEmptyLines().map { it.take(MAX_COMMIT_CHARS) },
        )
    }

    private fun String.nonEmptyLines() = lines().filter { it.isNotBlank() }

    /** Whether the repository's own configuration names a program that `git status` would run. */
    private fun runsPrograms(top: Path): Boolean {
        val dotGit = go(".git", top) ?: throw Unsafe()
        val own = if (Files.isDirectory(dotGit)) dotGit else {
            go(small(dotGit).lineSequence().first().substringAfter("gitdir:", "").trim(), top) ?: throw Unsafe()
        }
        val shared = go("commondir", own)?.let { go(small(it).trim(), own) ?: throw Unsafe() } ?: own
        for (dir in setOf(own, shared)) {
            for ((name, depth) in listOf("." to 1, "info" to 1, "objects" to 2, "refs" to 8, "reftable" to 1)) checkLinks(dir, name, depth)
        }
        checkAlternates(shared)

        val files = listOf(shared.resolve("config"), own.resolve("config.worktree"), shared.resolve("config.worktree"))
            .filterTo(mutableListOf()) { Files.exists(it, LinkOption.NOFOLLOW_LINKS) }
        var found = false
        var i = 0
        while (i < files.size) {
            val file = go(files[i++].toString(), top) ?: continue
            for ((key, value) in entries(file)) {
                if (PROGRAM.matches(key)) found = true
                if (FILE_KEYS.any { key.startsWith(it, ignoreCase = true) } && (DesktopLocalPaths.isNetwork(value) || "://" in value)) throw Unsafe()
                if (key.lowercase() in FILES_OF_STATUS && value.isNotEmpty()) go(value, top, home)
                // a submodule names its own folder here; any other one is not the repository's to show
                if (key.equals("core.worktree", ignoreCase = true) && go(value, own) != top) throw Unsafe()
                if (!INCLUDE.matches(key)) continue
                // what only git can spell out is not known here
                if (value.startsWith("%") || value.startsWith("~") && !value.startsWith("~/")) found = true
                else go(value, file.parent, home)?.let { if (it !in files) files.add(it) }
            }
            if (files.size > MAX_FILES) throw Unsafe()
        }
        return found
    }

    /** Null when there is nothing. */
    private fun go(name: String, dir: Path, home: Path? = null): Path? {
        val place = DesktopLocalPaths.findLocal(name, dir, home)
        if (place.there && place.file == null) throw Unsafe()
        return place.file
    }

    private fun small(file: Path): String = Files.newInputStream(file).use { String(it.readNBytes(64 * 1024), Charsets.UTF_8) }

    private fun checkLinks(dir: Path, name: String, depth: Int) {
        val folder = go(name, dir) ?: return
        val links = Files.walk(folder, depth).use { all -> all.filter { Files.isSymbolicLink(it) }.toList() }
        for (link in links) go(link.fileName.toString(), link.parent)
    }

    /** Other folders that git takes objects from. */
    private fun checkAlternates(shared: Path) {
        val folders = mutableListOf(shared.resolve("objects"))
        var i = 0
        while (i < folders.size) {
            val folder = folders[i++]
            val list = go("info/alternates", folder) ?: continue
            for (line in small(list).nonEmptyLines().filter { !it.startsWith("#") }) {
                go(line, folder)?.let { if (it !in folders) folders.add(it) }
            }
            if (folders.size > MAX_FILES) throw Unsafe()
        }
    }

    /** One configuration file as git reads it, without following its includes. */
    private fun entries(file: Path): List<Pair<String, String>> {
        // in no repository: else git would first read the one it is about
        val text = git(file.parent, mapOf("GIT_DIR" to file.resolveSibling("no-repository").toString()), "config", "--file", file.toString(), "--no-includes", "-z", "--list") ?: throw Unsafe()
        return text.split(Char(0)).filter { it.isNotEmpty() }.map { it.substringBefore('\n') to it.substringAfter('\n', "") }
    }

    /**
     * git that only looks. It starts at the folder that has the `.git` and does not take another one for a repository: that
     * is the one whose configuration was read.
     */
    private fun look(top: Path, vararg args: String): String? = git(top, mapOf("GIT_CEILING_DIRECTORIES" to top.parent?.toString().orEmpty()), *args)

    private fun git(folder: Path, env: Map<String, String>, vararg args: String): String? = runCatching {
        val quiet = listOf(
            "core.fsmonitor=false", "core.hooksPath=/dev/null", "credential.helper=", "safe.bareRepository=explicit", "core.quotepath=off", "color.ui=false",
        ).flatMap { listOf("-c", it) }
        val builder = ProcessBuilder(listOf("git", "--no-optional-locks", "--no-pager") + quiet + args).directory(folder.toFile()).redirectError(ProcessBuilder.Redirect.DISCARD)
        builder.environment().apply {
            keys.removeAll { it.uppercase() in setOf("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY") }
            // nothing is fetched: not for a partial clone either
            putAll(mapOf("GIT_TERMINAL_PROMPT" to "0", "GIT_ALLOW_PROTOCOL" to "none", "GIT_NO_LAZY_FETCH" to "1", "LC_ALL" to "C"))
            putAll(env)
        }
        val process = builder.start()
        process.outputStream.close()
        val output = CapturedOutput(2 * 1024 * 1024)
        val reading = thread(isDaemon = true) { runCatching { process.inputStream.use(output::drain) } }
        val left = TimeUnit.NANOSECONDS.toMillis(until - System.nanoTime()).coerceIn(0, COMMAND_MS)
        if (!process.waitFor(left, TimeUnit.MILLISECONDS)) {
            ProcessTree(process).kill()
            return@runCatching null
        }
        reading.join(1000)
        output.result(process.exitValue(), timedOut = false).takeIf { process.exitValue() == 0 && it.leftOut == 0L }?.output
    }.getOrNull()
}
