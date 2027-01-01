package dev.leash.personal.desktop.projects

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AccountTree
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.PauseCircle
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material.icons.outlined.SwapHoriz
import androidx.compose.material.icons.outlined.Verified
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Error
import androidx.compose.material.icons.automirrored.rounded.Help
import androidx.compose.material.icons.rounded.PanTool
import androidx.compose.material.icons.rounded.PauseCircle
import androidx.compose.material.icons.rounded.Signpost
import androidx.compose.material.icons.rounded.StopCircle
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectWorktreeState
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_active_time
import dev.leash.personal.desktop.res.proj_all_done
import dev.leash.personal.desktop.res.proj_count_done
import dev.leash.personal.desktop.res.proj_count_review
import dev.leash.personal.desktop.res.proj_count_short_done
import dev.leash.personal.desktop.res.proj_count_short_review
import dev.leash.personal.desktop.res.proj_count_short_waiting
import dev.leash.personal.desktop.res.proj_count_short_working
import dev.leash.personal.desktop.res.proj_count_waiting
import dev.leash.personal.desktop.res.proj_count_working
import dev.leash.personal.desktop.res.proj_dismiss
import dev.leash.personal.desktop.res.proj_files_count
import dev.leash.personal.desktop.res.proj_handing_to
import dev.leash.personal.desktop.res.proj_held_detail
import dev.leash.personal.desktop.res.proj_held_title
import dev.leash.personal.desktop.res.proj_no_news
import dev.leash.personal.desktop.res.proj_paused
import dev.leash.personal.desktop.res.proj_reply_decision
import dev.leash.personal.desktop.res.proj_reply_failed
import dev.leash.personal.desktop.res.proj_reply_prompt
import dev.leash.personal.desktop.res.proj_reply_stopped
import dev.leash.personal.desktop.res.proj_resume
import dev.leash.personal.desktop.res.proj_starting
import dev.leash.personal.desktop.res.proj_status_done
import dev.leash.personal.desktop.res.proj_status_review
import dev.leash.personal.desktop.res.proj_status_waiting
import dev.leash.personal.desktop.res.proj_status_working
import dev.leash.personal.desktop.res.proj_wait_agent_down
import dev.leash.personal.desktop.res.proj_wait_decision
import dev.leash.personal.desktop.res.proj_wait_failed
import dev.leash.personal.desktop.res.proj_wait_permission
import dev.leash.personal.desktop.res.proj_wait_question
import dev.leash.personal.desktop.res.proj_wait_stopped
import dev.leash.personal.desktop.res.proj_waiting_since
import dev.leash.personal.desktop.res.proj_worktree_badge
import dev.leash.personal.desktop.ui.DeskButton
import dev.leash.personal.desktop.ui.DeskButtonStyle
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.RollingCount
import dev.leash.personal.ui.chat.durationText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.OrbitLiveBeacon
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.shimmer
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.list.RelativeAge
import dev.leash.personal.ui.projects.ProjectTaskTime
import dev.leash.personal.ui.projects.activeSeconds
import dev.leash.personal.ui.projects.countOf
import dev.leash.personal.ui.projects.isStarting
import dev.leash.personal.ui.projects.isThrough
import dev.leash.personal.desktop.res.age_days
import dev.leash.personal.desktop.res.age_hours
import dev.leash.personal.desktop.res.age_minutes
import dev.leash.personal.desktop.res.age_months
import dev.leash.personal.desktop.res.age_now
import dev.leash.personal.desktop.res.age_weeks
import dev.leash.personal.desktop.res.age_years
import dev.leash.personal.desktop.res.age_yesterday
import kotlinx.coroutines.delay
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

// Shared Projects visual tokens & leaf widgets, ported from ios/Leash/Views/Projects/ProjectStyle.swift,
// ProjectTaskStyle.swift, ProjectStatusPill.swift, ProjectTaskCard.swift, and ProjectCoordinatorTrays.swift.

