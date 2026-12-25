package dev.leash.personal.ui.ambient

import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.LiveAction
import dev.leash.personal.core.LiveTelemetryPhase
import dev.leash.personal.core.LiveTelemetrySnapshot
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.NotificationContent
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.array
import dev.leash.personal.core.get
import dev.leash.personal.core.liveTelemetrySnapshot
import dev.leash.personal.core.liveTokensPerSecond
import dev.leash.personal.core.orNull
import dev.leash.personal.core.string

/** The ambient pill's headline (ios MacAmbientPillView.headerTitle). */
sealed interface AmbientTitle {
    data class Conversation(val title: String) : AmbientTitle
    data object ApprovalRequested : AmbientTitle
    data object ActiveSession : AmbientTitle
    /** Nothing to name: the app's name. */
    data object Leash : AmbientTitle
}

/** The line under the headline, after the agent's name. */
sealed interface AmbientSubtitle {
    data class Folder(val name: String) : AmbientSubtitle
    data class Subagent(val label: String) : AmbientSubtitle
    data object Disconnected : AmbientSubtitle
}

/** The small count at the headline's end. */
sealed interface AmbientBadge {
    /** More requests wait than the one shown ([more]: how many more). */
    data class MorePending(val more: Int) : AmbientBadge
    data class Active(val count: Int) : AmbientBadge
}

/** What the agent the pill follows is doing (ios runningStatusDescription). */
sealed interface AmbientActivity {
    /** The step the agent is still at while a message sent into its turn waits, in the words of its chat. */
    data class Carried(val action: LiveAction) : AmbientActivity
    data class Tool(val title: String) : AmbientActivity
    data class Subagent(val title: String?) : AmbientActivity
    data class Streaming(val outputTokens: Int) : AmbientActivity
    data object StreamingResponse : AmbientActivity
    data object RunningTool : AmbientActivity
    data object Thinking : AmbientActivity
    data object Working : AmbientActivity
}

/** A permission option the pill answers with directly. */
data class AmbientOption(val id: String, val kind: String)

/**
 * Everything the floating status pill shows, derived from the model (ios MacAmbientPillView's computed properties) as kinds
 * and numbers for the app to word: the oldest request waiting for you first, else the busiest running conversation, else
 * whether the bridge is there.
 */
