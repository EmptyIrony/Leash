package dev.leash.personal.desktop.projects

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.CallSplit
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Commit
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Forum
import androidx.compose.material.icons.automirrored.outlined.InsertDriveFile
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.SwapHoriz
import androidx.compose.material.icons.rounded.AttachFile
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.RadioButtonUnchecked
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.loadProjectTask
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.core.protocol.ProjectOutput
import dev.leash.personal.core.protocol.ProjectOutputKind
import dev.leash.personal.core.protocol.ProjectPastSession
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectWorktree
import dev.leash.personal.core.protocol.ProjectWorktreeState
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.DesktopAttachmentLoader.ClipboardContent
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_active_time
import dev.leash.personal.desktop.res.proj_ahead
import dev.leash.personal.desktop.res.proj_back_esc
import dev.leash.personal.desktop.res.proj_can_merge_into
import dev.leash.personal.desktop.res.proj_check_failed
import dev.leash.personal.desktop.res.proj_check_passed
import dev.leash.personal.desktop.res.proj_copy_branch
import dev.leash.personal.desktop.res.proj_copy_command
import dev.leash.personal.desktop.res.proj_copy_hash
import dev.leash.personal.desktop.res.proj_copy_link
import dev.leash.personal.desktop.res.proj_copy_name
import dev.leash.personal.desktop.res.proj_copy_path
import dev.leash.personal.desktop.res.proj_dismiss
import dev.leash.personal.desktop.res.proj_entry_brief
import dev.leash.personal.desktop.res.proj_entry_coordinator
import dev.leash.personal.desktop.res.proj_entry_you
import dev.leash.personal.desktop.res.proj_from_base
import dev.leash.personal.desktop.res.proj_merged_into
import dev.leash.personal.desktop.res.proj_more
import dev.leash.personal.desktop.res.proj_open_conversation
import dev.leash.personal.desktop.res.proj_out_branches
import dev.leash.personal.desktop.res.proj_out_checks
import dev.leash.personal.desktop.res.proj_out_commits
import dev.leash.personal.desktop.res.proj_out_docs
import dev.leash.personal.desktop.res.proj_out_files
import dev.leash.personal.desktop.res.proj_out_links
import dev.leash.personal.desktop.res.proj_ready_mark_done
import dev.leash.personal.desktop.res.proj_record_earlier_hint
import dev.leash.personal.desktop.res.proj_record_empty
import dev.leash.personal.desktop.res.proj_record_empty_detail
import dev.leash.personal.desktop.res.proj_removed
import dev.leash.personal.desktop.res.proj_reply
import dev.leash.personal.desktop.res.proj_reply_delivered_hint
import dev.leash.personal.desktop.res.proj_reply_prompt
import dev.leash.personal.desktop.res.proj_section_earlier
import dev.leash.personal.desktop.res.proj_section_outputs
import dev.leash.personal.desktop.res.proj_section_record
import dev.leash.personal.desktop.res.proj_section_result
import dev.leash.personal.desktop.res.proj_section_worktree
import dev.leash.personal.desktop.res.proj_show_all_count
import dev.leash.personal.desktop.res.proj_show_less
import dev.leash.personal.desktop.res.proj_show_more
import dev.leash.personal.desktop.res.proj_started_at
import dev.leash.personal.desktop.res.proj_stop
import dev.leash.personal.desktop.res.proj_tab_tasks
import dev.leash.personal.desktop.res.proj_tools_count
import dev.leash.personal.desktop.res.proj_try_again
import dev.leash.personal.desktop.res.proj_turns_count
import dev.leash.personal.desktop.res.proj_uncommitted_changes
import dev.leash.personal.desktop.team.onRightClick
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskButton
import dev.leash.personal.desktop.ui.DeskButtonStyle
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.ui.chat.AttachmentPolicy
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
import dev.leash.personal.ui.markdown.MarkdownView
import dev.leash.personal.ui.projects.activeSeconds
import dev.leash.personal.ui.projects.hasOpenWorktree
import dev.leash.personal.ui.projects.needsYou
import dev.leash.personal.ui.projects.replyKey
import dev.leash.personal.ui.res.Res as SharedRes
import dev.leash.personal.ui.res.copy
import java.net.URI
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/**
 * Full Mac-style task page inside the right-hand project pane, ported from
 * `ios/Leash/Views/Projects/ProjectTaskDetailView.swift`, `MacProjectTaskDock.swift`,
 * `ProjectWorktreeStrip.swift`, `ProjectOutputsSection.swift`, `ProjectRecordTimeline.swift`,
 * and `ProjectReplyField.swift`.
 */
