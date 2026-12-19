package dev.leash.personal.ui.welcome

/** One clickable segment of a folder path: its title and the full path up to it. */
data class PathCrumb(val title: String, val path: String)

/**
 * Path arithmetic for folders on the agent's computer, POSIX or Windows (a Windows host answers with backslashes): the
 * folder browser's breadcrumbs and joins, New Conversation's `~` expansion and folder names (ios MacFolderBrowserSheet,
 * MacNewSessionSheet).
 */
object FolderPaths {
    private fun sep(path: String): Char = WorkspaceMapper.separatorOf(path)

    /** The path as segments, each the full path up to it; the agent's [home] collapses to "~". */
    fun crumbs(path: String, home: String?): List<PathCrumb> {
        if (path.isEmpty()) return emptyList()
        val sep = sep(path)
        val out = mutableListOf<PathCrumb>()
        var base = ""
        var rest = path
        if (!home.isNullOrEmpty() && (path == home || path.startsWith(if (home.endsWith(sep)) home else home + sep))) {
            out += PathCrumb("~", home)
            base = home
            rest = path.substring(home.length)
        } else if (path.startsWith("/")) {
            out += PathCrumb("/", "/")
            base = "/"
            rest = path.substring(1)
        }
        for (part in rest.split(sep).filter { it.isNotEmpty() }) {
            base = when {
                base.isEmpty() -> if (part.endsWith(":")) part + sep else part   // "C:" is the drive's root
                base.endsWith(sep) -> base + part
                else -> base + sep + part
            }
            out += PathCrumb(part, base)
        }
        return out
    }

    /** [name] inside [base]. */
    fun join(base: String, name: String): String {
        val sep = sep(base)
        return if (base.endsWith(sep)) base + name else base + sep + name
    }

    /** "~", "~/…" and "~\\…" are the agent's [home]; anything else is taken as typed. */
    fun expandHome(raw: String, home: String?): String {
        val p = raw.trim()
        if (!(p == "~" || p.startsWith("~/") || p.startsWith("~\\")) || home.isNullOrEmpty()) return p
        if (p == "~") return home
        val rest = p.substring(2)
        if (home.contains('\\') && !home.contains('/')) {
            val tail = rest.replace('/', '\\')
            return if (home.endsWith("\\")) home + tail else "$home\\$tail"
        }
        return if (home.endsWith("/")) home + rest else "$home/$rest"
    }

    /** The last component, for POSIX and Windows paths. */
    fun folderName(path: String): String {
        if (path.contains('\\') && !path.contains('/')) {
            val trimmed = if (path.endsWith("\\") && path.length > 3) path.dropLast(1) else path
            return trimmed.split('\\').lastOrNull { it.isNotEmpty() } ?: path
        }
        if (path == "/") return path
        return path.trimEnd('/').substringAfterLast('/').ifEmpty { path }
    }

    /** The subfolders whose names contain [query] (case-insensitive); all of them for a blank one. */
    fun filter(dirs: List<String>, query: String): List<String> {
        val q = query.trim()
        return if (q.isEmpty()) dirs else dirs.filter { it.contains(q, ignoreCase = true) }
    }
}
