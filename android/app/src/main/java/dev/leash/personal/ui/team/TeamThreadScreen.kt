package dev.leash.personal.ui.team

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.AddComment
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.design.GlassScope
import dev.leash.personal.ui.design.GlassSource
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.SpaceBackground
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.components.BackButton
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.GlassCircleButton
import dev.leash.personal.ui.design.components.LeashDialog
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.ScrollToBottomButton
import dev.leash.personal.ui.design.components.TopBar
import dev.leash.personal.ui.files.ProvideFiles
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import dev.leash.personal.text.res
import dev.leash.personal.text.errorText

sealed interface TeamThreadContentMode {
    data object Timeline : TeamThreadContentMode
    data class Session(val agent: String, val sessionId: String) : TeamThreadContentMode
}

/**
 * Team thread detail screen: horizontal baton strip (tap participant chip to toggle embedded
 * live session view vs merged timeline), overflow actions, and bottom composer dock.
 * Mirrors `ios/Leash/Views/Team/IOSTeamThreadView.swift`.
 */
@Composable
fun TeamThreadScreen(
    model: AppModel,
    team: TeamController,
    threadId: String,
    onBack: () -> Unit,
    onOpenSession: (String) -> Unit,
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val sample by team.sampleState.collectAsStateWithLifecycle()
    val board = remember(state, sample) { team.board(state, sample) }
    val thread = remember(board, threadId) { board.thread(threadId) }
    val isSample = team.isSample(state)
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()
    val reduced = LocalReduceMotion.current

    DisposableEffect(team) {
        team.appeared()
        onDispose { team.disappeared() }
    }

    var mode by remember(threadId) { mutableStateOf<TeamThreadContentMode>(TeamThreadContentMode.Timeline) }
    val composer = remember(threadId) { TeamComposerState() }
    var sheet by remember(threadId) { mutableStateOf<TeamHandoverMode?>(null) }
    var confirmDone by remember(threadId) { mutableStateOf(false) }
    var actionError by remember(threadId) { mutableStateOf<String?>(null) }
    var moreMenu by remember(threadId) { mutableStateOf(false) }
    var earlierMenu by remember(threadId) { mutableStateOf(false) }
    var pinned by remember(threadId) { mutableStateOf(true) }
    var dockPx by remember(threadId) { mutableIntStateOf(0) }
    val dockHeight = with(LocalDensity.current) { dockPx.toDp() }
    val timelineState = rememberLazyListState()

    LaunchedEffect(thread?.holder) {
        val t = thread ?: return@LaunchedEffect
        val cur = mode
        if (cur is TeamThreadContentMode.Session && cur.agent != t.holder) {
            val h = t.holder
            val sid = h?.let { t.sessions[it] }
            if (h != null && sid != null) mode = TeamThreadContentMode.Session(h, sid)
        }
    }

    fun act(work: suspend () -> Unit) {
        actionError = null
        scope.launch {
            try {
                work()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                actionError = words.errorText(e)
                haptics.touch(Haptic.Error)
            }
        }
    }

    fun liveTarget(t: TeamThread): Pair<String, String>? {
        val cur = mode
        if (cur is TeamThreadContentMode.Session) return cur.agent to cur.sessionId
        val h = t.holder
        if (h != null) t.sessions[h]?.let { return h to it }
        val last = t.participants.lastOrNull { t.sessions[it] != null }
        if (last != null) t.sessions[last]?.let { return last to it }
        return null
    }

    val statusTop = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    var headerPx by remember { mutableIntStateOf(0) }
    val topHeaderPad = if (headerPx > 0) with(LocalDensity.current) { headerPx.toDp() } + 8.dp else statusTop + 148.dp

    if (thread == null) {
        GlassScope(Modifier.fillMaxSize()) {
            GlassSource(Modifier.fillMaxSize()) {
                SpaceBackground(stars = false)
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    EmptyState(icon = LeashIcons.question, title = TeamStrings.threadNotFound, message = TeamStrings.threadNotFoundDesc)
                }
            }
            TopBar(title = TeamStrings.team, navigation = { BackButton(TeamStrings.back, onBack) })
        }
        return
    }

    val handoff = thread.handoff
    val subtitle = when {
        thread.merged -> TeamStrings.markedAsDone
        handoff is TeamHandoff.Writing -> TeamStrings.writingNoteCard(board.name(handoff.from))
        thread.holder == null -> TeamStrings.unassigned
        thread.running -> TeamStrings.isWorking(board.name(thread.holder))
        else -> TeamStrings.heldBy(board.name(thread.holder))
    }
    val watching = mode is TeamThreadContentMode.Session
    val live = liveTarget(thread)
    val fileAgent = thread.holder ?: thread.usual ?: "agy"
    val fileSessionId = thread.holder?.let { thread.sessions[it] }

    ProvideFiles(model, fileAgent, fileSessionId) {
        GlassScope(Modifier.fillMaxSize()) {
            GlassSource(Modifier.fillMaxSize()) {
                SpaceBackground(stars = false)
                when (val cur = mode) {
                    TeamThreadContentMode.Timeline -> TeamThreadTimeline(
                        thread = thread,
                        board = board,
                        model = model,
                        team = team,
                        isSample = isSample,
                        listState = timelineState,
                        pinned = pinned,
                        onPinnedChange = { pinned = it },
                        onCancelHandOver = { act { team.cancelHandOver(thread.id) } },
                        onOpenLive = { a, sid -> mode = TeamThreadContentMode.Session(a, sid) },
                        topPadding = topHeaderPad,
                        bottomPadding = dockHeight + 24.dp,
                    )
                    is TeamThreadContentMode.Session -> TeamEmbeddedSessionView(
                        model = model,
                        sessionId = cur.sessionId,
                        agent = cur.agent,
                        topPadding = topHeaderPad,
                        onBackToTimeline = { mode = TeamThreadContentMode.Timeline },
                        onOpenStandalone = { onOpenSession(cur.sessionId) },
                    )
                }
            }

            Column(Modifier.align(Alignment.TopCenter).fillMaxWidth().onSizeChanged { headerPx = it.height }) {
                TopBar(
                    title = thread.label,
                    subtitle = subtitle,
                    edgeVisible = true,
                    navigation = { BackButton(TeamStrings.back, onBack) },
                    actions = {
                        if (live != null && !isSample) {
                            GlassCircleButton(
                                icon = if (watching) LeashIcons.note else LeashIcons.terminal,
                                contentDescription = if (watching) TeamStrings.timeline else TeamStrings.live,
                                onClick = {
                                    haptics.touch(Haptic.Selection)
                                    mode = if (watching) TeamThreadContentMode.Timeline else TeamThreadContentMode.Session(live.first, live.second)
                                },
                                tint = if (watching) c.accent else c.textPrimary,
                            )
                        }
                        Box {
                            GlassCircleButton(LeashIcons.more, TeamStrings.more, { moreMenu = true })
                            val earlier = remember(thread.participants, thread.earlier) {
                                thread.participants.flatMap { p ->
                                    thread.earlier[p].orEmpty().mapIndexed { idx, sid -> Triple(p, idx + 1, sid) }
                                }
                            }
                            LeashMenu(moreMenu, { moreMenu = false }) {
                                if (thread.handoff != null) {
                                    LeashMenuItem(TeamStrings.stopHandOver, { moreMenu = false; act { team.cancelHandOver(thread.id) } }, icon = LeashIcons.stopped, destructive = true)
                                }
                                if (!thread.merged && thread.handoff == null && board.members.any { it.id != thread.holder }) {
                                    LeashMenuItem(
                                        TeamStrings.handOverEllipsis,
                                        {
                                            moreMenu = false
                                            sheet = if (thread.holder == null) TeamHandoverMode.Assign(thread.id, thread.usual)
                                            else TeamHandoverMode.HandOver(thread.id, null)
                                        },
                                        icon = Icons.Rounded.SwapHoriz,
                                    )
                                }
                                val holder = thread.holder
                                if (!thread.merged && holder != null && thread.handoff == null && (thread.sessions[holder] != null || isSample)) {
                                    LeashMenuItem(TeamStrings.continueInNewConv, { moreMenu = false; sheet = TeamHandoverMode.Restart(thread.id, holder) }, icon = Icons.Rounded.AddComment)
                                }
                                if (thread.merged) {
                                    LeashMenuItem(TeamStrings.reopen, { moreMenu = false; act { team.reopen(thread.id) } }, icon = Icons.AutoMirrored.Rounded.Undo)
                                } else {
                                    LeashMenuItem(TeamStrings.markAsDone, {
                                        moreMenu = false
                                        if (thread.running || thread.handoff != null) confirmDone = true
                                        else act { team.markDone(thread.id); haptics.touch(Haptic.Success) }
                                    }, icon = LeashIcons.done)
                                }
                                val sid = holder?.let { thread.sessions[it] }
                                if (sid != null) {
                                    LeashMenuDivider()
                                    LeashMenuItem(TeamStrings.openStandaloneChat, { moreMenu = false; onOpenSession(sid) }, icon = LeashIcons.openExternal)
                                }
                                if (earlier.isNotEmpty()) {
                                    LeashMenuItem(TeamStrings.earlierConversations, { moreMenu = false; earlierMenu = true }, icon = Icons.Rounded.History)
                                }
                            }
                            LeashMenu(earlierMenu, { earlierMenu = false }) {
                                earlier.forEach { (agentId, num, sid) ->
                                    LeashMenuItem(TeamStrings.earlierConvItem(board.name(agentId), num), { earlierMenu = false; onOpenSession(sid) }, icon = LeashIcons.openExternal)
                                }
                            }
                        }
                    },
                )

                BatonStrip(
                    thread = thread,
                    board = board,
                    mode = mode,
                    isSample = isSample,
                    onSelectSession = { a, sid ->
                        val same = mode is TeamThreadContentMode.Session && (mode as TeamThreadContentMode.Session).agent == a
                        mode = if (same) TeamThreadContentMode.Timeline else TeamThreadContentMode.Session(a, sid)
                    },
                    onOpenSession = onOpenSession,
                    onBeginHandOver = { targetAgent ->
                        mode = TeamThreadContentMode.Timeline
                        composer.beginHandOver(targetAgent, thread, board)
                    },
                )
            }

            if (mode is TeamThreadContentMode.Timeline) {
                AnimatedVisibility(
                    visible = !pinned && timelineState.canScrollForward,
                    modifier = Modifier.align(Alignment.BottomEnd).padding(end = 16.dp, bottom = dockHeight + 10.dp),
                    enter = Motion.popEnter(reduced),
                    exit = Motion.popExit(reduced),
                ) {
                    ScrollToBottomButton(
                        contentDescription = TeamStrings.timeline,
                        onClick = {
                            haptics.touch(Haptic.Light)
                            pinned = true
                            scope.launch { timelineState.animateScrollToItem(thread.entries.size.coerceAtLeast(0)) }
                        },
                        running = thread.running,
                    )
                }

                TeamThreadDock(
                    model = model,
                    team = team,
                    thread = thread,
                    board = board,
                    composer = composer,
                    actionError = actionError,
                    onDismissActionError = { actionError = null },
                    onOpenSessionMode = { a, sid -> mode = TeamThreadContentMode.Session(a, sid) },
                    onReopen = { act { team.reopen(thread.id); haptics.touch(Haptic.Selection) } },
                    onSent = { pinned = true },
                    onHeightChanged = { dockPx = it },
                    modifier = Modifier.align(Alignment.BottomCenter),
                )
            }
        }
    }

    sheet?.let { m -> TeamHandoverSheet(model = model, team = team, mode = m, onDismiss = { sheet = null }) }
    if (confirmDone) {
        LeashDialog(
            onDismiss = { confirmDone = false },
            title = TeamStrings.stillWorkingTitle(board.name(thread.holder)),
            message = TeamStrings.stillWorkingMessage,
            confirmLabel = TeamStrings.markAsDoneAnyway,
            onConfirm = { confirmDone = false; act { team.markDone(thread.id) } },
            dismissLabel = TeamStrings.cancel,
        )
    }
}
