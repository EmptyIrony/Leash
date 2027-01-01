package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceGitState
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * The state of a repository, read without running anything the repository names. A clone brings no `.git` along, but a
 * folder that was copied or unpacked does, and an agent can write to it. The same as bridge-rs/src/workspace/gitstate.rs.
 *
 * With `links` off, a symbolic link among git's own files means that nothing is told. So it is on Windows: Java does not
 * show there what such a link says (it takes `\??\` away), and git would follow the link itself.
 */
internal class DesktopLocalGitState private constructor(private val home: Path, private val links: Boolean, private val limits: Limits) {
    /** How long git may take, each command and all of it, and for the folders of the working tree: how many, and until when. */
    class Limits(val commandMs: Long = 4_000, val allMs: Long = 9_000, val folders: Int = 20_000, val foldersMs: Long = 3_000)

    companion object {
        private const val MAX_STATUS_LINES = 40
        private const val MAX_COMMIT_CHARS = 200
        private const val MAX_FILES = 20
        private const val MAX_OUTPUT = 32 * 1024 * 1024
        private val PROGRAM = Regex("filter\\..*\\.(clean|process)|lfs\\.extension\\..*", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))
        private val INCLUDE = Regex("include(if\\..*)?\\.path", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))
        private val FILE_KEYS = listOf("core.", "mailmap.", "extensions.")
        /** Where git goes only when it is told to fetch or push. */
        private val ADDRESSES = setOf("remote", "branch", "url")
        private val FILES_OF_STATUS = setOf("core.excludesfile", "core.attributesfile")

        /** Null outside of a repository, and where even git's own files lead to another computer. */
        fun read(root: Path, home: Path, links: Boolean = File.separatorChar == '/', limits: Limits = Limits()): WorkspaceGitState? =
            runCatching { DesktopLocalGitState(home, links, limits).state(root) }.getOrNull()
    }

    private val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(limits.allMs)
    private val foldersUntil = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(limits.foldersMs)
    /** Folders and configurations of git found harmless: the worktrees of a repository share them. */
    private val checked = mutableSetOf<Path>()

    /** The repository's files lead somewhere git must not be sent. */
    private class Unsafe : Exception()

    private fun state(root: Path): WorkspaceGitState? {
        // without links in it: git's pointers are followed from here by hand
        val top = DesktopLocalContext.folders(root).firstOrNull { Files.exists(it.resolve(".git"), LinkOption.NOFOLLOW_LINKS) }?.toRealPath() ?: return null
        val runsPrograms = runsPrograms(top) ?: throw Unsafe()
        // the quick ones first: the status may use up the time
        val branch = look(top, "symbolic-ref", "--short", "-q", "HEAD")?.trim()?.ifEmpty { null }
        val log = look(
            top, "log", "-5", "--format=%h %s", "--no-patch", "--no-ext-diff", "--no-textconv", "--no-show-signature", "--no-mailmap", "--no-notes", "--no-decorate",
        )
        val status = if (runsPrograms) null else status(top)?.nonEmptyLines()
        return WorkspaceGitState(
            branch = branch,
            status = status?.take(MAX_STATUS_LINES),
            moreStatus = ((status?.size ?: 0) - MAX_STATUS_LINES).coerceAtLeast(0).toLong(),
            commits = log.orEmpty().nonEmptyLines().map { it.take(MAX_COMMIT_CHARS) },
        )
    }

    private fun String.nonEmptyLines() = lines().filter { it.isNotBlank() }

    /**
     * `git status` also reads the `.git` of a submodule, and that of a folder it comes to in search of new files. Null when
     * one of them leads away, and where there are too many folders to know, or no time for them: without the new files the list
     * would call a folder clean that is not.
     */
    private fun status(top: Path): String? = try {
        // this one goes by the index alone
        val submodules = look(top, "ls-files", "-s", "-z")?.split(Char(0))?.filter { it.startsWith("160000 ") }?.map { it.substringAfter('\t') } ?: throw Unsafe()
        for (name in submodules) {
            if (System.nanoTime() > foldersUntil) throw Unsafe()
            if (go("$name/.git", top) != null) runsPrograms(top.resolve(name))
        }
        if (!knowsFolders(top, submodules.toSet())) throw Unsafe()
        look(top, "status", "--short", "--untracked-files=normal", "--ignore-submodules=dirty")
    } catch (_: Unsafe) {
        null
    }

    /** Looks for a `.git` in every folder that is not ignored. False when not all of them could be looked at. */
    private fun knowsFolders(top: Path, submodules: Set<String>): Boolean {
        var level = listOf("")
        var seen = 0
        while (level.isNotEmpty()) {
            val next = mutableListOf<String>()
            for (folder in level) {
                if (System.nanoTime() > foldersUntil) return false
                val path = top.resolve(folder)
                val names = runCatching {
                    Files.find(path, 1, { _, about -> about.isDirectory }).use { all -> all.filter { it != path }.map { it.fileName.toString() }.toList() }
                }.getOrNull()
                // what cannot be opened here is closed to git too
                if (names == null && Files.isReadable(path)) return false
                next += names.orEmpty().filter { it != ".git" }.map { if (folder.isEmpty()) it else "$folder/$it" }.filter { it !in submodules }
                if (seen + next.size > limits.folders) return false
            }
            seen += next.size
            val ignored = if (next.isEmpty()) emptySet() else {
                look(top, "check-ignore", "-z", "--stdin", input = next.joinToString("") { it + Char(0) })?.split(Char(0)).orEmpty().toSet()
            }
            level = next.filter { it !in ignored }
            for (folder in level) {
                if (System.nanoTime() > foldersUntil) return false
                if (Files.exists(top.resolve("$folder/.git"), LinkOption.NOFOLLOW_LINKS)) runsPrograms(top.resolve(folder))
            }
        }
        return true
    }

    /**
     * Whether the configuration of the repository in `top` names a program that `git status` would run. Null when its `.git`
     * leads to nothing.
     */
    private fun runsPrograms(top: Path): Boolean? {
        val dotGit = go(".git", top) ?: return null
        val own = if (Files.isDirectory(dotGit)) dotGit else {
            go(small(dotGit).lineSequence().first().substringAfter("gitdir:", "").trim(), top) ?: return null
        }
        val shared = go("commondir", own)?.let { go(small(it).trim(), own) ?: return null } ?: own
        for (dir in setOf(own, shared)) {
            if (!checked.add(dir)) continue
            for ((name, depth) in listOf("." to 1, "info" to 1, "objects" to 2, "refs" to 8, "reftable" to 1)) checkLinks(dir, name, depth)
        }
        checkAlternates(shared)

        val files = listOf(shared.resolve("config"), own.resolve("config.worktree"), shared.resolve("config.worktree"))
            .filterTo(mutableListOf()) { Files.exists(it, LinkOption.NOFOLLOW_LINKS) && checked.add(it) }
        var found = false
        var i = 0
        while (i < files.size) {
            val file = go(files[i++].toString(), top) ?: continue
            for ((key, value) in entries(file)) {
                // git-lfs writes to that folder when it looks at a changed file
                if (PROGRAM.matches(key) || key.equals("lfs.storage", ignoreCase = true)) found = true
                if (key.substringBefore('.').lowercase() !in ADDRESSES && DesktopLocalPaths.isNetwork(value.removePrefix(":(optional)"))) throw Unsafe()
                if (FILE_KEYS.any { key.startsWith(it, ignoreCase = true) } && "://" in value) throw Unsafe()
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
        val place = DesktopLocalPaths.findLocal(name, dir, home, links)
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
    private fun look(top: Path, vararg args: String, input: String = ""): String? =
        git(top, mapOf("GIT_CEILING_DIRECTORIES" to top.parent?.toString().orEmpty()), *args, input = input)

    private fun git(folder: Path, env: Map<String, String>, vararg args: String, input: String = ""): String? = runCatching {
        val quiet = listOf(
            "core.fsmonitor=false", "core.hooksPath=/dev/null", "diff.orderFile=/dev/null", "credential.helper=", "safe.bareRepository=explicit",
            "core.quotepath=off", "color.ui=false",
        ).flatMap { listOf("-c", it) }
        val builder = DesktopLocalProcess.builder(listOf("git", "--no-optional-locks", "--no-pager") + quiet + args).directory(folder.toFile()).redirectError(ProcessBuilder.Redirect.DISCARD)
        builder.environment().apply {
            keys.removeAll { it.uppercase() in setOf("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY") }
            // nothing is fetched: not for a partial clone either
            putAll(mapOf("GIT_TERMINAL_PROMPT" to "0", "GIT_ALLOW_PROTOCOL" to "none", "GIT_NO_LAZY_FETCH" to "1", "LC_ALL" to "C"))
            putAll(env)
        }
        val process = builder.start()
        thread(isDaemon = true) { runCatching { process.outputStream.use { it.write(input.toByteArray()) } } }
        var said: ByteArray? = null
        val reading = thread(isDaemon = true) { runCatching { said = process.inputStream.use { it.readNBytes(MAX_OUTPUT + 1) } } }
        val left = TimeUnit.NANOSECONDS.toMillis(until - System.nanoTime()).coerceIn(0, limits.commandMs)
        if (!process.waitFor(left, TimeUnit.MILLISECONDS)) {
            ProcessTree(process).kill()
            return@runCatching null
        }
        reading.join(1000)
        if (reading.isAlive || process.exitValue() != 0) null else said?.takeIf { it.size <= MAX_OUTPUT }?.toString(Charsets.UTF_8)
    }.getOrNull()
}