data class AmbientPillContent(
    val connected: Boolean,
    /** The oldest request waiting for an answer. */
    val pending: PendingRequest?,
    val pendingCount: Int,
    val runningCount: Int,
    /** Up to three distinct agents of the running conversations, for the compact pill's orbs. */
    val runningAgents: List<String>,
    /** The agent the pill speaks for (its colour and mark). */
    val activeAgent: String,
    /** The conversation a click opens. */
    val targetSessionId: String?,
    val title: AmbientTitle,
    val subtitle: AmbientSubtitle?,
    val badge: AmbientBadge?,
    val activity: AmbientActivity,
    /** Live output speed of the followed conversation, when at least 0.5 tok/s. */
    val tokensPerSecond: Double?,
    /** How long the followed turn has run, when at least a second and no speed is known. */
    val elapsedSeconds: Double?,
    val readyAgents: Int,
    /** The command (or path, URL, query) a permission request is about. */
    val commandPreview: String?,
    val allow: AmbientOption?,
    val deny: AmbientOption?,
) {
    enum class Mode { Pending, Running, Idle }

    val mode: Mode get() = when {
        pending != null -> Mode.Pending
        runningCount > 0 -> Mode.Running
        else -> Mode.Idle
    }

    companion object {
        private val COMMAND_KEYS = listOf("command", "CommandLine", "cmd", "commandLine", "code", "query", "url", "path", "file_path", "AbsolutePath", "pattern")

        /** The pill for [state]; [store] looks up a loaded conversation, [turnStartedAtMs] when its turn began. */
        fun of(state: AppState, store: (String) -> ChatStore?, turnStartedAtMs: (String) -> Long?, nowMs: Long): AmbientPillContent {
            val pending = state.pending.values.minWithOrNull(compareBy<PendingRequest>({ it.createdAtMs ?: Long.MIN_VALUE }, { it.key }))
            val topRunning = topRunningSession(state, store, nowMs)
            val target = pending?.sessionId ?: topRunning
            val summary = target?.let { sid -> state.sessions.firstOrNull { it.id == sid } }
            val activeAgent = pending?.agentId ?: summary?.agent ?: topRunning?.let(store)?.agent ?: state.agents.firstOrNull()?.id ?: "agy"
            val runningAgents = state.running.sorted()
                .map { sid -> state.sessions.firstOrNull { it.id == sid }?.agent ?: store(sid)?.agent ?: "agy" }
                .distinct().take(3)
            val followed = topRunning?.let(store)
            val snapshot = followed?.liveTelemetrySnapshot(nowMs)
            val tps = (snapshot?.instantTps ?: snapshot?.displayTps)?.takeIf { it >= 0.5 }
            val elapsed = if (tps != null) null else snapshot?.elapsedSeconds?.takeIf { it >= 1 }
                ?: topRunning?.let(turnStartedAtMs)?.let { (nowMs - it) / 1000.0 }?.takeIf { it >= 1 }
            val title = summary?.displayTitle?.let(AmbientTitle::Conversation)
                ?: target?.let(store)?.title?.takeIf { it.isNotEmpty() }?.let(AmbientTitle::Conversation)
                ?: when {
                    pending != null -> AmbientTitle.ApprovalRequested
                    state.running.isNotEmpty() -> AmbientTitle.ActiveSession
                    else -> AmbientTitle.Leash
                }
            val subtitle = summary?.folderName?.takeIf { it.isNotEmpty() }?.let(AmbientSubtitle::Folder)
                ?: pending?.subagent?.label?.takeIf { it.isNotEmpty() }?.let(AmbientSubtitle::Subagent)
                ?: if (state.isConnected) null else AmbientSubtitle.Disconnected
            val badge = when {
                state.pending.size > 1 -> AmbientBadge.MorePending(state.pending.size - 1)
                state.running.size > 1 -> AmbientBadge.Active(state.running.size)
                else -> null
            }
            val options = if (pending?.isPermission == true) {
                (pending.params["options"].array ?: emptyList()).mapNotNull { o -> o["optionId"].string?.let { (o["kind"].string ?: "") to it } }
            } else {
                emptyList()
            }
            val (allowId, denyId) = NotificationContent.quickAnswers(options)
            fun option(id: String?) = id?.let { i -> AmbientOption(i, options.first { it.second == i }.first) }
            return AmbientPillContent(
                connected = state.isConnected,
                pending = pending,
                pendingCount = state.pending.size,
                runningCount = state.running.size,
                runningAgents = runningAgents,
                activeAgent = activeAgent,
                targetSessionId = target,
                title = title,
                subtitle = subtitle,
                badge = badge,
                activity = activity(followed, snapshot),
                tokensPerSecond = tps,
                elapsedSeconds = elapsed,
                readyAgents = state.agents.count { it.isReady },
                commandPreview = pending?.let(::commandPreview),
                allow = option(allowId),
                deny = option(denyId),
            )
        }

        /** The running conversation to follow: one streaming now, else one loaded, else the latest updated. */
        private fun topRunningSession(state: AppState, store: (String) -> ChatStore?, nowMs: Long): String? {
            if (state.running.isEmpty()) return null
            val running = state.sessions.filter { it.id in state.running }
            return running.firstOrNull { store(it.id)?.liveTokensPerSecond(nowMs) != null }?.id
                ?: running.firstOrNull { store(it.id) != null }?.id
                ?: running.maxByOrNull { it.updatedAtMs ?: Long.MIN_VALUE }?.id
                ?: state.running.sorted().first()
        }

        private fun activity(store: ChatStore?, snapshot: LiveTelemetrySnapshot?): AmbientActivity {
            if (store == null || snapshot == null) return AmbientActivity.Working
            snapshot.carried?.let { return AmbientActivity.Carried(it) }
            activeTool(store)?.let { return AmbientActivity.Tool(it) }
            store.runningSubagents.lastOrNull()?.let { return AmbientActivity.Subagent(it.title ?: it.agentType) }
            val outputTokens = snapshot.outputTokens
            return when (snapshot.phase) {
                LiveTelemetryPhase.Streaming -> if (outputTokens > 0) AmbientActivity.Streaming(outputTokens) else AmbientActivity.StreamingResponse
                LiveTelemetryPhase.Tools -> AmbientActivity.RunningTool
                LiveTelemetryPhase.Thinking -> AmbientActivity.Thinking
            }
        }

        /** The tool the current turn is running, if any (back to the last prompt). */
        private fun activeTool(store: ChatStore): String? {
            for (entry in store.entries.asReversed()) {
                if (entry is ChatEntry.Message && entry.item.role == MessageItem.Role.User) return null
                if (entry is ChatEntry.Stats) return null
                if (entry is ChatEntry.Tool) {
                    val t = entry.item
                    if (!t.isStepsTool && (t.status == "in_progress" || t.status == "pending" || t.status.isEmpty())) {
                        return t.title.takeIf { it.isNotEmpty() && it != "Tool" } ?: t.commandPreview ?: t.title
                    }
                }
            }
            return null
        }

        private fun commandPreview(request: PendingRequest): String? {
            if (!request.isPermission) return null
            val call = request.params["toolCall"]
            val input = call["rawInput"].orNull ?: call["args"].orNull ?: return null
            return COMMAND_KEYS.firstNotNullOfOrNull { k -> input[k].string?.takeIf { it.isNotEmpty() } }
        }
    }
}
