package dev.leash.personal.desktop.projects

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.VerticalScrollbar
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollbarAdapter
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.PanTool
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.array
import dev.leash.personal.core.get
import dev.leash.personal.core.string
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectWorktreeState
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_agent_not_running_note
import dev.leash.personal.desktop.res.proj_ahead
import dev.leash.personal.desktop.res.proj_all_done
import dev.leash.personal.desktop.res.proj_allow
import dev.leash.personal.desktop.res.proj_answer
import dev.leash.personal.desktop.res.proj_answered_elsewhere
import dev.leash.personal.desktop.res.proj_cancel
import dev.leash.personal.desktop.res.proj_coord_requests_waiting
import dev.leash.personal.desktop.res.proj_deny
import dev.leash.personal.desktop.res.proj_details
import dev.leash.personal.desktop.res.proj_entry_coordinator
import dev.leash.personal.desktop.res.proj_hand_to_other
import dev.leash.personal.desktop.res.proj_mark_done
import dev.leash.personal.desktop.res.proj_merge
import dev.leash.personal.desktop.res.proj_open
import dev.leash.personal.desktop.res.proj_open_task
import dev.leash.personal.desktop.res.proj_reply
import dev.leash.personal.desktop.res.proj_restart_agent
import dev.leash.personal.desktop.res.proj_send
import dev.leash.personal.desktop.res.proj_show_all
import dev.leash.personal.desktop.res.proj_starting
import dev.leash.personal.desktop.res.proj_stopped_note
import dev.leash.personal.desktop.res.proj_tasks_empty
import dev.leash.personal.desktop.team.onRightClick
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskButton
import dev.leash.personal.desktop.ui.DeskButtonStyle
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.RollingCount
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.markdown.rememberInline
import dev.leash.personal.ui.projects.ProjectTaskListRow
import dev.leash.personal.ui.projects.ProjectWaitingItem
import dev.leash.personal.ui.projects.activeSeconds
import dev.leash.personal.ui.projects.allDone
import dev.leash.personal.ui.projects.hasOpenWorktree
import dev.leash.personal.ui.projects.headline
import dev.leash.personal.ui.projects.isExceptional
import dev.leash.personal.ui.projects.projectTaskListRows
import dev.leash.personal.ui.projects.replyKey
import kotlinx.coroutines.delay
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/**
 * A project's tasks in the side pane: optional hero dispatch graph, held card, then a single flat list grouped by
 * status with wait cards for tasks waiting on the user and flat hairline-divided rows for everything else.
 * Ported from `ios/LeashMac/Projects/MacProjectTaskList.swift` and `MacProjectTaskRow.swift`.
 */
