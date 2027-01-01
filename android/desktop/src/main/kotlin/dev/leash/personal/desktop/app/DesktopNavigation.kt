package dev.leash.personal.desktop.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.leash.personal.core.AppState
import dev.leash.personal.core.TurnChanges
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.ui.projects.allProjectWaitingItems
import dev.leash.personal.ui.projects.ownerOfSession

/** Which tab the Team workspace shows. */
enum class TeamTab { Board, Schedules, Done }

/** Where the Workspace Inspector / Split Deck docks: Auto is Bottom in a tall or narrow window and Trailing otherwise. */
enum class InspectorPlacement(val key: String) { Auto("auto"), Bottom("bottom"), Trailing("trailing") }

enum class InspectorTab { Changes, Files, Split }

enum class SplitPane { Primary, Split }

/** What the Inspector's preview shows: a file, or a turn's changes. */
sealed interface InspectorTarget {
    /** The conversation it is from, when that is not the one the panel belongs to (the second in Split View). */
    val sessionId: String?

    data class File(val path: String, override val sessionId: String? = null) : InspectorTarget
    data class Changes(val changes: TurnChanges, override val sessionId: String? = null) : InspectorTarget
}

/** File > New Thread… / New Schedule…: the Team view opens that sheet. */
enum class TeamNewRequest { Thread, Schedule }

/** Where Next Pending Approval went; [Nothing] means all caught up (the caller says so). */
enum class PendingJump { Project, Conversation, Thread, Nothing }

/**
 * What the window shows, shared with the shell's commands, with browser-style Back / Forward history (ios MacNavigation).
 * Plain Compose state, so it is tested without a window; [prefs] keeps the inspector placement and the split ratio.
 */
class DesktopNavigation(private val prefs: DesktopPrefs = DesktopPrefs(null)) {
    private val backStack = ArrayDeque<String>()
    private val forwardStack = ArrayDeque<String>()
    private var navigatingHistory = false
    private var historyVersion by mutableIntStateOf(0)

    private var _selection by mutableStateOf<String?>(null)

    /** The sidebar selection: Team ([TEAM_TAG]), Usage ([USAGE_TAG]), a Team thread ([threadTag]) or a conversation (its session id). */
    var selection: String?
        get() = _selection
        set(value) {
            val old = _selection
            _selection = value
            if (value == null || isTeamArea(value) || isProjectsArea(value) || isUsage(value)) focusedPane = SplitPane.Primary
            if (navigatingHistory || value == old) return
            if (old != null) {
                backStack.addLast(old)
                if (backStack.size > HISTORY_CAP) backStack.removeFirst()
                forwardStack.clear()
                historyVersion++
            }
        }

    var showNew by mutableStateOf(false)
    var showNewProject by mutableStateOf(false)
    /** The quick switcher and command bar (Ctrl+K). */
    var showQuickSwitcher by mutableStateOf(false)
    /** Quota & Capacity (Ctrl+Shift+Q). */
    var showQuota by mutableStateOf(false)
    /** The Daily Debrief receipt (Ctrl+Shift+D). */
    var showDailyReceipt by mutableStateOf(false)
    /** The multi-agent race (Ctrl+Shift+E). */
    var showParallelRace by mutableStateOf(false)
    var parallelRacePrompt by mutableStateOf("")
    var parallelRaceWorkspace by mutableStateOf("~")
    /** Counts up to replay the cold-boot ignition. */
    var ignitionReplayTick by mutableIntStateOf(0)

    private var _showInspector by mutableStateOf(false)

    /** The Workspace Inspector / Split Deck (Ctrl+Shift+B): closed by default for the most reading space. */
    var showInspector: Boolean
        get() = _showInspector
        set(value) {
            _showInspector = value
            if (value) return
            focusedPane = SplitPane.Primary
            // the second conversation is closed with the panel
            if (inspectorTarget?.sessionId != null) clearInspectorTarget()
        }

    private var _inspectorTab by mutableStateOf(InspectorTab.Changes)
    var inspectorTab: InspectorTab
        get() = _inspectorTab
        set(value) {
            _inspectorTab = value
            changesUnderFile = false
            if (value != InspectorTab.Split) focusedPane = SplitPane.Primary
        }

    var inspectorTarget by mutableStateOf<InspectorTarget?>(null)
        private set

