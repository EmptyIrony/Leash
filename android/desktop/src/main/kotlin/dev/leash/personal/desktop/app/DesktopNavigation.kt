package dev.leash.personal.desktop.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.leash.personal.core.AppState
import dev.leash.personal.core.TurnChanges
import dev.leash.personal.core.team.TeamBoard

/** Which tab the Team workspace shows. */
enum class TeamTab { Board, Schedules, Done }

/** Where the Workspace Inspector / Split Deck docks: Auto is Bottom in a tall or narrow window and Trailing otherwise. */
enum class InspectorPlacement(val key: String) { Auto("auto"), Bottom("bottom"), Trailing("trailing") }

enum class InspectorTab { Changes, Files, Split }

enum class SplitPane { Primary, Split }

/** What the Inspector's preview shows: a file, or a turn's changes. */
sealed interface InspectorTarget {
    data class File(val path: String) : InspectorTarget
    data class Changes(val changes: TurnChanges) : InspectorTarget
}

/** File > New Thread… / New Schedule…: the Team view opens that sheet. */
enum class TeamNewRequest { Thread, Schedule }

/** Where Next Pending Approval went; [Nothing] means all caught up (the caller says so). */
enum class PendingJump { Conversation, Thread, Nothing }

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
            if (!value) focusedPane = SplitPane.Primary
        }

    private var _inspectorTab by mutableStateOf(InspectorTab.Changes)
    var inspectorTab: InspectorTab
        get() = _inspectorTab
        set(value) {
            _inspectorTab = value
            if (value != InspectorTab.Split) focusedPane = SplitPane.Primary
        }

    var inspectorTarget by mutableStateOf<InspectorTarget?>(null)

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
    var splitSessionId by mutableStateOf<String?>(null)
    /** Which split pane a conversation click opens into while Dual Split is on. */
    var focusedPane by mutableStateOf(SplitPane.Primary)
    /** Ctrl+Shift+M: toggles voice input in the composer on screen. */
    var voiceToggleTick by mutableIntStateOf(0)
    var teamNew by mutableStateOf<TeamNewRequest?>(null)
    var teamTab by mutableStateOf(TeamTab.Board)

    /** Two conversations side by side or stacked. */
    val isSplitActive: Boolean
        get() = showInspector && inspectorTab == InspectorTab.Split && selection != null && !isTeamArea(selection) && !isUsage(selection)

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

    fun openProject(id: String) {
        selection = projectTag(id)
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

    fun inspectFile(path: String) {
        inspectorTarget = InspectorTarget.File(path)
        if (inspectorTab == InspectorTab.Split) inspectorTab = InspectorTab.Files
        showInspector = true
    }

    fun inspectChanges(changes: TurnChanges) {
        inspectorTarget = InspectorTarget.Changes(changes)
        inspectorTab = InspectorTab.Changes
        showInspector = true
    }

    fun clearInspectorTarget() {
        inspectorTarget = null
    }

    /** The oldest waiting request's conversation, else the first Team thread waiting for approval. */
    fun jumpToNextPending(state: AppState, board: TeamBoard): PendingJump {
        val sid = state.pending.values.sortedBy { it.key }.firstOrNull()?.sessionId
        if (sid != null) {
            selection = sid
            return PendingJump.Conversation
        }
        val t = board.open.firstOrNull { it.approval != null } ?: return PendingJump.Nothing
        openThread(t.id)
        return PendingJump.Thread
    }

    /** A notification click or a leash:// link: that conversation, or that Team thread. */
    fun consumeOpenRequest(sessionId: String, threadId: String?) {
        showNew = false
        showQuickSwitcher = false
        if (threadId != null) openThread(threadId) else select(sessionId)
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
