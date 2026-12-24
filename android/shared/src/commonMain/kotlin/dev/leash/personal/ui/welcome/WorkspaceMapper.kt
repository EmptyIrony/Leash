package dev.leash.personal.ui.welcome

import dev.leash.personal.core.AppState

/**
 * A workspace as Welcome and Parallel Race show it, merged across agents: [canonicalPath] is home-relative (`~`,
 * `~/workspace/Leash`) or absolute outside every home; [title] its last component (empty for the home, which the app words
 * as "General").
 */
data class CanonicalWorkspace(val canonicalPath: String, val title: String, val isGeneral: Boolean)

/** Where a canonical workspace is for one agent (ios MacWorkspaceMapper.Resolution). */
sealed interface WorkspaceResolution {
    /** The path to pass to session/new; [containerDisplay] the Claude Code container path when it was mapped there. */
    data class Mapped(val agentPath: String, val containerDisplay: String?) : WorkspaceResolution

    /** The folder is outside the directories mounted inside Claude Code's container ([display]: its canonical path). */
    data class UnmountedInCC(val display: String) : WorkspaceResolution
}

/**
 * Maps workspaces between agents that run natively on the bridge's computer and containerized Claude Code, whose
 * `/config/workspace` and `/config/Downloads` mount the host's `~/workspace` and `~/Downloads` (ios MacWorkspaceMapper).
 * [localHome] is the home of the computer the app runs on when it is also the bridge's (the Mac); null when it is not
 * (Windows talks to a bridge elsewhere).
 */
class WorkspaceMapper(private val state: AppState, private val localHome: String? = null) {

    /** True when [agentId] runs in a container with a `/config` home (Claude Code). */
    fun isContainerizedCC(agentId: String): Boolean {
        val h = state.agent(agentId)?.home ?: return agentId == "claude"
        return h == "/config" || h.startsWith("/config/")
    }

    /** Any path (host absolute, container `/config/workspace/…`, or `~/…`) as one canonical path, so agents' folders merge. */
    fun canonicalize(raw: String, agent: String? = null): CanonicalWorkspace {
        val p = trimmed(raw)
        if (p.isEmpty() || p == "~") return GENERAL

        for ((container, tilde) in CC_MOUNTS) {
            if (p == container) return named(tilde)
            if (p.startsWith("$container/")) return named(tilde + p.substring(container.length))
        }

        val homes = listOfNotNull(agent?.let { state.home(it) }, localHome, state.bridgeHome).filter { it.isNotEmpty() }
        for (h in homes) {
            if (p == h) return GENERAL
            val sep = separatorOf(h)
            val prefix = if (h.endsWith(sep)) h else h + sep
            if (p.startsWith(prefix)) return named("~/" + p.substring(prefix.length).replace('\\', '/'))
        }

        if (p.startsWith("~/")) return named(p)
        val name = lastComponent(p)
        return CanonicalWorkspace(p, name.ifEmpty { p }, false)
    }

    /**
     * The path [agentId] expects for [canonicalPath]: for Claude Code `~/workspace/…` becomes `/config/workspace/…` (and
     * Downloads), and a folder outside the mounts is [WorkspaceResolution.UnmountedInCC]; other agents get `~` expanded.
     */
    fun resolve(canonicalPath: String, agentId: String): WorkspaceResolution {
        val p = trimmed(canonicalPath).ifEmpty { "~" }
        val cc = isContainerizedCC(agentId)
        val targetHome = state.home(agentId) ?: if (cc) "/config" else localHome
        if (cc) {
            val home = targetHome ?: "/config"
            if (p == "~" || p == "/config") return WorkspaceResolution.Mapped(home, home)
            if (p.startsWith("/config/")) return WorkspaceResolution.Mapped(p, p)
            val asTilde = canonicalize(p).canonicalPath
            for ((container, tilde) in CC_MOUNTS) {
                if (asTilde == tilde) return WorkspaceResolution.Mapped(container, container)
                if (asTilde.startsWith("$tilde/")) {
                    val mapped = container + asTilde.substring(tilde.length)
                    return WorkspaceResolution.Mapped(mapped, mapped)
                }
            }
            return WorkspaceResolution.UnmountedInCC(asTilde)
        }
        val asTilde = canonicalize(p).canonicalPath
        if (targetHome.isNullOrEmpty()) return WorkspaceResolution.Mapped(asTilde, null)
        if (asTilde == "~") return WorkspaceResolution.Mapped(targetHome, null)
        if (asTilde.startsWith("~/")) {
            val sep = separatorOf(targetHome)
            val rest = asTilde.substring(2).let { if (sep == '\\') it.replace('/', '\\') else it }
            return WorkspaceResolution.Mapped(if (targetHome.endsWith(sep)) targetHome + rest else "$targetHome$sep$rest", null)
        }
        return WorkspaceResolution.Mapped(asTilde, null)
    }

    /** Recent workspaces across every agent's conversations, newest first, without repeats (at most 16). */
    fun recentWorkspaces(): List<CanonicalWorkspace> {
        val seen = mutableSetOf<String>()
        val out = mutableListOf<CanonicalWorkspace>()
        for (s in state.sessions) {
            if (s.cwd.isEmpty() || s.isTaskWorktree) continue
            val ws = canonicalize(s.cwd, s.agent)
            if (seen.add(ws.canonicalPath)) out += ws
            if (out.size >= MAX_RECENT) break
        }
        return out
    }

    /** [recentWorkspaces] with the home ("General") at the end when it is not among them, filtered by [query]. */
    fun pickerWorkspaces(query: String): List<CanonicalWorkspace> {
        val list = recentWorkspaces().let { if (it.any { w -> w.isGeneral }) it else it + GENERAL }
        val q = query.trim()
        if (q.isEmpty()) return list
        return list.filter { it.title.contains(q, ignoreCase = true) || it.canonicalPath.contains(q, ignoreCase = true) }
    }

    companion object {
        /** Mounted host ↔ Claude Code container pairs. */
        val CC_MOUNTS = listOf("/config/workspace" to "~/workspace", "/config/Downloads" to "~/Downloads")
        const val MAX_RECENT = 16
        val GENERAL = CanonicalWorkspace("~", "", true)

        private fun trimmed(raw: String): String {
            val p = raw.trim()
            return if (p.length > 1 && (p.endsWith("/") || (p.endsWith("\\") && !p.endsWith(":\\")))) p.dropLast(1) else p
        }

        private fun named(path: String) = CanonicalWorkspace(path, lastComponent(path), false)

        /** A Windows host answers with backslashes. */
        fun separatorOf(path: String): Char = if (path.contains('\\') && !path.contains('/')) '\\' else '/'

        fun lastComponent(path: String): String = path.trimEnd('/', '\\').substringAfterLast('/').substringAfterLast('\\')
    }
}
