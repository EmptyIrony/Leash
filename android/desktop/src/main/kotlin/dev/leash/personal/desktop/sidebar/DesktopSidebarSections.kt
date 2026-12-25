package dev.leash.personal.desktop.sidebar

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.BarChart
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.LinkState
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.agent_offline
import dev.leash.personal.desktop.res.agent_restart
import dev.leash.personal.desktop.res.agent_starting
import dev.leash.personal.desktop.res.filter_all
import dev.leash.personal.desktop.res.footer_agents_ready
import dev.leash.personal.desktop.res.footer_connected
import dev.leash.personal.desktop.res.footer_not_paired
import dev.leash.personal.desktop.res.folder_general
import dev.leash.personal.desktop.res.pair_hint
import dev.leash.personal.desktop.res.pair_title
import dev.leash.personal.desktop.res.section_active_threads
import dev.leash.personal.desktop.res.section_needs_approval
import dev.leash.personal.desktop.res.section_working_now
import dev.leash.personal.desktop.res.settings_help
import dev.leash.personal.desktop.res.sidebar_home
import dev.leash.personal.desktop.res.sidebar_team
import dev.leash.personal.desktop.res.sidebar_usage
import dev.leash.personal.desktop.res.toast_new_chat_in
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.LiveEqualizer
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.desktop.ui.linkText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.color
import dev.leash.personal.ui.components.LinkBadgeWithOptionalTail
import dev.leash.personal.ui.components.connectionStatus
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.list.FolderGroup
import dev.leash.personal.ui.list.SessionGrouping
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

// The sidebar's sections (ios Sidebar/MacSidebarView+Sections.swift).

/** Home / Team / Usage as three glass pills; Team counts what waits on you. */
@Composable
internal fun WorkspaceDeck(ctx: SidebarContext, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val sel = ctx.nav.selection
    val alerts = ctx.board.needsYouCount
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        NavPill(stringResource(Res.string.sidebar_home), LeashIcons.sparkles, c.accent, sel == null, null, Modifier.weight(1f)) { ctx.nav.select(null) }
        // with a badge Team takes a little of its neighbours' slack, so its title still reads beside the glyph and the badge
        NavPill(stringResource(Res.string.sidebar_team), Icons.Rounded.Groups, c.agentAgy, DesktopNavigation.isTeam(sel), alerts.takeIf { it > 0 }, Modifier.weight(if (alerts > 0) 1.2f else 1f)) {
            ctx.select(DesktopNavigation.TEAM_TAG)
        }
        NavPill(stringResource(Res.string.sidebar_usage), Icons.Rounded.BarChart, c.success, DesktopNavigation.isUsage(sel), null, Modifier.weight(1f)) { ctx.nav.openUsage() }
    }
}

@Composable
private fun NavPill(title: String, icon: ImageVector, tint: Color, selected: Boolean, badge: Int?, modifier: Modifier, onClick: () -> Unit) {
    val c = Leash.colors
    Row(
        modifier.height(32.dp)
            .pressable(onClickLabel = title, onClick = onClick)
            .glass(LeashShapes.capsule, tint = if (selected) tint.copy(alpha = 0.18f) else Color.Unspecified, shadow = false, blur = false, interactive = true)
            // a badge shares the pill with the glyph and the title: everything sits a little closer
            .padding(horizontal = if (badge == null) 4.dp else 3.dp),
        horizontalArrangement = Arrangement.spacedBy(if (badge == null) 4.5.dp else 3.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.size(if (badge == null) 13.dp else 12.dp), tint = if (selected) tint else c.textSecondary)
        // the title gives way first (shrinking as the Mac's minimumScaleFactor does, then cut), so the glyph and badge stay whole
        BasicText(
            title,
            style = DeskType.of(12f, if (selected) FontWeight.SemiBold else FontWeight.Medium).copy(color = c.textPrimary),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            autoSize = TextAutoSize.StepBased(minFontSize = 9.6.sp, maxFontSize = 12.sp, stepSize = 0.3.sp),
            modifier = Modifier.weight(1f, fill = false),
        )
        if (badge != null) CountBadge(badge, c.attention, 9.5f)
    }
}