internal data class ProjectStatusVisual(
    val icon: ImageVector,
    val color: Color,
    val label: String,
)

@Composable
internal fun projectStatusColor(status: ProjectTaskStatus, reason: ProjectWaitReason? = null): Color {
    val c = Leash.colors
    if (status == ProjectTaskStatus.WaitingOnYou && reason != null) {
        return if (reason == ProjectWaitReason.Failed || reason == ProjectWaitReason.AgentDown) c.danger else c.attention
    }
    return when (status) {
        ProjectTaskStatus.Working -> c.running
        ProjectTaskStatus.WaitingOnYou -> c.attention
        ProjectTaskStatus.ReadyForReview -> c.success
        ProjectTaskStatus.Done -> c.textTertiary
    }
}

internal fun projectStatusIcon(status: ProjectTaskStatus, reason: ProjectWaitReason? = null): ImageVector {
    if (status == ProjectTaskStatus.WaitingOnYou && reason != null) {
        return when (reason) {
            ProjectWaitReason.Permission -> Icons.Rounded.PanTool
            ProjectWaitReason.Question -> Icons.AutoMirrored.Rounded.Help
            ProjectWaitReason.Decision -> Icons.Rounded.Signpost
            ProjectWaitReason.Failed -> Icons.Rounded.Warning
            ProjectWaitReason.AgentDown -> Icons.Rounded.Bolt
            ProjectWaitReason.Stopped -> Icons.Rounded.StopCircle
        }
    }
    return when (status) {
        ProjectTaskStatus.Working -> Icons.Outlined.RadioButtonUnchecked
        ProjectTaskStatus.WaitingOnYou -> Icons.Rounded.Error
        ProjectTaskStatus.ReadyForReview -> Icons.Outlined.CheckCircle
        ProjectTaskStatus.Done -> Icons.Rounded.CheckCircle
    }
}

@Composable
internal fun projectStatusVisual(status: ProjectTaskStatus, reason: ProjectWaitReason? = null): ProjectStatusVisual {
    val label = if (status == ProjectTaskStatus.WaitingOnYou && reason != null) {
        projectWaitReasonTitle(reason)
    } else {
        when (status) {
            ProjectTaskStatus.Working -> stringResource(Res.string.proj_status_working)
            ProjectTaskStatus.WaitingOnYou -> stringResource(Res.string.proj_status_waiting)
            ProjectTaskStatus.ReadyForReview -> stringResource(Res.string.proj_status_review)
            ProjectTaskStatus.Done -> stringResource(Res.string.proj_status_done)
        }
    }
    return ProjectStatusVisual(projectStatusIcon(status, reason), projectStatusColor(status, reason), label)
}

@Composable
internal fun projectWaitReasonTitle(reason: ProjectWaitReason): String = when (reason) {
    ProjectWaitReason.Permission -> stringResource(Res.string.proj_wait_permission)
    ProjectWaitReason.Question -> stringResource(Res.string.proj_wait_question)
    ProjectWaitReason.Decision -> stringResource(Res.string.proj_wait_decision)
    ProjectWaitReason.Failed -> stringResource(Res.string.proj_wait_failed)
    ProjectWaitReason.AgentDown -> stringResource(Res.string.proj_wait_agent_down)
    ProjectWaitReason.Stopped -> stringResource(Res.string.proj_wait_stopped)
}

@Composable
internal fun projectReplyPrompt(task: ProjectTask): String {
    if (task.status != ProjectTaskStatus.WaitingOnYou) return stringResource(Res.string.proj_reply_prompt)
    return when (task.wait?.reason) {
        ProjectWaitReason.Decision -> stringResource(Res.string.proj_reply_decision)
        ProjectWaitReason.Failed -> stringResource(Res.string.proj_reply_failed)
        ProjectWaitReason.Stopped -> stringResource(Res.string.proj_reply_stopped)
        else -> stringResource(Res.string.proj_reply_prompt)
    }
}

