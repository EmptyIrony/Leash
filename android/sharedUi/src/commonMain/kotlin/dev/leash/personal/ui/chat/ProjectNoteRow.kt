package dev.leash.personal.ui.chat

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Chat
import androidx.compose.material.icons.automirrored.rounded.Help
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material.icons.outlined.SwapHoriz
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Error
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.NotificationsActive
import androidx.compose.material.icons.rounded.PanTool
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Signpost
import androidx.compose.material.icons.rounded.StopCircle
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectNote
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.plainTextClipEntry
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.markdown.BlockKind
import dev.leash.personal.ui.markdown.BlockText
import dev.leash.personal.ui.markdown.LocalSelectionRow
import dev.leash.personal.ui.markdown.MessageBlock
import dev.leash.personal.ui.markdown.SelectableMessage
import dev.leash.personal.ui.markdown.blockIndex
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.copy
import dev.leash.personal.ui.res.proj_note_brief
import dev.leash.personal.ui.res.proj_note_events
import dev.leash.personal.ui.res.proj_note_handoff
import dev.leash.personal.ui.res.proj_note_message
import dev.leash.personal.ui.res.proj_note_reply
import dev.leash.personal.ui.res.proj_note_show_less
import dev.leash.personal.ui.res.proj_note_show_more
import dev.leash.personal.ui.res.proj_note_start
import dev.leash.personal.ui.res.proj_note_status_done
import dev.leash.personal.ui.res.proj_note_status_review
import dev.leash.personal.ui.res.proj_note_status_waiting
import dev.leash.personal.ui.res.proj_note_status_working
import dev.leash.personal.ui.res.proj_note_wait_agent_down
import dev.leash.personal.ui.res.proj_note_wait_decision
import dev.leash.personal.ui.res.proj_note_wait_failed
import dev.leash.personal.ui.res.proj_note_wait_permission
import dev.leash.personal.ui.res.proj_note_wait_question
import dev.leash.personal.ui.res.proj_note_wait_stopped
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource

/** Exact fold rule from `ios/Leash/Views/Projects/ProjectNoteRow.swift`. */
fun projectNoteFolds(text: String): Boolean {
    val trimmed = text.trim()
    return trimmed.length > 280 || trimmed.count { it == '\n' } + 1 > 5
}

/**
 * A message a project sent into a conversation (task updates, brief, coordinator message, handoff, start):
 * rendered as a quiet accent-tinted card on the answer's rail, ported 1:1 from `ios/Leash/Views/Projects/ProjectNoteRow.swift`.
 */
@Composable
fun ProjectNoteRow(
    item: MessageItem,
    note: ProjectNote,
    modifier: Modifier = Modifier,
    canOpenTask: (taskId: String) -> Boolean = { false },
    onOpenTask: (taskId: String) -> Unit = {},
    initialExpanded: Boolean = false,
) {
    val labels = projectNoteStatusLabels()
    SelectableMessage(0, { projectNoteBlocks(note, item.text, unfolded = true, labels) }) { message ->
        ProjectNoteCard(item, note, message, modifier, canOpenTask, onOpenTask, initialExpanded)
    }
}

