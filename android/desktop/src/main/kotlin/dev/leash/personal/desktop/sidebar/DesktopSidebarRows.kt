package dev.leash.personal.desktop.sidebar

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Computer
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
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
import dev.leash.personal.desktop.res.conversation_untitled
import dev.leash.personal.desktop.res.expand_all
import dev.leash.personal.desktop.res.folder_new_help
import dev.leash.personal.desktop.res.row_draft
import dev.leash.personal.desktop.res.row_in_other_pane
import dev.leash.personal.desktop.res.row_mark_read
import dev.leash.personal.desktop.res.row_mark_unread
import dev.leash.personal.desktop.res.row_open_in_split
import dev.leash.personal.desktop.res.show_more
import dev.leash.personal.desktop.res.ws_peer_offline
import dev.leash.personal.desktop.res.thread_approve
import dev.leash.personal.desktop.res.thread_handing_off
import dev.leash.personal.desktop.res.thread_unassigned
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.LiveEqualizer
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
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

// What the sidebar's rows say (ios Sidebar/MacSidebarRows.swift); how a row looks is SidebarRow's.

/** A right click opens [onMenu] (the row's context menu). */
@OptIn(ExperimentalComposeUiApi::class)
private fun Modifier.onRightClick(onMenu: () -> Unit): Modifier =
    onPointerEvent(PointerEventType.Press) { e -> if (e.buttons.isSecondaryPressed) onMenu() }

/** A Team thread: its holder's mark, its label, who has it, and a dot when it needs you. */
@Composable
internal fun SidebarThreadRow(thread: TeamThread, board: TeamBoard, selected: Boolean, showsDetails: Boolean, onSelect: () -> Unit) {
    val c = Leash.colors
    val handoff = thread.handoff
    val approval = thread.approval
    val holder = thread.holder
    SidebarRow(
        title = thread.label,
        selected = selected,
        onClick = onSelect,
        icon = {
            when {
                thread.running || handoff != null -> LiveEqualizer(holder?.let { c.agentTint(it) } ?: c.running, 11.dp)
                holder != null -> AgentIcon(holder, 14.5.dp)
                else -> SidebarSymbol(LeashIcons.general)
            }
        },
        trailing = {
            if (showsDetails) {
                Words(
                    when {
                        handoff is TeamHandoff.Writing -> stringResource(Res.string.thread_handing_off, board.name(handoff.from))
                        approval != null -> stringResource(Res.string.thread_approve, board.name(approval.to))
                        holder != null -> board.name(holder)
                        else -> stringResource(Res.string.thread_unassigned)
                    },
                )
            }
            if (approval != null || thread.waiting || board.prompts.any { it.thread == thread.id }) {
                Box(Modifier.size(7.dp).background(c.attention, CircleShape))
            }
        },
    )
}

/**
 * A conversation (ios MacConversationRow): one line, with its agent's icon and when it was last used. The same row under a folder
 * ([level] 1) and in the lists over the folders ([folder] says where it belongs). Right click: open in split view, mark read /
 * unread.
 */
@Composable
internal fun DesktopConversationRow(
    session: SessionSummary,
    level: Int,
    folder: String?,
    running: Boolean,
    draft: Boolean,
    unread: Boolean,
    selected: Boolean,
    inOtherPane: Boolean,
    showsDetails: Boolean,
    onSelect: () -> Unit,
    onOpenInSplit: () -> Unit,
    onToggleUnread: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val needsYou = session.pendingCount > 0
    var menu by remember { mutableStateOf(false) }
    Box(modifier.fillMaxWidth().onRightClick { menu = true }) {
        SidebarRow(
            title = session.displayTitle ?: stringResource(Res.string.conversation_untitled, session.shortId),
            selected = selected,
            onClick = onSelect,
            level = level,
            unread = unread && !needsYou,
            icon = {
                when {
                    needsYou -> SidebarSymbol(LeashIcons.needsYou, c.attention)
                    running -> LiveEqualizer(c.agentTint(session.agent), 11.dp)
                    else -> AgentIcon(session.agent, 14.5.dp)
                }
            },
            trailing = {
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                    val thread = session.thread
                    val updated = session.updatedAtMs
                    when {
                        inOtherPane -> DeskTooltip(stringResource(Res.string.row_in_other_pane)) { Mark(Icons.Outlined.VerticalSplit) }
                        session.lockedBy != null -> Mark(LeashIcons.locked)
                        thread != null -> DeskTooltip(thread) { Mark(LeashIcons.subagent) }
                    }
                    when {
                        needsYou || running -> {
                            if (showsDetails && folder != null) Words(folder)
                            if (needsYou) CountBadge(session.pendingCount)
                        }
                        draft && showsDetails -> Words(stringResource(Res.string.row_draft), c.attention)
                        draft -> DeskTooltip(stringResource(Res.string.row_draft)) { Mark(LeashIcons.edit, c.attention) }
                        showsDetails && updated != null -> Words(relativeAgeText(updated))
                    }
                }
            },
        )
        LeashMenu(menu, onDismiss = { menu = false }) {
            LeashMenuItem(stringResource(Res.string.row_open_in_split), { menu = false; onOpenInSplit() }, icon = Icons.Outlined.HorizontalSplit)
            LeashMenuDivider()
            if (unread) LeashMenuItem(stringResource(Res.string.row_mark_read), { menu = false; onToggleUnread() }, icon = LeashIcons.markRead)
            else LeashMenuItem(stringResource(Res.string.row_mark_unread), { menu = false; onToggleUnread() }, icon = LeashIcons.markUnread)
        }
    }
}