/** Strips leading Markdown block markers (`### `, `- `, `> `, fenced ticks) for compact single-line previews. */
internal fun cleanSummaryHeadline(raw: String): String {
    val firstLine = raw.lineSequence()
        .map { it.trim() }
        .firstOrNull { it.isNotEmpty() && !it.startsWith("```") }
        ?: return ""
    return firstLine
        .replace(Regex("^#{1,6}\\s+"), "")
        .replace(Regex("^>\\s*"), "")
        .replace(Regex("^[-*+]\\s+"), "")
        .replace(Regex("^\\d+\\.\\s+"), "")
        .trim()
}

/** The solid surface of a project card; [attention] marks one that waits on the user (ios `.projectCard`). */
@Composable
internal fun Modifier.projectCardSurface(attention: Boolean = false, padding: Dp = 12.dp, radius: Dp = DeskRadius.card): Modifier {
    val c = Leash.colors
    val shape = ContinuousShape(radius)
    val border = if (attention) c.attention.copy(alpha = 0.45f) else c.hairline
    return this
        .fillMaxWidth()
        .clip(shape)
        .background(c.bgRaised, shape)
        .border(1.dp, border, shape)
        .padding(padding)
}

/** An agent's or coordinator's words, set apart from the app's own (ios `.projectSunkenBox`). */
@Composable
internal fun Modifier.projectSunkenBox(): Modifier {
    val shape = ContinuousShape(DeskRadius.inset)
    return this
        .fillMaxWidth()
        .background(Leash.colors.bgSunken, shape)
        .padding(horizontal = 10.dp, vertical = 8.dp)
}

