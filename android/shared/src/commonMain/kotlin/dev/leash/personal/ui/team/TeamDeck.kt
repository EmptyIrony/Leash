package dev.leash.personal.ui.team

import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamPresence
import dev.leash.personal.core.team.TeamThread

// What the desktop Team board decides before it draws (ios LeashMac Team/TeamView+Deck): the mission deck's order, the adaptive
// card grid, and the hand-over menu a card or a Needs You row offers.

/** Waiting for you: an approval, a stopped holder, or a looping / stalled flag. */
fun TeamThread.isUrgent(nowMs: Long): Boolean = approval != null || waiting || flag(nowMs) != null

/**
 * The mission deck: the open threads (only those [filterAgent] holds or worked on, when set), urgent first, then running, then
 * mid-hand-over, then the most recently taken.
 */
fun teamDeckThreads(board: TeamBoard, filterAgent: String?, nowMs: Long): List<TeamThread> =
    board.open
        .filter { t -> filterAgent == null || t.holder == filterAgent || filterAgent in t.participants }
        .sortedWith(
            compareByDescending<TeamThread> { it.isUrgent(nowMs) }
                .thenByDescending { it.running }
                .thenByDescending { it.handoff != null }
                .thenByDescending { it.heldSinceMs },
        )

/** An adaptive grid's columns (SwiftUI `GridItem(.adaptive(minimum:maximum:))`): how many fit and how wide each one is. */
data class TeamGridColumns(val count: Int, val width: Float)

/** As many [minimum]-wide columns as fit in [width] with [spacing] between them, each stretched to share the rest, up to [maximum]. */
fun teamAdaptiveColumns(width: Float, minimum: Float, spacing: Float, maximum: Float = Float.POSITIVE_INFINITY): TeamGridColumns {
    val count = maxOf(1, ((width + spacing) / (minimum + spacing)).toInt())
    val each = ((width - spacing * (count - 1)) / count).coerceAtMost(maximum).coerceAtLeast(0f)
    return TeamGridColumns(count, each)
}

/** What a thread's hand-over menu offers (right click on a card, a Needs You row). */
data class TeamHandOverMenu(
    /** Stop Hand-Over: a note is being written. */
    val canStop: Boolean,
    /** Hand Back to its usual agent while another one borrows it. */
    val handBackTo: String?,
    /** Continue in New Conversation: the holder starts over from a handoff note. */
    val continueFresh: String?,
    /** Hand Over To: everyone but the holder (disabled mid-hand-over). */
    val targets: List<TeamMember>,
    val targetsEnabled: Boolean,
    /** Open the holder's standalone chat: (holder, its session). */
    val standalone: Pair<String, String>?,
)

fun teamHandOverMenu(t: TeamThread, board: TeamBoard, isSample: Boolean): TeamHandOverMenu {
    val idle = t.handoff == null
    val holder = t.holder
    return TeamHandOverMenu(
        canStop = !idle,
        handBackTo = t.borrowedFrom?.takeIf { idle },
        continueFresh = holder?.takeIf { idle && (t.sessions[it] != null || isSample) },
        targets = board.members.filter { it.id != holder },
        targetsEnabled = idle,
        standalone = holder?.let { h -> t.sessions[h]?.let { h to it } },
    )
}

/** How a hand-over target is described in a thread's Hand Over menu: the usual one, and what it is doing. */
data class TeamHandOverOption(val member: TeamMember, val usual: Boolean, val presence: TeamPresence)

fun teamHandOverOptions(t: TeamThread, board: TeamBoard): List<TeamHandOverOption> =
    board.members.filter { it.id != t.holder }.map { TeamHandOverOption(it, usual = t.usual == it.id, presence = board.presence(it.id)) }
