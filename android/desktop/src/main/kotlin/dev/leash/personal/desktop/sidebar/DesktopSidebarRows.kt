package dev.leash.personal.desktop.sidebar

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.HorizontalSplit
import androidx.compose.material.icons.outlined.VerticalSplit
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.age_days
import dev.leash.personal.desktop.res.age_hours
import dev.leash.personal.desktop.res.age_minutes
import dev.leash.personal.desktop.res.age_months
import dev.leash.personal.desktop.res.age_now
import dev.leash.personal.desktop.res.age_weeks
import dev.leash.personal.desktop.res.age_years
import dev.leash.personal.desktop.res.age_yesterday
import dev.leash.personal.desktop.res.collapse_all
import dev.leash.personal.desktop.res.expand_all
import dev.leash.personal.desktop.res.folder_new_help
import dev.leash.personal.desktop.res.row_draft
import dev.leash.personal.desktop.res.row_in_other_pane
import dev.leash.personal.desktop.res.row_mark_read
import dev.leash.personal.desktop.res.row_mark_unread
import dev.leash.personal.desktop.res.row_open_in_split
import dev.leash.personal.desktop.res.conversation_untitled
import dev.leash.personal.desktop.res.show_more
import dev.leash.personal.desktop.res.thread_agents
import dev.leash.personal.desktop.res.thread_approve
import dev.leash.personal.desktop.res.thread_handing_off
import dev.leash.personal.desktop.res.thread_unassigned
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.LiveEqualizer
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.list.RelativeAge
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

// The sidebar's rows (ios Sidebar/MacSidebarRows.swift, Views/Sessions/SessionRow.swift MacSidebarRow, Team SidebarThreadRow).

/** A right click opens [onMenu] (the row's context menu). */
@OptIn(ExperimentalComposeUiApi::class)
private fun Modifier.onRightClick(onMenu: () -> Unit): Modifier =
    onPointerEvent(PointerEventType.Press) { e -> if (e.buttons.isSecondaryPressed) onMenu() }

/** A plain sidebar row: hover fill, and when selected a calm accent tint with a 3 × 16 dp accent bar at its leading edge. */
@Composable
internal fun SidebarRow(selected: Boolean, onClick: () -> Unit, content: @Composable RowScope.() -> Unit) {
    val shape = ContinuousShape(DeskRadius.row)
    val source = remember { MutableInteractionSource() }
    val hovered by source.collectIsHoveredAsState()
    val fill by animateColorAsState(if (selected) Desk.colors.selectedBg else if (hovered) Desk.colors.hoverBg else Color.Transparent, Motion.quick())
    Box(Modifier.fillMaxWidth().pressable(scale = PressScale.Row, onClick = onClick).hoverable(source).background(fill, shape)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, content = content)
        if (selected) Box(Modifier.align(Alignment.CenterStart).padding(start = 1.dp).size(3.dp, 16.dp).background(Leash.colors.accent, LeashShapes.capsule))
    }
}

