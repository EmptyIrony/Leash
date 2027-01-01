package dev.leash.personal.ui.list

import android.text.format.DateUtils
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material3.Icon
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.R
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.ui.components.errorWords
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.DraftText
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.RowStatus
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.SessionRow
import dev.leash.personal.ui.design.components.UnreadDot
import dev.leash.personal.ui.design.components.groupItem

/** Horizontal tinted agent filter pills for 3+ agents (iOS `iosFilterChip`). */
@Composable
internal fun AgentFilterChips(agents: List<AgentInfo>, selected: String, onSelect: (String) -> Unit, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    Row(
        modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        FilterPillChip(
            label = stringResource(R.string.all),
            selected = selected == "all",
            tint = c.accent,
            onClick = {
                if (selected != "all") {
                    haptics.touch(Haptic.Selection)
                    onSelect("all")
                }
            },
        )
        agents.forEach { agent ->
            val on = selected == agent.id
            FilterPillChip(
                label = agent.label,
                selected = on,
                tint = c.agentTint(agent.id),
                leading = { AgentIcon(agent.id, 13.dp) },
                onClick = {
                    if (!on) {
                        haptics.touch(Haptic.Selection)
                        onSelect(agent.id)
                    }
                },
            )
        }
    }
}

@Composable
private fun FilterPillChip(
    label: String,
    selected: Boolean,
    tint: Color,
    onClick: () -> Unit,
    leading: (@Composable () -> Unit)? = null,
) {
    val c = Leash.colors
    Row(
        Modifier
            .pressable(scale = PressScale.Compact, onClick = onClick)
            .heightIn(min = 34.dp)
            .clip(LeashShapes.capsule)
            .background(if (selected) tint.copy(alpha = 0.18f) else c.bgRaised)
            .border(1.dp, if (selected) tint.copy(alpha = 0.55f) else c.hairline, LeashShapes.capsule)
            .padding(horizontal = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        leading?.invoke()
        Text(
            label,
            style = if (selected) Leash.type.subheadline.medium() else Leash.type.subheadline,
            color = if (selected) c.textPrimary else c.textSecondary,
            maxLines = 1,
        )
    }
}

/** Rows of one grouped card, split into lazy items. The card ends with the last row unless a "Show all" row follows ([lastIsEnd]). */
internal fun LazyListScope.conversationItems(
    rows: List<SessionSummary>,
    keyPrefix: String,
    state: AppState,
    model: AppModel,
    showAgent: Boolean,
    onOpen: (String) -> Unit,
    lastIsEnd: Boolean = true,
    showFolder: Boolean = false,
) {
    itemsIndexed(rows, key = { _, s -> keyPrefix + s.id }) { i, s ->
        val last = i == rows.lastIndex && lastIsEnd
        ConversationItem(s, state, model, showAgent, onOpen, Modifier.animateItem(placementSpec = dev.leash.personal.ui.design.Motion.layout()).groupItem(first = i == 0, last = last), separator = !last, showFolder = showFolder)
    }
}

/** Not paired, the connection failed, an agent is down, or the list could not load. */
@Composable
internal fun StatusCard(state: AppState, model: AppModel, onSettings: () -> Unit) {
    if (!state.settingsLoaded) return
    val c = Leash.colors
    if (!state.isConfigured) {
        Column(
            Modifier.padding(top = 16.dp).groupItem(first = true, last = true).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(LeashIcons.scan, null, Modifier.size(28.dp), tint = c.accent)
            Text(stringResource(R.string.pair_with_bridge), style = Leash.type.title3, color = c.textPrimary)
            Text(stringResource(R.string.pair_with_bridge_detail), style = Leash.type.subheadline, color = c.textSecondary)
            Spacer(Modifier.height(4.dp))
            LeashButton(stringResource(R.string.settings), onSettings, Modifier.fillMaxWidth())
        }
        return
    }
    val failed = state.connection as? LinkState.Failed
    if (failed != null) {
        Notice(LeashIcons.failed, errorWords().linkText(failed), c.danger)
        return
    }
    if (state.isConnected) {
        val down = if (state.agents.isEmpty()) {
            if (state.agentState == "ready") emptyList() else listOf(AgentInfo("agy", "Antigravity", state.agentState, state.agentError))
        } else state.agents.filter { !it.isReady }
        if (down.isNotEmpty()) {
            Column(Modifier.padding(top = 16.dp).groupItem(first = true, last = true).padding(horizontal = 16.dp, vertical = 8.dp)) {
                down.forEach { a ->
                    Row(Modifier.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (a.state == "starting") Spinner(size = 18.dp) else AgentIcon(a.id, 18.dp)
                        Column(Modifier.weight(1f)) {
                            Text(
                                if (a.state == "starting") stringResource(R.string.agent_starting, a.label) else stringResource(R.string.agent_not_running, a.label),
                                style = Leash.type.body, color = c.textPrimary,
                            )
                            a.error?.let { Text(errorWords().agentProblemText(it), style = Leash.type.footnote, color = c.textSecondary, maxLines = 3, overflow = TextOverflow.Ellipsis) }
                        }
                        if (a.state == "down") LeashButton(stringResource(R.string.restart), { model.restartAgent(a.id) }, style = ButtonStyle.Tinted, size = ButtonSize.Small)
                    }
                }
            }
            return
        }
    }
    state.sessionsError?.let { Notice(LeashIcons.warning, errorWords().problemText(it), c.attention) }
}

@Composable
private fun Notice(icon: ImageVector, text: String, tint: Color) {
    Row(
        Modifier.padding(top = 16.dp).groupItem(first = true, last = true).padding(16.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(icon, null, Modifier.size(20.dp), tint = tint)
        Text(text, style = Leash.type.subheadline.copy(fontWeight = FontWeight.Medium), color = Leash.colors.textPrimary)
    }
}

/** The header of a folder's section, see [FoldHeader]. */
@Composable
internal fun FolderHeader(
    g: FolderGroup,
    state: AppState,
    model: AppModel,
    showAgent: Boolean,
    open: Boolean,
    searching: Boolean,
    onToggle: () -> Unit,
    onCollapseAll: () -> Unit,
    onExpandAll: () -> Unit,
) {
    val (title, general) = SessionGrouping.folderTitle(g.folder, if (g.workspace != null) null else state.home(g.agent))
    FoldHeader(
        if (general) stringResource(R.string.general) else title,
        if (general) LeashIcons.general else LeashIcons.folder,
        g.items, state, model, open, searching, onToggle, onCollapseAll, onExpandAll,
        leading = if (showAgent) ({ AgentIcon(g.agent, 14.dp) }) else null,
    )
}

/** The collapsed header also says how many conversations the section holds and whether one is working. Long-press: collapse or expand all. */
@Composable
internal fun FoldHeader(
    title: String,
    icon: ImageVector,
    rows: List<SessionSummary>,
    state: AppState,
    model: AppModel,
    open: Boolean,
    searching: Boolean,
    onToggle: () -> Unit,
    onCollapseAll: () -> Unit,
    onExpandAll: () -> Unit,
    leading: (@Composable () -> Unit)? = null,
) {
    val c = Leash.colors
    val running = rows.count { it.running || it.id in state.running }
    val unread = rows.count { model.isUnread(it) }
    var menu by remember { mutableStateOf(false) }
    Box(Modifier.padding(top = 12.dp)) {
        SectionHeader(
            title,
            icon = icon,
            leading = leading,
            expanded = open,
            onClick = onToggle,
            onLongClick = { if (!searching) menu = true },
            trailing = if (open) null else ({
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (running > 0) Spinner(size = 12.dp)
                    if (unread > 0) UnreadDot(true, Modifier.semantics { contentDescription = "$unread" }, size = 7.dp)
                    Text(rows.size.toString(), style = Leash.type.subheadline.tabular(), color = c.textTertiary)
                }
            }),
        )
        LeashMenu(menu, { menu = false }) {
            LeashMenuItem(stringResource(R.string.collapse_all), { menu = false; onCollapseAll() })
            LeashMenuItem(stringResource(R.string.expand_all), { menu = false; onExpandAll() })
        }
    }
}

/** One conversation row with leading swipe-to-toggle read/unread and long-press menu (iOS SessionRow). */
@Composable
internal fun ConversationItem(
    s: SessionSummary,
    state: AppState,
    model: AppModel,
    showAgent: Boolean,
    onOpen: (String) -> Unit,
    modifier: Modifier,
    separator: Boolean,
    showFolder: Boolean = false,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    val unread = model.isUnread(s)
    val running = s.running || s.id in state.running
    var menu by remember { mutableStateOf(false) }
    val coordinator = stringResource(R.string.coordinator)
    val folderLabel = remember(showFolder, s.project, coordinator, s.cwd, s.agent, state.bridgeHome, state.agents) {
        val project = s.project
        if (!showFolder) null
        // a task's folder is a worktree with a number for a name: its project says more
        else if (project != null && s.isOfProject) { if (project.taskId == null) project.name + " · " + coordinator else project.name }
        else {
            val (title, general) = SessionGrouping.folderTitle(s.cwd, if (s.isLocalWorkspace) null else state.home(s.agent))
            if (general) null else title
        }
    }
    val currentUnread by rememberUpdatedState(unread)
    val swipeState = rememberSwipeToDismissBoxState()
    LaunchedEffect(swipeState.currentValue) {
        if (swipeState.currentValue == SwipeToDismissBoxValue.StartToEnd) {
            haptics.touch(Haptic.Selection)
            model.setUnread(s.id, !currentUnread)
            swipeState.reset()
        }
    }
    val swipingRight = swipeState.dismissDirection == SwipeToDismissBoxValue.StartToEnd
    Box(modifier) {
        SwipeToDismissBox(
            state = swipeState,
            enableDismissFromStartToEnd = true,
            enableDismissFromEndToStart = false,
            backgroundContent = {
                if (swipingRight) {
                    Box(
                        Modifier
                            .fillMaxSize()
                            .background(c.accent)
                            .padding(horizontal = 20.dp),
                        contentAlignment = Alignment.CenterStart,
                    ) {
                        Icon(
                            if (unread) LeashIcons.markRead else LeashIcons.markUnread,
                            contentDescription = stringResource(if (unread) R.string.mark_read else R.string.mark_unread),
                            tint = c.onAccent,
                            modifier = Modifier.size(20.dp),
                        )
                    }
                }
            },
        ) {
            SessionRow(
                s.displayTitle ?: stringResource(R.string.conversation_untitled, s.shortId),
                modifier = Modifier.background(c.bgRaised),
                unread = unread,
                status = when {
                    s.pendingCount > 0 -> RowStatus.NeedsYou
                    running -> RowStatus.Running
                    s.lockedBy != null -> RowStatus.Locked
                    else -> RowStatus.None
                },
                agentId = s.agent,
                last = !separator,
                onClick = { onOpen(s.id) },
                onLongClick = { menu = true },
            ) { ConversationMeta(s, showAgent, folderLabel, state.drafts[s.id]) }
        }
        LeashMenu(menu, { menu = false }) {
            LeashMenuItem(
                stringResource(if (unread) R.string.mark_read else R.string.mark_unread),
                { menu = false; model.setUnread(s.id, !unread) },
                icon = if (unread) LeashIcons.markRead else LeashIcons.markUnread,
            )
        }
    }
}

@Composable
private fun RowScope.ConversationMeta(
    s: SessionSummary,
    showAgent: Boolean,
    folderLabel: String?,
    draft: String?,
) {
    if (showAgent) AgentIcon(s.agent, 12.dp)
    if (!folderLabel.isNullOrEmpty()) {
        Text(folderLabel, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text("·")
    }
    val first = draft?.lineSequence()?.firstOrNull()?.trim()?.take(120)
    if (!first.isNullOrEmpty()) {
        val label = stringResource(R.string.draft_prefix, "").trim()
        DraftText(label, first, Modifier.weight(1f, fill = false))
        if (s.updatedAtMs != null) Text("·")
    }
    s.updatedAtMs?.let { Text(relativeAge(it), maxLines = 1) }
    s.thread?.takeIf { it.isNotBlank() }?.let { threadTitle ->
        Text("·")
        Icon(Icons.Rounded.Groups, null, Modifier.size(12.dp), tint = Leash.colors.accent)
        Text(threadTitle, color = Leash.colors.accent, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
    s.lockedBy?.let { Text("· " + stringResource(R.string.open_in_other, it), maxLines = 1, overflow = TextOverflow.Ellipsis) }
}

/** "5 min. ago" in the system language; a phone clock a little behind the bridge's must not read "in 1 minute". */
internal fun relativeAge(ms: Long): String {
    val now = System.currentTimeMillis()
    return DateUtils.getRelativeTimeSpanString(minOf(ms, now), now, DateUtils.MINUTE_IN_MILLIS, DateUtils.FORMAT_ABBREV_RELATIVE).toString()
}
