package dev.leash.personal.desktop.team

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.outlined.AddComment
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.FilterList
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.PanTool
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.SubdirectoryArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamHandover
import dev.leash.personal.core.team.TeamNext
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.core.team.heldText
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.team_desk_active_missions
import dev.leash.personal.desktop.res.team_desk_hand_over_to_help
import dev.leash.personal.desktop.res.team_desk_hand_to
import dev.leash.personal.desktop.res.team_desk_menu_hand_over_to
import dev.leash.personal.desktop.res.team_desk_menu_hand_over_to_usual
import dev.leash.personal.desktop.res.team_desk_needs_you_expand
import dev.leash.personal.desktop.res.team_desk_new_thread_ellipsis
import dev.leash.personal.desktop.res.team_desk_no_threads_for
import dev.leash.personal.desktop.res.team_desk_open_standalone_of
import dev.leash.personal.desktop.res.team_desk_standing_by
import dev.leash.personal.desktop.res.team_desk_started_by_schedule
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.shimmer
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.team.OrbitPreview
import dev.leash.personal.ui.team.TeamApprovalCard
import dev.leash.personal.ui.team.TeamAutoDots
import dev.leash.personal.ui.team.TeamCardLiveLine
import dev.leash.personal.ui.team.TeamFlagBadge
import dev.leash.personal.ui.team.TeamPromptCard
import dev.leash.personal.ui.team.TeamRelayChain
import dev.leash.personal.ui.team.TeamStoppedCard
import dev.leash.personal.ui.team.TeamStrings
import dev.leash.personal.ui.team.TeamUnassignedCard
import dev.leash.personal.ui.team.rememberNowTick
import dev.leash.personal.ui.team.teamAdaptiveColumns
import dev.leash.personal.ui.team.teamDeckThreads
import dev.leash.personal.ui.team.teamHandOverMenu
import org.jetbrains.compose.resources.stringResource

// The Board tab (ios TeamView.swift boardPane + TeamView+Deck.swift): the orbit stage, the Needs You rail when something waits
// for you, and the mission deck of instrument cards. Cards drag onto orbit nodes to hand over; right click for the menu.

@Composable
internal fun TeamBoardPane(shell: DesktopShell, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    var origin by remember { mutableStateOf(Offset.Zero) }
    Box(Modifier.fillMaxSize().onGloballyPositioned { origin = it.positionInRoot() }) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            TeamOrbitStage(shell, board, ui, errorText)
            val reduced = LocalReduceMotion.current
            AnimatedVisibility(board.needsYouCount > 0, enter = Motion.revealEnter(reduced, 6), exit = Motion.revealExit(reduced)) {
                NeedsYouRail(shell, board, ui, errorText)
            }
            MissionDeck(shell, board, ui, errorText)
        }
        // the card being dragged, under the pointer
        val dragging = ui.drag.threadId
        if (dragging != null) {
            val c = Leash.colors
            val p = ui.drag.pointer - origin
            Text(
                ui.drag.label,
                style = DeskType.of(12f, FontWeight.SemiBold),
                color = c.textPrimary,
                maxLines = 1,
                modifier = Modifier
                    .offset { IntOffset(p.x.toInt() + 12, p.y.toInt() + 8) }
                    .shadow(10.dp, LeashShapes.capsule)
                    .background(c.bgRaised, LeashShapes.capsule)
                    .border(1.dp, c.accent.copy(alpha = 0.5f), LeashShapes.capsule)
                    .padding(horizontal = 10.dp, vertical = 5.dp),
            )
        }
    }
}