@Composable
internal fun DesktopProjectTaskPage(
    project: Project,
    task: ProjectTask,
    drafts: ProjectDrafts,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val shell = LocalDesktopShell.current
    val state by shell.model.state.collectAsState()
    val c = Leash.colors
    val stale = !state.isConnected

    var loadError by remember(task.id) { mutableStateOf<String?>(null) }
    var loadedAtMs by remember(task.id) { mutableLongStateOf(0L) }
    var attempt by remember(task.id) { mutableIntStateOf(0) }

    val entries = drafts.details[task.id]?.entries
    val sent = drafts.sentReplies[task.id].orEmpty()

    // Throttled 1 s reload matching ios `ProjectTaskPage.load()`.
    LaunchedEffect(project.id, task.id, task.updatedAt, !stale, attempt) {
        if (stale) return@LaunchedEffect
        val rest = 1000L - (Clock.now() - loadedAtMs)
        if (rest > 0L) delay(rest)
        loadedAtMs = Clock.now()
        try {
            val detail = shell.model.loadProjectTask(project.id, task.id)
            drafts.keepDetail(task.id, detail)
            loadError = null
            drafts.settle(task.id, detail.entries)
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Exception) {
            loadError = desktopErrorText(e)
        }
    }

    val openFile = LocalOpenFile.current

    val commands = remember(project, task, drafts, stale) {
        DesktopProjectTaskCommands(shell, drafts, project, task, stale)
    }

    Column(modifier.fillMaxSize().background(Desk.colors.sunkenBg)) {
        // Top navigation bar (ios `MacProjectTaskBar`, 34 dp + 1 dp hairline)
        Row(
            Modifier
                .fillMaxWidth()
                .height(34.dp)
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            DeskTooltip(stringResource(Res.string.proj_back_esc)) {
                Row(
                    Modifier
                        .height(26.dp)
                        .deskHover(6.dp)
                        .pressable(scale = PressScale.Compact, onClick = onBack)
                        .padding(horizontal = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Icon(
                        Icons.AutoMirrored.Rounded.KeyboardArrowLeft,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                        tint = c.textSecondary,
                    )
                    Text(
                        stringResource(Res.string.proj_tab_tasks),
                        style = DeskType.of(12.5f, FontWeight.Medium),
                        color = c.textPrimary,
                        maxLines = 1,
                    )
                }
            }
            Spacer(Modifier.weight(1f))
            val sid = task.sessionId
            if (sid != null) {
                DeskTooltip(stringResource(Res.string.proj_open_conversation)) {
                    Box(
                        Modifier
                            .size(28.dp)
                            .deskHover(6.dp)
                            .pressable(scale = PressScale.Compact, onClick = { shell.navigation.selection = sid }),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            Icons.Outlined.Forum,
                            contentDescription = stringResource(Res.string.proj_open_conversation),
                            modifier = Modifier.size(15.dp),
                            tint = c.textSecondary,
                        )
                    }
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))

        // Scrollable page body
        val scroll = rememberScrollState()
        val request = remember(task.sessionId, state.pending) {
            task.sessionId?.let { sid -> state.pendingFor(sid).firstOrNull() }
        }
        val agentLabel = state::agentLabel
        val agentState: (String) -> String? = { id -> state.agent(id)?.state }
        val nowMs = rememberProjectClockMs(active = (task.running || task.needsYou) && !stale, intervalMs = 30_000L)

        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(scroll)
                .padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            // 1. Header
            ProjectTaskHeader(task = task, agentLabel = agentLabel, stale = stale, nowMs = nowMs)

            // 2. Waiting block (if needsYou)
            if (task.needsYou) {
                val reason = task.wait?.reason ?: ProjectWaitReason.Question
                Box(Modifier.projectCardSurface(attention = true)) {
                    DesktopProjectWaitBody(
                        commands = commands,
                        reason = reason,
                        request = request,
                        agentLabel = agentLabel,
                        agentState = agentState,
                        stale = stale,
                        nowMs = nowMs,
                        isCard = false,
                        replying = task.id in drafts.replyOpenTasks,
                        onToggleReply = {
                            drafts.replyOpenTasks = drafts.replyOpenTasks + task.id
                            drafts.pendingReplyTaskId = task.id
                        },
                        onOpenTask = {},
                    )
                }
            }

            // 3. Per-task RPC errors
            ProjectTaskErrors(keys = listOf(task.id), drafts = drafts)

            // 4. Result (summary Markdown)
            val summary = task.summary?.trim().orEmpty()
            if (summary.isNotEmpty()) {
                ProjectTaskSection(title = stringResource(Res.string.proj_section_result)) {
                    var copyMenu by remember { mutableStateOf(false) }
                    Box(Modifier.fillMaxWidth().onRightClick { copyMenu = true }) {
                        MarkdownView(
                            text = summary,
                            onOpenFile = openFile,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        DropdownMenu(expanded = copyMenu, onDismissRequest = { copyMenu = false }, containerColor = c.panel) {
                            DropdownMenuItem(
                                text = { Text(stringResource(SharedRes.string.copy), style = DeskType.trayDetail) },
                                leadingIcon = { Icon(Icons.Outlined.ContentCopy, null, Modifier.size(15.dp)) },
                                onClick = {
                                    copyMenu = false
                                    copyTextWithToast(shell, summary)
                                },
                            )
                        }
                    }
                }
            }

            // 5. Worktree
            task.worktree?.let { wt ->
                ProjectTaskSection(title = stringResource(Res.string.proj_section_worktree)) {
                    ProjectWorktreeStrip(worktree = wt)
                }
            }

            // 6. Outputs
            if (task.outputs.isNotEmpty()) {
                ProjectTaskSection(title = stringResource(Res.string.proj_section_outputs), count = task.outputs.size) {
                    ProjectOutputsSection(
                        outputs = task.outputs,
                        onOpenPath = openFile,
                    )
                }
            }

            // 7. Record timeline
            ProjectTaskSection(title = stringResource(Res.string.proj_section_record)) {
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    when {
                        entries != null && (entries.isNotEmpty() || sent.isNotEmpty()) -> {
                            ProjectRecordTimeline(
                                project = project,
                                entries = entries,
                                sent = sent,
                                agentLabel = agentLabel,
                                onOpenFile = openFile,
                            )
                        }
                        entries != null -> {
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(stringResource(Res.string.proj_record_empty), style = DeskType.trayBody, color = c.textTertiary)
                                Text(stringResource(Res.string.proj_record_empty_detail), style = DeskType.trayBody, color = c.textTertiary)
                            }
                        }
                        else -> {
                            if (loadError == null) {
                                Box(Modifier.fillMaxWidth().heightIn(min = 44.dp), contentAlignment = Alignment.Center) {
                                    Spinner(size = 16.dp, color = c.textSecondary)
                                }
                            }
                            if (sent.isNotEmpty()) {
                                ProjectRecordTimeline(
                                    project = project,
                                    entries = emptyList(),
                                    sent = sent,
                                    agentLabel = agentLabel,
                                    onOpenFile = openFile,
                                )
                            }
                        }
                    }
                    loadError?.let { msg ->
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(Icons.Rounded.Warning, null, Modifier.size(14.dp), tint = c.danger)
                            Text(msg, style = DeskType.trayDetail, color = c.textPrimary, modifier = Modifier.weight(1f))
                            DeskButton(
                                text = stringResource(Res.string.proj_try_again),
                                onClick = { attempt += 1 },
                                style = DeskButtonStyle.Secondary,
                                enabled = !stale,
                            )
                        }
                    }
                }
            }

            // 8. Earlier Conversations
            if (task.earlier.isNotEmpty()) {
                ProjectTaskSection(title = stringResource(Res.string.proj_section_earlier)) {
                    ProjectEarlierConversations(
                        earlier = task.earlier,
                        agentLabel = agentLabel,
                        onOpenSession = { shell.navigation.selection = it },
                    )
                }
            }
        }

        // Bottom dock (ios `MacProjectTaskDock`)
        MacProjectTaskDock(
            commands = commands,
            task = task,
            drafts = drafts,
        )
    }
}

