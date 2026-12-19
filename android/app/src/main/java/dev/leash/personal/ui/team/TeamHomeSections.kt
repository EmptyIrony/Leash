package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.AddComment
import androidx.compose.material.icons.rounded.Badge
import androidx.compose.material.icons.rounded.FilterList
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.PlaylistAddCheck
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
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.Clock
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.text.linkText
import dev.leash.personal.text.problemText
import dev.leash.personal.text.res
import dev.leash.personal.ui.chat.MessageMenu
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.bold
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular

private fun matchesThread(t: TeamThread, board: TeamBoard, search: String): Boolean =
    search.isBlank() || t.title.contains(search, ignoreCase = true) ||
        (t.ref ?: "").contains(search, ignoreCase = true) ||
        t.step.contains(search, ignoreCase = true) ||
        board.name(t.holder).contains(search, ignoreCase = true)

/** Board tab content: pulse strip, Needs You section, and Active Threads list. */
@Composable
internal fun TeamBoardList(
    board: TeamBoard,
    model: AppModel,
    team: TeamController,
    state: AppState,
    isSample: Boolean,
    search: String,
    filterAgent: String?,
    needsYouCollapsed: Boolean,
    cardErrors: Map<String, String>,
    listState: LazyListState,
    topPadding: Dp,
    bottomPadding: Dp,
    onToggleFilter: (String) -> Unit,
    onClearFilter: () -> Unit,
    onToggleNeedsYou: () -> Unit,
    onOpenThread: (String) -> Unit,
    onOpenSession: (String) -> Unit,
    onHandOver: (TeamHandoverMode) -> Unit,
    onStopHandOver: (String) -> Unit,
    onDismissError: (String) -> Unit,
    onMarkDone: (TeamThread) -> Unit,
    onNewThread: (String?) -> Unit,
    onNewSchedule: (String) -> Unit,
    onEditRole: (TeamMember) -> Unit,
    onStanding: () -> Unit,
    onRequestRemoteFolder: (TeamApprovalFolderRequest) -> Unit,
) {
    val c = Leash.colors
    val now = Clock.now()
    val ordered = remember(board.threads, filterAgent, search, now / 60_000L) {
        board.open.filter { t ->
            (filterAgent == null || t.holder == filterAgent || filterAgent in t.participants) && matchesThread(t, board, search)
        }.sortedWith(
            compareByDescending<TeamThread> { it.approval != null || it.waiting || it.flag(now) != null }
                .thenByDescending { it.running }
                .thenByDescending { it.handoff != null }
                .thenByDescending { it.heldSinceMs },
        )
    }
    val showNeedsYou = board.needsYouCount > 0 && search.isBlank()

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = listState,
        contentPadding = PaddingValues(top = topPadding, bottom = bottomPadding),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        val failedConn = state.connection as? LinkState.Failed
        if (!isSample && failedConn != null) {
            item("conn-err") {
                val msg = res().linkText(failedConn)
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp).teamCard().padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(LeashIcons.warning, null, Modifier.size(16.dp), tint = c.danger)
                    Text(msg, style = Leash.type.footnote, color = c.danger)
                }
            }
        }
        // a board this version cannot read: drawn empty, and why
        val boardError = if (isSample) null else state.teamBoardError
        if (boardError != null) {
            item("board-err") {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp).teamCard().padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(LeashIcons.warning, null, Modifier.size(16.dp), tint = c.danger)
                    Text(res().problemText(boardError), style = Leash.type.footnote, color = c.danger)
                }
            }
        }

        if (board.members.isNotEmpty() && search.isBlank()) {
            item("pulse") {
                AgentPulseStrip(
                    board = board,
                    isSample = isSample,
                    filterAgent = filterAgent,
                    onToggleFilter = onToggleFilter,
                    onNewThread = { onNewThread(it) },
                    onNewSchedule = onNewSchedule,
                    onEditRole = onEditRole,
                    onStanding = onStanding,
                )
            }
        }

        if (showNeedsYou) {
            item("needs-header") {
                NeedsYouHeader(
                    count = board.needsYouCount,
                    collapsed = needsYouCollapsed,
                    onToggle = onToggleNeedsYou,
                    modifier = Modifier.padding(horizontal = 16.dp),
                )
            }
            if (!needsYouCollapsed) {
                items(board.prompts, key = { "prompt:${it.id}" }) { p ->
                    TeamPromptCard(
                        prompt = p,
                        board = board,
                        team = team,
                        onOpen = {
                            val promptThread = p.thread
                            val promptSession = p.sessionId
                            if (promptThread != null) onOpenThread(promptThread)
                            else if (promptSession != null) onOpenSession(promptSession)
                        },
                        modifier = Modifier.padding(horizontal = 16.dp),
                    )
                }
                items(board.approvals, key = { "approval:${it.id}" }) { t ->
                    TeamApprovalCard(
                        thread = t,
                        board = board,
                        team = team,
                        onRequestRemoteFolder = onRequestRemoteFolder,
                        textMenu = { text, markdown, content -> MessageMenu(text, markdown = markdown) { content() } },
                        onOpenThread = { onOpenThread(t.id) },
                        modifier = Modifier.padding(horizontal = 16.dp),
                    )
                }
                items(board.stopped, key = { "stopped:${it.id}" }) { t ->
                    TeamStoppedCard(t, board, onOpen = { onOpenThread(t.id) }, modifier = Modifier.padding(horizontal = 16.dp))
                }
                items(board.unassigned, key = { "unassigned:${it.id}" }) { t ->
                    TeamUnassignedCard(
                        thread = t,
                        board = board,
                        onOpen = { onOpenThread(t.id) },
                        onAssign = { to -> onHandOver(TeamHandoverMode.Assign(t.id, to)) },
                        modifier = Modifier.padding(horizontal = 16.dp),
                    )
                }
            }
        }

        if (ordered.isNotEmpty() || (search.isBlank() && filterAgent != null)) {
            item("threads-header") {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        filterAgent?.let { TeamStrings.threadsWith(board.name(it)) } ?: TeamStrings.activeThreads,
                        style = Leash.type.subheadline.semibold(),
                        color = c.textSecondary,
                    )
                    Text(
                        "${ordered.size}",
                        style = Leash.type.caption.semibold().tabular(),
                        color = c.textTertiary,
                        modifier = Modifier.clip(LeashShapes.capsule).background(c.bgSunken).padding(horizontal = 7.dp, vertical = 1.dp),
                    )
                    Spacer(Modifier.weight(1f))
                    if (filterAgent != null) {
                        LeashButton(TeamStrings.showAll, onClearFilter, style = ButtonStyle.Plain, size = ButtonSize.Small)
                    }
                }
            }
        }

        items(ordered, key = { "thread:${it.id}" }) { t ->
            TeamThreadCard(
                thread = t,
                board = board,
                isSample = isSample,
                liveLine = { fallback ->
                    t.holder?.let { h -> TeamCardLiveLine(model = model, team = team, sessionId = t.sessions[h], agent = h, fallback = fallback) }
                },
                actionError = cardErrors[t.id],
                onClick = { onOpenThread(t.id) },
                onHandOver = { to -> onHandOver(TeamHandoverMode.HandOver(t.id, to)) },
                onStopHandOver = { onStopHandOver(t.id) },
                onDismissError = { onDismissError(t.id) },
                onMarkDone = { onMarkDone(t) },
                onOpenSession = onOpenSession,
                onRestart = { holder -> onHandOver(TeamHandoverMode.Restart(t.id, holder)) },
                modifier = Modifier.padding(horizontal = 16.dp),
            )
        }

        if (ordered.isEmpty()) {
            item("empty-board") {
                if (search.isNotBlank()) {
                    EmptyState(icon = LeashIcons.search, title = TeamStrings.noSearchResults(search), modifier = Modifier.padding(top = 24.dp))
                } else if (filterAgent != null) {
                    Column(Modifier.fillMaxWidth().padding(top = 16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        EmptyState(icon = Icons.Rounded.FilterList, title = TeamStrings.noActiveThreads, message = TeamStrings.holdsNoOpenThread(board.name(filterAgent)))
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            LeashButton(TeamStrings.showAll, onClearFilter, style = ButtonStyle.Tinted)
                            LeashButton(TeamStrings.newThread, { onNewThread(filterAgent) }, enabled = isSample || state.isConnected)
                        }
                    }
                } else {
                    EmptyState(
                        icon = Icons.Rounded.Groups,
                        title = TeamStrings.noActiveThreads,
                        message = TeamStrings.startThreadHint,
                        actionLabel = if (isSample || state.isConnected) TeamStrings.newThread else null,
                        onAction = { onNewThread(null) },
                        modifier = Modifier.padding(top = 24.dp),
                    )
                }
            }
        }
    }
}