/** What waits for you, above the deck (ios needsYouRail): prompts, approvals, stopped and unassigned threads; collapsible. */
@Composable
private fun NeedsYouRail(shell: DesktopShell, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val c = Leash.colors
    val nav = shell.navigation
    val shape = ContinuousShape(DeskRadius.card)
    val chevron by animateFloatAsState(if (ui.needsYouCollapsed) -90f else 0f, Motion.disclose())
    Column(
        Modifier.fillMaxWidth().background(c.attention.copy(alpha = 0.07f), shape).border(1.dp, c.attention.copy(alpha = 0.32f), shape).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.pressable(scale = PressScale.Text) { ui.needsYouCollapsed = !ui.needsYouCollapsed },
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Rounded.PanTool, null, Modifier.size(13.dp), tint = c.attention)
                Text(TeamStrings.needsYou, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary)
                TeamCountPill(board.needsYouCount, Color.White, c.attention)
                Icon(dev.leash.personal.ui.design.LeashIcons.chevronDown, null, Modifier.size(13.dp).rotate(chevron), tint = c.textSecondary)
            }
            Spacer(Modifier.weight(1f))
            if (ui.needsYouCollapsed) Text(stringResource(Res.string.team_desk_needs_you_expand), style = DeskType.of(11.5f), color = c.textSecondary)
        }
        if (!ui.needsYouCollapsed) {
            val hover = { id: String? -> { inside: Boolean -> highlight(ui, id, inside) } }
            val cells = buildList<@Composable () -> Unit> {
                for (p in board.prompts) add {
                    TeamPromptCard(
                        p, board, shell.team,
                        onOpen = { val tid = p.thread; val sid = p.sessionId; if (tid != null) nav.openThread(tid) else if (sid != null) nav.select(sid) },
                        modifier = Modifier.onHoverChange(hover(p.thread)),
                    )
                }
                for (t in board.approvals) add {
                    TeamFileLinks(ui, t, t.approval?.from) {
                        TeamApprovalCard(
                            t, board, shell.team,
                            onRequestRemoteFolder = { ui.approvalFolder = it },
                            onOpenThread = { nav.openThread(t.id) },
                            modifier = Modifier.onHoverChange(hover(t.id)),
                        )
                    }
                }
                for (t in board.stopped) add {
                    WithHandOverMenu(shell, t, board, ui, errorText) { menu ->
                        TeamStoppedCard(t, board, onOpen = { nav.openThread(t.id) }, modifier = Modifier.onHoverChange(hover(t.id)).onRightClick(menu))
                    }
                }
                for (t in board.unassigned) add {
                    WithHandOverMenu(shell, t, board, ui, errorText) { menu ->
                        TeamUnassignedCard(
                            t, board,
                            onOpen = { nav.openThread(t.id) },
                            onAssign = { to -> (to ?: board.members.firstOrNull()?.id)?.let { ui.orbitProposal = TeamHandover(t.id, it) } },
                            modifier = Modifier.onHoverChange(hover(t.id)).onRightClick(menu).dragsThread(t, board, ui),
                        )
                    }
                }
            }
            val narrow = ui.boardWidth < 680f
            AdaptiveGrid(cells, minimum = if (narrow) 280f else 340f, spacing = 10f)
        }
    }
}

private fun highlight(ui: TeamDeskUi, id: String?, inside: Boolean) {
    if (id == null) return
    if (inside) ui.highlightedThread = id else if (ui.highlightedThread == id) ui.highlightedThread = null
}

/** Cells laid out in as many [minimum]-wide columns as fit, top-aligned rows (SwiftUI's adaptive LazyVGrid). */
@Composable
internal fun AdaptiveGrid(cells: List<@Composable () -> Unit>, minimum: Float, spacing: Float, maximum: Float = Float.POSITIVE_INFINITY) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val cols = teamAdaptiveColumns(maxWidth.value, minimum, spacing, maximum)
        Column(verticalArrangement = Arrangement.spacedBy(spacing.dp)) {
            for (row in cells.chunked(cols.count)) {
                Row(horizontalArrangement = Arrangement.spacedBy(spacing.dp), verticalAlignment = Alignment.Top) {
                    for (cell in row) Box(Modifier.width(cols.width.dp)) { cell() }
                }
            }
        }
    }
}