@Composable
private fun ProjectTaskSection(
    title: String,
    count: Int? = null,
    content: @Composable () -> Unit,
) {
    val c = Leash.colors
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.padding(start = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                title.uppercase(),
                style = DeskType.of(11f, FontWeight.SemiBold),
                color = c.textTertiary,
                maxLines = 1,
            )
            if (count != null) {
                Text(count.toString(), style = DeskType.meta.tabular(), color = c.textTertiary)
            }
        }
        content()
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ProjectTaskHeader(
    task: ProjectTask,
    agentLabel: (String) -> String,
    stale: Boolean,
    nowMs: Long,
) {
    val c = Leash.colors

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SelectionContainer {
            Text(
                task.title,
                style = DeskType.of(17f, FontWeight.SemiBold),
                color = c.textPrimary,
            )
        }
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            ProjectStatusPill(task = task, agentLabel = agentLabel, stale = stale)
            Row(
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                AgentIcon(agent = task.agent, size = 12.dp, modifier = Modifier.padding(top = 1.5.dp))
                val activeSec = task.activeSeconds(nowMs)
                val parts = buildList {
                    add(agentLabel(task.agent))
                    add(stringResource(Res.string.proj_started_at, projectRelativeAgeText(task.createdAt, nowMs)))
                    if (activeSec >= 1.0) add(stringResource(Res.string.proj_active_time, projectActiveDurationText(activeSec)))
                    if (task.stats.turns > 0L) {
                        val n = task.stats.turns.toInt()
                        add(pluralStringResource(Res.plurals.proj_turns_count, n, n))
                    }
                    if (task.stats.tools > 0L) {
                        val n = task.stats.tools.toInt()
                        add(pluralStringResource(Res.plurals.proj_tools_count, n, n))
                    }
                }
                DotSeparatedMetaFlow(parts = parts)
            }
        }
        if (task.status == ProjectTaskStatus.Working) {
            ProjectTaskStepLine(
                step = task.step,
                live = task.running && task.handoff == null && !stale,
            )
        }
    }
}

/**
 * Wraps `·`-separated metadata phrases across lines without splitting a phrase mid-word or leaving a stray `·`
 * at a line start/end.
 */
@Composable
private fun DotSeparatedMetaFlow(parts: List<String>, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val style = DeskType.meta.tabular()
    Layout(
        modifier = modifier,
        content = {
            parts.forEachIndexed { index, part ->
                Text(part, style = style, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (index < parts.lastIndex) {
                    Text("·", style = style, color = c.textSecondary, maxLines = 1)
                }
            }
        },
    ) { measurables, constraints ->
        val maxW = constraints.maxWidth
        val gap = 5.dp.roundToPx()
        val lineGap = 2.dp.roundToPx()
        val childConstraints = constraints.copy(minWidth = 0, minHeight = 0)
        val itemPlaceables = ArrayList<androidx.compose.ui.layout.Placeable>(parts.size)
        val sepPlaceables = ArrayList<androidx.compose.ui.layout.Placeable>((parts.size - 1).coerceAtLeast(0))
        var mIdx = 0
        for (i in parts.indices) {
            itemPlaceables += measurables[mIdx++].measure(childConstraints)
            if (i < parts.lastIndex) {
                sepPlaceables += measurables[mIdx++].measure(childConstraints)
            }
        }
        val placements = ArrayList<Triple<androidx.compose.ui.layout.Placeable, Int, Int>>()
        var x = 0
        var y = 0
        var lineH = 0
        var usedW = 0
        for (i in itemPlaceables.indices) {
            val item = itemPlaceables[i]
            val sep = if (i > 0) sepPlaceables[i - 1] else null
            val needX = if (x == 0 || sep == null) item.width else gap + sep.width + gap + item.width
            if (x > 0 && x + needX > maxW) {
                usedW = maxOf(usedW, x)
                x = 0
                y += lineH + lineGap
                lineH = 0
            }
            if (x > 0 && sep != null) {
                x += gap
                placements += Triple(sep, x, y)
                x += sep.width + gap
                lineH = maxOf(lineH, sep.height)
            }
            placements += Triple(item, x, y)
            x += item.width
            lineH = maxOf(lineH, item.height)
        }
        usedW = maxOf(usedW, x)
        val totalH = if (itemPlaceables.isEmpty()) 0 else y + lineH
        layout(usedW.coerceIn(constraints.minWidth, maxW), totalH.coerceIn(constraints.minHeight, constraints.maxHeight)) {
            for ((p, px, py) in placements) p.placeRelative(px, py)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ProjectWorktreeStrip(worktree: ProjectWorktree) {
    val shell = LocalDesktopShell.current
    val c = Leash.colors
    var menuOpen by remember { mutableStateOf(false) }

    Box(Modifier.fillMaxWidth().onRightClick { menuOpen = true }) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(
                Icons.AutoMirrored.Outlined.CallSplit,
                contentDescription = null,
                modifier = Modifier.padding(top = 2.dp).size(14.dp),
                tint = c.textSecondary,
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                SelectionContainer {
                    Text(
                        worktree.branch,
                        style = DeskType.of(12f, mono = true),
                        color = c.textPrimary,
                        maxLines = 2,
                        overflow = TextOverflow.MiddleEllipsis,
                    )
                }
                when (worktree.state) {
                    ProjectWorktreeState.Active -> {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                            itemVerticalAlignment = Alignment.CenterVertically,
                        ) {
                            Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(stringResource(Res.string.proj_from_base, worktree.base), style = DeskType.meta, color = c.textSecondary)
                                if (worktree.ahead > 0L) {
                                    Text("·", style = DeskType.meta, color = c.textSecondary)
                                    Text(stringResource(Res.string.proj_ahead, worktree.ahead.toInt()), style = DeskType.meta.tabular(), color = c.textSecondary)
                                }
                            }
                            if (worktree.dirty) {
                                Row(
                                    Modifier
                                        .background(c.attention.copy(alpha = 0.14f), LeashShapes.capsule)
                                        .padding(horizontal = 7.dp, vertical = 2.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Icon(Icons.Rounded.Edit, null, Modifier.size(11.dp), tint = c.attention)
                                    Text(stringResource(Res.string.proj_uncommitted_changes), style = DeskType.meta, color = c.textPrimary, maxLines = 1)
                                }
                            }
                        }
                    }
                    ProjectWorktreeState.Merged -> {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            Icon(Icons.Rounded.CheckCircle, null, Modifier.size(13.dp), tint = c.success)
                            Text(stringResource(Res.string.proj_merged_into, worktree.base), style = DeskType.meta, color = c.textSecondary)
                        }
                    }
                    ProjectWorktreeState.Removed -> {
                        Text(stringResource(Res.string.proj_removed), style = DeskType.meta, color = c.textTertiary)
                    }
                }
            }
        }

        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }, containerColor = c.panel) {
            DropdownMenuItem(
                text = { Text(stringResource(Res.string.proj_copy_branch), style = DeskType.trayDetail) },
                leadingIcon = { Icon(Icons.AutoMirrored.Outlined.CallSplit, null, Modifier.size(15.dp)) },
                onClick = {
                    menuOpen = false
                    copyTextWithToast(shell, worktree.branch)
                },
            )
            DropdownMenuItem(
                text = { Text(stringResource(Res.string.proj_copy_path), style = DeskType.trayDetail) },
                leadingIcon = { Icon(Icons.Outlined.ContentCopy, null, Modifier.size(15.dp)) },
                onClick = {
                    menuOpen = false
                    copyTextWithToast(shell, worktree.path)
                },
            )
        }
    }
}

