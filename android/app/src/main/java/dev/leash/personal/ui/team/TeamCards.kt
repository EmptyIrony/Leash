package dev.leash.personal.ui.team

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.AddComment
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.Icon
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamNext
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.core.team.heldText
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.shimmer
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem

/**
 * One open thread on the board: top tint stripe, title, relay chain, live/handoff/approval step,
 * inline error, footer with held timer, auto dots, and one-tap Hand Over.
 * Supports swipe EndToStart (Mark as Done) and StartToEnd (Hand Over), plus long-press context menu.
 */
@Composable
fun TeamThreadCard(
    thread: TeamThread,
    board: TeamBoard,
    model: AppModel,
    team: TeamController,
    isSample: Boolean,
    actionError: String? = null,
    onClick: () -> Unit,
    onHandOver: (to: String?) -> Unit,
    onStopHandOver: () -> Unit,
    onDismissError: () -> Unit,
    onMarkDone: () -> Unit,
    onOpenSession: (String) -> Unit,
    onRestart: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    val now = rememberNowTick(true, 30_000L)
    val flag = thread.flag(now)
    val attention = thread.approval != null || thread.waiting || flag != null
    val others = remember(board.members, thread.holder) { board.members.filter { it.id != thread.holder } }
    val canSwipeHandOver = thread.handoff == null && others.isNotEmpty()
    var menuOpen by remember { mutableStateOf(false) }

    val currentOnMarkDone by rememberUpdatedState(onMarkDone)
    val currentOnHandOver by rememberUpdatedState(onHandOver)
    val swipeState = rememberSwipeToDismissBoxState()
    LaunchedEffect(swipeState.currentValue) {
        when (swipeState.currentValue) {
            SwipeToDismissBoxValue.EndToStart -> {
                haptics.touch(Haptic.Selection)
                currentOnMarkDone()
                swipeState.reset()
            }
            SwipeToDismissBoxValue.StartToEnd -> {
                if (canSwipeHandOver) {
                    haptics.touch(Haptic.Selection)
                    currentOnHandOver(null)
                }
                swipeState.reset()
            }
            SwipeToDismissBoxValue.Settled -> {}
        }
    }

    Box(modifier) {
        SwipeToDismissBox(
            state = swipeState,
            enableDismissFromStartToEnd = canSwipeHandOver,
            enableDismissFromEndToStart = true,
            backgroundContent = {
                val dir = swipeState.dismissDirection
                if (dir != SwipeToDismissBoxValue.Settled) {
                    val bg = if (dir == SwipeToDismissBoxValue.StartToEnd) c.accent else c.success
                    val align = if (dir == SwipeToDismissBoxValue.StartToEnd) Alignment.CenterStart else Alignment.CenterEnd
                    val icon = if (dir == SwipeToDismissBoxValue.StartToEnd) Icons.Rounded.SwapHoriz else LeashIcons.doneFilled
                    Box(Modifier.fillMaxSize().clip(LeashShapes.card).background(bg).padding(horizontal = 20.dp), contentAlignment = align) {
                        Icon(icon, null, Modifier.size(22.dp), tint = c.onAccent)
                    }
                }
            },
        ) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .pressable(scale = PressScale.Row, onLongClick = { menuOpen = true }, onClick = onClick)
                    .teamCard(attention = attention),
            ) {
                val barColor = thread.holder?.let { c.agentTint(it) } ?: c.attention
                val barAlpha = if (thread.holder == null || thread.running || thread.handoff != null) 0.9f else 0.45f
                Box(Modifier.fillMaxWidth().height(2.5.dp).background(barColor.copy(alpha = barAlpha)))

                Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        val ref = thread.ref
                        if (ref != null) {
                            val tint = thread.holder?.let { c.agentTint(it) } ?: c.textSecondary
                            Text(
                                ref,
                                style = Leash.type.caption.semibold().tabular(),
                                color = tint,
                                modifier = Modifier.clip(LeashShapes.capsule).background(tint.copy(alpha = 0.14f)).padding(horizontal = 6.dp, vertical = 1.dp),
                            )
                        }
                        if (thread.scheduled) Icon(LeashIcons.queued, null, Modifier.size(13.dp), tint = c.textTertiary)
                        Text(thread.title, style = Leash.type.body.semibold(), color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                        if (flag != null) TeamFlagBadge(flag)
                    }

                    TeamRelayChain(thread = thread, board = board, modifier = Modifier.fillMaxWidth())

                    ThreadCardStepLine(thread, board, model, team, onStopHandOver)

                    val displayedError = actionError ?: if (thread.handoff == null) thread.error else null
                    AnimatedVisibility(displayedError != null) {
                        displayedError?.let { err ->
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                Icon(LeashIcons.warning, null, Modifier.size(14.dp), tint = c.danger)
                                Text(err, style = Leash.type.footnote, color = c.danger, maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                                if (actionError != null) {
                                    Box(Modifier.size(32.dp).pressable(onClickLabel = TeamStrings.dismiss, onClick = onDismissError), contentAlignment = Alignment.Center) {
                                        Icon(LeashIcons.close, TeamStrings.dismiss, Modifier.size(13.dp), tint = c.textSecondary)
                                    }
                                }
                            }
                        }
                    }

                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        val home = thread.borrowedFrom
                        if (home != null && thread.handoff == null) {
                            Row(
                                Modifier.pressable { onHandOver(home) }.heightIn(min = 30.dp),
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.AutoMirrored.Rounded.Undo, null, Modifier.size(13.dp), tint = c.accent)
                                Text(TeamStrings.returnTo(board.name(home)), style = Leash.type.caption.medium(), color = c.accent, maxLines = 1)
                            }
                            Text("·", style = Leash.type.caption, color = c.textTertiary)
                        }
                        Text(TeamStrings.held(heldText(thread.heldSinceMs, now)), style = Leash.type.caption.tabular(), color = c.textTertiary, maxLines = 1)
                        if (thread.auto > 0 && board.autoLimit > 0) TeamAutoDots(used = thread.auto, limit = board.autoLimit)
                        Spacer(Modifier.weight(1f))
                        if (others.isNotEmpty() && thread.handoff == null) {
                            Row(
                                Modifier
                                    .pressable { onHandOver(null) }
                                    .clip(LeashShapes.capsule)
                                    .background(c.accent.copy(alpha = 0.12f))
                                    .heightIn(min = 30.dp)
                                    .padding(horizontal = 10.dp),
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Rounded.SwapHoriz, null, Modifier.size(14.dp), tint = c.accent)
                                Text(TeamStrings.handOver, style = Leash.type.caption.semibold(), color = c.accent, maxLines = 1)
                            }
                        }
                    }
                }
            }
        }

        LeashMenu(menuOpen, { menuOpen = false }) {
            if (thread.handoff != null) {
                LeashMenuItem(TeamStrings.stopHandOver, { menuOpen = false; onStopHandOver() }, icon = LeashIcons.stopped, destructive = true)
            }
            val home = thread.borrowedFrom
            if (home != null && thread.handoff == null) {
                LeashMenuItem(TeamStrings.handBackTo(board.name(home)), { menuOpen = false; onHandOver(home) }, icon = Icons.AutoMirrored.Rounded.Undo)
            }
            if (thread.handoff == null && others.isNotEmpty()) {
                LeashMenuItem(TeamStrings.handOverEllipsis, { menuOpen = false; onHandOver(null) }, icon = Icons.Rounded.SwapHoriz)
            }
            val holder = thread.holder
            if (holder != null && thread.handoff == null && (thread.sessions[holder] != null || isSample)) {
                LeashMenuItem(TeamStrings.continueInNewConv, { menuOpen = false; onRestart(holder) }, icon = Icons.Rounded.AddComment)
            }
            LeashMenuDivider()
            LeashMenuItem(TeamStrings.openThread, { menuOpen = false; onClick() }, icon = LeashIcons.note)
            val sid = holder?.let { thread.sessions[it] }
            if (holder != null && sid != null) {
                LeashMenuItem(TeamStrings.openLiveChat(board.name(holder)), { menuOpen = false; onOpenSession(sid) }, icon = LeashIcons.terminal)
            }
            LeashMenuItem(TeamStrings.markAsDone, { menuOpen = false; onMarkDone() }, icon = LeashIcons.done)
        }
    }
}

