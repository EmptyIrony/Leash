package dev.leash.personal.desktop.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.staticCompositionLocalOf
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.desktop.projects.lacks
import dev.leash.personal.desktop.ui.DesktopTextScale
import dev.leash.personal.desktop.ui.ToolbarHost
import dev.leash.personal.desktop.voice.DesktopVoiceInput
import dev.leash.personal.ui.projects.ownerOfSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.yield

/**
 * Everything the window's screens share (the Mac app's environment: AppModel, MacNavigation, TeamModel.shared …): one per
 * window, provided as [LocalDesktopShell]. [scope] runs on the model's thread; [coldIgnition] is off for screenshots.
 */
class DesktopShell(
    val model: AppModel,
    val scope: CoroutineScope,
    val prefs: DesktopPrefs = DesktopPrefs(null),
    val team: TeamController = TeamController(model),
    val navigation: DesktopNavigation = DesktopNavigation(prefs),
    val textScale: DesktopTextScale = DesktopTextScale(prefs),
    val coldIgnition: Boolean = true,
    workspaceConfig: java.io.File = dev.leash.personal.desktop.workspace.DesktopLocalWorkspaceConfig.configFile(),
) {
    val toolbar = ToolbarHost()

    /** Dictation into the composers (ios MacVoiceInput.shared). */
    val voice = DesktopVoiceInput(scope)

    /** Local workspace host: shares this computer's folders, MCP servers and Skills with bridge-hosted agents. */
    val localWorkspace = dev.leash.personal.desktop.workspace.DesktopLocalWorkspaceController(model, scope, workspaceConfig, autoBind = coldIgnition)

    private val projectDrafts = HashMap<String, dev.leash.personal.desktop.projects.ProjectDrafts>()
    private val seenReports = dev.leash.personal.desktop.projects.SeenReports(prefs)

    /** The unsent replies and notes of a project. */
    internal fun projectDrafts(projectId: String) = projectDrafts.getOrPut(projectId) { dev.leash.personal.desktop.projects.ProjectDrafts(seenReports) }

    private val projectShown get() = DesktopNavigation.projectId(navigation.selection)?.let { projectDrafts(it) }

    /** The report open as a page over the project on screen. */
    val openReport: String? get() = projectShown?.openReportId

    /** Back to the project from its report; false when none is open. */
    fun leaveReport(): Boolean {
        val drafts = projectShown?.takeIf { it.openReportId != null } ?: return false
        drafts.openReportId = null
        return true
    }

    /** A file is shown over the project on screen. */
    internal val fileOverProject: Boolean get() = projectShown?.file != null

    /** One step back: out of a report first, then through the places visited. */
    val canGoBack: Boolean get() = openReport != null || navigation.canGoBack

    fun goBack() {
        if (!closeOverProject()) navigation.goBack()
    }

    /** Closes what lies over the project on screen, the topmost alone; false when nothing does. */
    internal fun closeOverProject(): Boolean {
        val drafts = projectShown ?: return false
        when {
            drafts.file != null -> drafts.file = null
            drafts.openReportId != null -> drafts.openReportId = null
            // a hand-over that is on its way keeps its sheet
            drafts.handoff != null -> if (drafts.handoff?.busy != true) drafts.handoff = null
            else -> return false
        }
        return true
    }

    /** What was attached to the reply to a task goes with the task. */
    internal fun forgetLostAttachments(board: ProjectsBoard) =
        projectDrafts.forEach { (id, drafts) -> drafts.forgetAttachments { board.lacks(id, it) } }

    /**
     * Opens [sessionId]'s owning active project (at its task, when it is a task's), else the conversation itself
     * (ios `MacNavigation.openOwner(ofSession:)`).
     */
    fun openOwner(sessionId: String, fallbackSplitId: String? = null) {
        navigation.openOwner(
            sessionId = sessionId,
            projectsBoard = model.state.value.projectsBoard,
            openTask = { projectId, taskId -> projectDrafts(projectId).openTask(taskId) },
            fallbackSplitId = fallbackSplitId,
        )
        // the coordinator's conversation is on the project's own page
        leaveReport()
    }

    /** How long a link to a conversation waits for the bridge to say whose it is. */
    internal var ownerWaitMs = 5_000L

    /**
     * Waits until it is known which project [sessionId] belongs to, if any, for a link that comes before the bridge is
     * connected (a toast that starts the app). Its `ready` brings the projects, or none where it has none. After [ownerWaitMs]
     * it goes on without. False when the user went somewhere else meanwhile: the link must not take them away again.
     */
    internal suspend fun awaitOwner(sessionId: String): Boolean {
        if (model.state.value.knowsOwner(sessionId)) return true
        navigation.showNew = false
        navigation.showQuickSwitcher = false
        val from = navigation.selection
        val left = { navigation.selection != from || navigation.showNew || navigation.showQuickSwitcher }
        withTimeoutOrNull(ownerWaitMs) {
            merge(model.state.filter { it.knowsOwner(sessionId) }, snapshotFlow(left).filter { it }).first()
        }
        yield()   // `ready` is taken in as a whole
        return !left()
    }

    /** The projects as of now, or, without a connection, what the last one said of this conversation. */
    private fun AppState.knowsOwner(sessionId: String): Boolean =
        isConnected || projectsBoard?.ownerOfSession(sessionId) != null ||
            sessions.any { s -> s.id == sessionId && s.project.let { it == null || it.earlier || it.archived } }

    /** What is written in the conversations and not sent. */
    val unsent = dev.leash.personal.desktop.chat.UnsentMessages(model)

    /** The conversations being started from the home page. */
    val homeStarts = dev.leash.personal.desktop.welcome.HomeStarts(scope, unsent, navigation)

    private val transcriptPlaces = LinkedHashMap<String, dev.leash.personal.desktop.chat.TranscriptPlace>()

    /** Where a conversation's transcript was left, so switching back lands there (ios MacTranscriptCoordinator). */
    internal fun transcriptPlace(sessionId: String): dev.leash.personal.desktop.chat.TranscriptPlace? = transcriptPlaces[sessionId]

    internal fun saveTranscriptPlace(sessionId: String, place: dev.leash.personal.desktop.chat.TranscriptPlace) {
        transcriptPlaces.remove(sessionId)
        transcriptPlaces[sessionId] = place
        if (transcriptPlaces.size > 64) transcriptPlaces.remove(transcriptPlaces.keys.first())
    }

    /** Brings the window back from the tray (the Mac's openWindow(id: "main")). */
    var showWindow: () -> Unit = {}
    /** Opens the Settings window (Ctrl+,). */
    var openSettings: () -> Unit = {}
    /** Quits the app (Ctrl+Q, the tray's Quit). */
    var quit: () -> Unit = {}

    /** The user has Windows not show Leash's notifications, as last looked ([lookAtNotifications] looks again). */
    var notificationsOff: StateFlow<Boolean> = MutableStateFlow(false)
    var lookAtNotifications: () -> Unit = {}

    private var _sidebarWidth by mutableFloatStateOf(prefs.double(DesktopPrefs.SIDEBAR_WIDTH)?.toFloat()?.coerceIn(SIDEBAR_MIN, SIDEBAR_MAX) ?: SIDEBAR_IDEAL)

    /** The sidebar column's width in dp (204…300, 260 at first: room for the rows' times); remembered. */
    var sidebarWidth: Float
        get() = _sidebarWidth
        set(value) {
            _sidebarWidth = value.coerceIn(SIDEBAR_MIN, SIDEBAR_MAX)
        }

    fun saveSidebarWidth() = prefs.set(DesktopPrefs.SIDEBAR_WIDTH, _sidebarWidth)

    private var _projectPaneWidth by mutableStateOf(
        prefs.double(DesktopPrefs.PROJECT_PANE_WIDTH)?.toFloat()?.takeIf { it > 0f },
    )

    /** The project right pane's preferred width in dp, shared across all projects; null uses the default (360 dp). */
    val projectPaneWidth: Float?
        get() = _projectPaneWidth

    fun saveProjectPaneWidth(width: Float) {
        _projectPaneWidth = width
        prefs.set(DesktopPrefs.PROJECT_PANE_WIDTH, width)
    }

    fun resetProjectPaneWidth() {
        _projectPaneWidth = null
        prefs.set(DesktopPrefs.PROJECT_PANE_WIDTH, null)
    }

    private var _sidebarHidden by mutableStateOf(prefs.string(DesktopPrefs.SIDEBAR_HIDDEN) == "true")

    /** The sidebar column collapsed (View > Hide Sidebar, or automatically for a trailing inspector in a narrow window). */
    var sidebarHidden: Boolean
        get() = _sidebarHidden
        set(value) {
            _sidebarHidden = value
            prefs.set(DesktopPrefs.SIDEBAR_HIDDEN, value)
        }

    /** Hides the sidebar for this run only (a trailing inspector in a narrow window); the remembered choice stays. */
    fun autoHideSidebar() {
        _sidebarHidden = true
    }

    companion object {
        const val SIDEBAR_MIN = 204f
        const val SIDEBAR_IDEAL = 260f
        const val SIDEBAR_MAX = 300f
    }
}

val LocalDesktopShell = staticCompositionLocalOf<DesktopShell> { error("LocalDesktopShell is not provided: DesktopRoot provides it") }
