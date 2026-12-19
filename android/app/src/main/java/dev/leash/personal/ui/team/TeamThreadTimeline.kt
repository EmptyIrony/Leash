package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamEntry
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.core.team.formatShortTime
import dev.leash.personal.ui.chat.FileChip
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.chat.MessageMenu
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.bold
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.shimmer
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.UserBubble
import dev.leash.personal.ui.markdown.MarkdownView
import kotlinx.coroutines.flow.filter

private sealed interface TimelineRow {
    val key: String
    data class Entry(val entry: TeamEntry) : TimelineRow { override val key: String get() = entry.id }
    data class Writing(val from: String) : TimelineRow { override val key: String get() = "timeline.writing" }
    data class Working(val holder: String) : TimelineRow { override val key: String get() = "timeline.working" }
}

/**
 * Merged chronological timeline of a Team thread: user messages, agent replies, handoff notes,
 * baton relay bridges, review rounds, errors, events, and live working/writing rows.
 * Mirrors `ios/Leash/Views/Team/IOSTeamThreadView+Timeline.swift`.
 */
@Composable
fun TeamThreadTimeline(
    thread: TeamThread,
    board: TeamBoard,
    model: AppModel,
    team: TeamController,
    isSample: Boolean,
    listState: LazyListState,
    pinned: Boolean,
    onPinnedChange: (Boolean) -> Unit,
    onCancelHandOver: () -> Unit,
    onOpenLive: (agent: String, sessionId: String) -> Unit,
    topPadding: Dp,
    bottomPadding: Dp,
    modifier: Modifier = Modifier,
) {
    val rows = remember(thread.entries, thread.handoff, thread.running, thread.holder) {
        buildList<TimelineRow> {
            for (e in thread.entries) add(TimelineRow.Entry(e))
            val h = thread.handoff
            val holder = thread.holder
            when {
                h is TeamHandoff.Writing -> add(TimelineRow.Writing(h.from))
                thread.running && holder != null -> add(TimelineRow.Working(holder))
            }
        }
    }

    val currentOnPinned by rememberUpdatedState(onPinnedChange)
    LaunchedEffect(listState) {
        snapshotFlow { listState.isScrollInProgress }
            .filter { !it }
            .collect { currentOnPinned(!listState.canScrollForward) }
    }

    val lastKey = rows.lastOrNull()?.key
    LaunchedEffect(lastKey) {
        if (rows.isEmpty()) return@LaunchedEffect
        val isMine = thread.entries.lastOrNull()?.kind is TeamEntry.Kind.You
        if (pinned || isMine) {
            listState.animateScrollToItem(rows.lastIndex)
        }
    }

    LazyColumn(
        modifier = modifier.fillMaxSize(),
        state = listState,
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = topPadding, bottom = bottomPadding),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (rows.isEmpty()) {
            item("empty") {
                EmptyState(
                    icon = LeashIcons.note,
                    title = TeamStrings.nothingHereYet,
                    message = TeamStrings.nothingHereDesc,
                    modifier = Modifier.padding(top = 40.dp),
                )
            }
        }
        items(rows, key = { it.key }) { row ->
            when (row) {
                is TimelineRow.Entry -> TimelineEntryView(row.entry, board)
                is TimelineRow.Writing -> WritingRow(row.from, board, onCancelHandOver)
                is TimelineRow.Working -> {
                    val sid = if (isSample) null else thread.sessions[row.holder]
                    TeamWorkingCard(
                        model = model,
                        team = team,
                        agent = row.holder,
                        name = board.name(row.holder),
                        sessionId = sid,
                        onOpenLive = { if (sid != null) onOpenLive(row.holder, sid) },
                    )
                }
            }
        }
    }
}