/** A row's trailing words: never so many that the title has no room. */
@Composable
private fun Words(text: String, tint: Color = Leash.colors.textSecondary) =
    Text(text, style = DeskType.of(11f).tabular(), color = tint, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 104.dp))

@Composable
private fun Mark(icon: ImageVector, tint: Color = Leash.colors.textTertiary) = Icon(icon, null, Modifier.size(12.dp), tint = tint)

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

/** "Show all 134" on the children's text edge. */
@Composable
internal fun ShowMoreRow(total: Int, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    val hovered by source.collectIsHoveredAsState()
    Box(
        modifier.fillMaxWidth().height(SidebarMetrics.childHeight)
            .pressable(scale = PressScale.Row, onClick = onClick)
            .deskHover(DeskRadius.row, source = source)
            .padding(start = SidebarMetrics.rowInset + SidebarMetrics.indent * 2, end = SidebarMetrics.rowInset),
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(stringResource(Res.string.show_more, total), style = DeskType.of(12f), color = if (hovered) Leash.colors.accent else Leash.colors.textSecondary, maxLines = 1)
    }
}

/**
 * A folder (ios MacSidebarFolderRow): the parent of its conversations, semibold and one step left of them. Folded, a dot says that
 * something in it is unread; on hover a "+" for a new conversation there takes the count's place.
 */
@Composable
internal fun SidebarFolderRow(
    title: String,
    isGeneral: Boolean,
    count: Int,
    open: Boolean,
    unread: Boolean,
    creating: Boolean,
    canCreate: Boolean,
    searching: Boolean,
    canCollapseAll: Boolean,
    canExpandAll: Boolean,
    onToggle: () -> Unit,
    onQuickNew: () -> Unit,
    onCollapseAll: () -> Unit,
    onExpandAll: () -> Unit,
    workspacePeerName: String? = null,
    peerOnline: Boolean = true,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val source = remember { MutableInteractionSource() }
    val hovered by source.collectIsHoveredAsState()
    var menu by remember { mutableStateOf(false) }
    val reduced = LocalReduceMotion.current
    val help = stringResource(Res.string.folder_new_help, title)
    val isLocalWs = workspacePeerName != null
    Box(
        modifier.fillMaxWidth().onRightClick { menu = true }.semantics {
            heading()
            if (open) collapse { onToggle(); true } else expand { onToggle(); true }
        },
    ) {
        SidebarRow(
            title = title,
            selected = false,
            onClick = onToggle,
            weight = FontWeight.SemiBold,
            source = source,
            icon = {
                val sym = when {
                    isLocalWs -> androidx.compose.material.icons.Icons.Outlined.Computer
                    isGeneral -> LeashIcons.general
                    else -> LeashIcons.folder
                }
                val tint = when {
                    isLocalWs -> if (peerOnline) c.accent.copy(alpha = 0.92f) else c.textTertiary
                    isGeneral -> c.textSecondary
                    else -> c.accent.copy(alpha = 0.88f)
                }
                SidebarSymbol(sym, tint)
            },
            trailing = {
                if (isLocalWs) {
                    val peerLabel = workspacePeerName.orEmpty()
                    if (!peerOnline) {
                        DeskTooltip(stringResource(Res.string.ws_peer_offline, peerLabel)) {
                            Box(Modifier.size(6.dp).background(c.attention.copy(alpha = 0.85f), CircleShape))
                        }
                    }
                    if (!hovered && peerLabel.isNotEmpty()) {
                        Text(
                            peerLabel,
                            style = DeskType.of(10f, FontWeight.Medium),
                            color = c.textTertiary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.widthIn(max = 68.dp),
                        )
                    }
                }
                AnimatedVisibility(unread && !open, enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced)) {
                    Box(Modifier.size(6.dp).background(c.accent, CircleShape))
                }
                when {
                    creating -> Spinner(size = 12.dp)
                    hovered && canCreate -> DeskTooltip(help) {
                        Box(Modifier.size(22.dp).pressable(onClickLabel = help, onClick = onQuickNew).deskHover(6.dp), contentAlignment = Alignment.Center) {
                            Icon(LeashIcons.plus, help, Modifier.size(14.dp), tint = c.accent)
                        }
                    }
                    else -> Text(count.toString(), style = DeskType.of(11f).tabular(), color = c.textSecondary)
                }
                SidebarChevron(open)
            },
        )
        LeashMenu(menu, onDismiss = { menu = false }) {
            if (canCreate) {
                LeashMenuItem(help, { menu = false; onQuickNew() }, icon = LeashIcons.squareAndPencil)
                LeashMenuDivider()
            }
            if (!searching) {
                LeashMenuItem(stringResource(Res.string.collapse_all), { menu = false; onCollapseAll() }, enabled = canCollapseAll)
                LeashMenuItem(stringResource(Res.string.expand_all), { menu = false; onExpandAll() }, enabled = canExpandAll)
            }
        }
    }
}
