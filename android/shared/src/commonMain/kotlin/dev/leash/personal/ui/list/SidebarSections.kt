package dev.leash.personal.ui.list

import dev.leash.personal.core.AppState
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.folderShown

/** What the desktop sidebar lists: every listed row, then the three kinds of section (ios MacSidebarOutline). */
data class SidebarSnapshot(
    val all: List<SessionSummary>,
    /** Conversations that wait for an approval, then those at work: of every agent, whatever the filter says. */
    val needsYou: List<SessionSummary>,
    val working: List<SessionSummary>,
    /** Everything else by folder, narrowed to the filter's agent. */
    val folders: List<FolderGroup>,
    /** The filter left no conversation, though there are some of other agents. */
    val filterIsEmpty: Boolean = false,
)

/** A row the sidebar's arrow keys step through, in the order they are drawn (ios MacSidebarOutline.Row). */
sealed interface SidebarItem {
    data object Home : SidebarItem
    data object Team : SidebarItem
    data object Usage : SidebarItem
    data class Thread(val id: String) : SidebarItem
    data class NeedsYou(val sessionId: String) : SidebarItem
    data class Working(val sessionId: String) : SidebarItem
    data class InFolder(val folderId: String, val sessionId: String) : SidebarItem
}

/**
 * The Mac-layout sidebar's sections (ios Sidebar/MacSidebarView): conversations waiting on you, then working ones, then
 * folders. Unlike the phone list ([SessionGrouping.groups]) a folder is keyed by its short path, every agent's home
 * shares one General folder, and a Team thread's conversations stay hidden unless asked for.
 */
object SidebarSections {
    /** The id of the folder that holds every agent's home directory. */
    const val GENERAL_FOLDER = "leash.general"

    /** The agent the filter shows: null for all, with a single agent, or when the filtered agent is gone. */
    fun filterAgent(state: AppState): String? =
        if (state.agents.size > 1) state.agents.firstOrNull { it.id == state.agentFilter }?.id else null

    /** The folder a conversation is listed under: [GENERAL_FOLDER] for an agent's home, else its short path without a trailing slash. */
    fun folderKey(s: SessionSummary, state: AppState): String {
        val peer = s.workspace?.peerId
        if (peer == null && SessionGrouping.folderTitle(s.cwd, state.home(s.agent)).second) return GENERAL_FOLDER
        val p = state.folderShown(s)
        val key = if (p.length > 1 && p.endsWith("/")) p.dropLast(1) else p
        return if (peer != null) "peer:$peer|$key" else key
    }

    /**
     * The sections for [search]. A Team thread's conversations ([threadSessionIds]) and task worktrees are left out
     * unless searching, the setting shows them, the row is the [selection] or it waits on you. The agent filter narrows the
     * folders only: it never hides a request or a running conversation.
     */
    fun snapshot(state: AppState, threadSessionIds: Set<String>, selection: String?, search: String): SidebarSnapshot {
        val searching = search.isNotBlank()
        val hideBackground = !searching && !state.showThreadSessions
        val hidden = if (hideBackground) threadSessionIds else emptySet()
        val shown = state.sessions.filter { s ->
            s.pendingCount > 0 || s.id == selection || (s.id !in hidden && (!hideBackground || !s.isTaskWorktree))
        }
        val agent = filterAgent(state)
        var filtered = false
        val all = mutableListOf<SessionSummary>()
        val needs = mutableListOf<SessionSummary>()
        val working = mutableListOf<SessionSummary>()
        val folders = LinkedHashMap<String, MutableList<SessionSummary>>()
        for (s in SessionGrouping.filter(shown, "all", multiAgent = true, search = search)) {
            when {
                s.pendingCount > 0 -> needs += s
                s.running || s.id in state.running -> working += s
                agent != null && s.agent != agent -> { filtered = true; continue }
                else -> folders.getOrPut(folderKey(s, state)) { mutableListOf() } += s
            }
            all += s
        }
        val groups = folders.map { (k, items) -> FolderGroup(k, items.first().agent, items.first().cwd, items, items.first().workspace) }
        return SidebarSnapshot(all, needs, working, groups, filterIsEmpty = groups.isEmpty() && filtered)
    }

    /** Searching opens every folder. */
    fun isExpanded(folderId: String, expanded: Set<String>, searching: Boolean): Boolean = searching || folderId in expanded

    /** A big folder shows its newest few and "show more"; searching or [uncapped] (show more was clicked) shows them all. */
    fun visibleItems(g: FolderGroup, searching: Boolean, uncapped: Set<String>): Pair<List<SessionSummary>, Int> =
        if (g.id in uncapped) g.items to 0 else SessionGrouping.visibleItems(g, searching)

    /** The saved open folders (newline-separated), or the newest folder alone before anything was saved; null while there is none. */
    fun loadExpansion(raw: String?, firstFolder: String?): Set<String>? = when {
        raw != null -> raw.split('\n').filter { it.isNotEmpty() }.toSet()
        firstFolder != null -> setOf(firstFolder)
        else -> null
    }

    fun saveExpansion(ids: Set<String>): String = ids.sorted().joinToString("\n")

    /** The rows the arrow keys visit, as drawn: the pages, what waits, the open threads (when their section is open), what works, the open folders. */
    fun keyboardOrder(
        snap: SidebarSnapshot,
        openThreadIds: List<String>,
        threadsExpanded: Boolean,
        expanded: Set<String>,
        searching: Boolean,
        uncapped: Set<String>,
    ): List<SidebarItem> = buildList {
        add(SidebarItem.Home)
        add(SidebarItem.Team)
        add(SidebarItem.Usage)
        snap.needsYou.forEach { add(SidebarItem.NeedsYou(it.id)) }
        if (threadsExpanded) openThreadIds.forEach { add(SidebarItem.Thread(it)) }
        snap.working.forEach { add(SidebarItem.Working(it.id)) }
        for (g in snap.folders) {
            if (!isExpanded(g.id, expanded, searching)) continue
            visibleItems(g, searching, uncapped).first.forEach { add(SidebarItem.InFolder(g.id, it.id)) }
        }
    }

    /** Where an arrow key goes from [current] (an index into the rows, or null): clamped at the ends; from a row that is not listed, the first one. */
    fun step(count: Int, current: Int?, step: Int): Int? = when {
        count == 0 -> null
        current != null && current in 0 until count -> (current + step).coerceIn(0, count - 1)
        else -> 0
    }
}
