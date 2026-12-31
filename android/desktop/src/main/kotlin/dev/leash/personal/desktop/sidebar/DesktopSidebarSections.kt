package dev.leash.personal.desktop.sidebar

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Group
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppState
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.protocol.LinkPathPush
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.SplitPane
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.agent_offline
import dev.leash.personal.desktop.res.agent_restart
import dev.leash.personal.desktop.res.agent_starting
import dev.leash.personal.desktop.res.filter_all
import dev.leash.personal.desktop.res.filter_all_agents
import dev.leash.personal.desktop.res.filter_help
import dev.leash.personal.desktop.res.folder_general
import dev.leash.personal.desktop.res.footer_agents_ready
import dev.leash.personal.desktop.res.footer_connected
import dev.leash.personal.desktop.res.footer_not_paired
import dev.leash.personal.desktop.res.pair_hint
import dev.leash.personal.desktop.res.pair_title
import dev.leash.personal.desktop.res.section_active_threads
import dev.leash.personal.desktop.res.section_conversations
import dev.leash.personal.desktop.res.settings_help
import dev.leash.personal.desktop.res.sidebar_home
import dev.leash.personal.desktop.res.sidebar_team
import dev.leash.personal.desktop.res.sidebar_usage
import dev.leash.personal.desktop.res.toast_new_chat_in
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.FirstFit
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.desktop.ui.linkText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.color
import dev.leash.personal.ui.components.connectionStatus
import dev.leash.personal.ui.components.linkPathBadge
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.list.FolderGroup
import dev.leash.personal.ui.list.SessionGrouping
import dev.leash.personal.ui.list.SidebarItem
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

// The sidebar's sections (ios Sidebar/MacSidebarView+Sections.swift).

/** Home, Team and Usage: plain rows like the rest; Team counts what waits on you. */
@Composable
internal fun PageRow(ctx: SidebarContext, page: SidebarItem) {
    val sel = ctx.nav.selection
    when (page) {
        SidebarItem.Team -> SidebarRow(
            stringResource(Res.string.sidebar_team), DesktopNavigation.isTeam(sel), { ctx.select(DesktopNavigation.TEAM_TAG) },
            icon = { SidebarSymbol(Icons.Outlined.Group) },
            trailing = { if (ctx.board.needsYouCount > 0) CountBadge(ctx.board.needsYouCount) },
        )
        SidebarItem.Usage -> SidebarRow(
            stringResource(Res.string.sidebar_usage), DesktopNavigation.isUsage(sel), { ctx.select(DesktopNavigation.USAGE_TAG) },
            icon = { SidebarSymbol(Icons.Outlined.BarChart) },
        )
        else -> SidebarRow(
            stringResource(Res.string.sidebar_home), sel == null, { ctx.select(null) },
            icon = { SidebarSymbol(Icons.Outlined.Home) },
        )
    }
}

/** How many things wait: a solid capsule in the attention colour. */
@Composable
internal fun CountBadge(n: Int, modifier: Modifier = Modifier) {
    val c = Leash.colors
    Text(
        n.toString(),
        style = DeskType.of(10.5f, FontWeight.Bold).tabular(),
        // white on the dark theme's amber is hard to read
        color = if (c.dark) Color(0xFF1A1204) else Color.White,
        modifier = modifier.background(c.attention, LeashShapes.capsule).padding(horizontal = 6.dp, vertical = 1.5.dp),
    )
}

/**
 * "Conversations", and beside it what narrows the folders below to one agent: "All" and the agents' icons, or a menu where they do
 * not fit (ios MacSidebarAgentFilter).
 */
@Composable
internal fun ConversationsLabel(ctx: SidebarContext) = SidebarLabel(stringResource(Res.string.section_conversations)) {
    val agents = ctx.state.agents
    if (agents.size > 1) {
        FirstFit(2, Modifier.weight(1f)) { variant, fill ->
            Row(if (fill) Modifier.fillMaxWidth() else Modifier, horizontalArrangement = Arrangement.spacedBy(1.dp, Alignment.End)) {
                val pick = { id: String -> ctx.shell.model.setAgentFilter(id) }
                if (variant == 0) FilterStrip(agents, ctx.filterAgent, pick) else FilterMenu(agents, ctx.filterAgent, pick)
            }
        }
    }
}