/** The deck of open threads (ios missionDeck): filtered by the orbit's agent, urgent and running first. */
@Composable
private fun MissionDeck(shell: DesktopShell, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val c = Leash.colors
    val now = rememberNowTick(true, 30_000L)
    val items = teamDeckThreads(board, ui.filterAgent, now)
    val filter = ui.filterAgent
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(
                if (filter != null) TeamStrings.threadsWith(board.name(filter)) else stringResource(Res.string.team_desk_active_missions),
                style = DeskType.of(13f, FontWeight.SemiBold), color = c.textSecondary,
            )
            TeamCountPill(items.size, c.textTertiary, c.bgSunken)
            Spacer(Modifier.weight(1f))
            if (filter != null) TeamButton(TeamStrings.showAll, { ui.filterAgent = null }, kind = TeamButtonKind.Plain)
        }
        if (items.isEmpty()) {
            val shape = ContinuousShape(DeskRadius.card)
            Column(
                Modifier.fillMaxWidth()
                    .background(c.bgSunken.copy(alpha = 0.45f), shape)
                    .drawBehind {
                        drawRoundRect(
                            c.hairline, cornerRadius = CornerRadius(DeskRadius.card.toPx()),
                            style = Stroke(1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx()))),
                        )
                    }
                    .padding(vertical = 44.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Icon(if (filter == null) Icons.Rounded.AutoAwesome else Icons.Outlined.FilterList, null, Modifier.size(22.dp), tint = c.textTertiary)
                Text(
                    if (filter == null) stringResource(Res.string.team_desk_standing_by) else stringResource(Res.string.team_desk_no_threads_for, board.name(filter)),
                    style = DeskType.of(13f, FontWeight.Medium), color = c.textSecondary,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (filter != null) TeamButton(TeamStrings.showAll, { ui.filterAgent = null }, large = true)
                    TeamButton(stringResource(Res.string.team_desk_new_thread_ellipsis), { ui.openNewThread(filter) }, kind = TeamButtonKind.Prominent, large = true)
                }
            }
        } else {
            val cells = items.map { t -> @Composable { DeckCard(shell, t, board, ui, errorText) } }
            AdaptiveGrid(cells, minimum = 340f, spacing = 14f, maximum = 540f)
        }
    }
}

/** Drags this thread onto an orbit node (the Mac's `.draggable(t.id)`). */
@Composable
internal fun Modifier.dragsThread(t: TeamThread, board: TeamBoard, ui: TeamDeskUi): Modifier {
    var coords by remember { mutableStateOf<LayoutCoordinates?>(null) }
    val current by rememberUpdatedState(board)
    return onGloballyPositioned { coords = it }.pointerInput(t.id) {
        detectDragGestures(
            onDragStart = { off -> coords?.let { ui.previewHandOver = null; ui.drag.start(t.id, t.label, it.localToRoot(off)) } },
            onDrag = { change, _ ->
                change.consume()
                coords?.let { ui.drag.move(it.localToRoot(change.position), current) }
            },
            onDragEnd = { ui.drag.end()?.let { (id, to) -> ui.orbitProposal = TeamHandover(id, to) } },
            onDragCancel = { ui.drag.end() },
        )
    }
}

/** Wraps [content] with the thread's right-click hand-over menu and the card's hand-over popover. */
@Composable
private fun WithHandOverMenu(
    shell: DesktopShell,
    t: TeamThread,
    board: TeamBoard,
    ui: TeamDeskUi,
    errorText: (Throwable) -> String,
    content: @Composable (openMenu: () -> Unit) -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    Box {
        content { menu = true }
        LeashMenu(menu, onDismiss = { menu = false }) { HandOverMenuItems(shell, t, board, ui, errorText) { menu = false } }
        CardProposalPopover(shell, t, board, ui, errorText)
    }
}

