package dev.leash.personal.ui.list

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Workspaces
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.ui.components.color
import dev.leash.personal.ui.components.LinkStatusLine
import dev.leash.personal.ui.components.connectionStatus
import dev.leash.personal.ui.design.GlassScope
import dev.leash.personal.ui.design.GlassSource
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.SpaceBackground
import dev.leash.personal.ui.design.softBottomEdge
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.components.BottomActions
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.GlassCircleButton
import dev.leash.personal.ui.design.components.GlassCircleSlot
import dev.leash.personal.ui.design.components.LargeTitle
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LeashRefreshBox
import dev.leash.personal.ui.design.components.LoadingState
import dev.leash.personal.ui.design.components.SearchField
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.components.ShowAllRow
import dev.leash.personal.ui.design.components.TopBar
import dev.leash.personal.ui.design.components.groupItem
import dev.leash.personal.ui.quota.QuotaRings
import dev.leash.personal.ui.quota.QuotaSheet
import dev.leash.personal.ui.quota.quotaRingsDescription
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.working
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/**
 * The conversation list (ios SessionListView): Needs you and Working promoted first, then one collapsible section per folder.
 * There are no project pages here, so the conversations of projects are a folded section at the end.
 */
@Composable
fun SessionListScreen(
    model: AppModel,
    onOpenChat: (String) -> Unit,
    onOpenFolder: (agent: String, folder: String) -> Unit,
    onNew: () -> Unit,
    onSettings: () -> Unit,
    onParallelRace: (() -> Unit)? = null,
    inTabBar: Boolean = false,
    activeTeamSessionIds: Set<String> = emptySet(),
    onSearchOpenChange: (Boolean) -> Unit = {},
) {
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val haptics = dev.leash.personal.ui.design.rememberHaptics()
    var search by rememberSaveable { mutableStateOf("") }
    var searchOpen by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(searchOpen) { onSearchOpenChange(searchOpen) }
    DisposableEffect(Unit) { onDispose { onSearchOpenChange(false) } }
    val agentFilter = state.agentFilter
    val expandedRaw = state.expandedFolders

    val multiAgent = state.agents.size > 1
    val searching = search.isNotBlank()
    val baseSessions = remember(state.sessions, inTabBar, searching, state.showThreadSessions, activeTeamSessionIds) {
        SessionGrouping.visibleInList(state.sessions, inTabBar, searching, state.showThreadSessions, activeTeamSessionIds)
    }
    val filtered = remember(baseSessions, agentFilter, multiAgent, search) { SessionGrouping.filter(baseSessions, agentFilter, multiAgent, search) }
    val needsYou = remember(filtered) { SessionGrouping.needsYou(filtered) }
    val working = remember(filtered, state.running) { SessionGrouping.working(filtered, state.running) }
    val groups = remember(filtered, state.running) { SessionGrouping.groups(filtered, state.running) }
    val ofProjects = remember(state.sessions, searching, state.showThreadSessions, agentFilter, multiAgent, search) {
        SessionGrouping.filter(SessionGrouping.ofProjects(state.sessions, searching, state.showThreadSessions), agentFilter, multiAgent, search)
    }
    LaunchedEffect(state.settingsLoaded, groups.firstOrNull()?.id) {
        if (state.settingsLoaded && expandedRaw == null && groups.isNotEmpty()) {
            model.setExpandedFolders(SessionGrouping.initialExpansion(groups).joinToString("\n"))
        }
    }
    val expanded = remember(expandedRaw) { expandedRaw?.split('\n')?.filter { it.isNotEmpty() }?.toSet() ?: emptySet() }
    fun setExpanded(ids: Set<String>) { model.setExpandedFolders(ids.sorted().joinToString("\n")) }
    val showAgent = multiAgent && agentFilter == "all"

    val list = rememberLazyListState()
    val titleGone by remember { derivedStateOf { list.firstVisibleItemIndex > 0 || list.firstVisibleItemScrollOffset > 120 } }
    val scrolled by remember { derivedStateOf { list.firstVisibleItemIndex > 0 || list.firstVisibleItemScrollOffset > 0 } }
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

    GlassScope(Modifier.fillMaxSize()) {
        LeashRefreshBox(
            refreshing = state.sessionsLoading && state.sessions.isNotEmpty(),
            onRefresh = { scope.launch { model.refreshSessions() } },
            modifier = Modifier.fillMaxSize(),
            indicatorTop = top + 56.dp,
        ) {
            GlassSource(Modifier.fillMaxSize()) {
                SpaceBackground()
                LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(top = top + 60.dp, bottom = bottom + 96.dp)) {
                    item("title") {
                        val st = if (state.settingsLoaded && state.isConfigured) connectionStatus(state) else null
                        LargeTitle(
                            stringResource(R.string.app_name_title),
                            subtitleContent = st?.let { { LinkStatusLine(it, Leash.type.footnote) } },
                        )
                    }
                    if (multiAgent) item("agent-filter") {
                        if (state.agents.size >= 3) {
                            AgentFilterChips(state.agents, agentFilter, { model.setAgentFilter(it) }, Modifier.padding(top = 14.dp))
                        } else {
                            val options = listOf("all" to stringResource(R.string.all)) + state.agents.map { it.id to it.label }
                            SegmentedControl(
                                options.map { it.second }, options.indexOfFirst { it.first == agentFilter }.coerceAtLeast(0), { model.setAgentFilter(options[it].first) },
                                Modifier.padding(start = 16.dp, end = 16.dp, top = 16.dp).fillMaxWidth(),
                            )
                        }
                    }
                    item("status") { StatusCard(state, model, onSettings) }
                    if (needsYou.isNotEmpty()) {
                        item("needs-you-header") {
                            SectionHeader(
                                stringResource(R.string.needs_you),
                                Modifier.padding(top = 12.dp),
                                icon = LeashIcons.needsYou,
                                titleColor = c.attention,
                                trailing = { Text(needsYou.size.toString(), style = Leash.type.footnote.tabular(), color = c.textTertiary) },
                            )
                        }
                        conversationItems(needsYou, "n:", state, model, showAgent, onOpenChat, showFolder = true)
                    }
                    if (working.isNotEmpty()) {
                        item("working-header") {
                            SectionHeader(
                                stringResource(Res.string.working),
                                Modifier.padding(top = 12.dp),
                                leading = { Box(Modifier.size(7.dp).clip(CircleShape).background(c.running)) },
                                titleColor = c.running,
                                trailing = { Text(working.size.toString(), style = Leash.type.footnote.tabular(), color = c.textTertiary) },
                            )
                        }
                        conversationItems(working, "w:", state, model, showAgent, onOpenChat, showFolder = true)
                    }
                    val ids = groups.map { it.id }.toSet() + SessionGrouping.PROJECTS_SECTION
                    fun toggle(id: String) {
                        if (searching) return
                        haptics.touch(dev.leash.personal.core.Haptic.Selection)
                        setExpanded(if (id in expanded) expanded - id else expanded + id)
                    }
                    groups.forEach { g ->
                        val open = searching || g.id in expanded
                        item("h:" + g.id) {
                            FolderHeader(
                                g, state, model, showAgent, open, searching,
                                onToggle = { toggle(g.id) },
                                onCollapseAll = { setExpanded(expanded - ids) }, onExpandAll = { setExpanded(expanded + ids) },
                            )
                        }
                        if (open) {
                            val (shown, hidden) = SessionGrouping.visibleItems(g, searching, state.running)
                            conversationItems(shown, "r:", state, model, showAgent, onOpenChat, lastIsEnd = hidden == 0)
                            if (hidden > 0) item("more:" + g.id) {
                                ShowAllRow(stringResource(R.string.show_all_count, g.items.size), { onOpenFolder(g.agent, g.folder) }, Modifier.groupItem(first = false, last = true))
                            }
                        }
                    }
                    if (ofProjects.isNotEmpty()) {
                        val open = searching || SessionGrouping.PROJECTS_SECTION in expanded
                        item("projects-header") {
                            FoldHeader(
                                stringResource(R.string.projects), Icons.Outlined.Workspaces, ofProjects, state, model, open, searching,
                                onToggle = { toggle(SessionGrouping.PROJECTS_SECTION) },
                                onCollapseAll = { setExpanded(expanded - ids) }, onExpandAll = { setExpanded(expanded + ids) },
                            )
                        }
                        if (open) conversationItems(ofProjects, "p:", state, model, showAgent, onOpenChat, showFolder = true)
                    }
                    val empty = state.isConfigured && filtered.isEmpty() && ofProjects.isEmpty()
                    if (empty && searching) item("no-match") {
                        EmptyState(LeashIcons.search, stringResource(R.string.no_matches), Modifier.padding(top = 48.dp), message = stringResource(R.string.no_matches_detail, search))
                    } else if (empty && state.sessions.isNotEmpty()) item("no-agent-rows") {
                        EmptyState(LeashIcons.note, stringResource(R.string.no_conversations), Modifier.padding(top = 48.dp))
                    } else if (empty && state.agentReady && !state.sessionsLoading) item("none") {
                        EmptyState(
                            LeashIcons.note, stringResource(R.string.no_conversations), Modifier.padding(top = 48.dp),
                            message = stringResource(R.string.no_conversations_detail),
                            actionLabel = stringResource(R.string.new_conversation), onAction = onNew,
                        )
                    } else if (empty && state.sessionsLoading && state.sessions.isEmpty()) item("loading") {
                        LoadingState(stringResource(R.string.loading), Modifier.padding(top = 64.dp))
                    }
                }
            }
        }
        var quotaOpen by rememberSaveable { mutableStateOf(false) }
        var topComposeMenu by remember { mutableStateOf(false) }
        val canRace = multiAgent && state.isConnected && onParallelRace != null
        TopBar(
            title = stringResource(R.string.app_name_title),
            titleVisible = titleGone,
            edgeVisible = scrolled,
            actions = {
                if (state.isConfigured) {
                    val pool = state.tightestPool
                    GlassCircleSlot(quotaRingsDescription(pool), { quotaOpen = true }) { QuotaRings(pool, known = state.quotas.isNotEmpty()) }
                    if (inTabBar) {
                        Box {
                            GlassCircleButton(
                                LeashIcons.squareAndPencil,
                                stringResource(R.string.new_conversation),
                                { if (state.agentReady) onNew() },
                                tint = if (state.agentReady) c.accentControl else c.textTertiary,
                                enabled = state.agentReady,
                                onLongClick = if (canRace && state.agentReady) ({ topComposeMenu = true }) else null,
                            )
                            LeashMenu(topComposeMenu, { topComposeMenu = false }) {
                                LeashMenuItem(stringResource(R.string.new_conversation), { topComposeMenu = false; onNew() }, icon = LeashIcons.squareAndPencil)
                                LeashMenuItem(stringResource(R.string.parallel_race), { topComposeMenu = false; onParallelRace?.invoke() }, icon = LeashIcons.raceFlag)
                            }
                        }
                    }
                }
            },
            navigation = {
                val st = if (state.isConfigured) connectionStatus(state) else null
                GlassCircleButton(
                    LeashIcons.server, stringResource(R.string.settings), onSettings,
                    badge = st?.let { s -> { Box(Modifier.padding(4.dp).size(9.dp).clip(CircleShape).background(s.kind.color())) } },
                )
            },
        )
        if (quotaOpen) QuotaSheet(model) { quotaOpen = false }
        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(bottom + 80.dp).softBottomEdge(blur = true))
        val reduced = LocalReduceMotion.current
        AnimatedVisibility(
            visible = !searchOpen && state.isConfigured, modifier = Modifier.align(Alignment.BottomCenter),
            enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced),
        ) {
            var composeMenu by remember { mutableStateOf(false) }
            if (inTabBar) {
                BottomActions(
                    end = if (state.sessions.isNotEmpty()) ({ GlassCircleButton(LeashIcons.search, stringResource(R.string.search), { searchOpen = true }, size = 52.dp) }) else null,
                )
            } else {
                BottomActions(
                    start = if (state.sessions.isNotEmpty()) ({ GlassCircleButton(LeashIcons.search, stringResource(R.string.search), { searchOpen = true }, size = 52.dp) }) else null,
                    end = {
                        Box {
                            GlassCircleButton(
                                LeashIcons.squareAndPencil,
                                stringResource(R.string.new_conversation),
                                { if (state.agentReady) onNew() },
                                size = 52.dp,
                                tint = if (state.agentReady) c.accentControl else c.textTertiary,
                                enabled = state.agentReady,
                                onLongClick = if (canRace && state.agentReady) ({ composeMenu = true }) else null,
                            )
                            LeashMenu(composeMenu, { composeMenu = false }) {
                                LeashMenuItem(stringResource(R.string.new_conversation), { composeMenu = false; onNew() }, icon = LeashIcons.squareAndPencil)
                                LeashMenuItem(stringResource(R.string.parallel_race), { composeMenu = false; onParallelRace?.invoke() }, icon = LeashIcons.raceFlag)
                            }
                        }
                    },
                )
            }
        }
        AnimatedVisibility(
            visible = searchOpen, modifier = Modifier.align(Alignment.BottomCenter),
            enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced),
        ) {
            Row(
                Modifier.fillMaxWidth().navigationBarsPadding().imePadding().padding(horizontal = 16.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically,
            ) {
                SearchField(search, { search = it }, stringResource(R.string.search_conversations), stringResource(R.string.clear), Modifier.weight(1f))
                GlassCircleButton(LeashIcons.close, stringResource(R.string.close_search), { searchOpen = false; search = "" }, size = 48.dp)
            }
        }
    }
}
