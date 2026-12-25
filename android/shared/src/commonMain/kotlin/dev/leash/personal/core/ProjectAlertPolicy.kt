package dev.leash.personal.core

import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectsBoard

/**
 * Pure alert decision rules for Projects (counterpart to ios `ProjectAlertPolicy.swift`).
 *
 * One event, one signal, from the coordinator:
 * - Working coordinator: sub-task turn-ends, failures, `waiting_on_you` decisions, and published reports are silent;
 *   the coordinator's own turn end signals once.
 * - Fallback (coordinator unavailable: wakes off, wake limit reached with news held, agent not ready, or conversation
 *   gone): waiting (failed / agentDown) and round-through alerts fire once each.
 * - Permission / question requests (`requestKey != null`) are alerted directly via `addPending` / `alertRequest`.
 * - Task conversations the user wrote into directly (`userPrompted == true`) behave like ordinary conversations.
 */
object ProjectAlertPolicy {
    data class AlertItem(
        val project: String,
        val subtitle: String,
        val isFailure: Boolean,
        val round: Long? = null,
        val aboutSessionId: String? = null,
        val aboutAgent: String? = null,
        val fallback: Boolean,
    )

    data class AlertState(
        /** Keys seen on the last board; null until the first board arrives. */
        val known: Set<String>? = null,
        /** Newest round timestamp seen per project (tracked even when coordinator is working to avoid stale re-alerts). */
        val rounds: Map<String, Long> = emptyMap(),
    )

    data class AlertDiff(
        val toPost: List<Pair<String, AlertItem>> = emptyList(),
    )

    /** Whether the coordinator will not be told or cannot answer task news, so fallback alerts apply. */
    fun coordinatorUnavailable(project: Project, agentReady: Boolean): Boolean =
        !project.wakes.enabled || project.wakes.held || project.coordinator.sessionId == null || !agentReady

    /** Whether [sessionId] is a project task conversation whose ordinary turn-end alert should be suppressed. */
    fun coversTurnEnd(sessionId: String, board: ProjectsBoard?, userPrompted: Boolean): Boolean {
        if (userPrompted || board == null) return false
        return board.projects.any { p ->
            p.tasks.any { t -> t.sessionId == sessionId || t.earlier.any { it.sessionId == sessionId } }
        }
    }

    /** Builds trackable alert items for [board]. */
    fun items(board: ProjectsBoard, isAgentReady: (String) -> Boolean): Map<String, AlertItem> {
        val out = LinkedHashMap<String, AlertItem>()
        for (p in board.projects) {
            val fallback = coordinatorUnavailable(p, isAgentReady(p.agent))
            for (t in p.tasks) {
                val w = t.wait ?: continue
                if (t.status != ProjectTaskStatus.WaitingOnYou) continue
                if (w.requestKey != null) continue
                if (w.reason == ProjectWaitReason.Stopped || w.reason == ProjectWaitReason.Decision) continue
                out["waiting.${p.id}.${t.id}.${w.at}"] = AlertItem(
                    project = p.id,
                    subtitle = "${p.name} · ${t.title}",
                    isFailure = true,
                    aboutSessionId = t.sessionId,
                    aboutAgent = t.agent,
                    fallback = fallback,
                )
            }
            if (p.counts.working == 0L && p.counts.waiting == 0L && p.counts.review > 0L) {
                val last = p.tasks.filter { it.status == ProjectTaskStatus.ReadyForReview }.maxByOrNull { it.statusAt }
                if (last != null) {
                    out["through.${p.id}.${last.statusAt}"] = AlertItem(
                        project = p.id,
                        subtitle = p.name,
                        isFailure = false,
                        round = last.statusAt,
                        aboutSessionId = last.sessionId,
                        aboutAgent = last.agent,
                        fallback = fallback,
                    )
                }
            }
        }
        return out
    }

    /** Advances [state] for [board] and returns the next state plus fallback alerts to post. */
    fun diff(board: ProjectsBoard, isAgentReady: (String) -> Boolean, state: AlertState): Pair<AlertState, AlertDiff> {
        val items = items(board, isAgentReady)
        val last = state.known
        val told = state.rounds
        val now = items.keys.toSet()
        val nextRounds = told.toMutableMap()
        for (item in items.values) {
            val r = item.round ?: continue
            nextRounds[item.project] = maxOf(nextRounds[item.project] ?: 0L, r)
        }
        val nextState = AlertState(known = now, rounds = nextRounds)
        if (last == null) return nextState to AlertDiff()

        val toPost = mutableListOf<Pair<String, AlertItem>>()
        for (key in (now - last).sorted()) {
            val item = items[key] ?: continue
            if (!item.fallback) continue
            val r = item.round
            if (r != null && r <= (told[item.project] ?: 0L)) continue
            toPost += key to item
        }
        return nextState to AlertDiff(toPost)
    }
}
