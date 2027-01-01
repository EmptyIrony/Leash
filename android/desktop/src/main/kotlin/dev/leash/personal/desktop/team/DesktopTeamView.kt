package dev.leash.personal.desktop.team

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddComment
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamScheduleEditor
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.TeamNewRequest
import dev.leash.personal.desktop.app.TeamTab
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.team_desk_done_empty_desc
import dev.leash.personal.desktop.res.team_desk_done_restart_bridge
import dev.leash.personal.desktop.res.team_desk_done_today_count
import dev.leash.personal.desktop.res.team_desk_done_today_title
import dev.leash.personal.desktop.res.team_desk_new_help
import dev.leash.personal.desktop.res.team_desk_new_thread_ellipsis
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToolbarItems
import dev.leash.personal.desktop.ui.FirstFit
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.SpaceBackground
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.team.TeamRelayChain
import dev.leash.personal.ui.team.TeamStrings
import org.jetbrains.compose.resources.stringResource

/**
 * The Team workspace (ios LeashMac TeamView): Board / Schedules / Done tabs in the toolbar with the New Thread split button
 * (new schedule, automatic hand-over limit, standing instructions); a selected thread replaces the board with its thread view.
 */
@Composable
fun DesktopTeamView() {
    val shell = LocalDesktopShell.current
    val nav = shell.navigation
    val team = shell.team
    val state by shell.model.state.collectAsState()
    val sample by team.sampleState.collectAsState()
    val board = remember(state, sample) { team.board(state, sample) }
    val isSample = team.isSample(state)
    val ui = shell.teamUi
    val errorText = LocalErrorText.current
    val density = LocalDensity.current
    val threadId = nav.selectedThreadId
    val showingThread = threadId != null && nav.teamTab != TeamTab.Schedules

    DisposableEffect(team) {
        team.appeared()
        onDispose { team.disappeared() }
    }
    // File > New Thread… / New Schedule…
    LaunchedEffect(nav.teamNew) {
        when (nav.teamNew) {
            TeamNewRequest.Thread -> ui.openNewThread(null)
            TeamNewRequest.Schedule -> ui.scheduleEditor = TeamScheduleEditor.New(null)
            null -> return@LaunchedEffect
        }
        nav.teamNew = null
    }

    Box(Modifier.fillMaxSize().onSizeChanged { with(density) { ui.boardWidth = it.width.toDp().value } }) {
        if (showingThread) {
            Box(Modifier.fillMaxSize().background(Desk.colors.canvas))
        } else {
            SpaceBackground(Modifier.fillMaxSize())
        }
        AnimatedContent(showingThread, transitionSpec = { fadeIn() togetherWith fadeOut() }) { thread ->
            if (thread && threadId != null) {
                androidx.compose.runtime.key(threadId) { TeamThreadView(threadId) }
            } else {
                BoardToolbar(shell, board, isSample, ui, errorText, summary(nav.teamTab, board, isSample, state.teamBoardError?.takeIf { !isSample }?.let { problemText(it) }))
                when (nav.teamTab) {
                    TeamTab.Board -> TeamBoardPane(shell, board, ui, errorText)
                    TeamTab.Schedules -> TeamSchedulesTab(shell, board, ui, errorText)
                    TeamTab.Done -> DoneTab(shell, board, ui, errorText)
                }
            }
        }

        TeamNewThreadSheet(ui.showNew, board.members, ui.newThreadAgent, onDismiss = { ui.showNew = false })
        TeamScheduleSheet(ui.scheduleEditor, board, onDismiss = { ui.scheduleEditor = null })
        TeamStandingSheet(ui.showStanding, board.members, board.standing, onDismiss = { ui.showStanding = false })
        val confirm = ui.confirmDone
        TeamConfirmDialog(
            visible = confirm != null,
            title = TeamStrings.stillWorkingTitle(board.name(confirm?.holder)),
            message = TeamStrings.stillWorkingMessage,
            confirm = TeamStrings.markAsDoneAnyway,
            destructive = false,
            onConfirm = { confirm?.let { t -> ui.act(shell, errorText) { markDone(t.id) } } },
            onDismiss = { ui.confirmDone = null },
        )
        TeamApprovalFolderDialog(shell, board, ui.approvalFolder, errorText, onDismiss = { ui.approvalFolder = null })
        TeamProblemDialog(ui.problem, onDismiss = { ui.problem = null })
        TeamFileSheet(ui, threadId)
    }
}

