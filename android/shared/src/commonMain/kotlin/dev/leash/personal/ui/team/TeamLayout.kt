package dev.leash.personal.ui.team

import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.LiveAction
import dev.leash.personal.core.platform.padTwoDigits
import dev.leash.personal.core.team.TeamEntry
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread

// What the Team cards and the thread timeline decide before they draw (ios Team views): the relay chain's order, the rows of a
// thread's timeline, the turn timer, and the live step a running holder shows.

/** "4:05" under an hour, "1:02:03" past it: how long the holder's turn has run. */
fun teamElapsedTimer(startedMs: Long, nowMs: Long): String {
    val secs = ((nowMs - startedMs) / 1000L).coerceAtLeast(0L)
    val h = secs / 3600L
    val m = ((secs % 3600L) / 60L).toInt()
    val s = (secs % 60L).toInt()
    return if (h > 0) "$h:${padTwoDigits(m)}:${padTwoDigits(s)}" else "$m:${padTwoDigits(s)}"
}

/** The relay chain's agents in order: who held the thread before, then the holder last. */
fun teamRelayTrail(participants: List<String>, holder: String?): List<String> = buildList {
    for (p in participants) if (p != holder) add(p)
    holder?.let { add(it) }
}

/** A row of a thread's timeline: an entry, the handoff note being written, or the holder at work. */
sealed interface TeamTimelineRow {
    val key: String

    data class Entry(val entry: TeamEntry) : TeamTimelineRow {
        override val key: String get() = entry.id
    }

    data class Writing(val from: String) : TeamTimelineRow {
        override val key: String get() = "timeline.writing"
    }

    data class Working(val holder: String) : TeamTimelineRow {
        override val key: String get() = "timeline.working"
    }
}

/** The thread's entries, then a live row: the note being written while a hand-over is underway, else the holder's turn. */
fun teamTimelineRows(thread: TeamThread): List<TeamTimelineRow> = buildList {
    for (e in thread.entries) add(TeamTimelineRow.Entry(e))
    val h = thread.handoff
    val holder = thread.holder
    when {
        h is TeamHandoff.Writing -> add(TeamTimelineRow.Writing(h.from))
        thread.running && holder != null -> add(TeamTimelineRow.Working(holder))
    }
}

/** What a running holder is doing now: an action the screen words ("Running npm test…"), or a line of its own text. */
sealed interface TeamLiveStep {
    data class Action(val action: LiveAction) : TeamLiveStep

    data class Line(val text: String) : TeamLiveStep
}

/**
 * The live step of a running conversation, read from the end of its transcript back to your last message: the live action of
 * the latest steps, else the last line of the answer or of the thought (translated when [translateThoughts]); null when
 * nothing after your message says anything yet.
 */
fun teamLiveStep(items: List<DisplayItem>, translateThoughts: Boolean): TeamLiveStep? {
    for (item in items.asReversed()) {
        when (item) {
            is DisplayItem.Segment -> item.segment.liveLine?.let { return TeamLiveStep.Action(it) }
            is DisplayItem.Activity -> if (item.group.live) return TeamLiveStep.Action(item.group.liveAction)
            is DisplayItem.Answer -> lastLine(item.item.text)?.let { return TeamLiveStep.Line(it) }
            is DisplayItem.Thought -> lastLine(item.item.displayedThoughtText(translateThoughts))?.let { return TeamLiveStep.Line(it) }
            is DisplayItem.User -> return null
            else -> continue
        }
    }
    return null
}

private fun lastLine(text: String): String? = text.lineSequence().lastOrNull { it.isNotBlank() }?.trim()?.ifEmpty { null }
