package dev.leash.personal.desktop.sidebar

import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ManageSearch
import androidx.compose.material.icons.automirrored.outlined.ViewSidebar
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.Workspaces
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.desktop.app.DesktopAppMenuButton
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.ShellCommand
import dev.leash.personal.desktop.app.TOOLBAR_HEIGHT
import dev.leash.personal.desktop.app.run
import dev.leash.personal.desktop.app.titleBarArea
import dev.leash.personal.desktop.projects.ProjectTintBadge
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.empty_filter
import dev.leash.personal.desktop.res.no_results
import dev.leash.personal.desktop.res.no_results_hint
import dev.leash.personal.desktop.res.proj_sidebar
import dev.leash.personal.desktop.res.section_needs_approval
import dev.leash.personal.desktop.res.section_working_now
import dev.leash.personal.desktop.res.show_all_agents
import dev.leash.personal.desktop.res.shell_toggle_sidebar_help
import dev.leash.personal.desktop.res.sidebar_clear_search
import dev.leash.personal.desktop.res.sidebar_new_help
import dev.leash.personal.desktop.res.sidebar_quick_jump_help
import dev.leash.personal.desktop.res.sidebar_search
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.desktop.ui.sheetSunken
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.list.FolderGroup
import dev.leash.personal.ui.list.SidebarItem
import dev.leash.personal.ui.list.SidebarSections
import dev.leash.personal.ui.list.SidebarSnapshot
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/** One line of the sidebar's list, keyed so the arrow keys can scroll to it. */
internal sealed interface SidebarLine {
    val key: String

    data class Page(val item: SidebarItem) : SidebarLine { override val key = "page:" + item }
    data object ProjectsPage : SidebarLine { override val key = "page:projects" }
    data class ProjectItem(val project: Project) : SidebarLine { override val key = "project:" + project.id }
    data object Status : SidebarLine { override val key = "status" }
    data object NeedsLabel : SidebarLine { override val key = "needs" }
    data class Needs(val session: SessionSummary) : SidebarLine { override val key = "needs:" + session.id }
    data object ThreadsLabel : SidebarLine { override val key = "threads" }
    data class Thread(val thread: TeamThread) : SidebarLine { override val key = "thread:" + thread.id }
    data object WorkingLabel : SidebarLine { override val key = "working" }
    data class Working(val session: SessionSummary) : SidebarLine { override val key = "working:" + session.id }
    data object ConversationsLabel : SidebarLine { override val key = "conversations" }
    data class Folder(val group: FolderGroup) : SidebarLine { override val key = "folder:" + group.id }

    /** A conversation under its folder; [last]: a little space follows before the next folder. */
    data class Child(val folderId: String, val session: SessionSummary, val last: Boolean) : SidebarLine { override val key = "row:" + folderId + ":" + session.id }
    data class ShowMore(val folderId: String, val total: Int) : SidebarLine { override val key = "more:" + folderId }
    data object EmptyFilter : SidebarLine { override val key = "empty" }
}

/**
 * The window's sidebar (ios Sidebar/MacSidebarView): Home, Team, Usage, Projects, what waits on the user, Active Threads, what is at work,
 * and every conversation under its folder (capped, with "show all" and a hover "+"). One row ([SidebarRow]) on one grid
 * ([SidebarMetrics]); a bar under the list says how the agents and the connection are. Up / Down walk the rows while the list has
 * focus.
 */
@Composable
fun DesktopSidebar(onOpenSwitcher: () -> Unit) {
    val shell = LocalDesktopShell.current
    val state by shell.model.state.collectAsState()
    val sample by shell.team.sampleState.collectAsState()
    val board = remember(state, sample) { shell.team.board(state, sample) }
    DesktopSidebar(shell, state, board, onOpenSwitcher)
}