private val OutputKindOrder = listOf(
    ProjectOutputKind.Check,
    ProjectOutputKind.Commit,
    ProjectOutputKind.Branch,
    ProjectOutputKind.File,
    ProjectOutputKind.Doc,
    ProjectOutputKind.Link,
)

@Composable
private fun ProjectOutputsSection(
    outputs: List<ProjectOutput>,
    onOpenPath: (String) -> Unit,
    limit: Int = 6,
) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        for (kind in OutputKindOrder) {
            val items = outputs.filter { it.kind == kind }
            if (items.isNotEmpty()) {
                ProjectOutputGroup(kind = kind, items = items, limit = limit, onOpenPath = onOpenPath)
            }
        }
    }
}

@Composable
private fun ProjectOutputGroup(
    kind: ProjectOutputKind,
    items: List<ProjectOutput>,
    limit: Int,
    onOpenPath: (String) -> Unit,
) {
    val c = Leash.colors
    var expanded by remember(kind) { mutableStateOf(false) }
    val kindTitle = when (kind) {
        ProjectOutputKind.File -> stringResource(Res.string.proj_out_files)
        ProjectOutputKind.Commit -> stringResource(Res.string.proj_out_commits)
        ProjectOutputKind.Branch -> stringResource(Res.string.proj_out_branches)
        ProjectOutputKind.Doc -> stringResource(Res.string.proj_out_docs)
        ProjectOutputKind.Check -> stringResource(Res.string.proj_out_checks)
        ProjectOutputKind.Link -> stringResource(Res.string.proj_out_links)
    }

    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Text(kindTitle, style = DeskType.of(11.5f, FontWeight.SemiBold), color = c.textSecondary)
            Text(items.size.toString(), style = DeskType.meta.tabular(), color = c.textTertiary)
        }
        val visible = if (expanded) items else items.take(limit)
        for (item in visible) {
            ProjectOutputRow(output = item, onOpenPath = onOpenPath)
        }
        if (items.size > limit && !expanded) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 30.dp)
                    .deskHover(6.dp)
                    .clickable { expanded = true }
                    .padding(horizontal = 6.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                Text(
                    stringResource(Res.string.proj_show_all_count, items.size),
                    style = DeskType.of(12f, FontWeight.Medium),
                    color = c.accent,
                )
            }
        }
    }
}