    /** The conversation whose panel is on screen, and the one whose panel [inspectorTarget] was opened in. */
    private var panelSession: String? = null
    private var targetPanelSession: String? = null

    /** The conversations the bridge listed last. */
    private var listed: Set<String> = emptySet()

    /** Changes was open when a file came up on Files: without the file it is Changes again (on the Mac a file covers either tab). */
    private var changesUnderFile = false

    private var _placement by mutableStateOf(prefs.string(DesktopPrefs.INSPECTOR_PLACEMENT)?.let { k -> InspectorPlacement.entries.firstOrNull { it.key == k } } ?: InspectorPlacement.Auto)

    /** The preferred Inspector placement (Auto follows the window's shape live); remembered. */
    var inspectorPlacement: InspectorPlacement
        get() = _placement
        set(value) {
            _placement = value
            prefs.set(DesktopPrefs.INSPECTOR_PLACEMENT, value.key)
        }

    /** The window's size in dp, reported by the root view (drives Auto placement). */
    var windowWidth by mutableStateOf(1100f)
    var windowHeight by mutableStateOf(860f)

    private var _bottomRatio by mutableStateOf(prefs.double(DesktopPrefs.BOTTOM_SPLIT_RATIO)?.takeIf { it > 0.2 }?.toFloat() ?: 0.42f)

    /** The bottom Split Deck's share of the height (default ~42%); remembered. */
    var bottomSplitRatio: Float
        get() = _bottomRatio
        set(value) {
            _bottomRatio = value
            prefs.set(DesktopPrefs.BOTTOM_SPLIT_RATIO, value)
        }

    /** A second conversation pinned in the Split tab (null: the app picks one). */
    var splitSessionId: String?
        get() = _splitSessionId
        set(value) {
            _splitSessionId = value
            val from = inspectorTarget?.sessionId
            if (from != null && from != value) clearInspectorTarget()
        }
    private var _splitSessionId by mutableStateOf<String?>(null)

    /** Which split pane a conversation click opens into while Dual Split is on. */
    var focusedPane by mutableStateOf(SplitPane.Primary)
    /** Ctrl+Shift+M: toggles voice input in the composer on screen. */
    var voiceToggleTick by mutableIntStateOf(0)
    var teamNew by mutableStateOf<TeamNewRequest?>(null)
    var teamTab by mutableStateOf(TeamTab.Board)

    /** Two conversations side by side or stacked. */
    val isSplitActive: Boolean
        get() = showInspector && inspectorTab == InspectorTab.Split && selection != null && !isTeamArea(selection) && !isProjectsArea(selection) && !isUsage(selection)

    /** A tall window, or one too narrow for a column beside the chat. */
    val isPortraitLayout: Boolean get() = windowHeight > windowWidth * 1.02f || windowWidth < 1020f

    val effectiveInspectorPlacement: InspectorPlacement
        get() = when (inspectorPlacement) {
            InspectorPlacement.Auto -> if (isPortraitLayout) InspectorPlacement.Bottom else InspectorPlacement.Trailing
            else -> inspectorPlacement
        }

    val selectedThreadId: String? get() = threadId(selection)
    val canGoBack: Boolean get() = historyVersion >= 0 && backStack.isNotEmpty()
    val canGoForward: Boolean get() = historyVersion >= 0 && forwardStack.isNotEmpty()

    fun focusPane(pane: SplitPane) {
        val resolved = if (isSplitActive) pane else SplitPane.Primary
        if (focusedPane != resolved) focusedPane = resolved
    }

    /** Opens a conversation in the focused split pane (swapping when it is open in the other one). */
    fun openConversation(sessionId: String, fallbackSplitId: String? = null) {
        if (!isSplitActive) {
            focusedPane = SplitPane.Primary
            selection = sessionId
            return
        }
        val currentSplit = splitSessionId ?: fallbackSplitId
        if (focusedPane == SplitPane.Split) {
            if (sessionId == selection) {
                if (currentSplit != null && currentSplit != sessionId) {
                    selection = currentSplit
                    splitSessionId = sessionId
                } else {
                    focusedPane = SplitPane.Primary
                }
            } else {
                splitSessionId = sessionId
            }
        } else {
            val prevPrimary = selection
            if (sessionId == currentSplit && prevPrimary != null && prevPrimary != sessionId) {
                splitSessionId = prevPrimary
                selection = sessionId
            } else {
                selection = sessionId
            }
        }
    }

