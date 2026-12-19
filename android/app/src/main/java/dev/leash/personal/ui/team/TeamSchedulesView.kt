package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.PauseCircle
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlayCircle
import androidx.compose.material3.Icon
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamSchedule
import dev.leash.personal.core.team.TeamScheduleEditor
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.GroupRow
import dev.leash.personal.ui.design.components.LeashDialog
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LeashSwitch
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.groupItem
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import dev.leash.personal.text.res
import dev.leash.personal.text.errorText

/**
 * Schedules tab list: schedules grouped by agent, with pause/resume switch, swipe for Run Now & Delete,
 * long-press menu, and tap to edit. Mirrors `IOSTeamSchedulesList`.
 */
@Composable
fun TeamSchedulesList(
    board: TeamBoard,
    team: TeamController,
    search: String,
    onEdit: (TeamScheduleEditor) -> Unit,
    onOpenThread: (String) -> Unit,
    topPadding: Dp,
    bottomPadding: Dp,
    modifier: Modifier = Modifier,
) {
    val words = res()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()
    var deleting by remember { mutableStateOf<TeamSchedule?>(null) }
    val errors = remember { mutableStateMapOf<String, String>() }

    fun matches(s: TeamSchedule): Boolean =
        search.isBlank() || s.title.contains(search, ignoreCase = true) ||
            s.text.contains(search, ignoreCase = true) || board.name(s.agent).contains(search, ignoreCase = true)

    fun act(id: String, work: suspend () -> Unit) {
        errors.remove(id)
        scope.launch {
            try {
                work()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                errors[id] = words.errorText(e)
                haptics.touch(Haptic.Error)
            }
        }
    }

    val shown = remember(board.schedules, search) { board.schedules.filter(::matches) }

    LazyColumn(
        modifier = modifier.fillMaxSize(),
        contentPadding = PaddingValues(top = topPadding, bottom = bottomPadding),
    ) {
        if (board.schedules.isEmpty()) {
            item("empty") {
                EmptyState(
                    icon = LeashIcons.queued,
                    title = TeamStrings.noSchedulesYet,
                    message = TeamStrings.noSchedulesDesc,
                    actionLabel = TeamStrings.newSchedule,
                    onAction = { onEdit(TeamScheduleEditor.New(null)) },
                    modifier = Modifier.padding(top = 32.dp),
                )
            }
        } else if (search.isNotBlank() && shown.isEmpty()) {
            item("empty-search") {
                EmptyState(icon = LeashIcons.search, title = TeamStrings.noSearchResults(search), modifier = Modifier.padding(top = 32.dp))
            }
        } else {
            for (member in board.members) {
                val mine = shown.filter { it.agent == member.id }
                    .sortedWith(compareBy<TeamSchedule>({ it.hour }, { it.minute }, { it.title }))
                if (mine.isNotEmpty() || search.isBlank()) {
                    item("header:${member.id}") {
                        SectionHeader(
                            title = member.name,
                            leading = { AgentIcon(member.id, size = 15.dp) },
                            trailing = {
                                Box(Modifier.size(36.dp).pressable { onEdit(TeamScheduleEditor.New(member.id)) }, contentAlignment = Alignment.Center) {
                                    Icon(LeashIcons.plus, TeamStrings.newScheduleFor(member.name), Modifier.size(18.dp), tint = c.accent)
                                }
                            },
                            modifier = Modifier.padding(top = 8.dp),
                        )
                    }
                    if (mine.isEmpty()) {
                        item("none:${member.id}") {
                            GroupRow(Modifier.groupItem(first = true, last = true), last = true) {
                                Text(TeamStrings.noScheduledRuns, style = Leash.type.subheadline, color = c.textTertiary)
                            }
                        }
                    } else {
                        itemsIndexed(mine, key = { _, s -> s.id }) { idx, sched ->
                            ScheduleRowItem(
                                schedule = sched,
                                error = errors[sched.id] ?: sched.error,
                                first = idx == 0,
                                last = idx == mine.lastIndex,
                                onEdit = { onEdit(TeamScheduleEditor.Edit(sched)) },
                                onToggle = { on -> act(sched.id) { team.setScheduleEnabled(sched.id, on) } },
                                onRunNow = { act(sched.id) { team.runSchedule(sched.id); haptics.touch(Haptic.Success) } },
                                onOpenLastThread = sched.lastThread?.takeIf { board.thread(it) != null }?.let { tid -> { onOpenThread(tid) } },
                                onRequestDelete = { deleting = sched },
                            )
                        }
                    }
                }
            }
        }
    }

    deleting?.let { s ->
        LeashDialog(
            onDismiss = { deleting = null },
            title = TeamStrings.deleteConfirmTitle(s.title),
            message = TeamStrings.deleteConfirmMsg,
            confirmLabel = TeamStrings.deleteSchedule,
            onConfirm = { deleting = null; act(s.id) { team.deleteSchedule(s.id) } },
            dismissLabel = TeamStrings.cancel,
            destructive = true,
        )
    }
}

