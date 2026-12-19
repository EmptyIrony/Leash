package dev.leash.personal.ui.team

import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread

// What the desktop thread view decides (ios LeashMac Team/TeamThreadView + Composer): who the composer sends to, whether it can,
// whether sending hands the thread over, and whose live session the bar offers.

/** Who gets what the composer sends: the hand-over's target, else whoever holds the thread (its usual agent, the first member). */
fun teamComposerTarget(t: TeamThread, board: TeamBoard, handOverTarget: String?): String =
    handOverTarget ?: t.holder ?: t.usual ?: board.members.firstOrNull()?.id.orEmpty()

/** Sending to anyone but the holder (or in hand-over mode) hands the thread over with the message. */
fun teamComposerHandsOver(t: TeamThread, target: String, handOverMode: Boolean): Boolean = handOverMode || target != t.holder

/**
 * The send / hand-over button is live with a target, no note being written, nothing in flight, the remote folder filled in
 * when the bridge asked for one, and something to send (a hand-over may go without words).
 */
fun teamComposerCanSubmit(
    t: TeamThread,
    target: String,
    handOverMode: Boolean,
    busy: Boolean,
    folderMissing: Boolean,
    draft: String,
    hasAttachments: Boolean,
): Boolean = target.isNotEmpty() && t.handoff == null && !busy && !folderMissing && (handOverMode || draft.isNotBlank() || hasAttachments)

/** The composer is off for a finished thread and while a note is being written. */
fun teamComposerEnabled(t: TeamThread?): Boolean = t != null && !t.merged && t.handoff == null

/**
 * Pictures for an agent that does not take images go as PNG files ([toPng] converts one; null drops it): "image.png" alone,
 * "image-1.png", "image-2.png" … for several.
 */
fun teamImagesAsFiles(images: List<ByteArray>, toPng: (ByteArray) -> ByteArray?): List<PendingFile> =
    images.mapIndexedNotNull { i, d -> toPng(d)?.let { PendingFile(if (images.size == 1) "image.png" else "image-${i + 1}.png", it) } }

/** The live session the bar's Live button opens: the one being watched, else the holder's, else the latest participant's. */
fun teamLiveAgent(t: TeamThread, watching: String?): String? =
    watching ?: t.holder?.takeIf { t.sessions[it] != null } ?: t.participants.lastOrNull { t.sessions[it] != null }

/** Whether [agent] is writing the thread's handoff note now. */
fun teamIsWriting(t: TeamThread, agent: String): Boolean = (t.handoff as? TeamHandoff.Writing)?.from == agent

/** The thread view's subtitle, as a kind the screen words. */
sealed interface TeamThreadStatus {
    data object Done : TeamThreadStatus
    data object Unassigned : TeamThreadStatus
    data class Holds(val holder: String, val borrowed: Boolean) : TeamThreadStatus
}

fun teamThreadStatus(t: TeamThread): TeamThreadStatus {
    if (t.merged) return TeamThreadStatus.Done
    val h = t.holder ?: return TeamThreadStatus.Unassigned
    return TeamThreadStatus.Holds(h, borrowed = t.borrowedFrom != null)
}
