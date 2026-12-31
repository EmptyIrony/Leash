package dev.leash.personal.desktop.projects

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.loadProjectContext
import dev.leash.personal.core.loadProjectReport
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.saveProjectContext
import dev.leash.personal.core.setProjectTaskStatus
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_close
import dev.leash.personal.desktop.res.proj_marked_done_toast
import dev.leash.personal.desktop.res.proj_notes_conflict
import dev.leash.personal.desktop.res.proj_notes_empty
import dev.leash.personal.desktop.res.proj_notes_keep_mine
import dev.leash.personal.desktop.res.proj_notes_save
import dev.leash.personal.desktop.res.proj_notes_saved
import dev.leash.personal.desktop.res.proj_notes_take_theirs
import dev.leash.personal.desktop.res.proj_remove
import dev.leash.personal.desktop.res.proj_remove_anyway
import dev.leash.personal.desktop.res.proj_remove_worktree_body
import dev.leash.personal.desktop.res.proj_remove_worktree_title
import dev.leash.personal.desktop.res.proj_remove_worktree_unmerged_body
import dev.leash.personal.desktop.res.proj_remove_worktree_unmerged_title
import dev.leash.personal.desktop.res.proj_reports_empty
import dev.leash.personal.desktop.res.proj_tab_notes
import dev.leash.personal.desktop.res.proj_tab_reports
import dev.leash.personal.desktop.res.proj_tab_tasks
import dev.leash.personal.desktop.res.proj_undo
import dev.leash.personal.desktop.settings.FormField
import dev.leash.personal.desktop.team.TeamConfirmDialog
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskButton
import dev.leash.personal.desktop.ui.DeskButtonStyle
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.RollingCount
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.projects.neighbourId
import dev.leash.personal.ui.projects.open
import dev.leash.personal.ui.projects.projectTaskListRows
import dev.leash.personal.ui.projects.projectWaitingItems
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/**
 * Right-hand project pane ported from `ios/LeashMac/Projects/MacProjectPane.swift`:
 * slim left-aligned tab bar with sliding highlight, counts and dots; Tasks list / detail page; Notes; Reports.
 */