@Composable
private fun ProjectOutputRow(
    output: ProjectOutput,
    onOpenPath: (String) -> Unit,
) {
    val shell = LocalDesktopShell.current
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val nowMs = rememberProjectClockMs(active = false)
    var menuOpen by remember { mutableStateOf(false) }

    val urlHost = remember(output.kind, output.target) {
        if (output.kind == ProjectOutputKind.Link) {
            runCatching {
                val u = URI(output.target)
                val scheme = u.scheme?.lowercase()
                if (scheme == "http" || scheme == "https") u.host else null
            }.getOrNull()
        } else null
    }
    val detail = if (output.target == output.label || output.kind == ProjectOutputKind.Commit) null else output.target

    val act: () -> Unit = {
        when (output.kind) {
            ProjectOutputKind.Check, ProjectOutputKind.Commit, ProjectOutputKind.Branch ->
                copyTextWithToast(shell, output.target)
            ProjectOutputKind.File, ProjectOutputKind.Doc ->
                onOpenPath(output.target)
            ProjectOutputKind.Link -> {
                if (urlHost != null) {
                    scope.launch {
                        if (!DesktopOpener.openUrl(output.target)) copyTextWithToast(shell, output.target)
                    }
                } else {
                    copyTextWithToast(shell, output.target)
                }
            }
        }
    }

    Box(Modifier.fillMaxWidth().onRightClick { menuOpen = true }) {
        DeskTooltip(output.target) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 30.dp)
                    .deskHover(6.dp)
                    .pressable(onClick = act)
                    .padding(horizontal = 6.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(Modifier.width(20.dp), contentAlignment = Alignment.Center) {
                    when (output.kind) {
                        ProjectOutputKind.Check -> when (output.passed) {
                            true -> Icon(Icons.Rounded.Verified, null, Modifier.size(14.dp), tint = c.success)
                            false -> Icon(Icons.Rounded.Cancel, null, Modifier.size(14.dp), tint = c.danger)
                            null -> Icon(Icons.Rounded.RadioButtonUnchecked, null, Modifier.size(14.dp), tint = c.textTertiary)
                        }
                        ProjectOutputKind.Commit -> Icon(Icons.Outlined.Commit, null, Modifier.size(14.dp), tint = c.textSecondary)
                        ProjectOutputKind.Branch -> Icon(Icons.AutoMirrored.Outlined.CallSplit, null, Modifier.size(14.dp), tint = c.textSecondary)
                        ProjectOutputKind.File -> Icon(Icons.AutoMirrored.Outlined.InsertDriveFile, null, Modifier.size(14.dp), tint = c.textSecondary)
                        ProjectOutputKind.Doc -> Icon(Icons.Outlined.Description, null, Modifier.size(14.dp), tint = c.textSecondary)
                        ProjectOutputKind.Link -> Icon(Icons.Outlined.Link, null, Modifier.size(14.dp), tint = c.textSecondary)
                    }
                }
                OutputWordsRow(
                    label = output.label,
                    detail = detail,
                    modifier = Modifier.weight(1f),
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    when (output.kind) {
                        ProjectOutputKind.Check -> output.passed?.let { passed ->
                            Text(
                                stringResource(if (passed) Res.string.proj_check_passed else Res.string.proj_check_failed),
                                style = DeskType.stats,
                                color = if (passed) c.success else c.danger,
                                maxLines = 1,
                            )
                        }
                        ProjectOutputKind.Commit -> Text(
                            output.target.take(7),
                            style = DeskType.of(11f, mono = true),
                            color = c.textSecondary,
                            maxLines = 1,
                        )
                        ProjectOutputKind.File -> ProjectDiffStat(files = 0L, adds = output.adds ?: 0L, dels = output.dels ?: 0L)
                        ProjectOutputKind.Link -> urlHost?.let {
                            Text(it, style = DeskType.stats, color = c.textSecondary, maxLines = 1)
                        }
                        ProjectOutputKind.Branch, ProjectOutputKind.Doc -> Unit
                    }
                    Text(
                        projectRelativeAgeText(output.at, nowMs),
                        style = DeskType.stats,
                        color = c.textTertiary,
                        maxLines = 1,
                    )
                }
            }
        }

        val copyMenuLabel = when (output.kind) {
            ProjectOutputKind.Check -> stringResource(Res.string.proj_copy_command)
            ProjectOutputKind.Commit -> stringResource(Res.string.proj_copy_hash)
            ProjectOutputKind.Branch -> stringResource(Res.string.proj_copy_name)
            ProjectOutputKind.File, ProjectOutputKind.Doc -> stringResource(Res.string.proj_copy_path)
            ProjectOutputKind.Link -> stringResource(Res.string.proj_copy_link)
        }
        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }, containerColor = c.panel) {
            DropdownMenuItem(
                text = { Text(copyMenuLabel, style = DeskType.trayDetail) },
                leadingIcon = { Icon(Icons.Outlined.ContentCopy, null, Modifier.size(15.dp)) },
                onClick = {
                    menuOpen = false
                    copyTextWithToast(shell, output.target)
                },
            )
        }
    }
}

/**
 * Output row's label and optional mono detail path/command: gives [label] layout priority (matching Mac's
 * `.layoutPriority(1)` in `ProjectOutputsSection.swift`) and shows [detail] only when enough width remains to read it.
 */
@Composable
private fun OutputWordsRow(
    label: String,
    detail: String?,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    Layout(
        modifier = modifier,
        content = {
            Text(
                label,
                style = DeskType.trayBody,
                color = c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.MiddleEllipsis,
            )
            if (detail != null) {
                Text(
                    detail,
                    style = DeskType.of(11f, mono = true),
                    color = c.textTertiary,
                    maxLines = 1,
                    overflow = TextOverflow.MiddleEllipsis,
                )
            }
        },
    ) { measurables, constraints ->
        val maxW = constraints.maxWidth
        val gap = 8.dp.roundToPx()
        val minDetailW = 40.dp.roundToPx()
        val labelPlaceable = measurables[0].measure(constraints.copy(minWidth = 0, minHeight = 0))
        val remaining = maxW - labelPlaceable.width - gap
        val detailPlaceable = if (measurables.size > 1 && remaining >= minDetailW) {
            measurables[1].measure(constraints.copy(minWidth = 0, maxWidth = remaining, minHeight = 0))
        } else {
            null
        }
        val height = maxOf(labelPlaceable.height, detailPlaceable?.height ?: 0)
        val width = if (detailPlaceable != null) {
            (labelPlaceable.width + gap + detailPlaceable.width).coerceIn(constraints.minWidth, maxW)
        } else {
            labelPlaceable.width.coerceIn(constraints.minWidth, maxW)
        }
        layout(width, height.coerceIn(constraints.minHeight, constraints.maxHeight)) {
            labelPlaceable.placeRelative(0, (height - labelPlaceable.height) / 2)
            detailPlaceable?.placeRelative(labelPlaceable.width + gap, (height - detailPlaceable.height) / 2)
        }
    }
}