/** Who has a task: the agent's mark in a 24 dp disc, ringed in its tint (ios `ProjectTaskAgentDisc`). */
@Composable
internal fun ProjectTaskAgentDisc(agent: String, modifier: Modifier = Modifier) {
    val c = Leash.colors
    Box(
        modifier
            .size(24.dp)
            .background(c.bgSunken, CircleShape)
            .border(1.5.dp, c.agentTint(agent), CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        AgentIcon(agent, 14.dp)
    }
}

/** Periodic clock (every 30s) for active durations and waiting-since labels without ticking every second. */
@Composable
internal fun rememberProjectClockMs(active: Boolean = true, intervalMs: Long = 30_000L): Long {
    var now by remember { mutableLongStateOf(Clock.now()) }
    LaunchedEffect(active, intervalMs) {
        if (!active) return@LaunchedEffect
        while (true) {
            delay(intervalMs)
            now = Clock.now()
        }
    }
    return now
}

@Composable
internal fun projectActiveDurationText(seconds: Double): String =
    durationText(ProjectTaskTime.activeParts(seconds))

@Composable
internal fun projectSpanDurationText(sinceMs: Long, nowMs: Long): String =
    durationText(ProjectTaskTime.spanParts(sinceMs, nowMs))

@Composable
internal fun projectWaitingSinceText(sinceMs: Long, nowMs: Long): String =
    stringResource(Res.string.proj_waiting_since, durationText(ProjectTaskTime.spanParts(sinceMs, nowMs)))

@Composable
internal fun projectRelativeAgeText(atMs: Long, nowMs: Long): String = when (val age = RelativeAge.of(atMs, nowMs)) {
    RelativeAge.Now -> stringResource(Res.string.age_now)
    is RelativeAge.Minutes -> pluralStringResource(Res.plurals.age_minutes, age.n, age.n)
    is RelativeAge.Hours -> pluralStringResource(Res.plurals.age_hours, age.n, age.n)
    RelativeAge.Yesterday -> stringResource(Res.string.age_yesterday)
    is RelativeAge.Days -> pluralStringResource(Res.plurals.age_days, age.n, age.n)
    is RelativeAge.Weeks -> pluralStringResource(Res.plurals.age_weeks, age.n, age.n)
    is RelativeAge.Months -> pluralStringResource(Res.plurals.age_months, age.n, age.n)
    is RelativeAge.Years -> pluralStringResource(Res.plurals.age_years, age.n, age.n)
}

/** Where a task stands: symbol and label in a tinted capsule (ios `ProjectStatusPill`). */
@Composable
internal fun ProjectStatusPill(
    task: ProjectTask,
    agentLabel: (String) -> String,
    stale: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val handoff = task.handoff
    val starts = task.isStarting
    val works = task.status == ProjectTaskStatus.Working && task.running
    val visual = projectStatusVisual(task.status, task.wait?.reason)
    val color = if (handoff != null) c.accent else visual.color
    val label = when {
        handoff != null -> stringResource(Res.string.proj_handing_to, agentLabel(handoff.to))
        starts -> stringResource(Res.string.proj_starting)
        else -> visual.label
    }
    val live = (works || handoff != null) && !stale
    val phase = rememberLivePhase(active = live)

    Row(
        modifier
            .background(color.copy(alpha = 0.14f), LeashShapes.capsule)
            .padding(horizontal = 8.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        when {
            handoff != null -> Icon(Icons.Outlined.SwapHoriz, null, Modifier.size(12.dp), tint = color)
            starts -> Spinner(size = 11.dp, color = color)
            works -> OrbitLiveBeacon(phase = phase, size = 4.5.dp)
            else -> Icon(visual.icon, null, Modifier.size(12.dp), tint = color)
        }
        val quickFade = Motion.quick<Float>()
        AnimatedContent(
            targetState = label,
            transitionSpec = { fadeIn(quickFade) togetherWith fadeOut(quickFade) },
            label = "statusPillLabel",
        ) { text ->
            Text(
                text,
                style = DeskType.of(11.5f, FontWeight.SemiBold),
                color = c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.shimmer(live, phase),
            )
        }
    }
}

/** How many tasks stand where; zeros omitted (ios `ProjectCountChips`). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ProjectCountChips(
    counts: ProjectCounts,
    paused: Boolean = false,
    short: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    if (counts.isThrough) {
        Row(
            modifier,
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(Icons.Rounded.Verified, null, Modifier.size(13.dp), tint = c.success)
                Text(stringResource(Res.string.proj_all_done), style = DeskType.meta, color = c.textSecondary, maxLines = 1)
            }
            if (paused) PausedChip()
        }
        return
    }

    val entries = listOf(
        ProjectTaskStatus.WaitingOnYou,
        ProjectTaskStatus.Working,
        ProjectTaskStatus.ReadyForReview,
        ProjectTaskStatus.Done,
    ).mapNotNull { status ->
        val n = counts.countOf(status).toInt()
        if (n > 0) status to n else null
    }

    FlowRow(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(if (short) 8.dp else 10.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        for ((status, count) in entries) {
            val icon = projectStatusIcon(status)
            val tint = projectStatusColor(status)
            val label = when (status) {
                ProjectTaskStatus.WaitingOnYou -> stringResource(if (short) Res.string.proj_count_short_waiting else Res.string.proj_count_waiting, count)
                ProjectTaskStatus.Working -> stringResource(if (short) Res.string.proj_count_short_working else Res.string.proj_count_working, count)
                ProjectTaskStatus.ReadyForReview -> stringResource(if (short) Res.string.proj_count_short_review else Res.string.proj_count_review, count)
                ProjectTaskStatus.Done -> stringResource(if (short) Res.string.proj_count_short_done else Res.string.proj_count_done, count)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Icon(icon, null, Modifier.size(12.dp), tint = tint)
                RollingCount(
                    value = count,
                    style = DeskType.meta,
                    color = c.textSecondary,
                    format = { label },
                )
            }
        }
        if (paused) PausedChip()
    }
}

@Composable
private fun PausedChip() {
    val c = Leash.colors
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        Icon(Icons.Rounded.PauseCircle, null, Modifier.size(12.dp), tint = c.attention)
        Text(stringResource(Res.string.proj_paused), style = DeskType.meta, color = c.textSecondary, maxLines = 1)
    }
}

/** A task's latest news: while working, one mono line with shimmer, swapped at most once per second (ios `ProjectTaskStepLine`). */
@Composable
internal fun ProjectTaskStepLine(step: String, live: Boolean, modifier: Modifier = Modifier) {
    val c = Leash.colors
    var shown by remember { mutableStateOf<String?>(null) }
    var lastChangedMs by remember { mutableLongStateOf(0L) }

    LaunchedEffect(step) {
        val rest = 1000L - (Clock.now() - lastChangedMs)
        if (shown != null && rest > 0L) delay(rest)
        if (shown != step) {
            lastChangedMs = Clock.now()
            shown = step
        }
    }

    val line = shown ?: step
    val phase = rememberLivePhase(active = live && line.isNotEmpty())
    Box(modifier.fillMaxWidth()) {
        when {
            line.isEmpty() -> Text(
                stringResource(Res.string.proj_no_news),
                style = DeskType.trayBody,
                color = c.textTertiary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            live -> {
                val quickFade = Motion.quick<Float>()
                AnimatedContent(
                    targetState = line,
                    transitionSpec = { fadeIn(quickFade) togetherWith fadeOut(quickFade) },
                    label = "stepSwap",
                ) { current ->
                    Text(
                        current,
                        style = DeskType.of(11.5f, mono = true),
                        color = c.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.MiddleEllipsis,
                        modifier = Modifier.shimmer(true, phase),
                    )
                }
            }
            else -> Text(
                line,
                style = DeskType.trayBody,
                color = c.textSecondary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** "88 files +7283 −1388" in green/red (ios `ProjectDiffStat`). */
@Composable
internal fun ProjectDiffStat(files: Long? = null, adds: Long, dels: Long, modifier: Modifier = Modifier) {
    val c = Leash.colors
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        if (files != null && files > 0L) {
            val count = files.toInt()
            Text(pluralStringResource(Res.plurals.proj_files_count, count, count), style = DeskType.stats, color = c.textSecondary, maxLines = 1)
        }
        if (adds > 0L) {
            Text("+$adds", style = DeskType.stats, color = c.success, maxLines = 1)
        }
        if (dels > 0L) {
            Text("−$dels", style = DeskType.stats, color = c.danger, maxLines = 1)
        }
    }
}

/** What the task came to so far on a wait card: active time, files, checks, worktree (ios `ProjectTaskFooter`). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ProjectTaskFooter(task: ProjectTask, nowMs: Long, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val s = task.stats
    val activeSec = task.activeSeconds(nowMs)
    val empty = activeSec < 1.0 && s.files == 0L && s.checksPassed == 0L && s.checksFailed == 0L && task.isolation == ProjectIsolation.Shared
    if (empty) return
    val wt = task.worktree
    val worktreeNeedsCare = task.status == ProjectTaskStatus.Done && wt?.state == ProjectWorktreeState.Active && (wt.dirty || wt.ahead > 0L)

    FlowRow(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (activeSec >= 1.0) {
            Text(
                stringResource(Res.string.proj_active_time, projectActiveDurationText(activeSec)),
                style = DeskType.stats,
                color = c.textTertiary,
                maxLines = 1,
            )
        }
        if (s.files > 0L) {
            ProjectDiffStat(files = s.files, adds = s.adds, dels = s.dels)
        }
        if (s.checksPassed > 0L) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Icon(Icons.Rounded.Verified, null, Modifier.size(12.dp), tint = c.success)
                Text(s.checksPassed.toString(), style = DeskType.stats, color = c.textTertiary, maxLines = 1)
            }
        }
        if (s.checksFailed > 0L) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Icon(Icons.Rounded.Cancel, null, Modifier.size(12.dp), tint = c.danger)
                Text(s.checksFailed.toString(), style = DeskType.stats, color = c.textTertiary, maxLines = 1)
            }
        }
        if (task.isolation == ProjectIsolation.Worktree) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(Icons.Outlined.AccountTree, null, Modifier.size(12.dp), tint = if (worktreeNeedsCare) c.attention else c.textTertiary)
                Text(stringResource(Res.string.proj_worktree_badge), style = DeskType.stats, color = c.textTertiary, maxLines = 1)
            }
        }
    }
}

/** Per-task dismissible call errors (ios `ProjectTaskErrors`). */
@Composable
internal fun ProjectTaskErrors(keys: List<String>, drafts: ProjectDrafts, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val sixDp = with(LocalDensity.current) { 6.dp.roundToPx() }
    val active = keys.mapNotNull { k -> drafts.cardErrors[k]?.let { k to it } }
    AnimatedVisibility(
        visible = active.isNotEmpty(),
        enter = Motion.revealEnter(reduced, sixDp),
        exit = Motion.revealExit(reduced),
        modifier = modifier,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            for ((k, msg) in active) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(Icons.Rounded.Warning, null, Modifier.size(13.dp), tint = c.danger)
                    Text(msg, style = DeskType.trayDetail, color = c.textPrimary, modifier = Modifier.weight(1f))
                    Box(
                        Modifier
                            .size(20.dp)
                            .pressable(onClickLabel = stringResource(Res.string.proj_dismiss)) { drafts.cardErrors.remove(k) },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.Outlined.Close, stringResource(Res.string.proj_dismiss), Modifier.size(12.dp), tint = c.textSecondary)
                    }
                }
            }
        }
    }
}

/** Updates-paused card at the top of Tasks (ios `ProjectHeldCard`). */
@Composable
internal fun ProjectHeldCard(
    project: Project,
    busy: Boolean,
    enabled: Boolean,
    error: String?,
    onDismissError: () -> Unit,
    onResume: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val wakes = project.wakes
    Column(
        modifier.projectCardSurface(attention = true, padding = 12.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
            Icon(Icons.Outlined.PauseCircle, null, Modifier.size(16.dp).padding(top = 1.dp), tint = c.attention)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(Res.string.proj_held_title, wakes.limit.toInt()), style = DeskType.trayTitle, color = c.textPrimary)
                Text(stringResource(Res.string.proj_held_detail), style = DeskType.trayDetail, color = c.textSecondary)
            }
        }
        if (error != null) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Outlined.ErrorOutline, null, Modifier.size(13.dp), tint = c.danger)
                Text(error, style = DeskType.trayDetail, color = c.textPrimary, modifier = Modifier.weight(1f))
                Box(Modifier.size(20.dp).pressable(onClick = onDismissError), contentAlignment = Alignment.Center) {
                    Icon(Icons.Outlined.Close, stringResource(Res.string.proj_dismiss), Modifier.size(12.dp), tint = c.textSecondary)
                }
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                val limit = wakes.limit.toInt().coerceIn(0, 12)
                val used = wakes.used.toInt()
                for (i in 0 until limit) {
                    Box(Modifier.size(5.dp).background(if (i < used) c.attention else c.textTertiary.copy(alpha = 0.30f), CircleShape))
                }
                Text(
                    "${wakes.used}/${wakes.limit}",
                    style = DeskType.meta.tabular(),
                    color = c.textSecondary,
                    modifier = Modifier.padding(start = 2.dp),
                )
            }
            Spacer(Modifier.weight(1f))
            DeskButton(
                text = stringResource(Res.string.proj_resume),
                onClick = onResume,
                style = DeskButtonStyle.Prominent,
                enabled = enabled,
                busy = busy,
            )
        }
    }
}