@Composable
private fun FilterStrip(agents: List<AgentInfo>, active: String?, onPick: (String) -> Unit) {
    val c = Leash.colors
    FilterCell(stringResource(Res.string.filter_all_agents), active == null, { onPick("all") }) {
        Text(
            stringResource(Res.string.filter_all),
            style = DeskType.of(11.5f, if (active == null) FontWeight.SemiBold else FontWeight.Medium),
            color = if (active == null) c.textPrimary else c.textSecondary,
            maxLines = 1,
            modifier = Modifier.padding(horizontal = 5.dp),
        )
    }
    for (a in agents) {
        FilterCell(a.label, active == a.id, { onPick(a.id) }) {
            AgentIcon(a.id, 14.dp, modifier = Modifier.alpha(if (!a.isReady) 0.4f else if (active == null || active == a.id) 1f else 0.55f))
        }
    }
}

@Composable
private fun FilterCell(name: String, active: Boolean, onClick: () -> Unit, content: @Composable () -> Unit) {
    val fill by animateColorAsState(if (active) Desk.colors.selectedBg else Color.Transparent, Motion.quick())
    DeskTooltip(name) {
        Box(
            Modifier.height(22.dp).widthIn(min = 26.dp).semantics { selected = active }
                .pressable(onClickLabel = name, onClick = onClick).background(fill, ContinuousShape(7.dp)),
            contentAlignment = Alignment.Center,
        ) { content() }
    }
}