@Composable
private fun TimelineEntryView(entry: TeamEntry, board: TeamBoard) {
    val c = Leash.colors
    when (val k = entry.kind) {
        is TeamEntry.Kind.You -> {
            Column(Modifier.fillMaxWidth().padding(top = 6.dp), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                if (k.imageCount > 0) {
                    Row(
                        Modifier.clip(LeashShapes.capsule).background(c.bgSunken).padding(horizontal = 10.dp, vertical = 5.dp),
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(LeashIcons.photo, null, Modifier.size(14.dp), tint = c.textSecondary)
                        Text(TeamStrings.imageCount(k.imageCount), style = Leash.type.footnote.medium(), color = c.textSecondary)
                    }
                }
                k.files.forEach { FileChip(it) }
                if (k.text.isNotEmpty()) {
                    MessageMenu(k.text, markdown = false) { UserBubble(k.text) }
                }
            }
        }
        is TeamEntry.Kind.Agent -> {
            AgentEntryView(who = k.agent, name = board.name(k.agent), atMs = entry.atMs, text = k.text, work = k.work, note = k.note)
        }
        is TeamEntry.Kind.Handoff -> {
            RelayBridgeCard(
                from = k.from,
                to = k.to,
                badge = if (k.from == null) TeamStrings.assigned else TeamStrings.handedOver,
                question = k.question,
                atMs = entry.atMs,
                board = board,
            )
        }
        is TeamEntry.Kind.Passed -> {
            RelayBridgeCard(
                from = k.from,
                to = k.to,
                badge = if (k.from == k.to) TeamStrings.freshContext else TeamStrings.autoRelay,
                question = k.question,
                atMs = entry.atMs,
                board = board,
            )
        }
        is TeamEntry.Kind.Restart -> {
            RelayBridgeCard(from = k.agent, to = k.agent, badge = TeamStrings.newConversation, question = k.question, atMs = entry.atMs, board = board)
        }
        is TeamEntry.Kind.Round -> {
            val warn = k.number >= 3
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(LeashShapes.inset)
                    .background(c.bgSunken)
                    .border(1.dp, if (warn) c.attention.copy(alpha = 0.5f) else c.hairline, LeashShapes.inset)
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Text(
                    TeamStrings.roundBadge(k.number),
                    style = Leash.type.caption.semibold().tabular(),
                    color = if (warn) c.attention else c.textSecondary,
                    modifier = Modifier
                        .clip(LeashShapes.capsule)
                        .background((if (warn) c.attention else c.textTertiary).copy(alpha = 0.14f))
                        .padding(horizontal = 8.dp, vertical = 3.dp),
                )
                Text(k.text, style = Leash.type.subheadline, color = c.textSecondary, modifier = Modifier.weight(1f))
            }
        }
        is TeamEntry.Kind.Problem -> {
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(LeashShapes.inset)
                    .background(c.danger.copy(alpha = 0.10f))
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Icon(LeashIcons.warning, null, Modifier.padding(top = 1.dp).size(16.dp), tint = c.danger)
                Text(k.text, style = Leash.type.subheadline, color = c.danger, modifier = Modifier.weight(1f))
            }
        }
        is TeamEntry.Kind.Event -> {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val eventAgent = k.agent
                if (eventAgent != null) AgentIcon(eventAgent, size = 13.dp)
                else Icon(Icons.Rounded.Person, null, Modifier.size(13.dp), tint = c.textSecondary)
                Text(k.text, style = Leash.type.footnote, color = c.textSecondary)
                Text(formatShortTime(entry.atMs), style = Leash.type.caption2, color = c.textTertiary)
            }
        }
    }
}

@Composable
private fun AgentEntryView(who: String, name: String, atMs: Long, text: String, work: String?, note: Boolean) {
    val c = Leash.colors
    val tint = c.agentTint(who)
    val openFile = LocalOpenFile.current
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically) {
            AgentIcon(who, size = 16.dp)
            Text(name, style = Leash.type.subheadline.semibold(), color = c.textPrimary)
            if (note) {
                Row(
                    Modifier.clip(LeashShapes.capsule).background(tint.copy(alpha = 0.14f)).padding(horizontal = 7.dp, vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(LeashIcons.read, null, Modifier.size(11.dp), tint = tint)
                    Text(TeamStrings.handoffNoteBadge, style = Leash.type.caption.medium(), color = tint)
                }
            }
            Spacer(Modifier.weight(1f))
            Text(formatShortTime(atMs), style = Leash.type.caption2, color = c.textTertiary)
        }
        MessageMenu(text, markdown = true) {
            if (note) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(LeashShapes.card)
                        .background(c.bgRaised)
                        .border(1.dp, tint.copy(alpha = 0.3f), LeashShapes.card)
                        .padding(start = 5.dp, top = 10.dp, bottom = 10.dp, end = 14.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Box(Modifier.width(3.dp).height(24.dp).clip(LeashShapes.capsule).background(tint))
                    Box(Modifier.weight(1f)) { MarkdownView(text, onOpenFile = openFile) }
                }
            } else {
                MarkdownView(text, onOpenFile = openFile, modifier = Modifier.fillMaxWidth())
            }
        }
        if (work != null) {
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(LeashIcons.tool, null, Modifier.size(12.dp), tint = c.textTertiary)
                Text(work, style = Leash.type.caption, color = c.textTertiary)
            }
        }
    }
}