@Composable
internal fun DesktopProjectPane(
    project: Project,
    drafts: ProjectDrafts,
    actionError: String?,
    onError: (String?) -> Unit,
    modifier: Modifier = Modifier,
    heroSlot: @Composable (Project, (String) -> Unit) -> Unit = { p, onOpen ->
        val shell = LocalDesktopShell.current
        val st by shell.model.state.collectAsState()
        DesktopProjectDispatchGraphHero(
            project = p,
            drafts = drafts,
            stale = !st.isConnected,
            onOpenTask = onOpen,
        )
    },
    taskPageSlot: @Composable (Project, ProjectTask, ProjectDrafts, () -> Unit) -> Unit = { p, task, d, onClose ->
        DesktopProjectTaskPage(project = p, task = task, drafts = d, onBack = onClose)
    },
) {
    val shell = LocalDesktopShell.current
    val state by shell.model.state.collectAsState()
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val stale = !state.isConnected
    val waiting = remember(project, state.pending) {
        projectWaitingItems(project, state.pending) { sid -> state.pendingFor(sid) }
    }
    val hasNewReport = project.reports.firstOrNull()?.let { it.id !in drafts.seenReports } == true
    val listState = remember(project.id) { LazyListState() }

    // Settle open/cursor task if removed from board (ios `MacProjectsState.settle`).
    LaunchedEffect(project.id, project.tasks) {
        val ids = project.tasks.mapTo(HashSet()) { it.id }
        if (drafts.openTaskId != null && drafts.openTaskId !in ids) drafts.openTaskId = null
        if (drafts.cursorTaskId != null && drafts.cursorTaskId !in ids) drafts.cursorTaskId = null
    }

    val openTask = remember(project.tasks, drafts.openTaskId) {
        drafts.openTaskId?.let { id -> project.tasks.firstOrNull { it.id == id } }
    }

    Box(
        modifier
            .fillMaxHeight()
            .background(Desk.colors.sunkenBg)
            .onPreviewKeyEvent { e ->
                if (e.type != KeyEventType.KeyDown || drafts.tab != ProjectSideTab.Tasks) return@onPreviewKeyEvent false
                when (e.key) {
                    Key.Escape -> {
                        if (drafts.openTaskId != null) {
                            drafts.closeTask()
                            true
                        } else false
                    }
                    Key.DirectionDown, Key.DirectionUp -> {
                        if (openTask == null) {
                            val total = project.counts.open + project.counts.done
                            val showsDone = drafts.doneOpen ?: (total > 0L && project.counts.done == total && project.coordinator.pending == 0L)
                            val ids = projectTaskListRows(project, waiting, showsDone, drafts.showsAllDone).mapNotNull { it.taskId }
                            val next = neighbourId(drafts.cursorTaskId, if (e.key == Key.DirectionDown) 1 else -1, ids)
                            if (next != null) {
                                drafts.cursorTaskId = next
                                true
                            } else false
                        } else false
                    }
                    Key.Enter, Key.NumPadEnter -> {
                        val id = drafts.cursorTaskId
                        if (openTask == null && id != null) {
                            drafts.openTask(id)
                            true
                        } else false
                    }
                    Key.R -> {
                        val targetId = openTask?.id ?: drafts.cursorTaskId
                        val alreadyReplying = targetId != null && (targetId in drafts.replyOpenTasks || drafts.hasReplyDraft(targetId))
                        if (targetId != null && !alreadyReplying) {
                            drafts.openTask(targetId, openReply = true)
                            true
                        } else false
                    }
                    else -> false
                }
            },
    ) {
        Column(Modifier.fillMaxSize()) {
            // Slim Mac-style tab bar (35 dp + 1 dp hairline = 36 dp total)
            MacProjectTabBar(
                selected = drafts.tab,
                openTaskCount = project.counts.open.toInt(),
                waitingDot = waiting.isNotEmpty() && drafts.tab != ProjectSideTab.Tasks,
                reportCount = project.reports.size,
                newReportDot = hasNewReport,
                onSelect = { drafts.openTab(it) },
            )
            Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))

            actionError?.let { err ->
                Box(Modifier.padding(10.dp)) { SheetBanner(err, Icons.Outlined.ErrorOutline, c.danger) }
            }

            Box(Modifier.weight(1f).fillMaxWidth()) {
                when (drafts.tab) {
                    ProjectSideTab.Tasks -> {
                        val quickFade = Motion.quick<Float>()
                        val layoutSlide = Motion.layout<androidx.compose.ui.unit.IntOffset>()
                        AnimatedContent(
                            targetState = openTask?.id,
                            transitionSpec = {
                                if (reduced) {
                                    fadeIn(quickFade) togetherWith fadeOut(quickFade)
                                } else if (targetState != null && initialState == null) {
                                    (slideInHorizontally(layoutSlide) { it } + fadeIn(quickFade)) togetherWith
                                        fadeOut(quickFade)
                                } else if (targetState == null && initialState != null) {
                                    fadeIn(quickFade) togetherWith
                                        (slideOutHorizontally(layoutSlide) { it } + fadeOut(quickFade))
                                } else {
                                    fadeIn(quickFade) togetherWith fadeOut(quickFade)
                                }
                            },
                            label = "tasksPaneTransition",
                        ) { shownId ->
                            val shownTask = shownId?.let { id -> project.tasks.firstOrNull { it.id == id } }
                            if (shownTask != null) {
                                ProjectFileLinks(drafts, shownTask.agent, shownTask.sessionId) {
                                    taskPageSlot(project, shownTask, drafts) { drafts.closeTask() }
                                }
                            } else {
                                DesktopProjectTaskList(
                                    shell = shell,
                                    project = project,
                                    drafts = drafts,
                                    waiting = waiting,
                                    agentLabel = state::agentLabel,
                                    agentState = { id -> state.agent(id)?.state },
                                    stale = stale,
                                    listState = listState,
                                    onOpenTask = { drafts.openTask(it) },
                                    heroSlot = { heroSlot(project) { drafts.openTask(it) } },
                                )
                            }
                        }
                    }
                    ProjectSideTab.Notes -> ProjectNotesPane(project, drafts, onError = onError)
                    ProjectSideTab.Reports -> ProjectReportsPane(project, drafts, onError = onError)
                }
            }
        }

        // Floating Undo pill at the bottom of the pane after Mark as Done (ios `ProjectTaskUndoPill`)
        AnimatedVisibility(
            visible = drafts.undoDone != null,
            enter = Motion.popEnter(reduced),
            exit = Motion.popExit(reduced),
            modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = 12.dp, vertical = 10.dp),
        ) {
            drafts.undoDone?.let { offer ->
                Row(
                    Modifier
                        .clip(LeashShapes.capsule)
                        .background(c.panel)
                        .border(1.dp, Desk.colors.cardBorder, LeashShapes.capsule)
                        .padding(start = 12.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.Rounded.CheckCircle, null, Modifier.size(14.dp), tint = c.success)
                    Text(
                        stringResource(Res.string.proj_marked_done_toast, offer.title),
                        style = DeskType.trayDetail,
                        color = c.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    DeskButton(
                        text = stringResource(Res.string.proj_undo),
                        onClick = {
                            drafts.undoDone = null
                            shell.scope.launch {
                                runCatching { shell.model.setProjectTaskStatus(project.id, offer.taskId, ProjectTaskStatus.ReadyForReview) }
                            }
                        },
                        style = DeskButtonStyle.Plain,
                    )
                }
            }
        }
    }

    // Worktree removal confirmation dialog (two-stage when bridge reports unmerged work)
    val ask = drafts.removalAsk
    TeamConfirmDialog(
        visible = ask != null,
        title = stringResource(if (ask?.unmerged == true) Res.string.proj_remove_worktree_unmerged_title else Res.string.proj_remove_worktree_title),
        message = stringResource(if (ask?.unmerged == true) Res.string.proj_remove_worktree_unmerged_body else Res.string.proj_remove_worktree_body),
        confirm = stringResource(if (ask?.unmerged == true) Res.string.proj_remove_anyway else Res.string.proj_remove),
        destructive = true,
        onConfirm = {
            val current = ask ?: return@TeamConfirmDialog
            val t = project.tasks.firstOrNull { it.id == current.taskId } ?: return@TeamConfirmDialog
            DesktopProjectTaskCommands(shell, drafts, project, t, stale).removeWorktree(force = current.unmerged)
        },
        onDismiss = { drafts.removalAsk = null },
    )
}

