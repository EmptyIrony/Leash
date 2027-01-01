package dev.leash.personal.core

import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.core.protocol.WorkspaceMcpServerInfo
import dev.leash.personal.core.protocol.WorkspacePeerSummary
import dev.leash.personal.ui.welcome.FolderPaths

/**
 * Where a form starts its conversation or project: on the bridge's computer ([id] null) or in the local workspace of a
 * desktop. A desktop that goes offline while the form is open stays the choice and [blocked] says so: starting on the
 * bridge's computer instead is up to the user.
 */
data class WorkspacePick(val id: String?, val peer: WorkspacePeerSummary?, val online: Boolean) {
    val blocked: Boolean get() = id != null && !online

    /** The servers a conversation can use: those that loaded. */
    val mcpServers: List<WorkspaceMcpServerInfo> get() = peer?.mcpServers.orEmpty().filter { it.error == null }

    /** The binding for `session/new` and `projects/create`, without what the user switched off; null for the bridge's computer. */
    fun ref(root: String, mcpOff: Set<String>, skillsOff: Set<String>): SessionWorkspaceRef? = peer?.let { p ->
        SessionWorkspaceRef(
            peerId = p.peerId,
            peerName = p.name,
            root = root,
            mcpServers = mcpServers.map { it.id }.filter { it !in mcpOff }.sorted(),
            skills = p.skills.map { it.name }.filter { it !in skillsOff }.sorted(),
        )
    }

    /** The computers to offer: the ones online and, while it is away, the chosen one (excluding [omitPeerId]). */
    fun choices(peers: List<WorkspacePeerSummary>, omitPeerId: String? = null): List<WorkspacePeerSummary> {
        val visible = if (omitPeerId == null) peers else peers.filterNot { it.peerId == omitPeerId }
        return visible.filter { it.online || it.peerId == id } +
            listOfNotNull(peer?.takeIf { p -> p.peerId != omitPeerId && visible.none { it.peerId == p.peerId } })
    }

    companion object {
        /**
         * The initial peer selection when a New Conversation or New Project sheet opens: this computer's peer when
         * enabled and online, unless the connected bridge already runs natively on this computer ([bridgeIsThisComputer]).
         */
        fun initialPeerId(
            localEnabled: Boolean,
            localPeerId: String,
            peers: List<WorkspacePeerSummary>,
            bridgeIsThisComputer: Boolean,
        ): String? =
            if (!bridgeIsThisComputer && localEnabled && peers.any { it.online && it.peerId == localPeerId }) localPeerId else null

        /**
         * [last] is what was known of the chosen computer before: one that left is no longer among [peers]. When
         * [omitPeerId] is set (the bridge already runs natively on that computer), that peer is excluded and any
         * selection of it falls back to `null` (the bridge's computer).
         */
        fun of(
            id: String?,
            peers: List<WorkspacePeerSummary>,
            last: WorkspacePeerSummary?,
            omitPeerId: String? = null,
        ): WorkspacePick {
            val effectiveId = id?.takeUnless { it == omitPeerId }
            if (effectiveId == null) return WorkspacePick(null, null, online = true)
            val visible = if (omitPeerId == null) peers else peers.filterNot { it.peerId == omitPeerId }
            val fallback = last?.takeUnless { it.peerId == omitPeerId }
            val peer = visible.firstOrNull { it.peerId == effectiveId } ?: fallback?.takeIf { it.peerId == effectiveId }?.copy(online = false)
            return WorkspacePick(effectiveId, peer, online = peer?.online == true)
        }
    }
}

/**
 * Whether agents may work in [folder] on this computer, as far as its announced folders tell: it lies in one of them. A
 * task's worktree is left to that computer, which knows the repository it belongs to; so is an empty field.
 */
fun WorkspacePeerSummary.permits(folder: String): Boolean {
    val path = FolderPaths.expandHome(folder, home)
    return path.isEmpty() || SessionSummary.isTaskWorktreePath(path) || roots.any { isInsideFolder(path, it) }
}

/** The desktop folder a conversation works in; null when it runs on the bridge's computer. */
fun AppState.workspaceOf(sessionId: String?): SessionWorkspaceRef? {
    if (sessionId == null) return null
    val session = sessions.firstOrNull { it.id == sessionId }
    if (session != null) return session.workspace
    return projectsBoard?.projects?.firstOrNull { it.coordinator.sessionId == sessionId }?.workspace
}

/**
 * The conversation to read [path] through: [sessionId] when the file lies in its desktop folder, so that the bridge asks
 * that desktop. Null reads on the bridge's computer, where agents keep the files of their own (a widget's page, say).
 */
fun AppState.fileSession(path: String, sessionId: String?): String? =
    sessionId?.takeIf { id -> workspaceOf(id)?.let { isInsideFolder(path, it.root) } == true }

/** A conversation's folder as the screens show it: `~` stands for the home folder of the computer it is on. */
fun AppState.folderShown(s: SessionSummary): String = folderShown(s.cwd, s.agent, s.workspace)

/** The same for an open conversation; null while its folder is not known. */
fun AppState.folderShown(store: ChatStore): String? {
    val workspace = workspaceOf(store.sessionId)
    return (workspace?.root ?: store.cwd)?.let { folderShown(it, store.agent, workspace) }
}

fun AppState.folderShown(folder: String, agent: String, workspace: SessionWorkspaceRef?): String {
    if (workspace == null) return shortPath(folder, agent)
    // a computer that is not connected does not say where its home is, but the usual places tell
    val home = workspacePeer(workspace.peerId)?.home ?: USUAL_HOME.find(folder)?.value
    return shortLocalPath(folder, home)
}

private val USUAL_HOME = Regex("^([A-Za-z]:[/\\\\]Users|/Users|/home)[/\\\\][^/\\\\]+", RegexOption.IGNORE_CASE)

/** [path] with `~` for [home], when it is that folder or in it. */
internal fun withTilde(path: String, home: String?): String {
    val base = home?.trimEnd('/', '\\').orEmpty()
    return if (base.isNotEmpty() && isInsideFolder(path, base)) "~" + path.substring(minOf(base.length, path.length)) else path
}

/** Whether [path] is [folder] or in it, going by the text alone. Windows paths take either slash and any case. */
fun isInsideFolder(path: String, folder: String): Boolean {
    val windows = isWindowsPath(folder)
    fun parts(raw: String): List<String> {
        val text = if (windows) raw.replace('\\', '/').lowercase() else raw
        return text.split('/').filter { it.isNotEmpty() && it != "." }
    }
    if (windows != isWindowsPath(path) || !windows && !path.startsWith("/")) return false
    val inside = parts(path)
    val outer = parts(folder)
    return ".." !in inside && inside.size >= outer.size && inside.subList(0, outer.size) == outer
}

/** `C:\…`, also as a file URL has it (`/C:/…`), or a network path. */
internal fun isWindowsPath(path: String): Boolean = WINDOWS_PATH.containsMatchIn(path)
private val WINDOWS_PATH = Regex("^(/?[A-Za-z]:([/\\\\]|$)|\\\\\\\\)")