@Composable
private fun FilterMenu(agents: List<AgentInfo>, active: String?, onPick: (String) -> Unit) {
    val c = Leash.colors
    val help = stringResource(Res.string.filter_help)
    var open by remember { mutableStateOf(false) }
    DeskTooltip(help) {
        Row(
            Modifier.height(22.dp).pressable(onClickLabel = help, onClick = { open = true }).deskHover().padding(horizontal = 5.dp),
            horizontalArrangement = Arrangement.spacedBy(3.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (active != null) AgentIcon(active, 14.dp)
            else Text(stringResource(Res.string.filter_all), style = DeskType.of(11.5f, FontWeight.Medium), color = c.textSecondary, maxLines = 1)
            Icon(LeashIcons.unfoldMore, null, Modifier.size(12.dp), tint = c.textSecondary)
        }
        LeashMenu(open, onDismiss = { open = false }) {
            LeashMenuItem(stringResource(Res.string.filter_all_agents), { open = false; onPick("all") }, checkable = true, checked = active == null)
            for (a in agents) LeashMenuItem(a.label, { open = false; onPick(a.id) }, checkable = true, checked = active == a.id)
        }
    }
}

/** Active Threads, which folds. */
@Composable
internal fun ThreadsLabel(count: Int, open: Boolean, onToggle: () -> Unit) = SidebarLabel(stringResource(Res.string.section_active_threads), count) {
    Spacer(Modifier.weight(1f))
    Box(
        Modifier.size(22.dp).offset(x = 6.dp)
            .semantics { if (open) collapse { onToggle(); true } else expand { onToggle(); true } }
            .pressable(onClickLabel = stringResource(Res.string.section_active_threads), onClick = onToggle).deskHover(6.dp),
        contentAlignment = Alignment.Center,
    ) { SidebarChevron(open) }
}

/** [listed]: over the folders, among the conversations that wait or work. */
@Composable
internal fun ConversationLine(ctx: SidebarContext, s: SessionSummary, listed: Boolean = false, modifier: Modifier = Modifier) {
    val nav = ctx.nav
    val unread = ctx.shell.model.isUnread(s)
    val splitId = ctx.resolvedSplitSessionId
    val selected = if (nav.isSplitActive && nav.focusedPane == SplitPane.Split) splitId == s.id else nav.selection == s.id
    DesktopConversationRow(
        session = s,
        level = if (listed) 0 else 1,
        folder = if (listed) folderTitle(s.cwd, if (s.isLocalWorkspace) null else ctx.state.home(s.agent)) else null,
        running = s.running || s.id in ctx.state.running,
        draft = !ctx.state.drafts[s.id].isNullOrEmpty(),
        unread = unread,
        selected = selected,
        inOtherPane = nav.isSplitActive && !selected && (s.id == nav.selection || s.id == splitId),
        showsDetails = ctx.showsDetails,
        onSelect = { ctx.selectConversation(s.id) },
        onOpenInSplit = { nav.openSplitView(s.id) },
        onToggleUnread = { ctx.shell.model.setUnread(s.id, !unread) },
        modifier = modifier,
    )
}

/** A folder's title: its last path component, or General for an agent's home. */
@Composable
internal fun folderTitle(folder: String, home: String?): String {
    val (title, general) = SessionGrouping.folderTitle(folder, home)
    return if (general) stringResource(Res.string.folder_general) else title
}

@Composable
internal fun FolderLine(
    ctx: SidebarContext,
    group: FolderGroup,
    open: Boolean,
    creating: Boolean,
    canCreate: Boolean,
    canCollapseAll: Boolean,
    canExpandAll: Boolean,
    onToggle: () -> Unit,
    onQuickNew: () -> Unit,
    onCollapseAll: () -> Unit,
    onExpandAll: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val ws = group.workspace
    val peerOnline = ws == null || ctx.state.workspacePeers.any { it.peerId == ws.peerId && it.online }
    val general = ws == null && SessionGrouping.folderTitle(group.folder, ctx.state.home(group.agent)).second
    val title = if (ws != null) {
        SessionGrouping.folderTitle(group.folder, null).first
    } else {
        folderTitle(group.folder, ctx.state.home(group.agent))
    }
    SidebarFolderRow(
        title = title,
        isGeneral = general,
        count = group.items.size,
        open = open,
        unread = group.items.any { ctx.shell.model.isUnread(it) },
        creating = creating,
        canCreate = canCreate && peerOnline,
        searching = ctx.searching,
        canCollapseAll = canCollapseAll,
        canExpandAll = canExpandAll,
        onToggle = onToggle,
        onQuickNew = onQuickNew,
        onCollapseAll = onCollapseAll,
        onExpandAll = onExpandAll,
        workspacePeerName = ws?.let { it.peerName ?: it.peerId },
        peerOnline = peerOnline,
        modifier = modifier,
    )
}

/** The connection card: pairing, a failed link, or agents that are not running. */
@Composable
internal fun StatusCard(ctx: SidebarContext) {
    val c = Leash.colors
    val state = ctx.state
    val connection = state.connection
    when {
        !state.isConfigured -> Column(
            Modifier.statusCard(),
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Row(Modifier.pressable(onClick = { ctx.nav.select(null) }), horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.Link, null, Modifier.size(14.dp), tint = c.accent)
                Text(stringResource(Res.string.pair_title), style = DeskType.of(12.5f, FontWeight.SemiBold), color = c.accent)
            }
            Text(stringResource(Res.string.pair_hint), style = DeskType.sidebarMeta, color = c.textSecondary)
        }
        connection is LinkState.Failed -> Row(
            Modifier.statusCard(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(LeashIcons.warning, null, Modifier.size(13.dp), tint = c.danger)
            Text(linkText(connection.reason, connection.issue, connection.detail), style = DeskType.of(11.5f), color = c.danger)
        }
        state.isConnected && downAgents(state).isNotEmpty() -> Column(
            Modifier.statusCard(),
            verticalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            for (a in downAgents(state)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (a.state == "starting") Spinner(size = 13.dp) else AgentIcon(a.id, 15.dp)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(
                            stringResource(if (a.state == "starting") Res.string.agent_starting else Res.string.agent_offline, a.label),
                            style = DeskType.of(12f, FontWeight.Medium), color = c.textPrimary,
                        )
                        a.error?.detail?.let { Text(it, style = DeskType.of(10.5f), color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis) }
                    }
                    if (a.state == "down") {
                        LeashButton(stringResource(Res.string.agent_restart), onClick = { ctx.shell.model.restartAgent(a.id) }, style = ButtonStyle.Tinted, size = ButtonSize.Small)
                    }
                }
            }
        }
    }
}

@Composable
private fun Modifier.statusCard(): Modifier =
    padding(top = 8.dp).fillMaxWidth().background(Desk.colors.hoverBg, ContinuousShape(DeskRadius.row)).padding(SidebarMetrics.rowInset)