/**
 * Slim left-aligned tab bar matching `MacProjectTabBar` (`MacProjectPane.swift`):
 * 35 dp height, horizontal padding 10 dp, 2 dp spacing, sliding rounded highlight (`selectedBg`, 7 dp radius, 28 dp height),
 * rolling counts and 6 dp status dots.
 */
@Composable
private fun MacProjectTabBar(
    selected: ProjectSideTab,
    openTaskCount: Int,
    waitingDot: Boolean,
    reportCount: Int,
    newReportDot: Boolean,
    onSelect: (ProjectSideTab) -> Unit,
) {
    val c = Leash.colors
    val density = LocalDensity.current
    val tabBounds = remember { mutableStateMapOf<ProjectSideTab, Pair<Float, Float>>() }
    val activeBounds = tabBounds[selected]
    val pillX by animateDpAsState(
        targetValue = with(density) { (activeBounds?.first ?: 0f).toDp() },
        animationSpec = Motion.layout(),
        label = "tabPillX",
    )
    val pillW by animateDpAsState(
        targetValue = with(density) { (activeBounds?.second ?: 0f).toDp() },
        animationSpec = Motion.layout(),
        label = "tabPillW",
    )

    Box(
        Modifier
            .fillMaxWidth()
            .height(35.dp)
            .padding(horizontal = 10.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        // Sliding highlight pill behind the active tab
        if (activeBounds != null && activeBounds.second > 0f) {
            Box(
                Modifier
                    .offset { IntOffset(pillX.roundToPx(), 0) }
                    .width(pillW)
                    .height(28.dp)
                    .background(Desk.colors.selectedBg, ContinuousShape(7.dp)),
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            MacTabButton(
                title = stringResource(Res.string.proj_tab_tasks),
                count = openTaskCount,
                dot = if (waitingDot) c.attention else null,
                selected = selected == ProjectSideTab.Tasks,
                onClick = { onSelect(ProjectSideTab.Tasks) },
                onMeasured = { x, w -> tabBounds[ProjectSideTab.Tasks] = x to w },
            )
            MacTabButton(
                title = stringResource(Res.string.proj_tab_notes),
                count = 0,
                dot = null,
                selected = selected == ProjectSideTab.Notes,
                onClick = { onSelect(ProjectSideTab.Notes) },
                onMeasured = { x, w -> tabBounds[ProjectSideTab.Notes] = x to w },
            )
            MacTabButton(
                title = stringResource(Res.string.proj_tab_reports),
                count = reportCount,
                dot = if (newReportDot) c.accent else null,
                selected = selected == ProjectSideTab.Reports,
                onClick = { onSelect(ProjectSideTab.Reports) },
                onMeasured = { x, w -> tabBounds[ProjectSideTab.Reports] = x to w },
            )
        }
    }
}

@Composable
private fun MacTabButton(
    title: String,
    count: Int,
    dot: Color?,
    selected: Boolean,
    onClick: () -> Unit,
    onMeasured: (Float, Float) -> Unit,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    Row(
        Modifier
            .onGloballyPositioned { coords -> onMeasured(coords.positionInParent().x, coords.size.width.toFloat()) }
            .height(28.dp)
            .deskHover(cornerRadius = 7.dp, active = false)
            .pressable(onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Text(
            title,
            style = DeskType.of(12.5f, if (selected) FontWeight.SemiBold else FontWeight.Medium),
            color = if (selected) c.textPrimary else c.textSecondary,
            maxLines = 1,
        )
        if (count > 0) {
            RollingCount(
                value = count,
                style = DeskType.of(11f, FontWeight.Medium),
                color = c.textTertiary,
            )
        }
        AnimatedVisibility(
            visible = dot != null,
            enter = Motion.popEnter(reduced),
            exit = Motion.popExit(reduced),
        ) {
            if (dot != null) {
                Box(Modifier.size(6.dp).background(dot, CircleShape))
            }
        }
    }
}

@Composable
internal fun ProjectNotesPane(project: Project, drafts: ProjectDrafts, onError: (String?) -> Unit) {
    val shell = LocalDesktopShell.current
    val c = Leash.colors
    val savedToast = stringResource(Res.string.proj_notes_saved)
    val draft = drafts.notes

    LaunchedEffect(project.id, project.context.revision) {
        runCatching { shell.model.loadProjectContext(project.id) }
            .onSuccess { res ->
                snapshotFlow { drafts.savingNotes }.first { !it }
                drafts.notes = drafts.notes.arrived(res)
            }
            .onFailure { if (it !is CancellationException) onError(desktopErrorText(it)) }
    }

    fun save() {
        val sent = drafts.notes.text
        val from = drafts.notes.loaded ?: return
        drafts.savingNotes = true
        onError(null)
        shell.scope.launch {
            runCatching { shell.model.saveProjectContext(project.id, sent, from.info.revision) }
                .onSuccess { res ->
                    drafts.notes = drafts.notes.saved(sent, res)
                    DesktopToasts.show(savedToast)
                }
                .onFailure { if (it !is CancellationException) onError(desktopErrorText(it)) }
            drafts.savingNotes = false
        }
    }

    Column(Modifier.fillMaxSize().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (draft.newer != null) {
            SheetBanner(stringResource(Res.string.proj_notes_conflict), Icons.Outlined.ErrorOutline, c.attention)
            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.End),
            ) {
                DeskButton(
                    text = stringResource(Res.string.proj_notes_take_theirs),
                    onClick = { drafts.notes = drafts.notes.takeNewer() },
                    style = DeskButtonStyle.Plain,
                )
                DeskButton(
                    text = stringResource(Res.string.proj_notes_keep_mine),
                    onClick = { drafts.notes = drafts.notes.keepMine() },
                    style = DeskButtonStyle.Secondary,
                )
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            FormField(draft.text, { drafts.notes = drafts.notes.copy(text = it) }, stringResource(Res.string.proj_notes_empty), singleLine = false, minLines = 12, maxLines = 28)
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
            DeskButton(
                text = stringResource(Res.string.proj_notes_save),
                onClick = ::save,
                style = DeskButtonStyle.Prominent,
                enabled = !drafts.savingNotes && draft.canSave,
                busy = drafts.savingNotes,
            )
        }
    }
}

@Composable
internal fun ProjectReportsPane(project: Project, drafts: ProjectDrafts, onError: (String?) -> Unit) {
    val shell = LocalDesktopShell.current
    val scope = rememberCoroutineScope()
    val c = Leash.colors
    var openReport by remember { mutableStateOf<ProjectReport?>(null) }

    if (project.reports.isEmpty()) {
        Box(Modifier.fillMaxSize().padding(20.dp), contentAlignment = Alignment.Center) {
            Text(stringResource(Res.string.proj_reports_empty), style = DeskType.of(12.5f), color = c.textTertiary)
        }
    } else {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(project.reports, key = { it.id }) { head ->
                Column(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(c.bgRaised)
                        .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                        .deskHover(10.dp)
                        .clickable {
                            drafts.markReportSeen(head.id)
                            scope.launch {
                                runCatching { shell.model.loadProjectReport(project.id, head.id) }
                                    .onSuccess { openReport = it }
                                    .onFailure { if (it !is CancellationException) onError(desktopErrorText(it)) }
                            }
                        }
                        .padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(head.title, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary)
                    Text(head.headline, style = DeskType.of(12f), color = c.textSecondary, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }

    val r = openReport
    DesktopSheet(visible = r != null, onDismiss = { openReport = null }, maxWidth = 600.dp) {
        if (r == null) return@DesktopSheet
        SheetHeader(r.head.title, close = { openReport = null }, subtitle = r.head.headline)
        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 460.dp)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(r.body, style = DeskType.of(13f), color = c.textPrimary)
        }
        SheetFooter(leading = {}) {
            DeskButton(stringResource(Res.string.proj_close), { openReport = null }, style = DeskButtonStyle.Prominent)
        }
    }
}
