package dev.leash.personal.ui.team

import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamSchedule

// The desktop Team sheets' rules (ios LeashMac Team/TeamSchedules, TeamStanding, TeamNewThreadSheet): default titles and folders,
// what a save changes, and which conversations can become a thread.

/** A message's first line, at most [max] characters: what a thread or schedule is called when its title is left empty. */
fun teamFirstLine(text: String, max: Int = 60): String =
    text.lineSequence().firstOrNull { it.isNotEmpty() }.orEmpty().take(max).trim()

/** A schedule's title as its sheet shows it: empty when the bridge made it from the message's first line (shown as the hint). */
fun teamScheduleEditableTitle(s: TeamSchedule): String =
    if (s.title == s.text.lineSequence().firstOrNull { it.isNotEmpty() }.orEmpty().take(60)) "" else s.title

/** An agent's most recent folder (newest conversation with one), else its home. */
fun teamDefaultFolder(sessions: List<SessionSummary>, members: List<TeamMember>, agent: String): String =
    sessions.firstOrNull { it.agent == agent && it.cwd.isNotEmpty() && !it.isTaskWorktree }?.cwd ?: members.firstOrNull { it.id == agent }?.home.orEmpty()

/** The longest standing instruction the bridge keeps. */
const val TEAM_STANDING_LIMIT = 4000

/** Only the agents whose standing instructions changed (trimmed), with their new text. */
fun teamStandingChanges(members: List<TeamMember>, drafts: Map<String, String>, standing: Map<String, String>): Map<String, String> =
    members.mapNotNull { m ->
        val now = drafts[m.id].orEmpty().trim()
        if (now != standing[m.id].orEmpty().trim()) m.id to now else null
    }.toMap()

fun teamStandingTooLong(text: String?): Boolean = text.orEmpty().trim().length > TEAM_STANDING_LIMIT

/** An agent's conversations not in a thread yet, newest first as listed, at most [limit]. */
fun teamStandaloneConversations(sessions: List<SessionSummary>, agent: String, limit: Int = 30): List<SessionSummary> =
    sessions.filter { it.agent == agent && it.thread == null }.take(limit)

/** The first one another app does not have open: what Existing Conversation picks for you. */
fun teamFirstPickable(conversations: List<SessionSummary>): String? = conversations.firstOrNull { it.lockedBy == null }?.id

/** The picked conversation, unless another app has it open (or it is not this agent's standalone one). */
fun teamPickedConversation(conversations: List<SessionSummary>, id: String?): SessionSummary? =
    conversations.firstOrNull { it.id == id && it.lockedBy == null }

/** Where a new thread's conversation comes from. */
enum class TeamNewThreadSource { New, Existing }

/** New Thread can start with an agent that runs, nothing in flight, and words for a new conversation or a picked existing one. */
fun teamNewThreadReady(agent: String, busy: Boolean, offline: Boolean, source: TeamNewThreadSource, text: String, picked: SessionSummary?): Boolean {
    if (agent.isEmpty() || busy || offline) return false
    return when (source) {
        TeamNewThreadSource.New -> text.isNotBlank()
        TeamNewThreadSource.Existing -> picked != null
    }
}

/** What the thread is called if the title is left empty: the message's first line, or the picked conversation's title. */
fun teamNewThreadTitleHint(source: TeamNewThreadSource, text: String, picked: SessionSummary?): String? = when (source) {
    TeamNewThreadSource.New -> teamFirstLine(text.trim()).ifEmpty { null }
    TeamNewThreadSource.Existing -> picked?.displayTitle?.ifEmpty { null }
}
