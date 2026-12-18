package dev.leash.personal.core.team

import dev.leash.personal.core.Clock
import dev.leash.personal.core.FileRef
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Calendar
import java.util.Locale

/** Bridge error code when team/handOver or team/approve needs the project folder on a remote computer. */
const val TEAM_NEEDS_FOLDER_CODE = -32047

/** One agent on the team. */
data class TeamMember(
    val id: String,
    val name: String,
    val role: String = "",
    val home: String? = null,
    val isRemote: Boolean = false,
)

/** What an agent is doing right now. */
sealed interface TeamPresence {
    data object Working : TeamPresence
    data object Idle : TeamPresence
    data object WaitingForYou : TeamPresence
    data class NextRun(val atMs: Long) : TeamPresence
    data object Offline : TeamPresence
}

/** A hand-over an agent asked for that waits for you. */
data class TeamApproval(
    val from: String,
    val to: String,
    val note: String,
    val question: String,
    val reason: Reason,
) {
    enum class Reason { Limit, Offline, Folder }
}

/** What a thread's holder asked for in the turn it is in; it happens when the turn ends. */
sealed interface TeamNext {
    data class HandOver(val to: String) : TeamNext
    data object Finish : TeamNext
}

enum class TeamFlag { Looping, Stalled }

/** In-flight handoff state on a thread. */
sealed interface TeamHandoff {
    data class Writing(val from: String, val question: String) : TeamHandoff
}

/** One piece of work passed between agents. */
data class TeamThread(
    val id: String,
    val ref: String? = null,
    val title: String,
    val holder: String? = null,
    val usual: String? = null,
    val step: String = "",
    val round: Int = 1,
    val from: String? = null,
    val heldSinceMs: Long = Clock.now(),
    val borrowedFrom: String? = null,
    val handoff: TeamHandoff? = null,
    val ask: String? = null,
    val participants: List<String> = emptyList(),
    val entries: List<TeamEntry> = emptyList(),
    val merged: Boolean = false,
    val error: String? = null,
    val sessions: Map<String, String> = emptyMap(),
    val running: Boolean = false,
    val earlier: Map<String, List<String>> = emptyMap(),
    val stalls: Boolean = true,
    val scheduled: Boolean = false,
    val approval: TeamApproval? = null,
    val next: TeamNext? = null,
    val auto: Int = 0,
    val waiting: Boolean = false,
) {
    val label: String get() = if (ref != null) "$ref $title" else title

    fun flag(nowMs: Long = Clock.now()): TeamFlag? {
        if (round >= 3) return TeamFlag.Looping
        if (stalls && nowMs - heldSinceMs > 45L * 60_000L) return TeamFlag.Stalled
        return null
    }
}

/** A line of a thread's timeline. */
data class TeamEntry(
    val id: String,
    val atMs: Long,
    val kind: Kind,
) {
    sealed interface Kind {
        data class You(
            val text: String,
            val files: List<FileRef> = emptyList(),
            val imageCount: Int = 0,
        ) : Kind

        data class Agent(
            val agent: String,
            val text: String,
            val work: String? = null,
            val note: Boolean = false,
        ) : Kind

        data class Handoff(
            val from: String?,
            val to: String,
            val question: String,
        ) : Kind

        data class Passed(
            val from: String,
            val to: String,
            val question: String,
        ) : Kind

        data class Round(
            val number: Int,
            val text: String,
        ) : Kind

        data class Event(
            val agent: String?,
            val text: String,
        ) : Kind

        data class Problem(
            val text: String,
        ) : Kind

        data class Restart(
            val agent: String,
            val question: String,
        ) : Kind
    }
}

/** A permission prompt or elicitation an agent is stopped on. */
data class TeamPrompt(
    val id: String,
    val agent: String,
    val thread: String? = null,
    val text: String,
    val sinceMs: Long,
    val sessionId: String? = null,
    val conversation: String? = null,
    val isPermission: Boolean = true,
)

/** How often a schedule runs (0 = Sunday, matching the bridge's weekday numbering). */
sealed interface TeamRepeat {
    data object EveryDay : TeamRepeat
    data object Weekdays : TeamRepeat
    data object Weekends : TeamRepeat
    data class Custom(val daysList: List<Int>) : TeamRepeat

    val days: List<Int>?
        get() = when (this) {
            EveryDay -> null
            Weekdays -> listOf(1, 2, 3, 4, 5)
            Weekends -> listOf(0, 6)
            is Custom -> daysList
        }

    companion object {
        fun from(days: List<Int>?): TeamRepeat = when (days) {
            null -> EveryDay
            listOf(1, 2, 3, 4, 5) -> Weekdays
            listOf(0, 6) -> Weekends
            else -> Custom(days)
        }
    }
}