@Composable
private fun RelayBridgeCard(from: String?, to: String, badge: String, question: String, atMs: Long, board: TeamBoard) {
    val c = Leash.colors
    val left = from?.let { c.agentTint(it) } ?: c.accent
    val right = c.agentTint(to)
    val lineBrush = Brush.horizontalGradient(listOf(left, right))
    val bgBrush = Brush.horizontalGradient(listOf(left.copy(alpha = 0.07f), right.copy(alpha = 0.07f)))

    Column(
        Modifier
            .fillMaxWidth()
            .clip(LeashShapes.row)
            .background(bgBrush)
            .border(1.dp, Brush.horizontalGradient(listOf(left.copy(alpha = 0.35f), right.copy(alpha = 0.35f))), LeashShapes.row)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            if (from != null) {
                Box(Modifier.clip(CircleShape).background(left.copy(alpha = 0.14f)).padding(5.dp)) {
                    AgentIcon(from, size = 14.dp)
                }
                Box(Modifier.width(22.dp).height(1.5.dp).clip(LeashShapes.capsule).background(lineBrush))
                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(11.dp), tint = right)
            }
            Row(
                Modifier.clip(LeashShapes.capsule).background(right.copy(alpha = 0.14f)).padding(horizontal = 8.dp, vertical = 3.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                AgentIcon(to, size = 14.dp)
                Text(board.name(to), style = Leash.type.footnote.semibold(), color = c.textPrimary, maxLines = 1)
            }
            Text(badge, style = Leash.type.caption, color = c.textSecondary, maxLines = 1)
            Spacer(Modifier.weight(1f))
            Text(formatShortTime(atMs), style = Leash.type.caption2, color = c.textTertiary)
        }
        if (question.isNotEmpty()) {
            Text(question, style = Leash.type.subheadline, color = c.textPrimary)
        }
    }
}

@Composable
private fun WritingRow(from: String, board: TeamBoard, onStop: () -> Unit) {
    val c = Leash.colors
    val phase = rememberLivePhase(true)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        AgentIcon(from, size = 16.dp)
        Text(
            TeamStrings.writingNoteLine(board.name(from)),
            style = Leash.type.subheadline,
            color = c.textSecondary,
            modifier = Modifier.weight(1f).shimmer(true, phase),
        )
        LeashButton(TeamStrings.stop, onStop, style = ButtonStyle.Destructive, size = ButtonSize.Small)
    }
}

@Composable
private fun TeamWorkingCard(
    model: AppModel,
    team: TeamController,
    agent: String,
    name: String,
    sessionId: String?,
    onOpenLive: () -> Unit,
) {
    FollowLiveSession(model, team, sessionId, agent)
    val c = Leash.colors
    val store = sessionId?.let { model.existingStore(it) }
    val live = rememberLiveStepLine(store)
    val started = sessionId?.let { model.turnStartedAtMs(it) } ?: store?.turnStartedAtMs
    val now = rememberNowTick(started != null, 1_000L)
    val phase = rememberLivePhase(true)
    val tint = c.agentTint(agent)

    Column(
        Modifier
            .fillMaxWidth()
            .then(if (sessionId != null) Modifier.pressable(scale = PressScale.Row, onClick = onOpenLive) else Modifier)
            .teamCard()
            .border(1.dp, tint.copy(alpha = 0.3f), LeashShapes.card)
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            AgentIcon(agent, size = 16.dp)
            Text(TeamStrings.isWorking(name), style = Leash.type.subheadline.semibold(), color = c.textPrimary, modifier = Modifier.weight(1f).shimmer(true, phase))
            if (started != null) {
                Text(TeamStrings.elapsedTimer(started, now), style = Leash.type.monoSmall.tabular(), color = c.textTertiary)
            }
        }
        Row(
            Modifier.fillMaxWidth().clip(LeashShapes.inset).background(c.codeBg).padding(horizontal = 10.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (live != null) {
                Text("❯", style = Leash.type.mono.bold(), color = tint)
                Text(live, style = Leash.type.mono, color = c.codeInk, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, modifier = Modifier.weight(1f))
            } else {
                Spacer(Modifier.weight(1f))
            }
            if (sessionId != null) {
                Row(horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(TeamStrings.live, style = Leash.type.footnote.semibold(), color = c.accent)
                    Icon(LeashIcons.chevronRight, null, Modifier.size(14.dp), tint = c.accent)
                }
            }
        }
    }
}
