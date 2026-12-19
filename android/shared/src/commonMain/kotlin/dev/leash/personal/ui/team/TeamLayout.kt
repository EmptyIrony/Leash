package dev.leash.personal.ui.team

import dev.leash.personal.core.platform.padTwoDigits
import dev.leash.personal.core.team.TeamEntry
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread

// What the Team cards and the thread timeline decide before they draw (ios Team views): the relay chain's order, the rows of a
// thread's timeline, and the turn timer.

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