    fun toggleInspectorDockPosition() {
        inspectorPlacement = if (effectiveInspectorPlacement == InspectorPlacement.Bottom) InspectorPlacement.Trailing else InspectorPlacement.Bottom
        showInspector = true
    }

    fun openSplitView(sessionId: String? = null) {
        if (sessionId != null) splitSessionId = sessionId
        inspectorTab = InspectorTab.Split
        showInspector = true
        focusedPane = SplitPane.Split
    }

    fun browseFiles() {
        inspectorTab = InspectorTab.Files
        showInspector = true
    }

    fun select(target: String?) {
        selection = target
    }

    fun goBack() {
        val prev = backStack.removeLastOrNull() ?: return
        selection?.let { forwardStack.addLast(it) }
        historyVersion++
        navigatingHistory = true
        selection = prev
        navigatingHistory = false
    }

    fun goForward() {
        val next = forwardStack.removeLastOrNull() ?: return
        selection?.let { backStack.addLast(it) }
        historyVersion++
        navigatingHistory = true
        selection = next
        navigatingHistory = false
    }

    fun openTeam(tab: TeamTab = TeamTab.Board) {
        teamTab = tab
        if (!isTeamArea(selection) || tab != TeamTab.Board) selection = TEAM_TAG
    }

    fun openUsage() {
        selection = USAGE_TAG
    }

    fun openProjects() {
        selection = PROJECTS_TAG
    }

    fun openProject(
        id: String,
        taskId: String? = null,
        openTask: (projectId: String, taskId: String) -> Unit = { _, _ -> },
    ) {
        selection = projectTag(id)
        if (taskId != null) openTask(id, taskId)
    }

    /**
     * The active project (at the task, when it is a task's) this conversation belongs to right now, else the conversation
     * itself (ios `MacNavigation.openOwner(ofSession:)`).
     */
    fun openOwner(
        sessionId: String,
        projectsBoard: ProjectsBoard?,
        openTask: (projectId: String, taskId: String) -> Unit = { _, _ -> },
        fallbackSplitId: String? = null,
    ) {
        val owner = projectsBoard?.ownerOfSession(sessionId)
        if (owner != null) {
            openProject(owner.project.id, owner.task?.id, openTask)
        } else {
            openConversation(sessionId, fallbackSplitId)
        }
    }

    fun openThread(id: String) {
        if (teamTab == TeamTab.Schedules) teamTab = TeamTab.Board
        selection = threadTag(id)
    }

    fun closeThread() {
        if (threadId(selection) != null) selection = TEAM_TAG
    }

    /** Team with a new thread's or schedule's sheet open (File > New Thread… / New Schedule…). */
    fun openTeamNew(what: TeamNewRequest) {
        openTeam(if (what == TeamNewRequest.Schedule) TeamTab.Schedules else TeamTab.Board)
        teamNew = what
    }

    /** [sessionId] as in [InspectorTarget.sessionId]. */
    fun inspectFile(path: String, sessionId: String? = null) {
        val fromChanges = inspectorTab == InspectorTab.Changes || changesUnderFile
        inspect(InspectorTarget.File(path, sessionId))
        inspectorTab = InspectorTab.Files
        changesUnderFile = fromChanges
        showInspector = true
    }

    /** [sessionId] as in [InspectorTarget.sessionId]. */
    fun inspectChanges(changes: TurnChanges, sessionId: String? = null) {
        inspect(InspectorTarget.Changes(changes, sessionId))
        inspectorTab = InspectorTab.Changes
        showInspector = true
    }

    private fun inspect(target: InspectorTarget) {
        inspectorTarget = target
        targetPanelSession = panelSession
        // the Split tab, which goes out of sight now, comes back with the same conversation, not with the latest then
        if (target.sessionId != null && panelSession != null) splitSessionId = target.sessionId
    }

    fun clearInspectorTarget() {
        inspectorTarget = null
        if (changesUnderFile) inspectorTab = InspectorTab.Changes
    }

    /** [sessionId] is on screen with its panel: a file or changes opened anywhere else do not follow there. */
    fun panelShown(sessionId: String) {
        panelSession = sessionId
        if (inspectorTarget != null && targetPanelSession != sessionId) clearInspectorTarget()
    }