/** Done tab content: completed threads today with Reopen action & swipe. */
@Composable
internal fun TeamDoneList(
    board: TeamBoard,
    search: String,
    cardErrors: Map<String, String>,
    listState: LazyListState,
    topPadding: Dp,
    bottomPadding: Dp,
    onOpenThread: (String) -> Unit,
    onReopen: (TeamThread) -> Unit,
) {
    val done = remember(board.done, search) { board.done.filter { matchesThread(it, board, search) } }
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = listState,
        contentPadding = PaddingValues(top = topPadding, bottom = bottomPadding),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        items(done, key = { "done:${it.id}" }) { t ->
            DoneThreadRow(
                thread = t,
                board = board,
                error = cardErrors[t.id],
                onOpen = { onOpenThread(t.id) },
                onReopen = { onReopen(t) },
                modifier = Modifier.padding(horizontal = 16.dp),
            )
        }
        if (done.isEmpty()) {
            item("empty-done") {
                if (search.isNotBlank()) {
                    EmptyState(icon = LeashIcons.search, title = TeamStrings.noSearchResults(search), modifier = Modifier.padding(top = 24.dp))
                } else {
                    EmptyState(
                        icon = LeashIcons.done,
                        title = if (board.doneToday > 0) TeamStrings.doneToday(board.doneToday) else TeamStrings.nothingDoneYet,
                        message = TeamStrings.doneEmptyDesc,
                        modifier = Modifier.padding(top = 24.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun AgentPulseStrip(
    board: TeamBoard,
    isSample: Boolean,
    filterAgent: String?,
    onToggleFilter: (String) -> Unit,
    onNewThread: (String) -> Unit,
    onNewSchedule: (String) -> Unit,
    onEditRole: (TeamMember) -> Unit,
    onStanding: () -> Unit,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    Row(
        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        for (m in board.members) {
            val presence = board.presence(m.id)
            val selected = filterAgent == m.id
            val lane = board.lane(m.id).size
            var menuOpen by remember(m.id) { mutableStateOf(false) }
            Box {
                Row(
                    Modifier
                        .widthIn(min = 112.dp)
                        .heightIn(min = 54.dp)
                        .pressable(onLongClick = { menuOpen = true }) { haptics.touch(Haptic.Selection); onToggleFilter(m.id) }
                        .clip(LeashShapes.row)
                        .background(c.bgRaised)
                        .then(if (selected) Modifier.background(c.accent.copy(alpha = 0.10f)) else Modifier)
                        .border(if (selected) 1.5.dp else 1.dp, if (selected) c.accent.copy(alpha = 0.75f) else c.hairline, LeashShapes.row)
                        .padding(start = 10.dp, end = 14.dp, top = 8.dp, bottom = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier.size(32.dp).clip(CircleShape).background(c.bgSunken).border(1.5.dp, TeamPresenceStyle.ring(presence), CircleShape),
                        contentAlignment = Alignment.Center,
                    ) { AgentIcon(m.id, size = 18.dp) }
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(m.name, style = Leash.type.subheadline.semibold(), color = c.textPrimary, maxLines = 1)
                            if (m.isRemote) Icon(LeashIcons.server, null, Modifier.size(11.dp), tint = c.textTertiary)
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.size(5.5.dp).clip(CircleShape).background(TeamPresenceStyle.tint(presence)))
                            val suffix = if (lane > 0) " · $lane" else ""
                            Text(TeamPresenceStyle.label(presence) + suffix, style = Leash.type.caption.tabular(), color = c.textSecondary, maxLines = 1)
                        }
                    }
                }
                LeashMenu(menuOpen, { menuOpen = false }) {
                    LeashMenuItem(TeamStrings.newThreadWith(m.name), { menuOpen = false; onNewThread(m.id) }, icon = Icons.Rounded.AddComment)
                    LeashMenuItem(TeamStrings.newScheduleFor(m.name), { menuOpen = false; onNewSchedule(m.id) }, icon = LeashIcons.queued)
                    LeashMenuItem(TeamStrings.editRoleEllipsis, { menuOpen = false; onEditRole(m) }, icon = Icons.Rounded.Badge)
                    if (!isSample) {
                        LeashMenuItem(TeamStrings.standingInstructionsEllipsis, { menuOpen = false; onStanding() }, icon = Icons.Rounded.PlaylistAddCheck)
                    }
                }
            }
        }
    }
}

@Composable
private fun NeedsYouHeader(count: Int, collapsed: Boolean, onToggle: () -> Unit, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    Row(
        modifier.fillMaxWidth().heightIn(min = 44.dp).pressable(scale = PressScale.Text) { haptics.touch(Haptic.Selection); onToggle() },
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(LeashIcons.needsYou, null, Modifier.size(16.dp), tint = c.attention)
        Text(TeamStrings.needsYou, style = Leash.type.subheadline.semibold(), color = c.textPrimary)
        Text(
            "$count",
            style = Leash.type.caption.bold().tabular(),
            color = c.onAccent,
            modifier = Modifier.clip(LeashShapes.capsule).background(c.attention).padding(horizontal = 7.dp, vertical = 1.dp),
        )
        Spacer(Modifier.weight(1f))
        Icon(LeashIcons.chevronDown, null, Modifier.size(16.dp).rotate(if (collapsed) -90f else 0f), tint = c.textSecondary)
    }
}

@Composable
private fun DoneThreadRow(
    thread: TeamThread,
    board: TeamBoard,
    error: String?,
    onOpen: () -> Unit,
    onReopen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val currentReopen by rememberUpdatedState(onReopen)
    val swipeState = rememberSwipeToDismissBoxState()
    LaunchedEffect(swipeState.currentValue) {
        if (swipeState.currentValue == SwipeToDismissBoxValue.EndToStart) {
            currentReopen()
            swipeState.reset()
        }
    }
    SwipeToDismissBox(
        state = swipeState,
        modifier = modifier,
        enableDismissFromStartToEnd = false,
        enableDismissFromEndToStart = true,
        backgroundContent = {
            if (swipeState.dismissDirection == SwipeToDismissBoxValue.EndToStart) {
                Box(Modifier.fillMaxSize().clip(LeashShapes.card).background(c.accent).padding(horizontal = 20.dp), contentAlignment = Alignment.CenterEnd) {
                    Icon(Icons.AutoMirrored.Rounded.Undo, null, Modifier.size(20.dp), tint = c.onAccent)
                }
            }
        },
    ) {
        Row(
            Modifier.fillMaxWidth().pressable(scale = PressScale.Row, onClick = onOpen).teamCard().padding(14.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    thread.ref?.let { Text(it, style = Leash.type.caption.semibold().tabular(), color = c.textSecondary) }
                    Text(thread.title, style = Leash.type.body.semibold(), color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                TeamRelayChain(thread = thread, board = board, compact = true)
                error?.let { TeamFormError(it) }
            }
            LeashButton(TeamStrings.reopen, onReopen, style = ButtonStyle.Tinted, size = ButtonSize.Small)
        }
    }
}