/** A card's hand-over waiting for confirmation, in a popover under it. */
@Composable
private fun CardProposalPopover(shell: DesktopShell, t: TeamThread, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val h = ui.cardProposal?.takeIf { it.thread == t.id }
    val to = h?.let { board.member(it.to) }
    TeamPopover(h != null && to != null, onDismiss = { if (ui.cardProposal?.thread == t.id) ui.cardProposal = null }) {
        if (h == null || to == null) return@TeamPopover
        TeamHandoverPopoverContent(
            thread = t, to = to, fromName = t.holder?.let { board.name(it) }, fresh = h.fresh, errorText = errorText,
            confirm = { q, folder -> shell.team.handOver(h.thread, h.to, q, folder, h.fresh); ui.cardProposal = null },
            cancel = { ui.cardProposal = null },
        )
    }
}

/** Hand Back first when it is borrowed, then a fresh start, every other agent (the usual one marked), then the thread itself. */
@Composable
internal fun HandOverMenuItems(shell: DesktopShell, t: TeamThread, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String, close: () -> Unit) {
    val menu = teamHandOverMenu(t, board, shell.team.isSample(shell.model.state.value))
    val nav = shell.navigation
    if (menu.canStop) LeashMenuItem(TeamStrings.stopHandOver, { close(); ui.act(shell, errorText) { cancelHandOver(t.id) } }, icon = Icons.Outlined.StopCircle)
    menu.handBackTo?.let { home -> LeashMenuItem(TeamStrings.handBackTo(board.name(home)), { close(); ui.cardProposal = TeamHandover(t.id, home) }, icon = Icons.AutoMirrored.Rounded.Undo) }
    menu.continueFresh?.let { holder -> LeashMenuItem(TeamStrings.continueInNewConv, { close(); ui.cardProposal = TeamHandover(t.id, holder, fresh = true) }, icon = Icons.Outlined.AddComment) }
    for (m in menu.targets) {
        val label = if (t.usual == m.id) stringResource(Res.string.team_desk_menu_hand_over_to_usual, m.name) else stringResource(Res.string.team_desk_menu_hand_over_to, m.name)
        LeashMenuItem(label, { close(); ui.cardProposal = TeamHandover(t.id, m.id) }, enabled = menu.targetsEnabled)
    }
    LeashMenuDivider()
    LeashMenuItem(TeamStrings.openThread, { close(); nav.openThread(t.id) }, icon = dev.leash.personal.ui.design.LeashIcons.general)
    menu.standalone?.let { (holder, sid) ->
        LeashMenuItem(stringResource(Res.string.team_desk_open_standalone_of, board.name(holder)), { close(); nav.select(sid) }, icon = dev.leash.personal.ui.design.LeashIcons.openExternal)
    }
    LeashMenuItem(TeamStrings.markAsDone, { close(); ui.markDone(shell, t, errorText) }, icon = Icons.Outlined.CheckCircle)
}