/** The subtitle under the tab's title: the board's counts, or nothing where the title says it all. */
@Composable
private fun summary(tab: TeamTab, b: TeamBoard, isSample: Boolean, boardError: String?): String? {
    if (boardError != null) return boardError
    return when (tab) {
        TeamTab.Schedules -> if (b.schedules.isEmpty()) null else TeamStrings.scheduledCount(b.schedules.size)
        TeamTab.Done -> if (b.doneToday == 0) null else TeamStrings.doneToday(b.doneToday)
        TeamTab.Board -> {
            val working = b.open.count { it.running }
            listOfNotNull(
                if (working > 0) TeamStrings.runningCount(working) else null,
                TeamStrings.threadsCount(b.open.size),
                if (isSample) TeamStrings.sample else null,
            ).joinToString(" · ")
        }
    }
}

/** The toolbar of the board's tabs: the title, the tab picker and the New Thread split button with its menu. */
@Composable
private fun BoardToolbar(shell: DesktopShell, board: TeamBoard, isSample: Boolean, ui: TeamDeskUi, errorText: (Throwable) -> String, subtitle: String?) {
    val nav = shell.navigation
    val title = when (nav.teamTab) {
        TeamTab.Board -> TeamStrings.team
        TeamTab.Schedules -> TeamStrings.schedules
        TeamTab.Done -> stringResource(Res.string.team_desk_done_today_title)
    }
    val tabs = listOf(TeamStrings.board, TeamStrings.schedules, TeamStrings.done)
    val newThread = stringResource(Res.string.team_desk_new_thread_ellipsis)
    val newSchedule = TeamStrings.newScheduleEllipsis
    val help = stringResource(Res.string.team_desk_new_help)
    val autoWords = TeamStrings.autoHandOvers
    val askWords = TeamStrings.askEveryTime
    val limitWords = listOf(3, 6, 10, 20).associateWith { TeamStrings.upToInARow(it) }
    val standingWords = TeamStrings.standingInstructionsEllipsis
    val replayWords = TeamStrings.replaySample
    DesktopToolbarItems(title, subtitle) {
        var menu by remember { mutableStateOf(false) }
        val onSchedules = nav.teamTab == TeamTab.Schedules
        // beside the window's buttons in a small window the "+" goes without its words, then the tabs move together
        FirstFit(3) { variant, chosen ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                TeamTabsPicker(tabs, nav.teamTab.ordinal, tight = variant == 2) { nav.teamTab = TeamTab.entries[it] }
                Spacer(Modifier.width(12.dp))
                Box {
                    SplitButton(
                        text = if (onSchedules) newSchedule else newThread,
                        help = help,
                        iconOnly = variant > 0,
                        onPrimary = { if (onSchedules) ui.scheduleEditor = TeamScheduleEditor.New(null) else ui.openNewThread(null) },
                        onMenu = { menu = true },
                    )
                    // the variants that are only measured open no menu
                    LeashMenu(menu && chosen, onDismiss = { menu = false }) {
                        LeashMenuItem(newThread, { menu = false; ui.openNewThread(null) }, icon = Icons.Outlined.AddComment)
                        LeashMenuItem(newSchedule, { menu = false; ui.scheduleEditor = TeamScheduleEditor.New(null) }, icon = Icons.Rounded.Schedule)
                        if (!isSample) {
                            LeashMenuDivider()
                            LeashMenuItem(autoWords, {}, enabled = false)
                            LeashMenuItem(askWords, { menu = false; ui.act(shell, errorText) { setAutoLimit(0) } }, checkable = true, checked = board.autoLimit == 0)
                            for ((n, words) in limitWords) {
                                LeashMenuItem(words, { menu = false; ui.act(shell, errorText) { setAutoLimit(n) } }, checkable = true, checked = board.autoLimit == n)
                            }
                            LeashMenuItem(standingWords, { menu = false; ui.showStanding = true }, icon = LeashIcons.sliders)
                        } else {
                            LeashMenuDivider()
                            LeashMenuItem(replayWords, { menu = false; shell.team.replaySample() }, icon = LeashIcons.refresh)
                        }
                    }
                }
            }
        }
    }
}