/** A solid count capsule (white on [fill]). */
@Composable
internal fun CountBadge(n: Int, fill: Color, size: Float, modifier: Modifier = Modifier) {
    Text(
        n.toString(),
        style = DeskType.of(size, FontWeight.Bold).tabular(),
        color = Color.White,
        modifier = modifier.background(fill, LeashShapes.capsule).padding(horizontal = 4.5.dp, vertical = 1.dp),
    )
}

/** All / one pill per agent, in a glass capsule; equal widths up to three agents, else it scrolls. */
@Composable
internal fun AgentFilterStrip(ctx: SidebarContext, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val agents = ctx.state.agents
    val active = ctx.filterAgent
    val all = stringResource(Res.string.filter_all)
    val model = ctx.shell.model
    Box(modifier.fillMaxWidth().glass(LeashShapes.capsule, shadow = false, blur = false)) {
        if (agents.size <= 3) {
            Row(Modifier.fillMaxWidth().padding(3.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                FilterPill(all, null, active == null, true, Modifier.weight(1f)) { model.setAgentFilter("all") }
                for (a in agents) {
                    FilterPill(shortAgentName(a), agentDot(a), active == a.id, true, Modifier.weight(1f)) { model.setAgentFilter(a.id) }
                }
            }
        } else {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(3.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                FilterPill(all, null, active == null, false, Modifier) { model.setAgentFilter("all") }
                for (a in agents) {
                    FilterPill(shortAgentName(a), agentDot(a), active == a.id, false, Modifier) { model.setAgentFilter(a.id) }
                }
            }
        }
    }
}

@Composable
private fun agentDot(a: AgentInfo): Color = if (a.isReady) Leash.colors.agentTint(a.id) else Leash.colors.textTertiary.copy(alpha = 0.45f)

@Composable
private fun FilterPill(label: String, dot: Color?, active: Boolean, fill: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Leash.colors
    val bg by animateColorAsState(if (active) c.bgRaised.copy(alpha = 0.92f) else Color.Transparent, Motion.quick())
    Row(
        modifier.height(24.dp)
            .pressable(onClickLabel = label, onClick = onClick)
            .then(if (active) Modifier.shadow(3.dp, LeashShapes.capsule, ambientColor = Color.Black.copy(alpha = 0.10f), spotColor = Color.Black.copy(alpha = 0.10f)) else Modifier)
            .background(bg, LeashShapes.capsule)
            .padding(horizontal = if (fill) 4.dp else 8.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (dot != null) Box(Modifier.size(5.5.dp).background(dot, CircleShape))
        Text(label, style = DeskType.of(11f, if (active) FontWeight.SemiBold else FontWeight.Medium), color = if (active) c.textPrimary else c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** The filter's short names: product names for the three known agents, else the bridge's label. */
internal fun shortAgentName(a: AgentInfo): String = when (a.id) {
    "claude" -> "Claude"
    "codex" -> "Codex"
    "agy" -> "Agy"
    else -> a.label
}

/** A collapsible section title with its count (Active Threads). */
@Composable
internal fun ThreadsHeader(count: Int, open: Boolean, onToggle: () -> Unit) {
    val c = Leash.colors
    val turn by animateFloatAsState(if (open) 90f else 0f, Motion.quick())
    Row(
        Modifier.padding(top = 8.dp).fillMaxWidth().height(28.dp).pressable(scale = PressScale.Row, onClick = onToggle).deskHover(6.dp).padding(horizontal = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(LeashIcons.chevronRight, null, Modifier.size(12.dp).rotate(turn), tint = c.textTertiary)
        Icon(LeashIcons.subagent, null, Modifier.size(13.dp), tint = c.textSecondary)
        Text(stringResource(Res.string.section_active_threads), style = DeskType.sidebarSection, color = c.textSecondary, maxLines = 1, modifier = Modifier.weight(1f))
        Text(count.toString(), style = DeskType.sidebarMeta.tabular(), color = c.textTertiary)
    }
}

/** Needs Approval: the hand, the title and a count pill in the attention colour. */
@Composable
internal fun NeedsHeader(count: Int) = PriorityHeader(stringResource(Res.string.section_needs_approval), count, Leash.colors.attention) {
    Icon(LeashIcons.needsYou, null, Modifier.size(12.dp), tint = Leash.colors.attention)
}

/** Working Now: a live equalizer, the title and a count pill in the running colour. */
@Composable
internal fun WorkingHeader(count: Int) = PriorityHeader(stringResource(Res.string.section_working_now), count, Leash.colors.running) {
    LiveEqualizer(Leash.colors.running, 10.dp)
}

@Composable
private fun PriorityHeader(title: String, count: Int, tint: Color, glyph: @Composable () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, top = 10.dp, bottom = 3.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        glyph()
        Text(title, style = DeskType.of(11.5f, FontWeight.SemiBold), color = tint, modifier = Modifier.weight(1f))
        Text(
            count.toString(),
            style = DeskType.of(11f, FontWeight.SemiBold).tabular(),
            color = tint,
            modifier = Modifier.background(tint.copy(alpha = 0.14f), LeashShapes.capsule).padding(horizontal = 6.dp, vertical = 1.dp),
        )
    }
}

@Composable
internal fun ThreadLine(ctx: SidebarContext, thread: dev.leash.personal.core.team.TeamThread) {
    val tag = DesktopNavigation.threadTag(thread.id)
    val selected = ctx.nav.selection == tag
    SidebarRow(selected, onClick = { ctx.select(tag) }) { SidebarThreadRow(thread, ctx.board, selected) }
}

@Composable
internal fun ConversationLine(ctx: SidebarContext, s: dev.leash.personal.core.SessionSummary, showFolder: Boolean = false, nested: Boolean = false) {
    val nav = ctx.nav
    val unread = ctx.shell.model.isUnread(s)
    val splitId = ctx.resolvedSplitSessionId
    val selected = if (nav.isSplitActive && nav.focusedPane == dev.leash.personal.desktop.app.SplitPane.Split) splitId == s.id else nav.selection == s.id
    val inOtherPane = nav.isSplitActive && !selected && (s.id == nav.selection || s.id == splitId)
    val folder = if (showFolder) folderTitle(s.cwd, ctx.state.home(s.agent)) else null
    DesktopConversationRow(
        session = s,
        showAgent = ctx.showsAllAgents,
        nested = nested,
        draft = ctx.state.drafts[s.id],
        unread = unread,
        selected = selected,
        inOtherPane = inOtherPane,
        folderLabel = folder,
        onSelect = { ctx.selectConversation(s.id) },
        onOpenInSplit = { nav.openSplitView(s.id) },
        onToggleUnread = { ctx.shell.model.setUnread(s.id, !unread) },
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
) {
    val general = SessionGrouping.folderTitle(group.folder, ctx.state.home(group.agent)).second
    DesktopFolderHeader(
        title = folderTitle(group.folder, ctx.state.home(group.agent)),
        isGeneral = general,
        count = group.items.size,
        open = open,
        runningCount = group.items.count { it.running || it.id in ctx.state.running },
        unreadCount = group.items.count { ctx.shell.model.isUnread(it) },
        creating = creating,
        canCreate = canCreate,
        searching = ctx.searching,
        canCollapseAll = canCollapseAll,
        canExpandAll = canExpandAll,
        onToggle = onToggle,
        onQuickNew = onQuickNew,
        onCollapseAll = onCollapseAll,
        onExpandAll = onExpandAll,
    )
}

/** An open folder's rows, indented on a hairline rail, with "show all" under a capped list. */
@Composable
internal fun FolderRows(ctx: SidebarContext, group: FolderGroup, shown: List<dev.leash.personal.core.SessionSummary>, hidden: Int, onShowMore: () -> Unit) {
    val rail = Desk.colors.hairline.copy(alpha = 0.75f)
    Box(
        Modifier.fillMaxWidth().padding(bottom = 6.dp).drawBehind {
            val x = 12.dp.toPx()
            drawLine(rail, Offset(x, 4.dp.toPx()), Offset(x, size.height - 4.dp.toPx()), 1.dp.toPx())
        },
    ) {
        Column(Modifier.padding(start = 14.dp), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            for (s in shown) ConversationLine(ctx, s, nested = true)
            if (hidden > 0) ShowMoreButton(group.items.size, onShowMore)
        }
    }
}

/** The connection card: pairing, a failed link, or agents that are not running. */
@Composable
internal fun StatusCard(ctx: SidebarContext) {
    val c = Leash.colors
    val state = ctx.state
    val connection = state.connection
    when {
        !state.isConfigured -> Column(
            Modifier.padding(top = 4.dp).fillMaxWidth().sunkenCard().padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Row(Modifier.pressable(onClick = { ctx.nav.select(null) }), horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.Link, null, Modifier.size(14.dp), tint = c.accent)
                Text(stringResource(Res.string.pair_title), style = DeskType.of(12.5f, FontWeight.SemiBold), color = c.accent)
            }
            Text(stringResource(Res.string.pair_hint), style = DeskType.sidebarMeta, color = c.textSecondary)
        }
        connection is LinkState.Failed -> Row(
            Modifier.padding(top = 4.dp).fillMaxWidth().background(c.danger.copy(alpha = 0.08f), ContinuousShape(10.dp)).padding(10.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(LeashIcons.warning, null, Modifier.size(13.dp), tint = c.danger)
            Text(linkText(connection.reason, connection.issue, connection.detail), style = DeskType.of(11.5f), color = c.danger)
        }
        state.isConnected && downAgents(state).isNotEmpty() -> Column(
            Modifier.padding(top = 4.dp).fillMaxWidth().sunkenCard().padding(9.dp),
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
private fun Modifier.sunkenCard(): Modifier {
    val shape = ContinuousShape(10.dp)
    return background(Desk.colors.sunkenBg, shape).border(1.dp, Desk.colors.sunkenBorder, shape)
}

/** Agents that are not up; before any agent list, the bridge's own agent state. */
private fun downAgents(state: dev.leash.personal.core.AppState): List<AgentInfo> =
    if (state.agents.isEmpty()) {
        if (state.agentState == "ready") emptyList() else listOf(AgentInfo("agy", "Antigravity", state.agentState, state.agentError))
    } else {
        state.agents.filter { !it.isReady }
    }

/** The bottom dock: the connection pill (opens Settings) and the gear. */
@Composable
internal fun SidebarFooter(ctx: SidebarContext, onOpenSettings: () -> Unit) {
    val c = Leash.colors
    val state = ctx.state
    val status = connectionStatus(state)
    val ready = state.agents.count { it.isReady }
    val label = when {
        !state.isConfigured -> stringResource(Res.string.footer_not_paired)
        !state.isConnected -> status.text
        ready > 0 -> pluralStringResource(Res.plurals.footer_agents_ready, ready, ready)
        else -> stringResource(Res.string.footer_connected)
    }
    val dot = status.kind.color()
    Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        DeskTooltip(status.text, Modifier.weight(1f)) {
            Row(
                Modifier.fillMaxWidth().height(30.dp)
                    .pressable(onClickLabel = status.text, onClick = onOpenSettings)
                    .glass(LeashShapes.capsule, shadow = false, blur = false, interactive = true)
                    .padding(horizontal = 11.dp),
                horizontalArrangement = Arrangement.spacedBy(7.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.size(7.dp).shadow(3.dp, CircleShape, ambientColor = dot.copy(alpha = 0.55f), spotColor = dot.copy(alpha = 0.55f)).background(dot, CircleShape))
                val badge = if (state.isConfigured && state.isConnected) status.pathBadge else null
                if (badge != null) {
                    LinkBadgeWithOptionalTail(badge, label, DeskType.sidebarFooter, Modifier.weight(1f))
                } else {
                    Text(label, style = DeskType.sidebarFooter, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        val help = stringResource(Res.string.settings_help)
        DeskTooltip(help) {
            Box(
                Modifier.size(30.dp).pressable(onClickLabel = help, onClick = onOpenSettings).glass(CircleShape, shadow = false, blur = false, interactive = true),
                contentAlignment = Alignment.Center,
            ) { Icon(LeashIcons.settings, help, Modifier.size(15.dp), tint = c.textSecondary) }
        }
    }
}

/** The folder header's "+": a new conversation in that folder with that folder's agent, opened, with a toast. */
internal fun quickNewInFolder(ctx: SidebarContext, group: FolderGroup, done: () -> Unit) {
    val shell = ctx.shell
    shell.scope.launch {
        try {
            val id = shell.model.newSession(group.folder, group.agent)
            ctx.nav.openConversation(id, ctx.resolvedSplitSessionId)
            val (title, general) = SessionGrouping.folderTitle(group.folder, ctx.state.home(group.agent))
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