/** A Team thread in the sidebar: its holder's mark, its label, who has it, and a dot or spinner when it needs you or works. */
@Composable
internal fun RowScope.SidebarThreadRow(thread: TeamThread, board: TeamBoard, selected: Boolean) {
    val c = Leash.colors
    Box(Modifier.width(14.dp), contentAlignment = Alignment.Center) {
        val h = thread.holder
        if (h != null) AgentIcon(h, 14.dp) else Icon(LeashIcons.general, null, Modifier.size(13.dp), tint = c.textSecondary)
    }
    Spacer(Modifier.width(7.dp))
    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(thread.label, style = DeskType.sidebarTitle.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        val handoff = thread.handoff
        val approval = thread.approval
        val holder = thread.holder
        val meta = when {
            handoff is TeamHandoff.Writing -> stringResource(Res.string.thread_handing_off, board.name(handoff.from))
            approval != null -> stringResource(Res.string.thread_approve, board.name(approval.to))
            holder != null -> board.name(holder) + if (thread.participants.size > 1) " " + pluralStringResource(Res.plurals.thread_agents, thread.participants.size, thread.participants.size) else ""
            else -> stringResource(Res.string.thread_unassigned)
        }
        Text(meta, style = DeskType.sidebarMeta, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
    Spacer(Modifier.width(4.dp))
    Box(Modifier.size(14.dp), contentAlignment = Alignment.Center) {
        when {
            thread.approval != null || thread.waiting || board.prompts.any { it.thread == thread.id } -> Box(Modifier.size(7.dp).background(c.attention, CircleShape))
            thread.running || thread.handoff != null -> Spinner(size = 12.dp, color = c.running)
        }
    }
}

/**
 * A conversation in the sidebar (ios MacConversationRow): a leading glyph (waiting hand, live equalizer in the agent's colour,
 * or the agent's mark), the title with an unread dot, a meta line (folder, draft, thread or age), and a trailing count, split or
 * lock glyph. Nested rows (inside a folder) are quieter. Right click: open in split view, mark read / unread.
 */
@Composable
internal fun DesktopConversationRow(
    session: SessionSummary,
    showAgent: Boolean,
    nested: Boolean,
    draft: String?,
    unread: Boolean,
    selected: Boolean,
    inOtherPane: Boolean,
    folderLabel: String?,
    onSelect: () -> Unit,
    onOpenInSplit: () -> Unit,
    onToggleUnread: () -> Unit,
) {
    val c = Leash.colors
    val aura = c.agentTint(session.agent)
    val needsYou = session.pendingCount > 0
    val running = session.running
    val source = remember { MutableInteractionSource() }
    val hovered by source.collectIsHoveredAsState()
    var menu by remember { mutableStateOf(false) }
    val shape = ContinuousShape(9.dp)
    val fill by animateColorAsState(
        when {
            selected -> Desk.colors.selectedBg
            needsYou -> c.attention.copy(alpha = if (hovered) 0.13f else 0.07f)
            hovered -> Desk.colors.hoverBg
            else -> Color.Transparent
        },
        Motion.quick(),
    )
    Box(
        Modifier.fillMaxWidth()
            .onRightClick { menu = true }
            .pressable(scale = PressScale.Row, onClick = onSelect)
            .hoverable(source)
            .background(fill, shape)
            .then(if (selected) Modifier.border(0.85.dp, aura.copy(alpha = 0.3f), shape) else Modifier),
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            val glyph = if (nested) 18.dp else 24.dp
            Box(
                Modifier.size(glyph).then(
                    if (nested) Modifier
                    else Modifier.background(if (needsYou) c.attention.copy(alpha = 0.16f) else if (running) aura.copy(alpha = 0.14f) else Desk.colors.hoverBg, ContinuousShape(7.dp)),
                ),
                contentAlignment = Alignment.Center,
            ) {
                when {
                    needsYou -> Icon(LeashIcons.needsYou, null, Modifier.size(13.dp), tint = c.attention)
                    running -> LiveEqualizer(aura, 11.dp)
                    else -> AgentIcon(session.agent, if (nested) 14.5.dp else 15.dp)
                }
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                    val reduced = LocalReduceMotion.current
                    AnimatedVisibility(unread && !needsYou, enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced)) {
                        Box(Modifier.size(6.dp).background(c.accent, CircleShape))
                    }
                    val strong = selected || unread
                    Text(
                        session.displayTitle ?: stringResource(Res.string.conversation_untitled, session.shortId),
                        style = DeskType.of(13f, if (strong) FontWeight.SemiBold else if (nested) FontWeight.Normal else FontWeight.Medium),
                        color = if (strong) c.textPrimary else c.textPrimary.copy(alpha = if (nested) 0.88f else 0.96f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                MetaLine(session, draft, folderLabel, showAgent)
            }
            when {
                needsYou -> Text(
                    session.pendingCount.toString(),
                    style = DeskType.of(10.5f, FontWeight.Bold).tabular(),
                    color = Color.White,
                    modifier = Modifier.background(c.attention, LeashShapes.capsule).padding(horizontal = 6.dp, vertical = 1.5.dp),
                )
                inOtherPane -> DeskTooltip(stringResource(Res.string.row_in_other_pane)) {
                    Icon(Icons.Outlined.VerticalSplit, null, Modifier.size(12.dp), tint = c.textTertiary)
                }
                session.lockedBy != null -> Icon(LeashIcons.locked, null, Modifier.size(11.dp), tint = c.textTertiary)
            }
        }
        if (selected) Box(Modifier.align(Alignment.CenterStart).padding(start = 2.dp).size(2.5.dp, 16.dp).background(aura, LeashShapes.capsule))
        LeashMenu(menu, onDismiss = { menu = false }) {
            LeashMenuItem(stringResource(Res.string.row_open_in_split), { menu = false; onOpenInSplit() }, icon = Icons.Outlined.HorizontalSplit)
            LeashMenuDivider()
            if (unread) LeashMenuItem(stringResource(Res.string.row_mark_read), { menu = false; onToggleUnread() }, icon = LeashIcons.markRead)
            else LeashMenuItem(stringResource(Res.string.row_mark_unread), { menu = false; onToggleUnread() }, icon = LeashIcons.markUnread)
        }
    }
}

@Composable
private fun MetaLine(session: SessionSummary, draft: String?, folderLabel: String?, showAgent: Boolean) {
    val c = Leash.colors
    val style = DeskType.of(11f)
    Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
        if (folderLabel != null) Text(folderLabel, style = style, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        val thread = session.thread
        val updated = session.updatedAtMs
        when {
            !draft.isNullOrEmpty() -> Text(stringResource(Res.string.row_draft, draft.lineSequence().first().trim().take(120)), style = style, color = c.attention, maxLines = 1, overflow = TextOverflow.Ellipsis)
            thread != null -> Row(horizontalArrangement = Arrangement.spacedBy(3.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(LeashIcons.subagent, null, Modifier.size(11.dp), tint = c.accent)
                Text(thread, style = style, color = c.accent, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            updated != null -> {
                if (folderLabel != null) Text("·", style = style, color = c.textTertiary)
                Text(relativeAgeText(updated), style = style, color = c.textTertiary, maxLines = 1)
            }
        }
    }
}

/** "5 min ago", "yesterday": a row's age in words. */
@Composable
fun relativeAgeText(atMs: Long, nowMs: Long = Clock.now()): String = when (val a = RelativeAge.of(atMs, nowMs)) {
    RelativeAge.Now -> stringResource(Res.string.age_now)
    is RelativeAge.Minutes -> pluralStringResource(Res.plurals.age_minutes, a.n, a.n)
    is RelativeAge.Hours -> pluralStringResource(Res.plurals.age_hours, a.n, a.n)
    RelativeAge.Yesterday -> stringResource(Res.string.age_yesterday)
    is RelativeAge.Days -> pluralStringResource(Res.plurals.age_days, a.n, a.n)
    is RelativeAge.Weeks -> pluralStringResource(Res.plurals.age_weeks, a.n, a.n)
    is RelativeAge.Months -> pluralStringResource(Res.plurals.age_months, a.n, a.n)
    is RelativeAge.Years -> pluralStringResource(Res.plurals.age_years, a.n, a.n)
}

/** The quiet "Show all N" under a capped folder. */
@Composable
internal fun ShowMoreButton(total: Int, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    val hovered by source.collectIsHoveredAsState()
    val ink = if (hovered) Leash.colors.accent else Leash.colors.textTertiary
    Row(
        Modifier.fillMaxWidth().height(28.dp).pressable(scale = PressScale.Row, onClick = onClick).deskHover(7.dp, source = source).padding(horizontal = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(stringResource(Res.string.show_more, total), style = DeskType.of(12f), color = ink)
        Icon(LeashIcons.chevronRight, null, Modifier.size(12.dp), tint = ink)
    }
}

/**
 * A project folder's header (level 1: 14 sp semibold, stronger than the 13 sp rows under it): chevron, folder or tray glyph,
 * title; collapsed, a live equalizer and an unread dot; the count, or on hover a "+" for a new conversation there.
 */
@Composable
internal fun DesktopFolderHeader(
    title: String,
    isGeneral: Boolean,
    count: Int,
    open: Boolean,
    runningCount: Int,
    unreadCount: Int,
    creating: Boolean,
    canCreate: Boolean,
    searching: Boolean,
    canCollapseAll: Boolean,
    canExpandAll: Boolean,
    onToggle: () -> Unit,
    onQuickNew: () -> Unit,
    onCollapseAll: () -> Unit,
    onExpandAll: () -> Unit,
) {
    val c = Leash.colors
    val source = remember { MutableInteractionSource() }
    val hovered by source.collectIsHoveredAsState()
    var menu by remember { mutableStateOf(false) }
    val turn by animateFloatAsState(if (open) 90f else 0f, Motion.quick())
    val reduced = LocalReduceMotion.current
    Box(Modifier.padding(top = if (open) 8.dp else 2.dp).fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().height(34.dp).onRightClick { menu = true }.deskHover(8.dp, source = source).padding(horizontal = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                Modifier.weight(1f).pressable(scale = PressScale.Row, onClick = onToggle),
                horizontalArrangement = Arrangement.spacedBy(7.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(LeashIcons.chevronRight, null, Modifier.size(12.dp).rotate(turn), tint = c.textTertiary)
                Icon(if (isGeneral) LeashIcons.general else LeashIcons.folder, null, Modifier.size(15.dp), tint = if (isGeneral) c.textSecondary else c.accent.copy(alpha = 0.88f))
                Text(title, style = DeskType.of(14f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                Spacer(Modifier.weight(1f))
                if (!open) {
                    if (runningCount > 0) LiveEqualizer(c.running, 10.dp)
                    AnimatedVisibility(unreadCount > 0, enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced)) {
                        Box(Modifier.size(6.dp).background(c.accent, CircleShape))
                    }
                }
                if (!hovered && !creating) Text(count.toString(), style = DeskType.of(11.5f, FontWeight.Medium).tabular(), color = c.textTertiary)
            }
            when {
                creating -> Box(Modifier.size(22.dp), contentAlignment = Alignment.Center) { Spinner(size = 12.dp) }
                hovered && canCreate -> {
                    val help = stringResource(Res.string.folder_new_help, title)
                    DeskTooltip(help) {
                        Box(
                            Modifier.size(22.dp).pressable(onClickLabel = help, onClick = onQuickNew).background(c.accent.copy(alpha = 0.14f), ContinuousShape(6.dp)),
                            contentAlignment = Alignment.Center,
                        ) { Icon(LeashIcons.plus, help, Modifier.size(13.dp), tint = c.accent) }
                    }
                }
            }
        }
        LeashMenu(menu, onDismiss = { menu = false }) {
            if (canCreate) {
                LeashMenuItem(stringResource(Res.string.folder_new_help, title), { menu = false; onQuickNew() }, icon = LeashIcons.squareAndPencil)
                LeashMenuDivider()
            }
            if (!searching) {
                LeashMenuItem(stringResource(Res.string.collapse_all), { menu = false; onCollapseAll() }, enabled = canCollapseAll)
                LeashMenuItem(stringResource(Res.string.expand_all), { menu = false; onExpandAll() }, enabled = canExpandAll)
            }
        }
    }
}