/** The Mac's segmented picker in the toolbar (at most 240 dp). */
@Composable
internal fun TeamTabsPicker(options: List<String>, selected: Int, tight: Boolean = false, onSelect: (Int) -> Unit) {
    val c = Leash.colors
    val track = ContinuousShape(7.dp)
    Row(Modifier.height(26.dp).background(c.segmentTrack, track).padding(2.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        options.forEachIndexed { i, label ->
            val on = i == selected
            val thumb = ContinuousShape(5.dp)
            Box(
                Modifier.height(22.dp)
                    .pressable(scale = PressScale.Text) { if (!on) onSelect(i) }
                    .then(if (on) Modifier.background(c.segmentThumb, thumb).border(0.5.dp, c.hairline, thumb) else Modifier)
                    .padding(horizontal = if (tight) 7.dp else 14.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(label, style = DeskType.of(12f, if (on) FontWeight.SemiBold else FontWeight.Medium), color = if (on) c.textPrimary else c.textSecondary, maxLines = 1)
            }
        }
    }
}

/** A toolbar button with its primary action and a chevron that opens its menu (the Mac's Menu with primaryAction). */
@Composable
private fun SplitButton(text: String, help: String, iconOnly: Boolean, onPrimary: () -> Unit, onMenu: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(7.dp)
    DeskTooltip(help) {
        Row(Modifier.height(26.dp).border(1.dp, c.hairline, shape), verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.height(26.dp).pressable(scale = PressScale.Compact, onClickLabel = text, onClick = onPrimary).deskHover(7.dp).padding(horizontal = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Rounded.Add, if (iconOnly) text else null, Modifier.size(14.dp), tint = c.textSecondary)
                if (!iconOnly) Text(text, style = DeskType.of(12f, FontWeight.Medium), color = c.textPrimary, maxLines = 1)
            }
            Box(Modifier.width(1.dp).height(14.dp).background(c.hairline))
            Box(
                Modifier.height(26.dp).width(22.dp).pressable(scale = PressScale.Compact, onClick = onMenu).deskHover(7.dp),
                contentAlignment = Alignment.Center,
            ) { Icon(LeashIcons.chevronDown, null, Modifier.size(12.dp), tint = c.textSecondary) }
        }
    }
}

/** Threads marked done today, to reopen (ios doneTabPane). */
@Composable
private fun DoneTab(shell: DesktopShell, b: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val c = Leash.colors
    val nav = shell.navigation
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (b.done.isEmpty()) {
            Column(Modifier.fillMaxWidth().padding(vertical = 64.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Outlined.CheckCircle, null, Modifier.size(28.dp), tint = c.textTertiary)
                Text(
                    if (b.doneToday > 0) stringResource(Res.string.team_desk_done_today_count, b.doneToday) else TeamStrings.nothingDoneYet,
                    style = DeskType.title3, color = c.textPrimary,
                )
                Text(
                    if (b.doneToday > 0) stringResource(Res.string.team_desk_done_restart_bridge) else stringResource(Res.string.team_desk_done_empty_desc),
                    style = DeskType.of(12.5f), color = c.textSecondary,
                )
            }
        } else {
            for (t in b.done) {
                val selected = nav.selectedThreadId == t.id
                val shape = ContinuousShape(DeskRadius.row)
                Row(
                    Modifier.fillMaxWidth()
                        .pressable(scale = PressScale.Row) { nav.openThread(t.id) }
                        .background(if (selected) c.accent.copy(alpha = 0.10f) else c.bgRaised, shape)
                        .border(1.dp, if (selected) c.accent.copy(alpha = 0.6f) else c.hairline, shape)
                        .padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                            t.ref?.let { Text(it, style = DeskType.of(11.5f).tabular(), color = c.textTertiary) }
                            Text(t.title, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        TeamRelayChain(t, b, compact = true)
                    }
                    TeamButton(TeamStrings.reopen, { ui.act(shell, errorText) { reopen(t.id) } })
                }
            }
        }
    }
}
