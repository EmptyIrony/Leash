package dev.leash.personal.desktop.workspace

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path

/**
 * Paths that a repository wrote: imports, links, git's own pointers. On Windows a mere look at `\\host\share` signs this
 * user in there, so a path is judged by its spelling first, and a link is read before anything follows it. The same rules
 * as in bridge-rs/src/workspace/inside.rs.
 */
internal object DesktopLocalPaths {
    private const val MAX_NAME = 1000
    private const val MAX_LINKS = 40
    private val DRIVE = Regex("[A-Za-z]:/.*")
    private val DEVICE = Regex("(con|prn|aux|nul|conin\\$|conout\\$|(com|lpt)[0-9¹²³])( *\\..*)?", RegexOption.IGNORE_CASE)
    private val onWindows = File.separatorChar == '\\'

    /** `file` is free of links. Without one: `there` says that the name exists and may not be followed. */
    class Place(val file: Path?, val there: Boolean)
    private val missing = Place(null, there = false)
    private val refused = Place(null, there = true)

    /** `//host`, `\\host`, `/\host`, `\\?\`, `\\.\`, `\??\`, and the same after a `~`. */
    fun isNetwork(name: String): Boolean {
        val s = slashes(name.trim()).let { if (it.startsWith("~/")) it.drop(1) else it }
        return s.startsWith("//") || s.startsWith("/??/")
    }

    /**
     * Where `name`, written in the folder `dir` below `within`, leads: the steps down from `within`. Null when it leads out
     * of there, to another computer or to a device. The disk is not touched. `~/` needs `home`; `alias` is another name of
     * `within`.
     */
    fun below(name: String, dir: List<String>, within: Path, home: Path? = null, alias: Path? = null): List<String>? {
        val s = slashes(name)
        if (s.length > MAX_NAME || isNetwork(s) || hasBadCharacter(s)) return null
        val whole = when {
            s.startsWith("~/") -> "${home ?: return null}/${s.drop(2)}"
            s.startsWith("/") || DRIVE.matches(s) -> s
            else -> null
        }
        val steps = mutableListOf<String>()
        if (whole == null) steps.addAll(dir)
        for (step in parts(whole ?: s)) {
            if (step != "..") steps.add(step) else if (steps.removeLastOrNull() == null) return null
        }
        val top = if (whole == null) emptyList() else {
            listOfNotNull(within, alias).map { parts(it.toString()) }
                .firstOrNull { t -> steps.size >= t.size && t.indices.all { t[it].equals(steps[it], ignoreCase = onWindows) } } ?: return null
        }
        return steps.drop(top.size).takeUnless { it.any(::isDevice) }
    }

    /** What `steps` below `within` lead to on the disk. Every link on the way has to stay in `within` too. */
    fun find(steps: List<String>, within: Path, alias: Path? = null): Place = runCatching {
        val todo = ArrayDeque(steps)
        var done = emptyList<String>()
        var path = within
        var links = 0
        var isLink = false
        while (todo.isNotEmpty()) {
            val step = todo.removeFirst()
            val next = path.resolve(step)
            if (Files.isSymbolicLink(next)) {
                if (++links > MAX_LINKS) return refused
                if (todo.isEmpty()) isLink = true
                val target = below(Files.readSymbolicLink(next).toString(), done, within, alias = alias) ?: return refused
                todo.addAll(0, target)
                done = emptyList()
                path = within
            } else {
                // a link to nothing counts as there: someone meant it to be. Not so a name in a folder that is a link
                if (!Files.exists(next, LinkOption.NOFOLLOW_LINKS)) return if (isLink) refused else missing
                done = done + step
                path = next
            }
        }
        // a junction of Windows, which leads to a disk of this computer at most
        val real = path.toRealPath()
        if (real.startsWith(within.toRealPath())) Place(real, there = true) else refused
    }.getOrDefault(refused)

    /**
     * `name`, written in the folder `dir` (which is free of links), wherever it is on this computer; refused when the way
     * leads to another one, or over a link while `links` are not allowed.
     */
    fun findLocal(name: String, dir: Path, home: Path? = null, links: Boolean = true): Place = runCatching {
        val named = local(name, dir, home) ?: return refused
        val path = withoutLinks(named)?.takeIf { links || it == named } ?: return refused
        if (Files.exists(path, LinkOption.NOFOLLOW_LINKS)) Place(path, there = true) else missing
    }.getOrDefault(refused)

    /**
     * Where the absolute `path`, which this computer spelled out, leads: the same without a link in it, whether or not
     * anything is there. Null when a link leads to another computer or round in circles.
     */
    fun withoutLinks(path: Path): Path? = runCatching {
        var todo = path
        repeat(MAX_LINKS) {
            // from the top of its disk, step by step, up to the first link
            val link = (1..todo.nameCount).map { todo.root.resolve(todo.subpath(0, it)) }.firstOrNull { Files.isSymbolicLink(it) } ?: return todo
            val target = local(Files.readSymbolicLink(link).toString(), link.parent, null) ?: return null
            todo = if (link == todo) target else target.resolve(link.relativize(todo))
        }
        null
    }.getOrNull()

    private fun local(name: String, dir: Path, home: Path?): Path? {
        val s = slashes(name)
        if (isNetwork(s) || hasBadCharacter(s)) return null
        val steps = parts(if (DRIVE.matches(s)) s.drop(2) else s)
        // `..` behind a name leads elsewhere once that name is a link, and not to the same place on every system
        if (steps.dropWhile { it == ".." }.any { it == ".." || isDevice(it) }) return null
        return (if (s.startsWith("~/") && home != null) home.resolve(s.drop(2)) else dir.resolve(s)).toAbsolutePath().normalize()
    }

    private fun slashes(name: String) = name.replace('\\', '/')
    private fun parts(path: String) = slashes(path).split('/').filter { it.isNotEmpty() && it != "." }
    private fun hasBadCharacter(s: String) = s.isEmpty() || s.any { it < ' ' || it in "?*<>|\"" }

    /** A step that Windows takes for something else than a file of that name. */
    private fun isDevice(step: String) = ':' in step || step.endsWith('.') || step.endsWith(' ') || DEVICE.matches(step)
}