@Composable
private fun ProjectNoteCard(
    item: MessageItem,
    note: ProjectNote,
    message: SelectableMessage?,
    modifier: Modifier,
    canOpenTask: (taskId: String) -> Boolean,
    onOpenTask: (taskId: String) -> Unit,
    initialExpanded: Boolean,
) {
    val c = Leash.colors
    val selectionRow = LocalSelectionRow.current
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    val text = remember(item.text) { item.text.trim() }
    val folds = remember(text) { projectNoteFolds(text) }
    val events = note.events.orEmpty()
    var expanded by remember(item.id, initialExpanded) { mutableStateOf(initialExpanded) }
    var menuOpen by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf("") }

    val headerStyle = remember { TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.SemiBold) }
    val wordsStyle = remember { TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Normal) }
    val shape = remember { ContinuousShape(10.dp) }
    val chevronDeg by animateFloatAsState(if (expanded) 180f else 0f, Motion.disclose(), label = "noteChevron")

    Box(
        modifier
            .fillMaxWidth()
            .pointerInput(text) {
                awaitPointerEventScope {
                    while (true) {
                        val ev = awaitPointerEvent()
                        if (ev.type == PointerEventType.Press && ev.buttons.isSecondaryPressed) {
                            copied = message?.clickedText ?: text
                            menuOpen = copied.isNotEmpty()
                        }
                    }
                }
            },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(c.accent.copy(alpha = 0.07f), shape)
                .border(1.dp, c.accent.copy(alpha = 0.18f), shape)
                .padding(horizontal = 14.dp, vertical = 11.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // Kind header: icon + title in accent
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(
                    projectNoteIcon(note.kind),
                    contentDescription = null,
                    modifier = Modifier.size(14.dp),
                    tint = c.accent,
                )
                Text(
                    projectNoteTitle(note.kind),
                    style = headerStyle,
                    color = c.accent,
                    maxLines = 1,
                )
            }

            // Events list (clickable when task is still on a project board)
            if (events.isNotEmpty()) {
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    events.forEachIndexed { i, e ->
                        val openable = canOpenTask(e.taskId)
                        ProjectNoteEventLine(
                            event = e,
                            row = i,
                            wordsStyle = wordsStyle,
                            headerStyle = headerStyle,
                            modifier = if (openable) {
                                Modifier
                                    .fillMaxWidth()
                                    .clip(ContinuousShape(6.dp))
                                    .pressable(scale = PressScale.Compact, onClick = { onOpenTask(e.taskId) })
                                    .padding(vertical = 1.dp)
                            } else {
                                Modifier.fillMaxWidth()
                            },
                        )
                    }
                }
            }

            // Words (shown when no events, or when expanded)
            if (text.isNotEmpty() && (events.isEmpty() || expanded)) {
                BlockText(
                    text,
                    index = NOTE_WORDS,
                    style = wordsStyle,
                    color = c.textPrimary,
                    maxLines = if (folds && !expanded) 4 else Int.MAX_VALUE,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            // Show more / Show less toggle
            if (folds || (events.isNotEmpty() && text.isNotEmpty())) {
                Row(
                    Modifier
                        .clip(ContinuousShape(4.dp))
                        .clickable { expanded = !expanded; selectionRow?.unfolded = expanded }
                        .padding(vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        stringResource(if (expanded) Res.string.proj_note_show_less else Res.string.proj_note_show_more),
                        style = headerStyle,
                        color = c.textSecondary,
                    )
                    Icon(
                        Icons.Rounded.KeyboardArrowDown,
                        contentDescription = null,
                        modifier = Modifier.size(14.dp).rotate(chevronDeg),
                        tint = c.textSecondary,
                    )
                }
            }
        }

        if (copied.isNotEmpty()) {
            DropdownMenu(
                expanded = menuOpen,
                onDismissRequest = { menuOpen = false },
                containerColor = c.panel,
            ) {
                DropdownMenuItem(
                    text = { Text(stringResource(Res.string.copy), style = wordsStyle, color = c.textPrimary) },
                    leadingIcon = { Icon(Icons.Outlined.ContentCopy, null, Modifier.size(15.dp), tint = c.textSecondary) },
                    onClick = {
                        menuOpen = false
                        scope.launch { clipboard.setClipEntry(plainTextClipEntry("project-note", copied)) }
                    },
                )
            }
        }
    }
}

@Composable
private fun ProjectNoteEventLine(
    event: ProjectEvent,
    row: Int,
    wordsStyle: TextStyle,
    headerStyle: TextStyle,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val statusColor = projectNoteStatusColor(event.status, event.reason)
    val statusIcon = projectNoteStatusIcon(event.status, event.reason)
    val statusLabel = projectNoteStatusLabel(event.status, event.reason)

    Row(
        modifier,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            statusIcon,
            contentDescription = null,
            modifier = Modifier.size(14.dp),
            tint = statusColor,
        )
        Spacer(Modifier.width(7.dp))
        BlockText(
            event.title,
            index = noteEventIndex(row, 0),
            style = wordsStyle,
            color = c.textPrimary,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Spacer(Modifier.width(8.dp))
        BlockText(
            statusLabel,
            index = noteEventIndex(row, 1),
            style = headerStyle,
            color = c.textSecondary,
            maxLines = 1,
        )
    }
}