/** The sidebar on a given state (the rendered screens bring their own). */
@Composable
internal fun DesktopSidebar(shell: DesktopShell, state: AppState, board: TeamBoard, onOpenSwitcher: () -> Unit) {
    val model = shell.model
    val nav = shell.navigation

    var search by remember { mutableStateOf("") }
    var uncapped by remember { mutableStateOf(emptySet<String>()) }
    var threadsExpanded by remember { mutableStateOf(true) }
    var expanded by remember { mutableStateOf(emptySet<String>()) }
    var expansionLoaded by remember { mutableStateOf(false) }
    var creatingFolder by remember { mutableStateOf<String?>(null) }

    val searching = search.isNotBlank()
    val selection = nav.selection
    val snap = remember(state, board, selection, search) { SidebarSections.snapshot(state, board.activeSessionIds, selection, search) }
    val openThreads = board.open
    val projectsBoard = state.projectsBoard
    val firstFolder = snap.folders.firstOrNull()?.id
    LaunchedEffect(firstFolder, state.settingsLoaded) {
        if (!expansionLoaded && state.settingsLoaded) {
            SidebarSections.loadExpansion(state.expandedFolders, firstFolder)?.let { expanded = it; expansionLoaded = true }
        }
    }
    fun setExpanded(next: Set<String>) {
        expanded = next
        if (expansionLoaded) model.setExpandedFolders(SidebarSections.saveExpansion(next))
    }

    val lines = remember(snap, openThreads, projectsBoard, threadsExpanded, expanded, searching, uncapped) {
        sidebarLines(snap, openThreads, projectsBoard, threadsExpanded, expanded, searching, uncapped)
    }

    val listState = rememberLazyListState()
    val focus = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    val showsDetails by remember(shell) { derivedStateOf { shell.sidebarWidth >= SidebarMetrics.DETAILS_FROM } }
    val ctx = SidebarContext(shell, state, board, searching, showsDetails, focus)

    fun move(step: Int) {
        val order = SidebarSections.keyboardOrder(snap, openThreads.map { it.id }, threadsExpanded, expanded, searching, uncapped)
        val current = order.indexOfFirst { tagOf(it) == nav.selection }.takeIf { it >= 0 }
        val next = SidebarSections.step(order.size, current, step) ?: return
        val item = order[next]
        nav.select(tagOf(item))
        val index = lines.indexOfFirst { it.key == lineKeyOf(item) }
        if (index >= 0) scope.launch { listState.reveal(index) }
    }

    Column(Modifier.fillMaxSize()) {
        // the sidebar's part of the toolbar
        Row(Modifier.fillMaxWidth().height(TOOLBAR_HEIGHT).titleBarArea().padding(horizontal = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            ToolbarIconButton(Icons.AutoMirrored.Outlined.ViewSidebar, stringResource(Res.string.shell_toggle_sidebar_help)) { shell.run(ShellCommand.ToggleSidebar) }
            Spacer(Modifier.weight(1f))
            ToolbarIconButton(Icons.AutoMirrored.Rounded.ManageSearch, stringResource(Res.string.sidebar_quick_jump_help), onClick = onOpenSwitcher)
            ToolbarIconButton(LeashIcons.squareAndPencil, stringResource(Res.string.sidebar_new_help), enabled = state.agentReady) { nav.showNew = true }
            DesktopAppMenuButton(shell)
        }
        SidebarSearchField(search, { search = it })
        Box(Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(
                Modifier.fillMaxSize()
                    .focusRequester(focus)
                    .onPreviewKeyEvent { e ->
                        if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                        when (e.key) {
                            Key.DirectionUp -> { move(-1); true }
                            Key.DirectionDown -> { move(1); true }
                            else -> false
                        }
                    }
                    .focusable(),
                state = listState,
                contentPadding = PaddingValues(start = SidebarMetrics.margin, end = SidebarMetrics.margin, top = 6.dp, bottom = 12.dp),
            ) {
                items(lines, key = { it.key }, contentType = { it::class }) { line ->
                    // a folder's rows come and go together, and what is below glides with them
                    val glide = Modifier.animateItem(Motion.quick(), Motion.disclose(), Motion.quick())
                    when (line) {
                        is SidebarLine.Page -> PageRow(ctx, line.item)
                        SidebarLine.ProjectsPage -> SidebarRow(
                            title = stringResource(Res.string.proj_sidebar),
                            selected = DesktopNavigation.isProjects(nav.selection),
                            onClick = { ctx.select(DesktopNavigation.PROJECTS_TAG) },
                            icon = { SidebarSymbol(Icons.Outlined.Workspaces) },
                            trailing = {
                                val waiting = projectsBoard?.waiting ?: 0L
                                if (waiting > 0L) CountBadge(waiting.toInt())
                            },
                        )
                        is SidebarLine.ProjectItem -> Box(glide) {
                            val p = line.project
                            val tag = DesktopNavigation.projectTag(p.id)
                            val waiting = p.counts.waiting + if (p.coordinator.pending > 0L) 1L else 0L
                            SidebarRow(
                                title = p.name,
                                selected = nav.selection == tag,
                                onClick = { ctx.select(tag) },
                                level = 1,
                                icon = { ProjectTintBadge(p.tint, p.name, size = 16.dp) },
                                trailing = {
                                    if (p.workspace != null) {
                                        Icon(Icons.Outlined.Computer, null, Modifier.size(12.dp), tint = Leash.colors.textTertiary)
                                    }
                                    if (waiting > 0L) CountBadge(waiting.toInt())
                                },
                            )
                        }
                        SidebarLine.Status -> StatusCard(ctx)
                        SidebarLine.NeedsLabel -> Box(glide) { SidebarLabel(stringResource(Res.string.section_needs_approval), snap.needsYou.size) }
                        is SidebarLine.Needs -> ConversationLine(ctx, line.session, listed = true, glide)
                        SidebarLine.ThreadsLabel -> Box(glide) { ThreadsLabel(openThreads.size, threadsExpanded) { threadsExpanded = !threadsExpanded } }
                        is SidebarLine.Thread -> Box(glide) {
                            val tag = DesktopNavigation.threadTag(line.thread.id)
                            SidebarThreadRow(line.thread, board, nav.selection == tag, ctx.showsDetails) { ctx.select(tag) }
                        }
                        SidebarLine.WorkingLabel -> Box(glide) { SidebarLabel(stringResource(Res.string.section_working_now), snap.working.size) }
                        is SidebarLine.Working -> ConversationLine(ctx, line.session, listed = true, glide)
                        SidebarLine.ConversationsLabel -> Box(glide) { ConversationsLabel(ctx) }
                        is SidebarLine.Folder -> FolderLine(
                            ctx, line.group,
                            open = SidebarSections.isExpanded(line.group.id, expanded, searching),
                            creating = creatingFolder == line.group.id,
                            canCreate = state.isReady(line.group.agent) && creatingFolder == null,
                            canCollapseAll = snap.folders.any { it.id in expanded },
                            canExpandAll = !snap.folders.all { it.id in expanded },
                            onToggle = {
                                if (!searching) setExpanded(if (line.group.id in expanded) expanded - line.group.id else expanded + line.group.id)
                            },
                            onQuickNew = {
                                if (creatingFolder == null) {
                                    creatingFolder = line.group.id
                                    quickNewInFolder(ctx, line.group) { creatingFolder = null }
                                }
                            },
                            onCollapseAll = { setExpanded(expanded - snap.folders.map { it.id }.toSet()) },
                            onExpandAll = { setExpanded(expanded + snap.folders.map { it.id }) },
                            modifier = glide,
                        )
                        is SidebarLine.Child -> ConversationLine(ctx, line.session, listed = false, glide.padding(bottom = if (line.last) SidebarMetrics.afterChildren else 0.dp))
                        is SidebarLine.ShowMore -> ShowMoreRow(line.total, glide.padding(bottom = SidebarMetrics.afterChildren)) { uncapped = uncapped + line.folderId }
                        SidebarLine.EmptyFilter -> EmptyFilter { model.setAgentFilter("all") }
                    }
                }
            }
            if (searching && snap.all.isEmpty()) NoResults(search.trim())
        }
        SidebarFooter(ctx, onOpenSettings = shell.openSettings)
    }
}

/** What the sidebar's pieces read. */
internal class SidebarContext(
    val shell: DesktopShell,
    val state: AppState,
    val board: TeamBoard,
    val searching: Boolean,
    /** There is room for the times and the folder names. */
    val showsDetails: Boolean,
    val focus: FocusRequester,
) {
    val nav: DesktopNavigation get() = shell.navigation
    val filterAgent: String? get() = SidebarSections.filterAgent(state)

    /** The conversation in the split pane: the pinned one if it is still listed, else a working one, else the next. */
    val resolvedSplitSessionId: String?
        get() {
            val primary = nav.selection
            if (!nav.isSplitActive || primary == null) return null
            val pinned = nav.splitSessionId
            if (pinned != null && pinned != primary && state.sessions.any { it.id == pinned }) return pinned
            val others = state.sessions.filter { it.id != primary }
            return (others.firstOrNull { it.running } ?: others.firstOrNull())?.id
        }

    fun select(tag: String?) {
        nav.select(tag)
        runCatching { focus.requestFocus() }
    }

    fun selectConversation(id: String) {
        shell.openOwner(id, fallbackSplitId = resolvedSplitSessionId)
        runCatching { focus.requestFocus() }
    }
}

/** Builds the ordered list of rows rendered by the sidebar's LazyColumn. */
internal fun sidebarLines(
    snap: SidebarSnapshot,
    openThreads: List<TeamThread>,
    projectsBoard: ProjectsBoard?,
    threadsExpanded: Boolean,
    expanded: Set<String>,
    searching: Boolean,
    uncapped: Set<String>,
): List<SidebarLine> = buildList {
    add(SidebarLine.Page(SidebarItem.Home))
    add(SidebarLine.Page(SidebarItem.Team))
    add(SidebarLine.Page(SidebarItem.Usage))
    if (projectsBoard != null) {
        add(SidebarLine.ProjectsPage)
        projectsBoard.projects.forEach { add(SidebarLine.ProjectItem(it)) }
    }
    add(SidebarLine.Status)
    if (snap.needsYou.isNotEmpty()) { add(SidebarLine.NeedsLabel); snap.needsYou.forEach { add(SidebarLine.Needs(it)) } }
    if (openThreads.isNotEmpty()) {
        add(SidebarLine.ThreadsLabel)
        if (threadsExpanded) openThreads.forEach { add(SidebarLine.Thread(it)) }
    }
    if (snap.working.isNotEmpty()) { add(SidebarLine.WorkingLabel); snap.working.forEach { add(SidebarLine.Working(it)) } }
    if (snap.folders.isNotEmpty() || snap.filterIsEmpty) add(SidebarLine.ConversationsLabel)
    for (g in snap.folders) {
        add(SidebarLine.Folder(g))
        if (!SidebarSections.isExpanded(g.id, expanded, searching)) continue
        val (shown, hidden) = SidebarSections.visibleItems(g, searching, uncapped)
        shown.forEachIndexed { i, s -> add(SidebarLine.Child(g.id, s, last = hidden == 0 && i == shown.lastIndex)) }
        if (hidden > 0) add(SidebarLine.ShowMore(g.id, g.items.size))
    }
    if (snap.filterIsEmpty) add(SidebarLine.EmptyFilter)
}

/** The navigation's selection that a row stands for (null: Home). */
internal fun tagOf(item: SidebarItem): String? = when (item) {
    SidebarItem.Home -> null
    SidebarItem.Team -> DesktopNavigation.TEAM_TAG
    SidebarItem.Usage -> DesktopNavigation.USAGE_TAG
    is SidebarItem.Thread -> DesktopNavigation.threadTag(item.id)
    is SidebarItem.NeedsYou -> item.sessionId
    is SidebarItem.Working -> item.sessionId
    is SidebarItem.InFolder -> item.sessionId
}

private fun lineKeyOf(item: SidebarItem): String = when (item) {
    SidebarItem.Home, SidebarItem.Team, SidebarItem.Usage -> SidebarLine.Page(item).key
    is SidebarItem.Thread -> "thread:" + item.id
    is SidebarItem.NeedsYou -> "needs:" + item.sessionId
    is SidebarItem.Working -> "working:" + item.sessionId
    is SidebarItem.InFolder -> "row:" + item.folderId + ":" + item.sessionId
}

/** Scrolls no further than it takes to show the whole row. */
private suspend fun LazyListState.reveal(index: Int) {
    val info = layoutInfo
    val row = info.visibleItemsInfo.firstOrNull { it.index == index }
    val bottom = info.viewportEndOffset - info.afterContentPadding
    when {
        row != null && row.offset < 0 -> animateScrollBy(row.offset.toFloat())
        row != null && row.offset + row.size > bottom -> animateScrollBy((row.offset + row.size - bottom).toFloat())
        row == null && index < firstVisibleItemIndex -> animateScrollToItem(index)
        row == null -> animateScrollToItem(index, -(bottom - info.visibleItemsInfo.lastOrNull()?.size.let { it ?: 0 }).coerceAtLeast(0))
    }
}

/** The sidebar's search field (ios `.searchable(placement: .sidebar)`): filters by title and folder. */
@Composable
private fun SidebarSearchField(value: String, onChange: (String) -> Unit) {
    val c = Leash.colors
    Row(
        Modifier.padding(horizontal = 10.dp).padding(bottom = 4.dp).fillMaxWidth().height(28.dp).sheetSunken(7.dp).padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(LeashIcons.search, null, Modifier.size(14.dp), tint = c.textTertiary)
        BasicTextField(
            value = value,
            onValueChange = onChange,
            singleLine = true,
            textStyle = DeskType.of(12.5f).copy(color = c.textPrimary),
            cursorBrush = SolidColor(c.accent),
            modifier = Modifier.weight(1f),
            decorationBox = { inner ->
                Box(contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty()) Text(stringResource(Res.string.sidebar_search), style = DeskType.of(12.5f), color = c.textTertiary, maxLines = 1)
                    inner()
                }
            },
        )
        if (value.isNotEmpty()) {
            val clear = stringResource(Res.string.sidebar_clear_search)
            Icon(Icons.Rounded.Cancel, clear, Modifier.size(14.dp).pressable(onClickLabel = clear) { onChange("") }, tint = c.textTertiary)
        }
    }
}

@Composable
private fun EmptyFilter(onShowAll: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = SidebarMetrics.rowInset, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(stringResource(Res.string.empty_filter), style = DeskType.of(12f), color = Leash.colors.textSecondary)
        LeashButton(stringResource(Res.string.show_all_agents), onClick = onShowAll, style = ButtonStyle.Tinted, size = ButtonSize.Small)
    }
}

/** No conversation matches the search (ios ContentUnavailableView.search). */
@Composable
private fun NoResults(query: String) {
    Column(Modifier.fillMaxSize().padding(horizontal = 20.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(LeashIcons.search, null, Modifier.size(28.dp), tint = Leash.colors.textTertiary)
        Spacer(Modifier.height(8.dp))
        Text(stringResource(Res.string.no_results, query), style = DeskType.of(13f, androidx.compose.ui.text.font.FontWeight.SemiBold), color = Leash.colors.textPrimary, textAlign = TextAlign.Center)
        Text(stringResource(Res.string.no_results_hint), style = DeskType.of(11.5f), color = Leash.colors.textSecondary, textAlign = TextAlign.Center)
    }
}