/** One thread on the deck (ios TeamView+Deck card): its holder's aura bar, title, relay chain, live step, footer of actions. */
@Composable
private fun DeckCard(shell: DesktopShell, t: TeamThread, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val c = Leash.colors
    val now = rememberNowTick(true, 30_000L)
    val flag = t.flag(now)
    val hovered = ui.hoveredCard == t.id
    val linked = ui.highlightedThread == t.id
    val holder = t.holder
    val holderAura = holder?.let { TeamAura.color(it, c) } ?: c.accent
    val accent = if (t.approval != null || t.waiting || flag != null || linked) c.attention else holderAura
    val others = board.members.filter { it.id != holder }
    val shape = ContinuousShape(DeskRadius.card)
    val stroke by animateColorAsState(
        when {
            linked -> c.attention
            hovered -> accent.copy(alpha = 0.55f)
            flag != null || t.approval != null -> c.attention.copy(alpha = 0.45f)
            else -> c.hairline
        },
        Motion.quick(),
    )

    WithHandOverMenu(shell, t, board, ui, errorText) { openMenu ->
        Column(
            Modifier.fillMaxWidth()
                .shadow(if (hovered) 12.dp else 0.dp, shape, clip = false, ambientColor = accent.copy(alpha = 0.14f), spotColor = accent.copy(alpha = 0.14f))
                .clip(shape)
                .background(if (hovered) c.bgRaised else c.bgRaised.copy(alpha = 0.86f))
                .then(if (t.running || hovered) Modifier.background(Brush.linearGradient(listOf(accent.copy(alpha = if (hovered) 0.11f else 0.06f), Color.Transparent))) else Modifier)
                .border(if (hovered || linked) 1.25.dp else 1.dp, stroke, shape)
                .onHoverChange { inside ->
                    ui.hoveredCard = if (inside) t.id else if (ui.hoveredCard == t.id) null else ui.hoveredCard
                    if (!inside && ui.previewHandOver?.from == holder) ui.previewHandOver = null
                }
                .onRightClick(openMenu)
                .dragsThread(t, board, ui)
                .pressable(scale = PressScale.Row) { shell.navigation.openThread(t.id) },
        ) {
            // the holder's aura along the top edge
            Box(
                Modifier.fillMaxWidth().height(2.5.dp).background(
                    if (holder != null) TeamAura.gradient(holder, c) else Brush.horizontalGradient(listOf(c.attention, c.attention.copy(alpha = 0.4f))),
                    alpha = if (holder == null || t.running || t.handoff != null || hovered) 0.95f else 0.45f,
                ),
            )
            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    t.ref?.let { ref ->
                        Text(
                            ref, style = DeskType.of(11.5f, FontWeight.SemiBold).tabular(), color = holderAura,
                            modifier = Modifier.background(holderAura.copy(alpha = 0.14f), ContinuousShape(4.dp)).padding(horizontal = 5.dp, vertical = 1.dp),
                        )
                    }
                    if (t.scheduled) {
                        DeskTooltip(stringResource(Res.string.team_desk_started_by_schedule)) {
                            Icon(Icons.Rounded.Schedule, stringResource(Res.string.team_desk_started_by_schedule), Modifier.size(12.dp), tint = c.textTertiary)
                        }
                    }
                    Text(t.title, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    if (flag != null) TeamFlagBadge(flag)
                    if (hovered) {
                        DeskTooltip(TeamStrings.markAsDone) {
                            Icon(
                                Icons.Outlined.CheckCircle, TeamStrings.markAsDone,
                                Modifier.size(16.dp).pressable(scale = PressScale.Compact) { ui.markDone(shell, t, errorText) },
                                tint = c.textSecondary,
                            )
                        }
                    }
                }
                TeamRelayChain(t, board)
                DeckStepLine(shell, t, board, ui, errorText)
                val error = t.error
                if (error != null && t.handoff == null) TeamErrorLine(error)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    t.borrowedFrom?.let { home ->
                        val tint = TeamAura.color(home, c)
                        Row(
                            Modifier.pressable(t.handoff == null, PressScale.Text) { ui.cardProposal = TeamHandover(t.id, home) },
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.AutoMirrored.Rounded.Undo, null, Modifier.size(11.dp), tint = tint)
                            Text(TeamStrings.returnTo(board.name(home)), style = DeskType.of(10.5f, FontWeight.Medium), color = tint, maxLines = 1)
                        }
                        Text("·", style = DeskType.of(10.5f), color = c.textTertiary)
                    }
                    Text(TeamStrings.held(heldText(t.heldSinceMs, now)), style = DeskType.of(10.5f).tabular(), color = c.textTertiary, maxLines = 1)
                    if (t.auto > 0 && board.autoLimit > 0) TeamAutoDots(t.auto, board.autoLimit)
                    Spacer(Modifier.weight(1f))
                    if (others.isNotEmpty() && t.handoff == null) {
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(stringResource(Res.string.team_desk_hand_to), style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1)
                            for (target in others) HandToButton(t, target.id, target.name, ui)
                        }
                    }
                }
            }
        }
    }
}

