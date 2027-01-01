package dev.leash.personal.desktop.team

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamHandover
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamScheduleEditor
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.projects.ProjectFile
import dev.leash.personal.ui.design.LeashDesignColors
import dev.leash.personal.ui.team.OrbitPreview
import dev.leash.personal.ui.team.TeamApprovalFolderRequest
import dev.leash.personal.ui.team.teamOrbitDropAllowed
import java.util.WeakHashMap
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * The Team workspace's view state (ios TeamView's @State): proposals waiting in a popover, the agent filter, hovers that light
 * the orbit, the sheets and dialogs. One per window ([DesktopShell.teamUi]), so File > New Thread… opened before the view
 * appears, or a screenshot's prepare step, finds its sheet open.
 */
class TeamDeskUi {
    /** A drop onto an orbit node, waiting for its confirmation popover on that node. */
    var orbitProposal by mutableStateOf<TeamHandover?>(null)
    /** A quick button or menu hand-over, waiting for its confirmation popover on that card. */
    var cardProposal by mutableStateOf<TeamHandover?>(null)
    var filterAgent by mutableStateOf<String?>(null)
    var hoveredCard by mutableStateOf<String?>(null)
    /** The arc a hovered quick hand-over button would draw on the orbit. */
    var previewHandOver by mutableStateOf<OrbitPreview?>(null)
    /** A thread hovered on the Needs You rail (its card below lights up). */
    var highlightedThread by mutableStateOf<String?>(null)
    var showNew by mutableStateOf(false)
    var newThreadAgent by mutableStateOf<String?>(null)
    var showStanding by mutableStateOf(false)
    var scheduleEditor by mutableStateOf<TeamScheduleEditor?>(null)
    var editingRoleFor by mutableStateOf<TeamMember?>(null)
    var needsYouCollapsed by mutableStateOf(false)
    /** The workspace's width in dp: a narrow board packs the Needs You rail tighter. */
    var boardWidth by mutableStateOf(1040f)
    /** A thread whose holder is still at work, waiting for Mark as Done Anyway. */
    var confirmDone by mutableStateOf<TeamThread?>(null)
    /** An action the bridge refused, said in an alert. */
    var problem by mutableStateOf<String?>(null)
    /** An approval to a remote agent that needs the folder on its computer. */
    var approvalFolder by mutableStateOf<TeamApprovalFolderRequest?>(null)
    /** A file named in a thread or on a card, shown over the view. */
    internal var file by mutableStateOf<ProjectFile?>(null)
    val drag = TeamDragState()

    fun openNewThread(agent: String?) {
        newThreadAgent = agent
        showNew = true
    }

    /** The thread driving the orbit's cross-highlights: the hovered Needs You row, else the hovered card. */
    fun focusThread(board: TeamBoard): TeamThread? = (highlightedThread ?: hoveredCard)?.let { board.thread(it) }

    /** Mark as done, asking first while its holder is still at work. */
    fun markDone(shell: DesktopShell, t: TeamThread, errorText: (Throwable) -> String) {
        if (t.running || t.handoff != null) confirmDone = t else act(shell, errorText) { shell.team.markDone(t.id) }
    }

    /** Runs an action on the bridge; a refusal is said in the alert. */
    fun act(shell: DesktopShell, errorText: (Throwable) -> String, work: suspend TeamController.() -> Unit) {
        shell.scope.launch {
            try {
                shell.team.work()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                problem = errorText(e)
            }
        }
    }
}

private val uiByShell = WeakHashMap<DesktopShell, TeamDeskUi>()

/** This window's Team view state. */
val DesktopShell.teamUi: TeamDeskUi
    get() = synchronized(uiByShell) { uiByShell.getOrPut(this) { TeamDeskUi() } }

/**
 * A card dragged onto an orbit node (the Mac's `.draggable` / `.dropDestination`), inside the window: the nodes report their
 * bounds, the card the pointer, both in root coordinates; a drop on a node that may take the thread proposes the hand-over.
 */
class TeamDragState {
    var threadId by mutableStateOf<String?>(null)
        private set
    var label by mutableStateOf("")
        private set
    var pointer by mutableStateOf(Offset.Zero)
        private set
    /** The node under the pointer that would take the thread. */
    var target by mutableStateOf<String?>(null)
        private set
    val nodes = mutableStateMapOf<String, Rect>()

    fun start(id: String, label: String, at: Offset) {
        threadId = id
        this.label = label
        pointer = at
        target = null
    }

    fun move(to: Offset, board: TeamBoard) {
        pointer = to
        val id = threadId ?: return
        target = nodes.entries.firstOrNull { (agent, r) -> r.contains(to) && teamOrbitDropAllowed(board, id, agent) }?.key
    }

    /** Ends the drag: the thread and the node it was dropped on, if any. */
    fun end(): Pair<String, String>? {
        val id = threadId
        val to = target
        threadId = null
        target = null
        return if (id != null && to != null) id to to else null
    }
}

/** Each agent's signature tint on the Mac Team board (ios AgentAura): Claude terracotta, Antigravity blue-violet, Codex teal. */
object TeamAura {
    fun color(agent: String, c: LeashDesignColors): Color = when (agent) {
        "claude" -> Color(0.87f, 0.49f, 0.34f)
        "codex" -> Color(0.19f, 0.75f, 0.59f)
        "agy" -> Color(0.46f, 0.58f, 0.99f)
        else -> c.accent
    }

    fun secondary(agent: String, c: LeashDesignColors): Color = when (agent) {
        "claude" -> Color(0.95f, 0.67f, 0.45f)
        "codex" -> Color(0.42f, 0.88f, 0.78f)
        "agy" -> Color(0.69f, 0.44f, 0.99f)
        else -> c.accent.copy(alpha = 0.7f)
    }

    fun gradient(agent: String, c: LeashDesignColors): Brush = Brush.horizontalGradient(listOf(color(agent, c), secondary(agent, c)))
}