@Composable
private fun ProjectRecordTimeline(
    project: Project,
    entries: List<ProjectEntry>,
    sent: List<SentProjectReply>,
    agentLabel: (String) -> String,
    onOpenFile: (String) -> Unit,
) {
    val c = Leash.colors
    var showsAll by remember(project.id) { mutableStateOf(false) }
    val recent = 20
    val most = 100
    val folds = !showsAll && entries.size > recent + 5
    val head = if (folds) entries.take(1) else entries
    val tail = if (folds) entries.takeLast(recent) else emptyList()
    val lastEntryId = if (sent.isEmpty()) entries.lastOrNull()?.id else null

    Column(Modifier.fillMaxWidth()) {
        for (entry in head) {
            ProjectRecordRow(
                project = project,
                entry = entry,
                isLast = entry.id == lastEntryId,
                agentLabel = agentLabel,
                onOpenFile = onOpenFile,
            )
        }
        if (folds) {
            ProjectRecordLine(
                isLast = false,
                node = { Icon(Icons.Outlined.MoreHoriz, null, Modifier.size(12.dp), tint = c.textTertiary) },
            ) {
                Box(
                    Modifier
                        .heightIn(min = 24.dp)
                        .clickable { showsAll = true }
                        .padding(vertical = 2.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    Text(
                        stringResource(Res.string.proj_show_all_count, entries.size),
                        style = DeskType.of(12f, FontWeight.Medium),
                        color = c.accent,
                    )
                }
            }
        }
        for (entry in tail) {
            ProjectRecordRow(
                project = project,
                entry = entry,
                isLast = entry.id == lastEntryId,
                agentLabel = agentLabel,
                onOpenFile = onOpenFile,
            )
        }
        for ((idx, reply) in sent.withIndex()) {
            ProjectSentRow(reply = reply, isLast = idx == sent.lastIndex)
        }
        if (entries.size >= most) {
            Text(
                stringResource(Res.string.proj_record_earlier_hint),
                style = DeskType.meta,
                color = c.textTertiary,
                modifier = Modifier.padding(top = 4.dp),
            )
        }
    }
}

@Composable
private fun ProjectRecordLine(
    isLast: Boolean,
    node: @Composable () -> Unit,
    content: @Composable () -> Unit,
) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().height(IntrinsicSize.Min),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Column(
            Modifier.width(20.dp).fillMaxHeight(),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(
                Modifier.size(20.dp).clip(CircleShape).background(c.panel),
                contentAlignment = Alignment.Center,
            ) {
                node()
            }
            if (!isLast) {
                Box(Modifier.width(1.dp).weight(1f).background(Desk.colors.hairline))
            }
        }
        Box(Modifier.weight(1f).padding(bottom = if (isLast) 0.dp else 16.dp)) {
            content()
        }
    }
}

@Composable
private fun ProjectRecordRow(
    project: Project,
    entry: ProjectEntry,
    isLast: Boolean,
    agentLabel: (String) -> String,
    onOpenFile: (String) -> Unit,
) {
    val c = Leash.colors
    val nowMs = rememberProjectClockMs(active = false)
    val text = entry.text?.trim().orEmpty()
    val statusVis = entry.status?.let { projectStatusVisual(it, entry.reason) }
    val tintColor = projectTintColor(project.tint)

    ProjectRecordLine(
        isLast = isLast,
        node = {
            when (entry.kind) {
                ProjectEntryKind.Brief -> Icon(Icons.Outlined.Description, null, Modifier.size(12.dp), tint = c.textSecondary)
                ProjectEntryKind.Coordinator -> Box(
                    Modifier.size(20.dp).clip(CircleShape).background(tintColor.copy(alpha = 0.20f)),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        project.name.firstOrNull()?.uppercaseChar()?.toString().orEmpty(),
                        style = DeskType.of(10f, FontWeight.Bold),
                        color = tintColor,
                    )
                }
                ProjectEntryKind.You -> Icon(Icons.Rounded.Person, null, Modifier.size(12.dp), tint = c.accent)
                ProjectEntryKind.Agent -> AgentIcon(agent = entry.agent.orEmpty(), size = 14.dp)
                ProjectEntryKind.Status -> Icon(
                    statusVis?.icon ?: Icons.Rounded.RadioButtonUnchecked,
                    null,
                    Modifier.size(12.dp),
                    tint = statusVis?.color ?: c.textTertiary,
                )
                ProjectEntryKind.Handoff -> Icon(Icons.Outlined.SwapHoriz, null, Modifier.size(12.dp), tint = c.accent)
            }
        },
    ) {
        Column(Modifier.fillMaxWidth().heightIn(min = 20.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val title = when (entry.kind) {
                    ProjectEntryKind.Brief -> stringResource(Res.string.proj_entry_brief)
                    ProjectEntryKind.Coordinator -> stringResource(Res.string.proj_entry_coordinator)
                    ProjectEntryKind.You -> stringResource(Res.string.proj_entry_you)
                    ProjectEntryKind.Agent -> entry.agent?.let(agentLabel).orEmpty()
                    ProjectEntryKind.Status -> statusVis?.label.orEmpty()
                    ProjectEntryKind.Handoff -> "${entry.agent?.let(agentLabel).orEmpty()} → ${entry.to?.let(agentLabel).orEmpty()}"
                }
                Text(
                    title,
                    style = DeskType.of(12f, FontWeight.SemiBold),
                    color = c.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    projectRelativeAgeText(entry.at, nowMs),
                    style = DeskType.meta.tabular(),
                    color = c.textTertiary,
                    maxLines = 1,
                )
            }
            if (text.isNotEmpty()) {
                when (entry.kind) {
                    ProjectEntryKind.Brief, ProjectEntryKind.Handoff -> ProjectRecordFold(text = text, lines = 4) {
                        MarkdownView(text = text, onOpenFile = onOpenFile)
                    }
                    ProjectEntryKind.Agent -> ProjectRecordFold(text = text, lines = 6) {
                        MarkdownView(text = text, onOpenFile = onOpenFile)
                    }
                    ProjectEntryKind.Coordinator, ProjectEntryKind.You -> ProjectRecordFold(text = text, lines = 6) {
                        Text(text, style = DeskType.trayBody, color = c.textSecondary)
                    }
                    ProjectEntryKind.Status -> Text(text, style = DeskType.trayBody, color = c.textSecondary)
                }
            }
            entry.work?.let { work ->
                val dur = projectActiveDurationText(work.ms / 1000.0)
                val n = work.tools.toInt()
                val tools = pluralStringResource(Res.plurals.proj_tools_count, n, n)
                Text("$dur · $tools", style = DeskType.stats, color = c.textTertiary)
            }
        }
    }
}

