package dev.leash.personal.ui.team

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.PlaylistAddCheck
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamScheduleEditor
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.components.color
import dev.leash.personal.ui.components.connectionStatus
import dev.leash.personal.ui.design.GlassScope
import dev.leash.personal.ui.design.GlassSource
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.SpaceBackground
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.softBottomEdge
import dev.leash.personal.ui.design.components.BottomActions
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.GlassCircleButton
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashDialog
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LeashRefreshBox
import dev.leash.personal.ui.design.components.SearchField
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.components.TopBar
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import dev.leash.personal.text.res
import dev.leash.personal.text.errorText

enum class TeamSegment { Board, Schedules, Done }

private data class TeamUndoItem(val id: String, val title: String, val token: UUID = UUID.randomUUID())
private data class NewThreadRequest(val agent: String? = null)

/**
 * The Team tab: Board / Schedules / Done under a stable top bar.
 * Mirrors `ios/Leash/Views/Team/IOSTeamHomeView.swift`.
 */
@Composable
fun TeamHomeScreen(
    model: AppModel,
    team: TeamController,
    onOpenThread: (String) -> Unit,
    onOpenSession: (String) -> Unit,
    onSettings: () -> Unit,
    inTabBar: Boolean = false,
    onSearchOpenChange: (Boolean) -> Unit = {},
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val sample by team.sampleState.collectAsStateWithLifecycle()
    val board = remember(state, sample) { team.board(state, sample) }
    val isSample = team.isSample(state)
    val boardReady = state.teamSupported || state.teamSampleBoard
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()
    val reduced = LocalReduceMotion.current

    DisposableEffect(team) {
        team.appeared()
        onDispose { team.disappeared() }
    }

    var segment by rememberSaveable { mutableStateOf(TeamSegment.Board) }
    var search by rememberSaveable { mutableStateOf("") }
    var searchOpen by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(searchOpen) { onSearchOpenChange(searchOpen) }
    DisposableEffect(Unit) { onDispose { onSearchOpenChange(false) } }
    var filterAgent by rememberSaveable { mutableStateOf<String?>(null) }
    var needsYouCollapsed by rememberSaveable { mutableStateOf(false) }
    var refreshing by remember { mutableStateOf(false) }

    var moreMenu by remember { mutableStateOf(false) }
    var autoLimitMenu by remember { mutableStateOf(false) }
    var menuError by remember { mutableStateOf<String?>(null) }

    var handOver by remember { mutableStateOf<TeamHandoverMode?>(null) }
    var newThread by remember { mutableStateOf<NewThreadRequest?>(null) }
    var scheduleEditor by remember { mutableStateOf<TeamScheduleEditor?>(null) }
    var showStanding by remember { mutableStateOf(false) }
    var roleFor by remember { mutableStateOf<TeamMember?>(null) }
    var approvalFolder by remember { mutableStateOf<TeamApprovalFolderRequest?>(null) }
    var confirmDone by remember { mutableStateOf<TeamThread?>(null) }
    var undo by remember { mutableStateOf<TeamUndoItem?>(null) }
    val cardErrors = remember { mutableStateMapOf<String, String>() }

    fun act(id: String, work: suspend () -> Unit) {
        cardErrors.remove(id)
        scope.launch {
            try {
                work()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                cardErrors[id] = words.errorText(e)
                haptics.touch(Haptic.Error)
            }
        }
    }

    fun finish(t: TeamThread, undoable: Boolean) {
        cardErrors.remove(t.id)
        val id = t.id
        val title = t.label
        scope.launch {
            try {
                team.markDone(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                cardErrors[id] = words.errorText(e)
                haptics.touch(Haptic.Error)
                return@launch
            }
            haptics.touch(Haptic.Success)
            if (!undoable) return@launch
            val item = TeamUndoItem(id, title)
            undo = item
            delay(model.queueUndoWindowMs)
            if (undo == item) undo = null
        }
    }

    fun markDone(t: TeamThread) {
        if (t.running || t.handoff != null) confirmDone = t else finish(t, undoable = true)
    }

    val summary = when (segment) {
        TeamSegment.Schedules -> if (board.schedules.isEmpty()) null else TeamStrings.scheduledCount(board.schedules.size)
        TeamSegment.Done -> if (board.doneToday == 0) null else TeamStrings.doneToday(board.doneToday)
        TeamSegment.Board -> buildList {
            val working = board.open.count { it.running }
            if (working > 0) add(TeamStrings.runningCount(working))
            add(TeamStrings.threadsCount(board.open.size))
            if (isSample) add(TeamStrings.sample)
        }.joinToString(" · ")
    }

    val statusTop = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val navBottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    var headerPx by remember { mutableIntStateOf(0) }
    val contentTop = if (headerPx > 0) with(LocalDensity.current) { headerPx.toDp() } + 6.dp else statusTop + if (boardReady) 124.dp else 64.dp
    val contentBottom = navBottom + 96.dp
    val boardListState = rememberLazyListState()
    val doneListState = rememberLazyListState()
    val scrolled by remember(segment) {
        derivedStateOf {
            when (segment) {
                TeamSegment.Board -> boardListState.firstVisibleItemIndex > 0 || boardListState.firstVisibleItemScrollOffset > 0
                TeamSegment.Done -> doneListState.firstVisibleItemIndex > 0 || doneListState.firstVisibleItemScrollOffset > 0
                TeamSegment.Schedules -> true
            }
        }
    }

    GlassScope(Modifier.fillMaxSize()) {
        LeashRefreshBox(
            refreshing = refreshing,
            onRefresh = {
                scope.launch {
                    refreshing = true
                    try { team.refreshBoard() } finally { refreshing = false }
                }
            },
            modifier = Modifier.fillMaxSize(),
            indicatorTop = contentTop,
        ) {
            GlassSource(Modifier.fillMaxSize()) {
                SpaceBackground()
                if (!boardReady) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        EmptyState(icon = Icons.Rounded.Groups, title = TeamStrings.connecting, message = TeamStrings.connectingDesc)
                    }
                } else {
                    when (segment) {
                        TeamSegment.Board -> TeamBoardList(
                            board = board,
                            model = model,
                            team = team,
                            state = state,
                            isSample = isSample,
                            search = search,
                            filterAgent = filterAgent,
                            needsYouCollapsed = needsYouCollapsed,
                            cardErrors = cardErrors,
                            listState = boardListState,
                            topPadding = contentTop,
                            bottomPadding = contentBottom,
                            onToggleFilter = { id -> filterAgent = if (filterAgent == id) null else id },
                            onClearFilter = { filterAgent = null },
                            onToggleNeedsYou = { needsYouCollapsed = !needsYouCollapsed },
                            onOpenThread = onOpenThread,
                            onOpenSession = onOpenSession,
                            onHandOver = { handOver = it },
                            onStopHandOver = { id -> act(id) { team.cancelHandOver(id) } },
                            onDismissError = { cardErrors.remove(it) },
                            onMarkDone = ::markDone,
                            onNewThread = { newThread = NewThreadRequest(it) },
                            onNewSchedule = { scheduleEditor = TeamScheduleEditor.New(it) },
                            onEditRole = { roleFor = it },
                            onStanding = { showStanding = true },
                            onRequestRemoteFolder = { approvalFolder = it },
                        )
                        TeamSegment.Schedules -> TeamSchedulesList(
                            board = board,
                            team = team,
                            search = search,
                            onEdit = { scheduleEditor = it },
                            onOpenThread = onOpenThread,
                            topPadding = contentTop,
                            bottomPadding = contentBottom,
                        )
                        TeamSegment.Done -> TeamDoneList(
                            board = board,
                            search = search,
                            cardErrors = cardErrors,
                            listState = doneListState,
                            topPadding = contentTop,
                            bottomPadding = contentBottom,
                            onOpenThread = onOpenThread,
                            onReopen = { t -> haptics.touch(Haptic.Selection); act(t.id) { team.reopen(t.id) } },
                        )
                    }
                }
            }
        }

        Column(Modifier.align(Alignment.TopCenter).fillMaxWidth().onSizeChanged { headerPx = it.height }) {
            TopBar(
                title = TeamStrings.team,
                subtitle = summary,
                edgeVisible = scrolled || boardReady,
                navigation = {
                    val st = if (state.isConfigured) connectionStatus(state) else null
                    GlassCircleButton(
                        LeashIcons.server,
                        TeamStrings.more,
                        onSettings,
                        badge = st?.let { s -> { Box(Modifier.padding(4.dp).size(9.dp).clip(CircleShape).background(s.kind.color())) } },
                    )
                },
                actions = {
                    Box {
                        GlassCircleButton(LeashIcons.more, TeamStrings.more, { moreMenu = true })
                        LeashMenu(moreMenu, { moreMenu = false }) {
                            if (!isSample) {
                                LeashMenuItem(
                                    TeamStrings.autoHandOvers,
                                    { moreMenu = false; autoLimitMenu = true },
                                    icon = Icons.Rounded.Repeat,
                                    supporting = if (board.autoLimit == 0) TeamStrings.askEveryTime else TeamStrings.upToInARow(board.autoLimit),
                                )
                                LeashMenuItem(TeamStrings.standingInstructionsEllipsis, { moreMenu = false; showStanding = true }, icon = Icons.Rounded.PlaylistAddCheck)
                            }
                            LeashMenuItem(TeamStrings.newScheduleEllipsis, { moreMenu = false; scheduleEditor = TeamScheduleEditor.New(filterAgent) }, icon = LeashIcons.queued)
                            if (isSample) {
                                LeashMenuDivider()
                                LeashMenuItem(TeamStrings.replaySample, { moreMenu = false; team.replaySample() }, icon = LeashIcons.replay)
                            }
                            menuError?.let { err ->
                                LeashMenuDivider()
                                Text(err, style = Leash.type.footnote, color = c.danger, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
                            }
                        }
                        LeashMenu(autoLimitMenu, { autoLimitMenu = false }) {
                            for (n in listOf(0, 3, 6, 10, 20)) {
                                LeashMenuItem(
                                    text = if (n == 0) TeamStrings.askEveryTime else TeamStrings.upToInARow(n),
                                    onClick = {
                                        autoLimitMenu = false
                                        menuError = null
                                        scope.launch {
                                            try { team.setAutoLimit(n) }
                                            catch (e: CancellationException) { throw e }
                                            catch (e: Exception) { menuError = words.errorText(e); haptics.touch(Haptic.Error) }
                                        }
                                    },
                                    checkable = true,
                                    checked = board.autoLimit == n,
                                )
                            }
                        }
                    }
                    GlassCircleButton(
                        icon = LeashIcons.plus,
                        contentDescription = if (segment == TeamSegment.Schedules) TeamStrings.newSchedule else TeamStrings.newThread,
                        onClick = {
                            if (segment == TeamSegment.Schedules) scheduleEditor = TeamScheduleEditor.New(filterAgent)
                            else newThread = NewThreadRequest(filterAgent)
                        },
                        tint = if (isSample || state.isConnected) c.accentControl else c.textTertiary,
                        enabled = isSample || state.isConnected,
                    )
                },
            )
            if (boardReady) {
                SegmentedControl(
                    options = listOf(TeamStrings.board, TeamStrings.schedules, TeamStrings.done),
                    selected = segment.ordinal,
                    onSelect = { segment = TeamSegment.entries[it] },
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 8.dp),
                )
            }
        }

        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(navBottom + 80.dp).softBottomEdge(blur = true))

        AnimatedVisibility(
            visible = undo != null,
            modifier = Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = if (inTabBar) 80.dp else 72.dp, start = 16.dp, end = 16.dp),
            enter = Motion.popEnter(reduced),
            exit = Motion.popExit(reduced),
        ) {
            undo?.let { u ->
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 50.dp).glass(LeashShapes.capsule, blur = true).padding(start = 16.dp, end = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(LeashIcons.doneFilled, null, Modifier.size(18.dp), tint = c.success)
                    Text(TeamStrings.markedDoneToast(u.title), style = Leash.type.subheadline, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    LeashButton(TeamStrings.undo, {
                        haptics.touch(Haptic.Selection)
                        undo = null
                        act(u.id) { team.reopen(u.id) }
                    }, style = ButtonStyle.Plain, size = ButtonSize.Small)
                }
            }
        }

        if (boardReady) {
            AnimatedVisibility(visible = !searchOpen, modifier = Modifier.align(Alignment.BottomCenter), enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced)) {
                BottomActions(
                    start = if (inTabBar) null else ({ GlassCircleButton(LeashIcons.search, TeamStrings.search, { searchOpen = true }, size = 52.dp) }),
                    end = if (inTabBar) ({ GlassCircleButton(LeashIcons.search, TeamStrings.search, { searchOpen = true }, size = 52.dp) }) else null,
                )
            }
            AnimatedVisibility(visible = searchOpen, modifier = Modifier.align(Alignment.BottomCenter), enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced)) {
                Row(
                    Modifier.fillMaxWidth().navigationBarsPadding().imePadding().padding(horizontal = 16.dp, vertical = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SearchField(search, { search = it }, TeamStrings.searchThreads, TeamStrings.clear, Modifier.weight(1f))
                    GlassCircleButton(LeashIcons.close, TeamStrings.closeSearch, { searchOpen = false; search = "" }, size = 48.dp)
                }
            }
        }
    }

    handOver?.let { mode ->
        TeamHandoverSheet(model = model, team = team, mode = mode, onDismiss = { handOver = null }, onDone = { tid -> if (mode is TeamHandoverMode.Escalate) onOpenThread(tid) })
    }
    newThread?.let { req ->
        TeamNewThreadSheet(model = model, team = team, members = board.members, initialAgent = req.agent, onDismiss = { newThread = null }, onCreated = { tid -> newThread = null; onOpenThread(tid) })
    }
    scheduleEditor?.let { ed ->
        TeamScheduleSheet(model = model, team = team, editor = ed, members = board.members, onDismiss = { scheduleEditor = null })
    }
    if (showStanding) {
        TeamStandingSheet(team = team, members = board.members, standing = board.standing, onDismiss = { showStanding = false })
    }
    roleFor?.let { m ->
        TeamRoleSheet(team = team, state = state, member = m, onDismiss = { roleFor = null })
    }
    approvalFolder?.let { req ->
        TeamRemoteFolderSheet(model = model, team = team, member = req.member, confirmTitle = TeamStrings.approve, onDismiss = { approvalFolder = null }) { folder ->
            team.approve(req.threadId, to = req.overrideTarget, folder = folder)
        }
    }
    confirmDone?.let { t ->
        LeashDialog(
            onDismiss = { confirmDone = null },
            title = TeamStrings.stillWorkingTitle(board.name(t.holder)),
            message = TeamStrings.stillWorkingMessage,
            confirmLabel = TeamStrings.markAsDoneAnyway,
            onConfirm = { confirmDone = null; finish(t, undoable = false) },
            dismissLabel = TeamStrings.cancel,
        )
    }
}
