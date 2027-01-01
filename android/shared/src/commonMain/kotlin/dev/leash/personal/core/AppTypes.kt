package dev.leash.personal.core

import dev.leash.personal.core.protocol.AgentProblem
import dev.leash.personal.core.protocol.AgentRequest
import dev.leash.personal.core.protocol.AgentSummary
import dev.leash.personal.core.protocol.AgentUpdate
import dev.leash.personal.core.protocol.AgentUpdateStage
import dev.leash.personal.core.protocol.BoardSnapshot
import dev.leash.personal.core.protocol.LinkPathPush
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.protocol.SessionEntry
import dev.leash.personal.core.protocol.SessionProjectRef
import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.core.protocol.UndoMode
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.core.protocol.WorkspacePeerSummary
import kotlinx.serialization.json.JsonElement

/** A native update still going (the bridge is updating the CLI or starting the agent again). */
val AgentUpdate.isInProgress: Boolean get() = state == AgentUpdateStage.Updating || state == AgentUpdateStage.Restarting

data class AgentInfo(
    val id: String,
    val label: String,
    /** `down`, `starting`, `ready` ([AgentState.string]) */
    val state: String,
    /** Why it is down; the UI words it (AgentProblemText). */
    val error: AgentProblem? = null,
    val home: String? = null,
    val name: String? = null,
    val imageInput: Boolean = false,
    /** Supports mid-turn step-boundary steering ("Send next") without cancelling in-flight tools. */
    val steering: Boolean = false,
    /** Antigravity's "Turbo": the bridge approves every permission prompt. Claude Code has its own modes for that. */
    val turbo: Boolean = false,
    /** /btw side questions (Claude Code: a throwaway fork on its host). */
    val btw: Boolean = false,
    /** Global Orchestrator toggle (Antigravity only; null on agents without Orchestrator). */
    val orchestrator: Boolean? = null,
    /** How this agent undoes a turn (in place, or a branch); null if it cannot. */
    val undo: UndoMode? = null,
    /** Whether the agent supports ACP `session/fork` for branching a conversation. */
    val fork: Boolean = false,
    /** Whether the bridge supports native CLI self-update (`bridge/updateAgent`) for this harness. */
    val canUpdate: Boolean = false,
    /** Latest native update lifecycle status reported by the bridge. */
    val update: AgentUpdate? = null,
) {
    val canUndo: Boolean get() = undo != null
    val isReady: Boolean get() = state == "ready"
    val isUpdating: Boolean get() = update?.isInProgress == true

    companion object {
        /** The bridge's [AgentSummary] (ready, bridge/agents, the `agent` push) as the screens keep it. */
        fun of(a: AgentSummary) = AgentInfo(
            id = a.id, label = a.label, state = a.state.string, error = a.error, home = a.home, name = a.name, imageInput = a.imageInput,
            steering = a.steering, turbo = a.turbo, btw = a.btw, orchestrator = a.orchestrator, undo = a.undo, fork = a.fork,
            canUpdate = a.canUpdate, update = a.update,
        )
    }
}