@Composable
internal fun DesktopProjectTaskList(
    shell: DesktopShell,
    project: Project,
    drafts: ProjectDrafts,
    waiting: List<ProjectWaitingItem>,
    agentLabel: (String) -> String,
    agentState: (String) -> String?,
    stale: Boolean,
    listState: LazyListState,
    onOpenTask: (String) -> Unit,
    modifier: Modifier = Modifier,
    heroSlot: @Composable () -> Unit = {},
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val nowMs = rememberProjectClockMs(active = project.tasks.any { it.running || it.status == ProjectTaskStatus.WaitingOnYou })
    val allDone = project.allDone
    val showsDone = drafts.doneOpen ?: allDone
    val rows = remember(project, waiting, showsDone, drafts.showsAllDone) {
        projectTaskListRows(project, waiting, showsDone = showsDone, showsAllDone = drafts.showsAllDone)
    }

    // Back from a task: keep it visible where it was in the list (ios `MacProjectTaskList.onAppear`).
    LaunchedEffect(drafts.leftTaskId) {
        val left = drafts.leftTaskId ?: return@LaunchedEffect
        val idx = rows.indexOfFirst { it.taskId == left }
        if (idx >= 0) {
            val visible = listState.layoutInfo.visibleItemsInfo.any { it.key == "task.$left" }
            if (!visible) listState.scrollToItem((idx + 1).coerceAtLeast(0))
        }
        drafts.leftTaskId = null
    }

    val threads = LocalProjectThreads.current
    LaunchedEffect(listState.isScrollInProgress) {
        if (listState.isScrollInProgress) threads?.interrupt()
    }

    Box(modifier.fillMaxSize().projectThreadPaneViewport()) {
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            state = listState,
            contentPadding = PaddingValues(12.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            item(key = "top") {
                Column(
                    Modifier.widthIn(max = 760.dp).fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (project.tasks.isEmpty()) {
                        Box(Modifier.fillMaxWidth().padding(vertical = 24.dp, horizontal = 12.dp), contentAlignment = Alignment.Center) {
                            Text(stringResource(Res.string.proj_tasks_empty), style = DeskType.of(12.5f), color = c.textTertiary)
                        }
                    } else {
                        heroSlot()
                    }
                    AnimatedVisibility(
                        visible = project.wakes.held,
                        enter = Motion.layoutEnter(reduced),
                        exit = Motion.layoutExit(reduced),
                    ) {
                        val resumeKey = "${project.id}.resume"
                        ProjectHeldCard(
                            project = project,
                            busy = resumeKey in drafts.busy,
                            enabled = !stale && resumeKey !in drafts.busy,
                            error = drafts.cardErrors[resumeKey],
                            onDismissError = { drafts.cardErrors.remove(resumeKey) },
                            onResume = { resumeProjectWithDrafts(shell, drafts, project.id) },
                        )
                    }
                    AnimatedVisibility(
                        visible = allDone,
                        enter = Motion.popEnter(reduced),
                        exit = Motion.popExit(reduced),
                    ) {
                        Row(
                            Modifier.padding(horizontal = 4.dp).height(28.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Icon(Icons.Rounded.Verified, null, Modifier.size(14.dp), tint = c.success)
                            Text(stringResource(Res.string.proj_all_done), style = DeskType.trayTitle, color = c.success)
                        }
                    }
                }
            }

            items(rows, key = { it.key }) { row ->
                val staged = threads?.isTaskStaged(row.taskId) == true
                val itemModifier = Modifier
                    .widthIn(max = 760.dp)
                    .fillMaxWidth()
                    .then(
                        if (staged) Modifier else Modifier.animateItem(
                            fadeInSpec = Motion.quick(),
                            fadeOutSpec = Motion.quick(),
                            placementSpec = Motion.layout(),
                        ),
                    )
                when (row) {
                    is ProjectTaskListRow.Header -> {
                        TaskGroupHeader(
                            status = row.status,
                            count = row.count,
                            open = if (row.status == ProjectTaskStatus.Done) showsDone else null,
                            onToggle = { drafts.doneOpen = !showsDone },
                            modifier = itemModifier,
                        )
                    }
                    is ProjectTaskListRow.CoordinatorWait -> {
                        Box(itemModifier.padding(bottom = 8.dp)) {
                            ProjectFileLinks(drafts, project.agent, project.coordinator.sessionId) {
                                DesktopCoordinatorWaitCard(
                                    shell = shell,
                                    item = row.item,
                                    agentLabel = agentLabel,
                                    stale = stale,
                                    nowMs = nowMs,
                                )
                            }
                        }
                    }
                    is ProjectTaskListRow.TaskWait -> {
                        Box(itemModifier.padding(bottom = 8.dp)) {
                            ProjectFileLinks(drafts, row.task.agent, row.task.sessionId) {
                                DesktopProjectWaitCard(
                                    shell = shell,
                                    project = project,
                                    task = row.task,
                                    request = row.item.request,
                                    drafts = drafts,
                                    agentLabel = agentLabel,
                                    agentState = agentState,
                                    stale = stale,
                                    nowMs = nowMs,
                                    onOpenTask = { onOpenTask(row.task.id) },
                                )
                            }
                        }
                    }
                    is ProjectTaskListRow.TaskItem -> {
                        ProjectThreadRowSlot(taskId = row.task.id, modifier = itemModifier) {
                            DesktopProjectTaskRow(
                                shell = shell,
                                project = project,
                                task = row.task,
                                divided = !row.first,
                                selected = drafts.cursorTaskId == row.task.id,
                                drafts = drafts,
                                agentLabel = agentLabel,
                                stale = stale,
                                nowMs = nowMs,
                                onOpen = { onOpenTask(row.task.id) },
                            )
                        }
                    }
                    ProjectTaskListRow.ShowMoreDone -> {
                        Box(
                            itemModifier
                                .height(28.dp)
                                .deskHover(6.dp)
                                .pressable { drafts.showsAllDone = true },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(stringResource(Res.string.proj_show_all), style = DeskType.trayDetail, color = c.accent)
                        }
                    }
                }
            }
        }
        VerticalScrollbar(
            rememberScrollbarAdapter(listState),
            Modifier.align(Alignment.CenterEnd).fillMaxHeight().padding(vertical = 4.dp, horizontal = 2.dp),
        )
    }
}

/** Group header matching `MacTaskGroupHeader`: icon (18 dp slot), section title, rolling count, optional Done chevron. */
@Composable
private fun TaskGroupHeader(
    status: ProjectTaskStatus,
    count: Int,
    open: Boolean?,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val visual = projectStatusVisual(status)
    val chevronAngle by animateFloatAsState(
        targetValue = if (open == false) -90f else 0f,
        animationSpec = Motion.disclose(),
        label = "doneChevron",
    )
    val rowMod = modifier
        .padding(top = 10.dp)
        .height(26.dp)
        .then(if (open != null) Modifier.deskHover(6.dp).clickable(onClick = onToggle) else Modifier)
        .padding(horizontal = 8.dp)

    Row(
        rowMod,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(Modifier.width(18.dp), contentAlignment = Alignment.Center) {
            Icon(
                if (status == ProjectTaskStatus.WaitingOnYou) Icons.Rounded.PanTool else visual.icon,
                null,
                Modifier.size(12.dp),
                tint = visual.color,
            )
        }
        Text(visual.label, style = DeskType.of(11.5f, FontWeight.SemiBold), color = c.textSecondary, maxLines = 1)
        RollingCount(value = count, style = DeskType.meta, color = c.textTertiary)
        Spacer(Modifier.weight(1f))
        if (open != null) {
            Icon(
                Icons.Rounded.KeyboardArrowDown,
                null,
                Modifier.size(14.dp).rotate(chevronAngle),
                tint = c.textTertiary,
            )
        }
    }
}

/**
 * One flat task row matching `MacProjectTaskRow.swift`:
 * 16 dp agent icon in 18 dp slot, title (13.5 sp semibold, max 2 lines), step or inline-Markdown headline,
 * optional exceptional status pill, meta facts (agent · duration · ahead · diff stats in green/red),
 * hairline divider above non-first rows, hover fill, click to open task page, right-click for Mac menu.
 */
@Composable
internal fun DesktopProjectTaskRow(
    shell: DesktopShell,
    project: Project,
    task: ProjectTask,
    divided: Boolean,
    selected: Boolean,
    drafts: ProjectDrafts,
    agentLabel: (String) -> String,
    stale: Boolean,
    nowMs: Long,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    var menuOpen by remember { mutableStateOf(false) }
    val commands = remember(project, task, stale) { DesktopProjectTaskCommands(shell, drafts, project, task, stale) }

    Box(modifier.fillMaxWidth()) {
        if (divided) {
            Box(
                Modifier
                    .align(Alignment.TopStart)
                    .fillMaxWidth()
                    .padding(start = 34.dp, end = 8.dp)
                    .height(1.dp)
                    .background(Desk.colors.hairline),
            )
        }
        Column(
            Modifier
                .fillMaxWidth()
                .deskHover(cornerRadius = DeskRadius.row, active = selected)
                .onRightClick { menuOpen = true }
                .clickable(onClick = onOpen)
                .padding(horizontal = 8.dp, vertical = 9.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(Modifier.size(18.dp).projectThreadIconEntrance(task.id), contentAlignment = Alignment.Center) {
                    AgentIcon(task.agent, 16.dp)
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(
                        task.title,
                        style = DeskType.trayTitle,
                        color = c.textPrimary,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.projectThreadWordsEntrance(task.id, 0),
                    )
                    Box(Modifier.projectThreadWordsEntrance(task.id, 1)) {
                        ProjectFileLinks(drafts, task.agent, task.sessionId) { TaskRowNews(task) }
                    }
                    if (task.isExceptional) {
                        ProjectStatusPill(task, agentLabel, stale)
                    }
                    Box(Modifier.projectThreadWordsEntrance(task.id, 2)) {
                        TaskRowFacts(task, agentLabel(task.agent), nowMs)
                    }
                }
                if (task.status == ProjectTaskStatus.ReadyForReview) {
                    Box(Modifier.align(Alignment.CenterVertically)) {
                        DesktopProjectTaskNextButton(commands = commands, prominent = false)
                    }
                }
            }
            ProjectTaskErrors(
                keys = listOf(task.id, task.replyKey),
                drafts = drafts,
                modifier = Modifier.padding(start = 26.dp),
            )
        }
        DesktopProjectTaskMenu(expanded = menuOpen, onDismiss = { menuOpen = false }, commands = commands)
    }
}

@Composable
private fun TaskRowNews(task: ProjectTask) {
    val c = Leash.colors
    when (task.status) {
        ProjectTaskStatus.Working, ProjectTaskStatus.WaitingOnYou -> {
            if (task.step.isNotEmpty()) {
                ProjectTaskStepLine(step = task.step, live = task.running && task.handoff == null)
            }
        }
        ProjectTaskStatus.ReadyForReview, ProjectTaskStatus.Done -> {
            val cleaned = remember(task.summary, task.step) { cleanSummaryHeadline(task.headline()) }
            if (cleaned.isNotEmpty()) {
                val annotated = rememberInline(cleaned, onOpenFile = LocalOpenFile.current, baseColor = c.textSecondary)
                Text(
                    annotated,
                    style = DeskType.of(12.5f),
                    color = c.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TaskRowFacts(task: ProjectTask, agentLabel: String, nowMs: Long) {
    val c = Leash.colors
    val activeSec = task.activeSeconds(nowMs)
    val lead = if (activeSec >= 1.0) "$agentLabel · ${projectActiveDurationText(activeSec)}" else agentLabel
    val wt = task.worktree
    val showAhead = wt != null && wt.state == ProjectWorktreeState.Active && wt.ahead > 0L && !task.running
    val showDiff = task.stats.files > 0L

    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val narrow = maxWidth < 310.dp
        if (narrow && showDiff) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(lead, style = DeskType.meta.tabular(), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (showAhead) {
                        Text("·", style = DeskType.meta, color = c.textSecondary)
                        Text(
                            stringResource(Res.string.proj_ahead, wt.ahead.toInt()),
                            style = DeskType.meta.tabular(),
                            color = if (task.status == ProjectTaskStatus.Done) c.attention else c.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                ProjectDiffStat(files = task.stats.files, adds = task.stats.adds, dels = task.stats.dels)
            }
        } else {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(lead, style = DeskType.meta.tabular(), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (showAhead) {
                    Text("·", style = DeskType.meta, color = c.textSecondary)
                    Text(
                        stringResource(Res.string.proj_ahead, wt.ahead.toInt()),
                        style = DeskType.meta.tabular(),
                        color = if (task.status == ProjectTaskStatus.Done) c.attention else c.textSecondary,
                        maxLines = 1,
                    )
                }
                if (showDiff) {
                    Text("·", style = DeskType.meta, color = c.textSecondary)
                    ProjectDiffStat(files = task.stats.files, adds = task.stats.adds, dels = task.stats.dels)
                }
            }
        }
    }
}

/** The one next step of a task that can be taken in: merge its worktree, or mark it done (ios `MacProjectTaskNextButton`). */
@Composable
internal fun DesktopProjectTaskNextButton(
    commands: DesktopProjectTaskCommands,
    prominent: Boolean,
    modifier: Modifier = Modifier,
) {
    val merges = commands.task.hasOpenWorktree
    val enabled = !commands.isBusy && if (merges) commands.canChangeWorktree else commands.canFinish
    DeskButton(
        text = stringResource(if (merges) Res.string.proj_merge else Res.string.proj_mark_done),
        onClick = { if (merges) commands.merge() else commands.finish() },
        style = if (prominent) DeskButtonStyle.Prominent else DeskButtonStyle.Secondary,
        enabled = enabled,
        busy = commands.isBusy,
        modifier = modifier,
    )
}

/**
 * Attention-bordered card for a task waiting on the user, with the answer in place
 * (ios `ProjectWaitCard` + `ProjectTaskCardContent` + `ProjectWaitBlock`).
 */
@Composable
internal fun DesktopProjectWaitCard(
    shell: DesktopShell,
    project: Project,
    task: ProjectTask,
    request: PendingRequest?,
    drafts: ProjectDrafts,
    agentLabel: (String) -> String,
    agentState: (String) -> String?,
    stale: Boolean,
    nowMs: Long,
    onOpenTask: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val sixDp = with(LocalDensity.current) { 6.dp.roundToPx() }
    var replying by remember(task.id) { mutableStateOf(false) }
    var menuOpen by remember { mutableStateOf(false) }
    val commands = remember(project, task, stale) { DesktopProjectTaskCommands(shell, drafts, project, task, stale) }
    val reason = task.wait?.reason ?: ProjectWaitReason.Decision

    LaunchedEffect(task.status) { replying = false }

    Box(modifier.fillMaxWidth()) {
        Column(
            Modifier
                .projectCardSurface(attention = true, padding = 12.dp)
                .onRightClick { menuOpen = true }
                .clickable(onClick = onOpenTask),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // Header: agent disc + title + agent label + status pill
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                ProjectTaskAgentDisc(task.agent)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(task.title, style = DeskType.trayTitle, color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(agentLabel(task.agent), style = DeskType.meta, color = c.textSecondary, maxLines = 1)
                }
                ProjectStatusPill(task, agentLabel, stale)
            }

            // Wait reason detail / quoted text
            DesktopProjectWaitBody(
                commands = commands,
                reason = reason,
                request = request,
                agentLabel = agentLabel,
                agentState = agentState,
                stale = stale,
                nowMs = nowMs,
                isCard = true,
                replying = replying,
                onToggleReply = { replying = !replying },
                onOpenTask = onOpenTask,
            )

            // Inline reply field: always open for Decision, or toggled by Reply on Failed / Stopped
            AnimatedVisibility(
                visible = replying || reason == ProjectWaitReason.Decision,
                enter = Motion.revealEnter(reduced, sixDp),
                exit = Motion.revealExit(reduced),
            ) {
                DesktopProjectReplyInline(
                    task = task,
                    drafts = drafts,
                    commands = commands,
                    takesFocus = replying,
                    onSent = { replying = false },
                )
            }

            ProjectTaskErrors(keys = listOf(task.id, task.replyKey), drafts = drafts)
            ProjectTaskFooter(task = task, nowMs = nowMs)
        }
        DesktopProjectTaskMenu(expanded = menuOpen, onDismiss = { menuOpen = false }, commands = commands)
    }
}

/** Wait detail + since line + action buttons, shared between WaitCard ([isCard]=true) and TaskPage ([isCard]=false). */
@Composable
internal fun DesktopProjectWaitBody(
    commands: DesktopProjectTaskCommands,
    reason: ProjectWaitReason,
    request: PendingRequest?,
    agentLabel: (String) -> String,
    agentState: (String) -> String?,
    stale: Boolean,
    nowMs: Long,
    isCard: Boolean,
    replying: Boolean,
    onToggleReply: () -> Unit,
    onOpenTask: () -> Unit,
) {
    val c = Leash.colors
    val task = commands.task
    val quoted = request?.toolTitle?.takeIf { it.isNotEmpty() } ?: task.wait?.detail?.takeIf { it.isNotEmpty() }
    val disabled = stale || commands.isBusy || commands.isLocked

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (quoted != null) {
            Row(Modifier.projectSunkenBox(), verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                if (reason == ProjectWaitReason.Failed) {
                    Icon(Icons.Rounded.Warning, null, Modifier.size(13.dp).padding(top = 2.dp), tint = c.danger)
                }
                Text(
                    quoted,
                    style = if (reason == ProjectWaitReason.Permission) DeskType.of(12f, mono = true) else DeskType.trayBody,
                    color = c.textPrimary,
                    maxLines = if (isCard) 3 else Int.MAX_VALUE,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        } else {
            val note = when (reason) {
                ProjectWaitReason.AgentDown -> stringResource(Res.string.proj_agent_not_running_note, agentLabel(task.agent))
                ProjectWaitReason.Stopped -> stringResource(Res.string.proj_stopped_note)
                else -> null
            }
            if (note != null) {
                Text(note, style = DeskType.trayBody, color = c.textSecondary)
            }
        }

        // Since + Details/Open Task link
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                projectWaitingSinceText(task.wait?.at ?: task.statusAt, nowMs),
                style = DeskType.meta.tabular(),
                color = c.textSecondary,
                maxLines = 1,
            )
            Spacer(Modifier.weight(1f))
            if (isCard && reason != ProjectWaitReason.Question) {
                Row(
                    Modifier
                        .deskHover(5.dp)
                        .pressable(onClick = onOpenTask)
                        .padding(horizontal = 4.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        stringResource(if (reason == ProjectWaitReason.Permission) Res.string.proj_details else Res.string.proj_open_task),
                        style = DeskType.of(11.5f, FontWeight.SemiBold),
                        color = c.accent,
                    )
                    Icon(Icons.Rounded.ChevronRight, null, Modifier.size(13.dp), tint = c.accent)
                }
            }
        }

        // Wait buttons (right-aligned desktop pair)
        when (reason) {
            ProjectWaitReason.Permission, ProjectWaitReason.Question -> {
                if (request != null) {
                    if (request.isPermission) {
                        WaitActionPair {
                            DeskButton(
                                text = stringResource(Res.string.proj_deny),
                                onClick = { commands.answerPermission(request, allow = false) },
                                style = DeskButtonStyle.Secondary,
                                enabled = !disabled,
                            )
                            DeskButton(
                                text = stringResource(Res.string.proj_allow),
                                onClick = { commands.answerPermission(request, allow = true) },
                                style = DeskButtonStyle.Prominent,
                                enabled = !disabled,
                            )
                        }
                    } else {
                        WaitActionPair {
                            if (isCard) {
                                DeskButton(
                                    text = stringResource(Res.string.proj_open_task),
                                    onClick = onOpenTask,
                                    style = DeskButtonStyle.Secondary,
                                    enabled = !disabled,
                                )
                            }
                            DeskButton(
                                text = stringResource(Res.string.proj_answer),
                                onClick = { commands.openConversation() },
                                style = DeskButtonStyle.Prominent,
                                enabled = !disabled,
                            )
                        }
                    }
                } else if (!stale) {
                    AnsweredElsewhereLine()
                }
            }
            ProjectWaitReason.Decision -> {
                if (!isCard) {
                    WaitActionPair {
                        DeskButton(
                            text = stringResource(if (replying) Res.string.proj_cancel else Res.string.proj_reply),
                            onClick = onToggleReply,
                            style = if (replying) DeskButtonStyle.Secondary else DeskButtonStyle.Prominent,
                            enabled = !disabled,
                        )
                    }
                }
            }
            ProjectWaitReason.Failed -> {
                WaitActionPair {
                    HandOffButton(commands, enabled = !disabled)
                    DeskButton(
                        text = stringResource(if (replying) Res.string.proj_cancel else Res.string.proj_reply),
                        onClick = onToggleReply,
                        style = if (replying) DeskButtonStyle.Secondary else DeskButtonStyle.Prominent,
                        enabled = !disabled,
                    )
                }
            }
            ProjectWaitReason.AgentDown -> {
                val starting = commands.isBusy || agentState(task.agent) == "starting"
                WaitActionPair {
                    HandOffButton(commands, enabled = !disabled)
                    DeskButton(
                        text = stringResource(if (starting) Res.string.proj_starting else Res.string.proj_restart_agent),
                        onClick = { commands.restartAgent() },
                        style = DeskButtonStyle.Prominent,
                        enabled = !disabled && !starting,
                        busy = starting,
                    )
                }
            }
            ProjectWaitReason.Stopped -> {
                WaitActionPair {
                    DeskButton(
                        text = stringResource(Res.string.proj_mark_done),
                        onClick = { commands.finish() },
                        style = DeskButtonStyle.Secondary,
                        enabled = !disabled && commands.canFinish,
                    )
                    DeskButton(
                        text = stringResource(if (replying) Res.string.proj_cancel else Res.string.proj_reply),
                        onClick = onToggleReply,
                        style = if (replying) DeskButtonStyle.Secondary else DeskButtonStyle.Prominent,
                        enabled = !disabled,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun WaitActionPair(content: @Composable () -> Unit) {
    FlowRow(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        content()
    }
}

@Composable
private fun HandOffButton(commands: DesktopProjectTaskCommands, enabled: Boolean) {
    DeskButton(stringResource(Res.string.proj_hand_to_other), { commands.handOff() }, style = DeskButtonStyle.Secondary, enabled = enabled)
}

@Composable
private fun AnsweredElsewhereLine() {
    var late by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        delay(2000L)
        late = true
    }
    Row(Modifier.heightIn(min = 24.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (late) {
            Icon(Icons.Rounded.Check, null, Modifier.size(13.dp), tint = Leash.colors.textSecondary)
            Text(stringResource(Res.string.proj_answered_elsewhere), style = DeskType.trayDetail, color = Leash.colors.textSecondary)
        } else {
            Spinner(size = 13.dp)
        }
    }
}

/** Coordinator wait card (ios `ProjectCoordinatorWaitCard`). */
@Composable
private fun DesktopCoordinatorWaitCard(
    shell: DesktopShell,
    item: ProjectWaitingItem,
    agentLabel: (String) -> String,
    stale: Boolean,
    nowMs: Long,
) {
    val c = Leash.colors
    val project = item.project
    val sid = project.coordinator.sessionId
    val pendingCount = maxOf(1, sid?.let { shell.model.state.value.pendingFor(it).size } ?: project.coordinator.pending.toInt())
    val perm = item.request?.takeIf { pendingCount == 1 && it.isPermission }
    val openCoord = { if (sid != null) shell.navigation.openConversation(sid) }

    Column(
        Modifier
            .projectCardSurface(attention = true, padding = 12.dp)
            .clickable(onClick = openCoord),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            ProjectTintBadge(project.tint, project.name, size = 24.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(project.name, style = DeskType.trayTitle, color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text("${stringResource(Res.string.proj_entry_coordinator)} · ${agentLabel(project.agent)}", style = DeskType.meta, color = c.textSecondary, maxLines = 1)
            }
            Icon(Icons.Rounded.PanTool, null, Modifier.size(15.dp), tint = c.attention)
        }
        val req = item.request
        val toolTitle = req?.toolTitle
        if (pendingCount == 1 && toolTitle != null) {
            Box(Modifier.projectSunkenBox()) {
                Text(
                    toolTitle,
                    style = if (req.isPermission) DeskType.of(12f, mono = true) else DeskType.trayBody,
                    color = c.textPrimary,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        } else {
            Text(pluralStringResource(Res.plurals.proj_coord_requests_waiting, pendingCount, pendingCount), style = DeskType.trayBody, color = c.textPrimary)
        }
        Text(projectWaitingSinceText(item.sinceMs, nowMs), style = DeskType.meta.tabular(), color = c.textSecondary)
        if (perm != null) {
            WaitActionPair {
                DeskButton(
                    text = stringResource(Res.string.proj_deny),
                    onClick = {
                        val options = perm.params["options"].array.orEmpty()
                        val pick = listOf("reject_once", "reject_always").firstNotNullOfOrNull { k -> options.firstOrNull { it["kind"].string == k } }
                        shell.model.answerPermission(perm, pick?.get("optionId").string, pick?.get("kind").string ?: "")
                    },
                    style = DeskButtonStyle.Secondary,
                    enabled = !stale,
                )
                DeskButton(
                    text = stringResource(Res.string.proj_allow),
                    onClick = {
                        val options = perm.params["options"].array.orEmpty()
                        val pick = listOf("allow_once", "allow_always").firstNotNullOfOrNull { k -> options.firstOrNull { it["kind"].string == k } }
                        shell.model.answerPermission(perm, pick?.get("optionId").string, pick?.get("kind").string ?: "")
                    },
                    style = DeskButtonStyle.Prominent,
                    enabled = !stale,
                )
            }
        } else {
            WaitActionPair {
                DeskButton(
                    text = stringResource(Res.string.proj_open),
                    onClick = openCoord,
                    style = DeskButtonStyle.Prominent,
                )
            }
        }
    }
}

/** Inline single/multi-line reply field on a wait card (ios `ProjectReplyInline`). */
@Composable
internal fun DesktopProjectReplyInline(
    task: ProjectTask,
    drafts: ProjectDrafts,
    commands: DesktopProjectTaskCommands,
    takesFocus: Boolean = false,
    onSent: () -> Unit = {},
) {
    val c = Leash.colors
    val text = drafts.replies[task.id].orEmpty()
    val busy = task.id in drafts.sending
    val canSend = commands.canReply && !busy && text.isNotBlank()
    var focused by remember { mutableStateOf(false) }
    val focusRequester = remember { FocusRequester() }
    val shape = ContinuousShape(14.dp)

    LaunchedEffect(takesFocus) {
        if (takesFocus) runCatching { focusRequester.requestFocus() }
    }

    Row(
        Modifier
            .fillMaxWidth()
            .alpha(if (commands.canReply) 1f else 0.5f)
            .background(c.bgSunken, shape)
            .border(1.dp, if (focused) c.accent.copy(alpha = 0.55f) else c.hairline, shape)
            .padding(start = 12.dp, end = 3.dp, top = 2.dp, bottom = 2.dp),
        verticalAlignment = Alignment.Bottom,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        BasicTextField(
            value = text,
            onValueChange = { drafts.replies[task.id] = it },
            enabled = commands.canReply,
            maxLines = 4,
            textStyle = DeskType.trayBody.copy(color = c.textPrimary),
            cursorBrush = SolidColor(c.accent),
            modifier = Modifier
                .weight(1f)
                .focusRequester(focusRequester)
                .onFocusChanged { focused = it.isFocused }
                .onPreviewKeyEvent { e ->
                    if (e.type == KeyEventType.KeyDown && (e.key == Key.Enter || e.key == Key.NumPadEnter) && !e.isShiftPressed) {
                        if (canSend) commands.sendReply(text, onSent = onSent)
                        true
                    } else false
                }
                .padding(vertical = 5.dp),
            decorationBox = { inner ->
                Box(Modifier.heightIn(min = 18.dp), contentAlignment = Alignment.CenterStart) {
                    if (text.isEmpty()) {
                        Text(projectReplyPrompt(task), style = DeskType.trayBody, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    inner()
                }
            },
        )
        ProjectSendCircleButton(
            enabled = canSend,
            busy = busy,
            onClick = { commands.sendReply(text, onSent = onSent) },
        )
    }
}

/** Circular 24 dp send arrow inside a 28 dp hit area (ios `ProjectSendButton` on macOS). */
@Composable
internal fun ProjectSendCircleButton(
    enabled: Boolean,
    busy: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    Box(
        modifier
            .size(28.dp)
            .pressable(enabled && !busy, PressScale.Compact, onClickLabel = stringResource(Res.string.proj_send), onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .size(24.dp)
                .background(if (enabled || busy) c.accent else c.hairline, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            if (busy) {
                Spinner(size = 12.dp, color = c.onAccent)
            } else {
                Icon(
                    Icons.Rounded.ArrowUpward,
                    stringResource(Res.string.proj_send),
                    Modifier.size(13.dp),
                    tint = if (enabled) c.onAccent else c.textTertiary,
                )
            }
        }
    }
}