/** Agents that are not up; before any agent list, the bridge's own agent state. */
private fun downAgents(state: AppState): List<AgentInfo> =
    if (state.agents.isEmpty()) {
        if (state.agentState == "ready") emptyList() else listOf(AgentInfo("agy", "Antigravity", state.agentState, state.agentError))
    } else {
        state.agents.filter { !it.isReady }
    }

/** The bar under the list (never over it): what the agents are up to, how the PC is connected, Settings. */
@Composable
internal fun SidebarFooter(ctx: SidebarContext, onOpenSettings: () -> Unit) {
    val state = ctx.state
    val status = connectionStatus(state)
    val ready = state.agents.count { it.isReady }
    val label = when {
        !state.isConfigured -> stringResource(Res.string.footer_not_paired)
        !state.isConnected -> status.text
        ready > 0 -> pluralStringResource(Res.plurals.footer_agents_ready, ready, ready)
        else -> stringResource(Res.string.footer_connected)
    }
    SidebarFooterBar(label, status.kind.color(), status.text, state.linkPath.takeIf { state.isConnected }, state.linkLatencyMs.takeIf { state.isConnected }, onOpenSettings)
}

/**
 * [path], [latencyMs]: how this PC reaches the bridge, and the round trip (null while that is not known). The agents' state goes
 * first, then the latency, then the relay's place; "Direct" or "Relayed" stays the longest.
 */
@Composable
internal fun SidebarFooterBar(status: String, dot: Color, help: String, path: LinkPathPush?, latencyMs: Int?, onOpenSettings: () -> Unit) {
    val c = Leash.colors
    val line = Desk.colors.hairline
    Row(
        Modifier.fillMaxWidth().height(SidebarMetrics.footerHeight)
            .drawBehind { drawRect(line, size = Size(size.width, 1.dp.toPx())) }
            .padding(start = SidebarMetrics.margin + SidebarMetrics.rowInset, end = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        DeskTooltip(help) {
            Box(Modifier.width(SidebarMetrics.iconColumn), contentAlignment = Alignment.Center) { Box(Modifier.size(7.dp).background(dot, CircleShape)) }
        }
        Spacer(Modifier.width(SidebarMetrics.iconGap))
        val agents = @Composable { modifier: Modifier ->
            Text(status, style = DeskType.sidebarFooter, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = modifier)
        }
        val badges = listOfNotNull(linkPathBadge(path, latencyMs), linkPathBadge(path, null), linkPathBadge(path?.copy(relay = null), null))
        if (badges.isEmpty()) {
            agents(Modifier.weight(1f))
        } else {
            FirstFit(badges.size + 1, Modifier.weight(1f)) { variant, fill ->
                Row(if (fill) Modifier.fillMaxWidth() else Modifier, horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (variant == 0) agents(if (fill) Modifier.weight(1f) else Modifier)
                    val badge = badges[(variant - 1).coerceAtLeast(0)]
                    Text(badge.text, style = DeskType.sidebarFooter, color = if (badge.isRelayed) c.attention else c.textSecondary, maxLines = 1, softWrap = false)
                }
            }
            Spacer(Modifier.width(4.dp))
        }
        val settings = stringResource(Res.string.settings_help)
        DeskTooltip(settings) {
            Box(Modifier.size(28.dp).pressable(onClickLabel = settings, onClick = onOpenSettings).deskHover(), contentAlignment = Alignment.Center) {
                Icon(LeashIcons.settings, settings, Modifier.size(15.dp), tint = c.textSecondary)
            }
        }
    }
}

/** The folder header's "+": a new conversation in that folder with that folder's agent, opened, with a toast. */
internal fun quickNewInFolder(ctx: SidebarContext, group: FolderGroup, done: () -> Unit) {
    val shell = ctx.shell
    shell.scope.launch {
        try {
            val id = shell.model.newSession(group.folder, group.agent, workspace = group.workspace)
            ctx.nav.openConversation(id, ctx.resolvedSplitSessionId)
            val (title, general) = SessionGrouping.folderTitle(group.folder, if (group.workspace != null) null else ctx.state.home(group.agent))
            val name = if (general) getString(Res.string.folder_general) else title
            DesktopToasts.show(getString(Res.string.toast_new_chat_in, name), LeashIcons.sparkles)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            DesktopToasts.show(desktopErrorText(e), LeashIcons.warning, ToastTint.Danger)
        } finally {
            done()
        }
    }
}