/** A scheduled recurring thread managed by the bridge (`team.mjs`). */
data class TeamSchedule(
    val id: String,
    val agent: String,
    val title: String,
    val text: String,
    val folder: String,
    val hour: Int,
    val minute: Int,
    val days: List<Int>? = null,
    val enabled: Boolean = true,
    val nextMs: Long? = null,
    val lastRunMs: Long? = null,
    val lastThread: String? = null,
    val error: String? = null,
    val starting: Boolean = false,
) {
    val repeatRule: TeamRepeat get() = TeamRepeat.from(days)

    fun timeText(locale: Locale = Locale.getDefault()): String {
        val dt = LocalDateTime.now().withHour(hour.coerceIn(0, 23)).withMinute(minute.coerceIn(0, 59)).withSecond(0)
        return dt.format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale))
    }

    companion object {
        /** Computes the next run epoch ms after [afterMs] for the sample board. */
        fun firstRunMs(hour: Int, minute: Int, days: List<Int>?, afterMs: Long = Clock.now()): Long? {
            val cal = Calendar.getInstance()
            for (offset in 0..7) {
                cal.timeInMillis = afterMs
                cal.add(Calendar.DAY_OF_YEAR, offset)
                cal.set(Calendar.HOUR_OF_DAY, hour.coerceIn(0, 23))
                cal.set(Calendar.MINUTE, minute.coerceIn(0, 59))
                cal.set(Calendar.SECOND, 0)
                cal.set(Calendar.MILLISECOND, 0)
                val slot = cal.timeInMillis
                if (slot <= afterMs) continue
                val bridgeWeekday = cal.get(Calendar.DAY_OF_WEEK) - 1 // Sunday = 0
                if (days != null && bridgeWeekday !in days) continue
                return slot
            }
            return null
        }
    }
}

/** What the schedule sheet opens for. */
sealed interface TeamScheduleEditor {
    data class New(val agent: String? = null) : TeamScheduleEditor
    data class Edit(val schedule: TeamSchedule) : TeamScheduleEditor

    val key: String
        get() = when (this) {
            is New -> "new:${agent.orEmpty()}"
            is Edit -> "edit:${schedule.id}"
        }
}

/** The Team board snapshot (live from the bridge or scripted sample). */
data class TeamBoard(
    val members: List<TeamMember> = emptyList(),
    val states: Map<String, TeamPresence> = emptyMap(),
    val threads: List<TeamThread> = emptyList(),
    val prompts: List<TeamPrompt> = emptyList(),
    val doneToday: Int = 0,
    val done: List<TeamThread> = emptyList(),
    val schedules: List<TeamSchedule> = emptyList(),
    val autoLimit: Int = 6,
    val standing: Map<String, String> = emptyMap(),
    val updatedAtMs: Long = Clock.now(),
) {
    fun schedulesOf(agent: String): List<TeamSchedule> =
        schedules.filter { it.agent == agent }.sortedWith(compareBy<TeamSchedule>({ it.hour }, { it.minute }, { it.title }))

    fun member(id: String?): TeamMember? = if (id == null) null else members.firstOrNull { it.id == id }
    fun name(id: String?): String = member(id)?.name ?: id.orEmpty()
    fun thread(id: String?): TeamThread? = if (id == null) null else threads.firstOrNull { it.id == id } ?: done.firstOrNull { it.id == id }

    fun threadForSession(sid: String): TeamThread? {
        val match: (TeamThread) -> Boolean = { t ->
            sid in t.sessions.values || t.earlier.values.any { sid in it }
        }
        return threads.firstOrNull(match) ?: done.firstOrNull(match)
    }

    val activeSessionIds: Set<String>
        get() = buildSet {
            for (t in open) {
                addAll(t.sessions.values)
                for (list in t.earlier.values) addAll(list)
            }
        }

    fun presence(of: String): TeamPresence {
        if (prompts.any { it.agent == of }) return TeamPresence.WaitingForYou
        if (states[of] == TeamPresence.Idle) {
            val next = schedules.filter { it.agent == of && it.enabled }.mapNotNull { it.nextMs }.minOrNull()
            if (next != null) return TeamPresence.NextRun(next)
        }
        return states[of] ?: TeamPresence.Offline
    }

    fun lane(agent: String, nowMs: Long = Clock.now()): List<TeamThread> =
        threads.filter { !it.merged && it.holder == agent }.sortedWith { a, b ->
            val fa = a.flag(nowMs) != null
            val fb = b.flag(nowMs) != null
            when {
                fa != fb -> if (fa) -1 else 1
                else -> a.heldSinceMs.compareTo(b.heldSinceMs)
            }
        }

    val unassigned: List<TeamThread> get() = threads.filter { !it.merged && it.holder == null }
    val approvals: List<TeamThread> get() = threads.filter { !it.merged && it.approval != null }
    val stopped: List<TeamThread> get() = threads.filter { !it.merged && it.waiting && !it.running && it.approval == null && it.holder != null }
    val open: List<TeamThread> get() = threads.filter { !it.merged }
    val needsYouCount: Int get() = prompts.size + unassigned.size + approvals.size + stopped.size
}

/** A hand-over waiting for confirmation. */
data class TeamHandover(
    val thread: String,
    val to: String,
    val fresh: Boolean = false,
) {
    val id: String get() = "$thread>$to${if (fresh) "+" else ""}"
}

/** Compact one-unit elapsed duration ("12m", "1h", "12分钟", "1小时"), minutes at least. */
fun heldText(sinceMs: Long, nowMs: Long = Clock.now(), isZh: Boolean = Locale.getDefault().language == "zh"): String {
    val secs = maxOf(60L, (nowMs - sinceMs) / 1000L)
    val hours = secs / 3600L
    val mins = (secs / 60L).coerceAtLeast(1L)
    return if (hours >= 1L) {
        if (isZh) "${hours}小时" else "${hours}h"
    } else {
        if (isZh) "${mins}分钟" else "${mins}m"
    }
}

/** Formats epoch milliseconds as short local time (e.g. "8:30 AM" / "08:30"). */
fun formatShortTime(atMs: Long, locale: Locale = Locale.getDefault()): String {
    val dt = Instant.ofEpochMilli(atMs).atZone(ZoneId.systemDefault()).toLocalTime()
    return dt.format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale))
}