/** A one-click hand-over to [agent] on a card's footer; hovering it previews the arc on the orbit. */
@Composable
private fun HandToButton(t: TeamThread, agent: String, name: String, ui: TeamDeskUi) {
    val c = Leash.colors
    val tint = TeamAura.color(agent, c)
    val shape = ContinuousShape(6.dp)
    DeskTooltip(stringResource(Res.string.team_desk_hand_over_to_help, name)) {
        Box(
            Modifier.size(24.dp, 22.dp)
                .onHoverChange { inside ->
                    val from = t.holder
                    if (inside && from != null) ui.previewHandOver = OrbitPreview(from, agent)
                    else if (ui.previewHandOver?.to == agent && ui.previewHandOver?.from == t.holder) ui.previewHandOver = null
                }
                .pressable(scale = PressScale.Compact) {
                    ui.previewHandOver = null
                    ui.cardProposal = TeamHandover(t.id, agent)
                }
                .background(tint.copy(alpha = 0.14f), shape)
                .border(0.75.dp, tint.copy(alpha = 0.35f), shape),
            contentAlignment = Alignment.Center,
        ) { AgentIcon(agent, 14.dp) }
    }
}

/** The live console ticker of a running card, or a crisp status line (ios stepLine). */
@Composable
private fun DeckStepLine(shell: DesktopShell, t: TeamThread, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val c = Leash.colors
    val inset = ContinuousShape(DeskRadius.inset)
    val handoff = t.handoff
    val approval = t.approval
    val holder = t.holder
    val next = t.next
    when {
        handoff is TeamHandoff.Writing -> {
            val tint = TeamAura.color(handoff.from, c)
            val phase = rememberLivePhase(true)
            Row(
                Modifier.fillMaxWidth().background(c.codeBg.copy(alpha = 0.85f), inset).border(1.dp, tint.copy(alpha = 0.35f), inset).padding(horizontal = 9.dp, vertical = 7.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Rounded.Description, null, Modifier.size(11.dp), tint = tint)
                Text(TeamStrings.writingNoteCard(board.name(handoff.from)), style = Leash.type.mono, color = c.textPrimary, maxLines = 1, modifier = Modifier.weight(1f).shimmer(true, phase))
                Text(
                    TeamStrings.stop, style = DeskType.of(10.5f, FontWeight.SemiBold), color = c.danger,
                    modifier = Modifier.pressable(scale = PressScale.Text) { ui.act(shell, errorText) { cancelHandOver(t.id) } },
                )
            }
        }
        approval != null -> Row(
            Modifier.fillMaxWidth().background(c.attention.copy(alpha = 0.09f), inset).padding(horizontal = 9.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Rounded.PanTool, null, Modifier.size(11.dp), tint = c.attention)
            Text(TeamStrings.awaitsApproval(board.name(approval.to)), style = DeskType.of(11.5f, FontWeight.Medium), color = c.attention)
        }
        t.running && holder != null -> {
            val aura = TeamAura.color(holder, c)
            TeamCardLiveLine(
                shell.model, shell.team, t.sessions[holder], holder,
                fallback = t.step.ifEmpty { TeamStrings.workingEllipsis },
                modifier = Modifier.border(1.dp, aura.copy(alpha = 0.28f), inset),
            )
        }
        next is TeamNext.HandOver -> {
            val tint = TeamAura.color(next.to, c)
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.SubdirectoryArrowRight, null, Modifier.size(12.dp), tint = tint)
                Text(TeamStrings.handsWhenTurnEnds(board.name(next.to)), style = DeskType.of(11.5f), color = tint)
            }
        }
        next == TeamNext.Finish -> Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.CheckCircle, null, Modifier.size(12.dp), tint = c.textSecondary)
            Text(TeamStrings.finishesWhenTurnEnds, style = DeskType.of(11.5f), color = c.textSecondary)
        }
        t.step.isEmpty() -> Text(TeamStrings.waitingForYou, style = DeskType.of(11.5f), color = c.textSecondary)
        else -> Text(t.step, style = DeskType.of(11.5f), color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}