    fun panelLeft(sessionId: String) {
        if (panelSession == sessionId) panelSession = null
    }

    /** The bridge's list is [ids] now: what is shown of a second conversation that is no longer there goes with it. */
    fun sessionsChanged(ids: Set<String>) {
        if (ids.isEmpty()) return   // not read yet, or no bridge
        val from = inspectorTarget?.sessionId
        if (from != null && from in listed && from !in ids) clearInspectorTarget()
        listed = ids
    }

    private var lastJump: String? = null

    /**
     * Ctrl+Shift+U walks everything that waits on the user, one press each (ios `MacNavigation.jumpToNextPending`):
     * what projects wait for (the longest first), other conversations' requests, and Team's approvals.
     */
    fun jumpToNextPending(
        state: AppState,
        board: TeamBoard,
        openTask: (projectId: String, taskId: String) -> Unit = { _, _ -> },
    ): PendingJump {
        val waits = allProjectWaitingItems(state.projectsBoard, state.pending) { state.pendingFor(it) }
        val covered = waits.mapNotNullTo(HashSet()) { it.request?.key }
        val stops = mutableListOf<Triple<String, PendingJump, () -> Unit>>()
        for (item in waits) {
            stops += Triple(item.id, PendingJump.Project) {
                openProject(item.project.id, item.task?.id, openTask)
            }
        }
        for (r in state.pending.values.sortedBy { it.key }) {
            if (r.key in covered) continue
            val sid = r.sessionId ?: continue
            val owner = state.projectsBoard?.ownerOfSession(sid)
            if (owner != null) {
                stops += Triple(r.key, PendingJump.Project) {
                    openProject(owner.project.id, owner.task?.id, openTask)
                }
            } else {
                stops += Triple(r.key, PendingJump.Conversation) { selection = sid }
            }
        }
        for (t in board.open) {
            if (t.approval != null) {
                stops += Triple(t.id, PendingJump.Thread) { openThread(t.id) }
            }
        }
        if (stops.isEmpty()) return PendingJump.Nothing
        val last = stops.indexOfFirst { it.first == lastJump }.takeIf { it >= 0 }
        val next = stops[if (last != null) (last + 1) % stops.size else 0]
        lastJump = next.first
        next.third()
        return next.second
    }

    /** A notification click or a leash:// link: that project (and task), Team thread, or conversation (routing project-owned ones to their project). */
    fun consumeOpenRequest(
        sessionId: String,
        threadId: String?,
        projectId: String? = null,
        taskId: String? = null,
        projectsBoard: ProjectsBoard? = null,
        openTask: (projectId: String, taskId: String) -> Unit = { _, _ -> },
    ) {
        showNew = false
        showQuickSwitcher = false
        when {
            projectId != null -> openProject(projectId, taskId, openTask)
            threadId != null -> openThread(threadId)
            sessionId.isNotEmpty() -> openOwner(sessionId, projectsBoard, openTask)
        }
    }

    companion object {
        const val HISTORY_CAP = 40
        const val TEAM_TAG = "leash.team"
        const val PROJECTS_TAG = "leash.projects"
        const val USAGE_TAG = "leash.usage"
        const val THREAD_TAG_PREFIX = "leash.thread:"
        const val PROJECT_TAG_PREFIX = "leash.project:"

        fun isTeam(selection: String?) = selection == TEAM_TAG
        fun isProjects(selection: String?) = selection == PROJECTS_TAG
        fun isUsage(selection: String?) = selection == USAGE_TAG
        fun threadTag(id: String) = THREAD_TAG_PREFIX + id
        fun threadId(selection: String?): String? = selection?.takeIf { it.startsWith(THREAD_TAG_PREFIX) }?.removePrefix(THREAD_TAG_PREFIX)
        fun isTeamArea(selection: String?) = isTeam(selection) || threadId(selection) != null
        fun projectTag(id: String) = PROJECT_TAG_PREFIX + id
        fun projectId(selection: String?): String? = selection?.takeIf { it.startsWith(PROJECT_TAG_PREFIX) }?.removePrefix(PROJECT_TAG_PREFIX)
        fun isProjectsArea(selection: String?) = isProjects(selection) || projectId(selection) != null
    }
}