@Composable
private fun ThreadCardStepLine(
    thread: TeamThread,
    board: TeamBoard,
    model: AppModel,
    team: TeamController,
    onStopHandOver: () -> Unit,
) {
    val c = Leash.colors
    val handoff = thread.handoff
    val approval = thread.approval
    val next = thread.next
    when {
        handoff is TeamHandoff.Writing -> {
            val phase = rememberLivePhase(true)
            Row(
                Modifier.fillMaxWidth().clip(LeashShapes.inset).background(c.codeBg).padding(start = 10.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(LeashIcons.read, null, Modifier.size(14.dp), tint = c.agentTint(handoff.from))
                Text(
                    TeamStrings.writingNoteCard(board.name(handoff.from)),
                    style = Leash.type.mono,
                    color = c.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).shimmer(true, phase),
                )
                LeashButton(TeamStrings.stop, onStopHandOver, style = ButtonStyle.Plain, size = ButtonSize.Small)
            }
        }
        approval != null -> {
            Row(
                Modifier.fillMaxWidth().clip(LeashShapes.inset).background(c.attention.copy(alpha = 0.09f)).padding(horizontal = 10.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(LeashIcons.needsYou, null, Modifier.size(14.dp), tint = c.attention)
                Text(TeamStrings.awaitsApproval(board.name(approval.to)), style = Leash.type.footnote.medium(), color = c.attention)
            }
        }
        thread.running && thread.holder != null -> {
            val holder = thread.holder
            if (holder != null) {
                TeamCardLiveLine(
                    model = model,
                    team = team,
                    sessionId = thread.sessions[holder],
                    agent = holder,
                    fallback = thread.step.ifEmpty { TeamStrings.workingEllipsis },
                )
            }
        }
        next is TeamNext.HandOver -> {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(15.dp), tint = c.textSecondary)
                Text(TeamStrings.handsWhenTurnEnds(board.name(next.to)), style = Leash.type.subheadline, color = c.textSecondary)
            }
        }
        next is TeamNext.Finish -> {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(LeashIcons.done, null, Modifier.size(15.dp), tint = c.textSecondary)
                Text(TeamStrings.finishesWhenTurnEnds, style = Leash.type.subheadline, color = c.textSecondary)
            }
        }
        thread.step.isEmpty() -> Text(TeamStrings.waitingForYou, style = Leash.type.subheadline, color = c.textSecondary)
        else -> Text(thread.step, style = Leash.type.subheadline, color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}