@Composable
private fun ProjectSentRow(reply: SentProjectReply, isLast: Boolean) {
    val c = Leash.colors
    Box(Modifier.alpha(0.55f)) {
        ProjectRecordLine(
            isLast = isLast,
            node = { Icon(Icons.Rounded.Person, null, Modifier.size(12.dp), tint = c.accent) },
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(Res.string.proj_entry_you), style = DeskType.of(12f, FontWeight.SemiBold), color = c.textPrimary)
                if (reply.text.isNotEmpty()) {
                    Text(reply.text, style = DeskType.trayBody, color = c.textSecondary)
                }
                if (reply.attachments > 0) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Icon(Icons.Rounded.AttachFile, null, Modifier.size(12.dp), tint = c.textTertiary)
                        Text(reply.attachments.toString(), style = DeskType.meta.tabular(), color = c.textTertiary)
                    }
                }
            }
        }
    }
}

@Composable
private fun ProjectRecordFold(
    text: String,
    lines: Int,
    content: @Composable () -> Unit,
) {
    val shell = LocalDesktopShell.current
    val c = Leash.colors
    val shouldFold = remember(text, lines) {
        text.lines().size > lines + 1 || text.length > lines * 64
    }
    var expanded by remember(text) { mutableStateOf(false) }
    val chevronDeg by animateFloatAsState(if (expanded) 180f else 0f, Motion.disclose(), label = "recordFoldChevron")
    var copyMenu by remember { mutableStateOf(false) }

    Box(Modifier.fillMaxWidth().onRightClick { copyMenu = true }) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (!shouldFold || expanded) {
                content()
            } else {
                Text(
                    cleanSummaryHeadline(text),
                    style = DeskType.trayBody,
                    color = c.textSecondary,
                    maxLines = lines,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (shouldFold) {
                Row(
                    Modifier
                        .clip(ContinuousShape(4.dp))
                        .clickable { expanded = !expanded }
                        .padding(vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    Text(
                        stringResource(if (expanded) Res.string.proj_show_less else Res.string.proj_show_more),
                        style = DeskType.of(11.5f, FontWeight.SemiBold),
                        color = c.textSecondary,
                    )
                    Icon(
                        Icons.Rounded.KeyboardArrowDown,
                        contentDescription = null,
                        modifier = Modifier.size(13.dp).rotate(chevronDeg),
                        tint = c.textSecondary,
                    )
                }
            }
        }
        DropdownMenu(expanded = copyMenu, onDismissRequest = { copyMenu = false }, containerColor = c.panel) {
            DropdownMenuItem(
                text = { Text(stringResource(SharedRes.string.copy), style = DeskType.trayDetail) },
                leadingIcon = { Icon(Icons.Outlined.ContentCopy, null, Modifier.size(15.dp)) },
                onClick = {
                    copyMenu = false
                    copyTextWithToast(shell, text)
                },
            )
        }
    }
}

@Composable
private fun ProjectEarlierConversations(
    earlier: List<ProjectPastSession>,
    agentLabel: (String) -> String,
    onOpenSession: (String) -> Unit,
) {
    val c = Leash.colors
    val dateFmt = remember { DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT) }
    Column(Modifier.fillMaxWidth()) {
        for (session in earlier.asReversed()) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 30.dp)
                    .deskHover(6.dp)
                    .pressable(onClick = { onOpenSession(session.sessionId) })
                    .padding(horizontal = 8.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                AgentIcon(agent = session.agent, size = 12.dp)
                Text(
                    "${agentLabel(session.agent)} · ${dateFmt.format(Date(session.since))}",
                    style = DeskType.trayBody,
                    color = c.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Icon(
                    Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                    contentDescription = null,
                    modifier = Modifier.size(14.dp),
                    tint = c.textTertiary,
                )
            }
        }
    }
}

