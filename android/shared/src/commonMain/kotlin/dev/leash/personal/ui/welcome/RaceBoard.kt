package dev.leash.personal.ui.welcome

import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.NoticeItem
import dev.leash.personal.core.Problem

enum class RaceStatus { Launching, Running, Finished, Stopped, Failed }

/** Why a lane did not get going: its folder is outside Claude Code's mounts ([display]), or the start failed ([problem]). */
sealed interface RaceFailure {
    data class Unmounted(val display: String) : RaceFailure
    data class Failed(val problem: Problem) : RaceFailure
}

/** One racer of a Parallel Race (ios RaceLane): its agent, its conversation once started, and how it ended. */
data class RaceLane(
    val agentId: String,
    val label: String,
    val startedAtMs: Long,
    val sessionId: String? = null,
    val status: RaceStatus = RaceStatus.Launching,
    val finishedAtMs: Long? = null,
    val finishRank: Int? = null,
    val failure: RaceFailure? = null,
) {
    val id: String get() = agentId
    val isLaunching get() = status == RaceStatus.Launching
    val isRunning get() = status == RaceStatus.Running
    val isFinished get() = status == RaceStatus.Finished
    val isStopped get() = status == RaceStatus.Stopped
}

/** The race's headline: still racing, ended with nobody through, or how many of how many finished. */
sealed interface RaceProgress {
    data object Racing : RaceProgress
    data object Ended : RaceProgress
    data class AllFinished(val total: Int) : RaceProgress
    data class Partial(val finished: Int, val total: Int) : RaceProgress
}

/**
 * Parallel Race bookkeeping (ios MacParallelRaceSheet): up to [MAX_RACERS] ready agents, lanes that launch, finish in rank
 * order, stop or fail, and the race's progress. Lanes are values: each step returns the new list.
 */
object RaceBoard {
    const val MAX_RACERS = 3

    /** The first ready agents, up to [MAX_RACERS]. */
    fun defaultSelection(readyIds: List<String>): List<String> = readyIds.take(MAX_RACERS)

    /** Adds or removes [id] (only a ready agent, and no more than [MAX_RACERS]). */
    fun toggle(selected: List<String>, id: String, ready: Boolean): List<String> = when {
        !ready -> selected
        id in selected -> selected - id
        selected.size < MAX_RACERS -> selected + id
        else -> selected
    }

    /** "Select All Ready" shows while two or more are ready and fewer are picked than could be. */
    fun canSelectAllReady(selected: List<String>, readyIds: List<String>): Boolean =
        readyIds.size >= 2 && selected.size < minOf(MAX_RACERS, readyIds.size)

    fun canStart(prompt: String, selected: List<String>, isReady: (String) -> Boolean): Boolean =
        prompt.isNotBlank() && selected.any(isReady)

    /** A lane per ready selected agent, launching. */
    fun start(selected: List<String>, isReady: (String) -> Boolean, label: (String) -> String, nowMs: Long): List<RaceLane> =
        selected.filter(isReady).map { RaceLane(it, label(it), nowMs) }

    fun launched(lanes: List<RaceLane>, id: String, sessionId: String, nowMs: Long): List<RaceLane> =
        lanes.map { if (it.id == id) it.copy(sessionId = sessionId, status = RaceStatus.Running, startedAtMs = nowMs) else it }

    /** A running lane's turn ended: [cancelled] stops it, else it finishes with the next rank. */
    fun finish(lanes: List<RaceLane>, id: String, cancelled: Boolean, nowMs: Long): List<RaceLane> {
        val lane = lanes.firstOrNull { it.id == id } ?: return lanes
        if (!lane.isRunning) return lanes
        val nextRank = (lanes.mapNotNull { it.finishRank }.maxOrNull() ?: 0) + 1
        return lanes.map {
            if (it.id != id) it
            else if (cancelled) it.copy(status = RaceStatus.Stopped, finishedAtMs = nowMs)
            else it.copy(status = RaceStatus.Finished, finishedAtMs = nowMs, finishRank = it.finishRank ?: nextRank)
        }
    }

    fun fail(lanes: List<RaceLane>, id: String, failure: RaceFailure, nowMs: Long): List<RaceLane> =
        lanes.map { if (it.id == id) it.copy(status = RaceStatus.Failed, failure = failure, finishedAtMs = nowMs) else it }

    /** [anyRunning]: a lane is launching or its conversation is working. */
    fun progress(lanes: List<RaceLane>, anyRunning: Boolean): RaceProgress {
        val finished = lanes.count { it.isFinished }
        return when {
            finished == 0 -> if (anyRunning) RaceProgress.Racing else RaceProgress.Ended
            finished == lanes.size -> RaceProgress.AllFinished(lanes.size)
            else -> RaceProgress.Partial(finished, lanes.size)
        }
    }

    /** A lane is live while it launches or its conversation works (before the store says, while the lane runs). */
    fun isLive(lane: RaceLane, store: ChatStore?): Boolean = lane.isLaunching || (store?.running ?: lane.isRunning)
}

/** What a race lane shows of its conversation (ios RaceLaneTranscript): answers, the latest thought, tool calls, errors. */
class RaceTranscript(store: ChatStore) {
    val answers: List<MessageItem> = store.entries.mapNotNull { (it as? ChatEntry.Message)?.item?.takeIf { m -> m.role == MessageItem.Role.Agent && m.hasVisibleContent } }
    val thought: MessageItem? = store.entries.asReversed().firstNotNullOfOrNull { (it as? ChatEntry.Message)?.item?.takeIf { m -> m.role == MessageItem.Role.Thought && m.hasVisibleContent } }
    val toolCount: Int = store.entries.count { it is ChatEntry.Tool && !it.item.isStepsTool }
    /** The title of the tool call still under way, if any. */
    val activeTool: String? = store.entries.asReversed().firstNotNullOfOrNull { e ->
        (e as? ChatEntry.Tool)?.item?.takeIf { !it.isStepsTool && (it.status == "in_progress" || it.status == "pending" || it.status.isEmpty()) }?.title
    }
    val errors: List<NoticeItem> = store.entries.mapNotNull { (it as? ChatEntry.Notice)?.item?.takeIf { n -> n.severity == "error" } }

    companion object {
        /** A turn that ended on an error with no answer failed; any other end is a finish (a stop when cancelled). */
        fun failedWithoutAnswer(store: ChatStore): Problem? =
            store.composerError?.takeIf { RaceTranscript(store).answers.isEmpty() }

        fun wasCancelled(store: ChatStore): Boolean = store.lastStopReason == "cancelled"
    }
}