@Composable
private fun ScheduleRowItem(
    schedule: TeamSchedule,
    error: String?,
    first: Boolean,
    last: Boolean,
    onEdit: () -> Unit,
    onToggle: (Boolean) -> Unit,
    onRunNow: () -> Unit,
    onOpenLastThread: (() -> Unit)?,
    onRequestDelete: () -> Unit,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    var menuOpen by remember { mutableStateOf(false) }
    val currentRun by rememberUpdatedState(onRunNow)
    val currentDelete by rememberUpdatedState(onRequestDelete)
    val swipeState = rememberSwipeToDismissBoxState()

    LaunchedEffect(swipeState.currentValue) {
        when (swipeState.currentValue) {
            SwipeToDismissBoxValue.StartToEnd -> { haptics.touch(Haptic.Selection); currentRun(); swipeState.reset() }
            SwipeToDismissBoxValue.EndToStart -> { haptics.touch(Haptic.Selection); currentDelete(); swipeState.reset() }
            SwipeToDismissBoxValue.Settled -> {}
        }
    }

    Box(Modifier.groupItem(first = first, last = last)) {
        SwipeToDismissBox(
            state = swipeState,
            enableDismissFromStartToEnd = true,
            enableDismissFromEndToStart = true,
            backgroundContent = {
                val dir = swipeState.dismissDirection
                if (dir != SwipeToDismissBoxValue.Settled) {
                    val bg = if (dir == SwipeToDismissBoxValue.StartToEnd) c.accent else c.danger
                    val align = if (dir == SwipeToDismissBoxValue.StartToEnd) Alignment.CenterStart else Alignment.CenterEnd
                    val icon = if (dir == SwipeToDismissBoxValue.StartToEnd) Icons.Rounded.PlayArrow else LeashIcons.delete
                    Box(Modifier.fillMaxSize().background(bg).padding(horizontal = 20.dp), contentAlignment = align) {
                        Icon(icon, null, Modifier.size(20.dp), tint = c.onAccent)
                    }
                }
            },
        ) {
            GroupRow(
                modifier = Modifier.background(c.bgRaised),
                last = last,
                onClick = onEdit,
                onLongClick = { menuOpen = true },
            ) {
                val glyph = when {
                    error != null -> LeashIcons.warning
                    schedule.enabled -> LeashIcons.queued
                    else -> Icons.Rounded.PauseCircle
                }
                val tint = when {
                    error != null -> c.danger
                    schedule.enabled -> c.accent
                    else -> c.textTertiary
                }
                Icon(glyph, null, Modifier.size(20.dp), tint = tint)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(schedule.title.ifEmpty { schedule.text }, style = Leash.type.body.semibold(), color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(
                        TeamScheduleText.whenText(schedule),
                        style = Leash.type.caption.medium(),
                        color = c.textSecondary,
                        modifier = Modifier.clip(LeashShapes.capsule).background(c.bgSunken).padding(horizontal = 8.dp, vertical = 2.dp),
                    )
                    if (schedule.title.isNotEmpty() && schedule.text.isNotEmpty()) {
                        Text(schedule.text, style = Leash.type.subheadline, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    val parts = listOfNotNull(
                        schedule.nextMs?.let { TeamStrings.nextRelative(TeamScheduleText.relativeTime(it)) },
                        schedule.lastRunMs?.let { TeamStrings.lastRelative(TeamScheduleText.relativeTime(it)) },
                    )
                    val meta = when {
                        parts.isNotEmpty() -> parts.joinToString(" · ")
                        !schedule.enabled -> TeamStrings.paused
                        else -> null
                    }
                    if (meta != null) Text(meta, style = Leash.type.caption, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (error != null) TeamFormError(error)
                }
                if (schedule.starting) Spinner(size = 18.dp, color = c.accent)
                else LeashSwitch(checked = schedule.enabled, onCheckedChange = onToggle)
            }
        }

        LeashMenu(menuOpen, { menuOpen = false }) {
            LeashMenuItem(TeamStrings.runNow, { menuOpen = false; onRunNow() }, icon = Icons.Rounded.PlayArrow)
            if (onOpenLastThread != null) LeashMenuItem(TeamStrings.openLastThread, { menuOpen = false; onOpenLastThread() }, icon = LeashIcons.note)
            LeashMenuItem(
                if (schedule.enabled) TeamStrings.pause else TeamStrings.resume,
                { menuOpen = false; onToggle(!schedule.enabled) },
                icon = if (schedule.enabled) Icons.Rounded.PauseCircle else Icons.Rounded.PlayCircle,
            )
            LeashMenuItem(TeamStrings.edit, { menuOpen = false; onEdit() }, icon = LeashIcons.edit)
            LeashMenuDivider()
            LeashMenuItem(TeamStrings.delete, { menuOpen = false; onRequestDelete() }, icon = LeashIcons.delete, destructive = true)
        }
    }
}