/** Bottom dock on the task page (ios `MacProjectTaskDock`): actions in one row + collapsible reply field opened from Reply. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun MacProjectTaskDock(
    commands: DesktopProjectTaskCommands,
    task: ProjectTask,
    drafts: ProjectDrafts,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val sixDpPx = with(LocalDensity.current) { 6.dp.roundToPx() }
    val takesIn = task.status == ProjectTaskStatus.ReadyForReview ||
        (task.status == ProjectTaskStatus.Done && task.hasOpenWorktree)
    val replying = task.id in drafts.replyOpenTasks ||
        drafts.hasReplyDraft(task.id) ||
        task.id in drafts.sending ||
        task.replyKey in drafts.cardErrors
    var moreMenu by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxWidth().background(Desk.colors.sunkenBg)) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))
        Column(
            Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            FlowRow(
                Modifier.fillMaxWidth().heightIn(min = 28.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                if (takesIn) {
                    val wt = task.worktree
                    val statusText = if (wt != null && wt.state == ProjectWorktreeState.Active) {
                        stringResource(Res.string.proj_can_merge_into, wt.base)
                    } else {
                        stringResource(Res.string.proj_ready_mark_done)
                    }
                    Row(
                        Modifier.weight(1f, fill = true),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Icon(
                            projectStatusIcon(task.status),
                            contentDescription = null,
                            modifier = Modifier.size(12.dp),
                            tint = projectStatusColor(task.status),
                        )
                        Text(
                            statusText,
                            style = DeskType.meta,
                            color = c.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                } else {
                    Spacer(Modifier.weight(1f))
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Box {
                        DeskTooltip(stringResource(Res.string.proj_more)) {
                            Box(
                                Modifier
                                    .size(26.dp)
                                    .clip(ContinuousShape(6.dp))
                                    .background(c.textPrimary.copy(alpha = 0.08f))
                                    .border(1.dp, Desk.colors.hairline, ContinuousShape(6.dp))
                                    .deskHover(6.dp)
                                    .pressable(enabled = !commands.isBusy, scale = PressScale.Compact, onClick = { moreMenu = true }),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.Outlined.MoreHoriz, stringResource(Res.string.proj_more), Modifier.size(15.dp), tint = c.textPrimary)
                            }
                        }
                        DesktopProjectTaskMenu(
                            expanded = moreMenu,
                            onDismiss = { moreMenu = false },
                            commands = commands,
                        )
                    }
                    if (task.running) {
                        DeskButton(
                            text = stringResource(Res.string.proj_stop),
                            onClick = { commands.stop() },
                            style = DeskButtonStyle.Secondary,
                            enabled = commands.canStop && !commands.isBusy,
                        )
                    }
                    if (!replying) {
                        DeskButton(
                            text = stringResource(Res.string.proj_reply),
                            onClick = {
                                drafts.replyOpenTasks = drafts.replyOpenTasks + task.id
                                drafts.pendingReplyTaskId = task.id
                            },
                            style = DeskButtonStyle.Secondary,
                            enabled = commands.canReply,
                        )
                    }
                    if (takesIn) {
                        DesktopProjectTaskNextButton(
                            commands = commands,
                            prominent = true,
                        )
                    }
                }
            }

            AnimatedVisibility(
                visible = replying,
                enter = Motion.revealEnter(reduced, sixDpPx),
                exit = Motion.revealExit(reduced),
            ) {
                DesktopProjectReplyField(
                    task = task,
                    drafts = drafts,
                    commands = commands,
                    onClose = {
                        drafts.replyOpenTasks = drafts.replyOpenTasks - task.id
                    },
                )
            }
        }
    }
}

/** Multi-line reply field docked at the bottom of the task page (ios `ProjectReplyField`). */
@Composable
private fun DesktopProjectReplyField(
    task: ProjectTask,
    drafts: ProjectDrafts,
    commands: DesktopProjectTaskCommands,
    onClose: () -> Unit,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val sixDpPx = with(LocalDensity.current) { 6.dp.roundToPx() }
    val text = drafts.replies[task.id].orEmpty()
    val sending = task.id in drafts.sending
    val attachments = drafts.attachments(task.id)
    val error = drafts.cardErrors[task.replyKey]
    val canSend = commands.canReply && !sending && (text.isNotBlank() || !attachments.isEmpty)
    val focusRequester = remember(task.id) { FocusRequester() }
    var focused by remember(task.id) { mutableStateOf(false) }
    var dropTargeted by remember(task.id) { mutableStateOf(false) }
    val sources = LocalAttachmentSources.current

    LaunchedEffect(drafts.pendingReplyTaskId, task.id) {
        if (drafts.pendingReplyTaskId == task.id) {
            drafts.pendingReplyTaskId = null
            delay(180L)
            runCatching { focusRequester.requestFocus() }
        }
    }

    val sendNow: () -> Unit = {
        if (canSend) {
            commands.sendReply(text, attachments) {
                if (!drafts.hasReplyDraft(task.id)) {
                    drafts.replyOpenTasks = drafts.replyOpenTasks - task.id
                }
            }
        }
    }

    /** True when the clipboard holds something else than text. */
    fun paste(): Boolean = when (val clip = sources.clipboard()) {
        is ClipboardContent.Files -> { commands.attachFiles(clip.files); true }
        is ClipboardContent.Picture -> commands.attachPicture(clip.image)
        null -> false
    }

    Box(
        Modifier.replyDropTarget(
            takes = { commands.canAttach && drafts.openTaskId == task.id },
            onOver = { dropTargeted = it },
            onDrop = commands::attachFiles,
        ),
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .alpha(if (commands.canReply) 1f else 0.5f)
                .clip(ContinuousShape(DeskRadius.card))
                .background(c.panel)
                .border(
                    1.dp,
                    if (dropTargeted) c.accent else if (focused) c.accent.copy(alpha = 0.55f) else Desk.colors.cardBorder,
                    ContinuousShape(DeskRadius.card),
                )
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            AnimatedVisibility(error != null, enter = Motion.layoutEnter(reduced), exit = Motion.layoutExit(reduced)) {
                lastShown(error)?.let { ReplyErrorLine(it, stringResource(Res.string.proj_dismiss)) { drafts.cardErrors.remove(task.replyKey) } }
            }
            AnimatedVisibility(!attachments.isEmpty, enter = Motion.layoutEnter(reduced), exit = Motion.layoutExit(reduced)) {
                lastShown(attachments.takeUnless { it.isEmpty })?.let { ReplyAttachmentStrip(it, uploading = sending, onRemove = { those -> drafts.detach(task.id, those) }) }
            }
            AnimatedVisibility(
                visible = task.running && (focused || canSend),
                enter = Motion.revealEnter(reduced, sixDpPx),
                exit = Motion.revealExit(reduced),
            ) {
                Text(
                    stringResource(Res.string.proj_reply_delivered_hint),
                    style = DeskType.meta,
                    color = c.textSecondary,
                    modifier = Modifier.padding(horizontal = 2.dp),
                )
            }
            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                ReplyAddMenu(
                    enabled = commands.canAttach,
                    photos = commands.takesPictures && attachments.pictures.size < AttachmentPolicy.MAX_PHOTOS,
                    onPick = commands::attachFiles,
                )
                Box(
                    Modifier
                        .weight(1f)
                        .heightIn(min = 26.dp, max = 104.dp)
                        .padding(horizontal = 2.dp, vertical = 4.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    if (text.isEmpty()) {
                        Text(
                            stringResource(Res.string.proj_reply_prompt),
                            style = DeskType.trayBody,
                            color = c.textTertiary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    BasicTextField(
                        value = text,
                        onValueChange = { drafts.replies[task.id] = it },
                        enabled = commands.canReply && !sending,
                        textStyle = DeskType.trayBody.copy(color = c.textPrimary),
                        cursorBrush = SolidColor(c.accent),
                        maxLines = 5,
                        modifier = Modifier
                            .fillMaxWidth()
                            .focusRequester(focusRequester)
                            .onFocusChanged { focused = it.isFocused }
                            .onPreviewKeyEvent { e ->
                                if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                                when {
                                    (e.key == Key.Enter || e.key == Key.NumPadEnter) && !e.isShiftPressed -> {
                                        if (canSend) sendNow()
                                        true
                                    }
                                    e.key == Key.V && e.isCtrlPressed && !e.isShiftPressed -> paste()
                                    e.key == Key.Escape && text.isBlank() && attachments.isEmpty && error == null && !sending -> {
                                        onClose()
                                        true
                                    }
                                    else -> false
                                }
                            },
                    )
                }
                ProjectSendCircleButton(
                    enabled = canSend,
                    busy = sending,
                    onClick = sendNow,
                )
            }
        }
        if (dropTargeted) ReplyDropHint(Modifier.align(Alignment.Center))
    }
}
