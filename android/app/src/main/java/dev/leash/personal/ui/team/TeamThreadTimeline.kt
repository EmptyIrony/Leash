package dev.leash.personal.ui.team

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamEntry
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.chat.FileChip
import dev.leash.personal.ui.chat.MessageMenu
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.components.EmptyState
import kotlinx.coroutines.flow.filter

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
    val rows = remember(thread.entries, thread.handoff, thread.running, thread.holder) { teamTimelineRows(thread) }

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
                is TeamTimelineRow.Entry -> TeamTimelineEntry(
                    row.entry,
                    board,
                    textMenu = { text, markdown, content -> MessageMenu(text, markdown = markdown) { content() } },
                    fileChip = { FileChip(it) },
                )
                is TeamTimelineRow.Writing -> TeamWritingRow(row.from, board, onCancelHandOver)
                is TeamTimelineRow.Working -> {
                    val sid = if (isSample) null else thread.sessions[row.holder]
                    LiveWorkingCard(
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

/** The holder at work: follows its session (unless a sample) and shows the live step and turn timer. */
@Composable
private fun LiveWorkingCard(
    model: AppModel,
    team: TeamController,
    agent: String,
    name: String,
    sessionId: String?,
    onOpenLive: () -> Unit,
) {
    FollowLiveSession(model, team, sessionId, agent)
    val store = sessionId?.let { model.existingStore(it) }
    val live = rememberLiveStepLine(store)
    val started = sessionId?.let { model.turnStartedAtMs(it) } ?: store?.turnStartedAtMs
    TeamWorkingCard(agent = agent, name = name, live = live, startedMs = started, canOpen = sessionId != null, onOpenLive = onOpenLive)
}