private fun projectNoteIcon(kind: ProjectNoteKind): ImageVector = when (kind) {
    ProjectNoteKind.Start -> Icons.Rounded.Flag
    ProjectNoteKind.Brief -> Icons.AutoMirrored.Rounded.Send
    ProjectNoteKind.Message -> Icons.AutoMirrored.Rounded.Chat
    ProjectNoteKind.Reply -> Icons.Rounded.Person
    ProjectNoteKind.Events -> Icons.Rounded.NotificationsActive
    ProjectNoteKind.Handoff -> Icons.Outlined.SwapHoriz
}

@Composable
private fun projectNoteTitle(kind: ProjectNoteKind): String = when (kind) {
    ProjectNoteKind.Start -> stringResource(Res.string.proj_note_start)
    ProjectNoteKind.Brief -> stringResource(Res.string.proj_note_brief)
    ProjectNoteKind.Message -> stringResource(Res.string.proj_note_message)
    ProjectNoteKind.Reply -> stringResource(Res.string.proj_note_reply)
    ProjectNoteKind.Events -> stringResource(Res.string.proj_note_events)
    ProjectNoteKind.Handoff -> stringResource(Res.string.proj_note_handoff)
}

@Composable
private fun projectNoteStatusColor(status: ProjectTaskStatus, reason: ProjectWaitReason?): Color {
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

private fun projectNoteStatusIcon(status: ProjectTaskStatus, reason: ProjectWaitReason?): ImageVector {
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
private fun projectNoteStatusLabel(status: ProjectTaskStatus, reason: ProjectWaitReason?): String = stringResource(projectNoteStatusResource(status, reason))

private fun projectNoteStatusResource(status: ProjectTaskStatus, reason: ProjectWaitReason?): StringResource {
    if (status == ProjectTaskStatus.WaitingOnYou && reason != null) {
        return when (reason) {
            ProjectWaitReason.Permission -> Res.string.proj_note_wait_permission
            ProjectWaitReason.Question -> Res.string.proj_note_wait_question
            ProjectWaitReason.Decision -> Res.string.proj_note_wait_decision
            ProjectWaitReason.Failed -> Res.string.proj_note_wait_failed
            ProjectWaitReason.AgentDown -> Res.string.proj_note_wait_agent_down
            ProjectWaitReason.Stopped -> Res.string.proj_note_wait_stopped
        }
    }
    return when (status) {
        ProjectTaskStatus.Working -> Res.string.proj_note_status_working
        ProjectTaskStatus.WaitingOnYou -> Res.string.proj_note_status_waiting
        ProjectTaskStatus.ReadyForReview -> Res.string.proj_note_status_review
        ProjectTaskStatus.Done -> Res.string.proj_note_status_done
    }
}

/** The words a note's card shows for the status of an event, to copy them from a card that is not on screen. */
@Composable
fun projectNoteStatusLabels(): (ProjectEvent) -> String {
    val labels = HashMap<StringResource, String>()
    for (status in ProjectTaskStatus.entries) for (reason in ProjectWaitReason.entries + null) {
        val res = projectNoteStatusResource(status, reason)
        if (res !in labels) labels[res] = stringResource(res)
    }
    return remember(labels) { { labels.getValue(projectNoteStatusResource(it.status, it.reason)) } }
}

private fun noteEventIndex(event: Int, column: Int) = blockIndex(0, event * 2 + column)
private val NOTE_WORDS = blockIndex(1)

/** The texts of a note's card: each event with its status, then the words unless the card folds them away. */
internal fun projectNoteBlocks(note: ProjectNote, text: String, unfolded: Boolean, statusLabel: (ProjectEvent) -> String): List<MessageBlock> = buildList {
    val events = note.events.orEmpty()
    events.forEachIndexed { i, e ->
        add(MessageBlock(noteEventIndex(i, 0), e.title, BlockKind.Cell(i, 0)))
        add(MessageBlock(noteEventIndex(i, 1), statusLabel(e), BlockKind.Cell(i, 1)))
    }
    val words = text.trim()
    if (words.isNotEmpty() && (events.isEmpty() || unfolded)) add(MessageBlock(NOTE_WORDS, words))
}