data class SessionSummary(
    val id: String,
    val agent: String = "agy",
    val cwd: String,
    val title: String?,
    val updatedAtMs: Long?,
    val running: Boolean,
    val pendingCount: Int,
    /** open in another client right now ("cli", "claude-desktop", …); such sessions can't be opened here */
    val lockedBy: String? = null,
    /** how the bridge's last turn here ended, and when */
    val lastStopReason: String? = null,
    val turnEndedAtMs: Long? = null,
    /**
     * When it was last read on any device (the bridge's clock, as [turnEndedAtMs]), and whether it was marked unread by
     * hand: the bridge keeps both (bridge/read), so the unread dot is the same on every Leash.
     */
    val seenAtMs: Long? = null,
    val markedUnread: Boolean = false,
    /** Team thread title when this conversation is one agent's part of a thread. */
    val thread: String? = null,
    /** The project whose coordinator or task this conversation is. */
    val project: SessionProjectRef? = null,
    /** Desktop local workspace binding when this conversation works on a desktop client's local folder. */
    val workspace: SessionWorkspaceRef? = null,
) {
    companion object {
        /** A listed conversation (the `sessions` push, session/list) as the screens keep it. */
        fun of(e: SessionEntry) = SessionSummary(
            id = e.sessionId, agent = e.agent, cwd = e.workspace?.root ?: e.cwd ?: "", title = e.title, updatedAtMs = parseIsoMillis(e.updatedAt),
            running = e.running || e.subagents > 0, pendingCount = e.pending.toInt(), lockedBy = e.lockedBy, lastStopReason = e.stopReason,
            turnEndedAtMs = e.turnEndedAt, seenAtMs = e.seenAt, markedUnread = e.markedUnread, thread = e.thread?.title?.takeIf { it.isNotEmpty() },
            project = e.project, workspace = e.workspace,
        )
        /** True when [path] is Leash's task worktree root (`~/.leash/worktrees`) or inside it. */
        fun isTaskWorktreePath(path: String): Boolean {
            val parts = path.split('/', '\\').filter { it.isNotEmpty() }
            for (i in 0 until parts.size - 1) {
                if (parts[i].equals(".leash", ignoreCase = true) && parts[i + 1].equals("worktrees", ignoreCase = true)) return true
            }
            return false
        }
    }

    val isLocalWorkspace: Boolean get() = workspace != null
    /** Null for a conversation with no title yet (the UI says "Conversation" and a piece of its id, see [shortId]). */
    val displayTitle: String? get() = title?.takeIf { it.isNotEmpty() }
    val shortId: String get() = id.take(8)
    val folderName: String get() = cwd.trimEnd('/', '\\').substringAfterLast('/').substringAfterLast('\\')
    /** True when this conversation runs in a task worktree (`~/.leash/worktrees/...`). */
    val isTaskWorktree: Boolean get() = isTaskWorktreePath(cwd)
    /** True when an active (non-archived) project shows this conversation on its own page (ios `livesInProject`). */
    val livesInProject: Boolean get() = project?.archived == false
    /** True when it is no ordinary conversation but a project's: of an active one, or in a task's worktree. */
    val isOfProject: Boolean get() = livesInProject || isTaskWorktree

    /**
     * True when the desktop sidebar hides this row by default (active Team thread, active project, or a task worktree),
     * keeping requests waiting on the user, the selected row, search, and "show thread sessions" (ios `hiddenInConversationList`).
     */
    fun hiddenInConversationList(
        hiddenThreadIds: Set<String>,
        searching: Boolean,
        showThreadSessions: Boolean,
        selection: String? = null,
    ): Boolean {
        if (searching || showThreadSessions || pendingCount > 0 || id == selection) return false
        return id in hiddenThreadIds || isOfProject
    }
}

/** The subagent a request came from (the bridge files it under the root conversation). */
data class SubagentRef(val sessionId: String, val title: String?, val agentType: String?) {
    val label: String get() = listOfNotNull(title, agentType.takeIf { it != title }).joinToString(" · ")
}

data class PendingRequest(
    val key: String,
    val agentId: String = "agy",
    val method: String,
    val sessionId: String?,
    val params: JsonElement,
    val subagent: SubagentRef? = null,
    val createdAtMs: Long? = null,
) {
    val isPermission: Boolean get() = method == "session/request_permission"
    /** What the request is about; null when it says nothing (the UI says "Needs your input"). */
    val toolTitle: String? get() = params["toolCall"]["title"].string ?: params["message"].string

    companion object {
        /** A request from the bridge ([AgentRequest]) with its loose ACP `params`. */
        fun of(r: AgentRequest, params: JsonElement) = PendingRequest(
            key = r.key, agentId = r.agentId, method = r.method.string, sessionId = r.sessionId, params = params,
            subagent = r.subagent?.let { SubagentRef(it.sessionId, it.title, it.description) }, createdAtMs = r.createdAt,
        )
    }
}

/** A conversation, Team thread, or project (and optional task) to bring on screen (a notification tap, a leash:// link): the root screen routes to it. */
data class OpenRequest(
    val sessionId: String = "",
    val threadId: String? = null,
    val projectId: String? = null,
    val taskId: String? = null,
    val id: PlatformUuid = randomUuid(),
)

enum class Haptic { Light, Medium, Heavy, Soft, Selection, Success, Warning, Error }

enum class RemoteOutcome { Done, BridgeUnreachable, AlreadyAnswered, Locked, ChangedElsewhere, Failed }

/**
 * Seams phase 3 fills in (notifications, the foreground service, the ongoing turn notification). Everything defaults to
 * "nothing happens", which is what the demo and the unit tests want.
 */
interface AppHooks {
    /** A request arrived while Leash is off screen: alert about it; true when it did (the bridge is then told, so Bark stays quiet). */
    fun alertRequest(request: PendingRequest, agentLabel: String, conversation: String?): Boolean = false
    fun requestArrived(request: PendingRequest, alerted: Boolean) {}
    fun requestResolved(key: String) {}
    /** A turn ended while Leash is off screen; true when it alerted. */
    fun alertTurnEnd(sessionId: String, agent: String, agentLabel: String, conversation: String?, stopReason: String?, beganMs: Long?): Boolean = false
    fun turnChanged(sessionId: String, running: Boolean, stopReason: String?, startedAtMs: Long?) {}
    fun turnStarted(sessionId: String) {}
    fun turnAborted(sessionId: String) {}
    fun haptic(kind: Haptic) {}
    /** After `ready`: these are the requests still waiting (answered ones left no `resolved` frame for this client). */
    fun requestsReconciled(pendingKeys: Set<String>) {}
    /** The conversation was seen (on screen, or marked read): its "finished" notification can go. */
    fun conversationSeen(sessionId: String) {}
    /** A different bridge (or none): everything shown for the old one goes. */
    fun reset() {}
    /** Asked once, at the first turn you start; true when it was dealt with (asked, or not needed). */
    fun askNotificationPermission(): Boolean = false
}

/** Everything the screens read. Nested chat state lives in [ChatStore] (one per conversation). */
data class AppState(
    val settingsLoaded: Boolean = false,
    val host: String = "",
    val port: Int = LeashLink.DEFAULT_PORT,
    val token: String = "",
    val bridgeName: String = "",
    val useDemo: Boolean = false,
    val connection: LinkState = LinkState.Idle,
    /** How this device currently reaches the bridge (direct vs Tailscale DERP relay, or local/unknown). */
    val linkPath: LinkPathPush? = null,
    /** Smoothed WebSocket ping-to-pong round-trip latency in ms. */
    val linkLatencyMs: Int? = null,
    val agentState: String = "unknown",
    val agentError: AgentProblem? = null,
    val agentName: String? = null,
    val bridgeHome: String? = null,
    val bridgeHostname: String? = null,
    val bridgePlatform: String? = null,
    /** True when an attended desktop client (Mac or Windows) is currently watching the bridge, so phone alerts stay quiet. */
    val deskAttended: Boolean = false,
    /**
     * On a desktop client, whether someone is currently at THIS computer (set via [AppModel.deskChanged]);
     * null on a phone, which follows the bridge's [deskAttended] instead.
     */
    val localDeskAttended: Boolean? = null,
    val imageInput: Boolean = false,
    val sessions: List<SessionSummary> = emptyList(),
    val sessionsLoading: Boolean = false,
    val sessionsError: Problem? = null,
    val pending: Map<String, PendingRequest> = emptyMap(),
    val running: Set<String> = emptySet(),
    val lastAttention: PendingRequest? = null,
    val agents: List<AgentInfo> = emptyList(),
    val quotas: Map<String, QuotaInfo> = emptyMap(),
    val quotaErrors: Map<String, Problem> = emptyMap(),
    val usageSupported: Boolean = false,
    val usageReports: Map<UsagePeriod, UsageReport> = emptyMap(),
    val usageLoading: Boolean = false,
    val usageError: Problem? = null,
    val usageVersion: Int = 0,
    val quotaBudgetDrafts: Map<String, QuotaBudgetAdjustment> = emptyMap(),
    /** a conversation the root screen should show (consumed there) */
    val openRequest: OpenRequest? = null,
    val drafts: Map<String, String> = emptyMap(),
    val turboConfirmed: Boolean = false,
    val bypassConfirmed: Boolean = false,
    /** keep the connection alive in the background (foreground service with an ongoing notification) while a turn works */
    val keepAlive: Boolean = true,
    /** the notification permission was asked for (once, at the first turn) */
    val notificationsAsked: Boolean = false,
    val hapticsEnabled: Boolean = true,
    val ignitionEnabled: Boolean = true,
    val translateThoughts: Boolean = false,
    val translateTargetLang: String = "",
    val lastNewAgent: String = "agy",
    val agentFilter: String = "all",
    val expandedFolders: String? = null,
    val teamSupported: Boolean = false,
    /** The bridge's latest Team board (ready, {op: "team"}, team/board); null before one or when it could not be read. */
    val teamBoard: BoardSnapshot? = null,
    /** Why the last board could not be read (a bridge and app that do not match). */
    val teamBoardError: Problem? = null,
    /** The bridge's latest Projects board (`ready`, `{op: "projects"}`), used for alert routing. */
    val projectsBoard: ProjectsBoard? = null,
    /** Connected desktop local workspace peers (`ready.workspaces`, `{op: "workspaces"}`). */
    val workspacePeers: List<WorkspacePeerSummary> = emptyList(),
    val teamTabs: Boolean = false,
    val showThreadSessions: Boolean = false,
    val teamSampleBoard: Boolean = false,
    val teamCustomRoles: Map<String, String> = emptyMap(),
    val voiceApiKey: String = "",
    val voiceMode: String = "smart",
    val voiceLocale: String = "auto",
    val voiceCustomVocabulary: String = "",
    /** cold-start built-in Tailscale loading gate has finished (connected, skipped, or not needed) */
    val tailnetGateDismissed: Boolean = false,
) {
    val isConfigured: Boolean get() = useDemo || (host.isNotEmpty() && token.isNotEmpty())
    val isConnected: Boolean get() = connection == LinkState.Connected
    /**
     * Whether this device posts local notifications while off screen (ios AppModel.alertsHere):
     * a desktop alerts while someone is at THIS computer (locked/asleep stays quiet so the phone alerts);
     * a phone alerts unless an attended desktop is watching the bridge.
     */
    val alertsHere: Boolean get() = localDeskAttended ?: !deskAttended
    /** something still goes on at the bridge (a turn, with its subagents, or a request): what leaving the app stays connected for */
    val hasWork: Boolean get() = running.isNotEmpty() || pending.isNotEmpty()
    /** at least one agent can take work */
    val agentReady: Boolean get() = isConnected && (if (agents.isEmpty()) agentState == "ready" else agents.any { it.isReady })
    fun agent(id: String): AgentInfo? = agents.firstOrNull { it.id == id }
    fun workspacePeer(peerId: String): WorkspacePeerSummary? = workspacePeers.firstOrNull { it.peerId == peerId }
    fun isReady(agentId: String): Boolean = isConnected && (agent(agentId)?.isReady ?: (agentId == "agy" && agentState == "ready"))
    fun steers(agentId: String) = agent(agentId)?.steering ?: false
    fun hasTurbo(agentId: String) = agent(agentId)?.turbo ?: false
    fun supportsOrchestrator(agentId: String) = agent(agentId)?.orchestrator != null
    fun orchestratorEnabled(agentId: String) = agent(agentId)?.orchestrator ?: true
    fun asksSideQuestions(agentId: String) = agent(agentId)?.btw ?: false
    fun canUndo(agentId: String) = agent(agentId)?.canUndo ?: false
    fun canFork(agentId: String) = agent(agentId)?.fork ?: false
    fun agentLabel(id: String): String = agent(id)?.label ?: when (id) {
        "claude" -> "Claude Code"
        "codex" -> "Codex"
        else -> "Antigravity"
    }
    /** legacy single-agent accessors (Antigravity) */
    val quota: QuotaInfo? get() = quotas["agy"] ?: quotas.values.firstOrNull()
    val quotaError: Problem? get() = quotaErrors["agy"]
    /** The tightest quota pool across all agents (for the list's rings). */
    val tightestPool: QuotaPool? get() = quotas.values.mapNotNull { it.mostConstrained }.minByOrNull { it.minFraction ?: 1.0 }
    fun pendingFor(sessionId: String): List<PendingRequest> = pending.values.filter { it.sessionId == sessionId }.sortedBy { it.key }
    fun home(agent: String): String? = agent(agent)?.home ?: bridgeHome
    fun shortPath(p: String, agent: String = "agy"): String = withTilde(p, home(agent))
    fun shortLocalPath(p: String, home: String?): String = withTilde(p, home)
    fun recentFolders(agent: String): List<String> {
        val seen = mutableSetOf<String>()
        val out = mutableListOf<String>()
        for (s in sessions) {
            if (s.agent == agent && !s.isLocalWorkspace && s.cwd.isNotEmpty() && !s.isTaskWorktree && seen.add(s.cwd)) {
                out += s.cwd
                if (out.size >= 12) break
            }
        }
        return out
    }
    fun recentLocalFolders(peerId: String): List<String> {
        val seen = mutableSetOf<String>()
        val out = mutableListOf<String>()
        for (s in sessions) {
            if (s.workspace?.peerId == peerId && s.cwd.isNotEmpty() && !s.isTaskWorktree && seen.add(s.cwd)) {
                out += s.cwd
                if (out.size >= 12) break
            }
        }
        return out
    }
    fun conversationTitle(sid: String?): String? = if (sid == null) null else {
        sessions.firstOrNull { it.id == sid }?.displayTitle
            ?: projectsBoard?.projects?.firstOrNull { it.coordinator.sessionId == sid }?.name
    }
    /** True when [sessionId] is the current coordinator conversation of an active project. */
    fun isProjectCoordinator(sessionId: String): Boolean {
        if (sessionId.isEmpty()) return false
        projectsBoard?.let { board -> return board.projects.any { it.coordinator.sessionId == sessionId } }
        return sessions.firstOrNull { it.id == sessionId }?.project?.let {
            it.taskId == null && !it.earlier && !it.archived
        } ?: false
    }
}
