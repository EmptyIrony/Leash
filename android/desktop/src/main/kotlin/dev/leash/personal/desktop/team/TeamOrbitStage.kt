package dev.leash.personal.desktop.team

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.PanTool
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamHandover
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamPresence
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.core.team.formatShortTime
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.TeamTab
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.team_desk_edit_role_label
import dev.leash.personal.desktop.res.team_desk_link_handing_off
import dev.leash.personal.desktop.res.team_desk_link_next
import dev.leash.personal.desktop.res.team_desk_new_schedule_for
import dev.leash.personal.desktop.res.team_desk_new_thread_for
import dev.leash.personal.desktop.res.team_desk_new_thread_for_help
import dev.leash.personal.desktop.res.team_desk_orbit_filtered
import dev.leash.personal.desktop.res.team_desk_orbit_hint
import dev.leash.personal.desktop.res.team_desk_orbit_hint_active
import dev.leash.personal.desktop.res.team_desk_orbit_title
import dev.leash.personal.desktop.res.team_desk_release_to_hand_over
import dev.leash.personal.desktop.res.team_desk_runs_elsewhere
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashDesignColors
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.team.OrbitArc
import dev.leash.personal.ui.team.OrbitLinkLabel
import dev.leash.personal.ui.team.OrbitLinkStyle
import dev.leash.personal.ui.team.OrbitQuad
import dev.leash.personal.ui.team.TeamOrbitGeometry
import dev.leash.personal.ui.team.TeamStrings
import dev.leash.personal.ui.team.teamOrbitAnimates
import dev.leash.personal.ui.team.teamOrbitGlowAgent
import dev.leash.personal.ui.team.teamOrbitIncoming
import dev.leash.personal.ui.team.teamOrbitLinks
import org.jetbrains.compose.resources.stringResource

// The Team Orbit stage at the top of the board (ios TeamOrbitCanvas.swift + TeamOrbitLayers.swift): every agent as a glowing
// node, live relay arcs between them, cards dropped on a node hand over, a click filters the deck, right click for more.

@Composable
internal fun TeamOrbitStage(shell: DesktopShell, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val c = Leash.colors
    val focused = ui.focusThread(board)
    val preview = ui.previewHandOver
    val links = teamOrbitLinks(board, focused, preview)
    val reduced = LocalReduceMotion.current
    val animate = teamOrbitAnimates(links, preview != null, reduced)
    val activeWorking = board.open.count { it.running }
    val glow = teamOrbitGlowAgent(board, ui.filterAgent, preview, focused)?.let { TeamAura.color(it, c) } ?: c.accent
    val shape = ContinuousShape(20.dp)

    Column(
        Modifier.fillMaxWidth()
            .background(c.bgRaised.copy(alpha = 0.62f), shape)
            .background(Brush.verticalGradient(listOf(glow.copy(alpha = 0.11f), Color.Transparent)), shape)
            .border(1.dp, c.hairline, shape)
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(6.dp).background(if (activeWorking > 0) c.running else c.textTertiary.copy(alpha = 0.6f), CircleShape))
                Text(stringResource(Res.string.team_desk_orbit_title), style = DeskType.of(11.5f, FontWeight.SemiBold), color = c.textSecondary)
            }
            val filter = ui.filterAgent
            AnimatedVisibility(filter != null, enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced)) {
                val f = filter ?: return@AnimatedVisibility
                val tint = TeamAura.color(f, c)
                Row(
                    Modifier.pressable(scale = PressScale.Compact) { ui.filterAgent = null }
                        .background(tint.copy(alpha = 0.14f), LeashShapes.capsule)
                        .padding(horizontal = 7.dp, vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(stringResource(Res.string.team_desk_orbit_filtered, board.name(f)), style = DeskType.of(10.5f, FontWeight.Medium), color = tint)
                    Icon(Icons.Rounded.Cancel, null, Modifier.size(11.dp), tint = tint)
                }
            }
            Spacer(Modifier.weight(1f))
            Text(
                if (activeWorking > 0) stringResource(Res.string.team_desk_orbit_hint_active, activeWorking) else stringResource(Res.string.team_desk_orbit_hint),
                style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }

        Box(Modifier.fillMaxWidth()) {
            OrbitArcs(board.members.map { it.id }, links, animate, Modifier.matchParentSize())
            Row(Modifier.fillMaxWidth().padding(top = 24.dp, bottom = 6.dp), horizontalArrangement = Arrangement.spacedBy(TeamOrbitGeometry.SPACING.dp)) {
                for (m in board.members) {
                    val items = board.lane(m.id)
                    val isFocusedHolder = focused?.holder == m.id
                    Box(Modifier.weight(1f)) {
                        TeamOrbitNode(
                            member = m,
                            board = board,
                            role = shell.team.role(m, shell.model.state.value),
                            threadCount = items.size,
                            runningCount = items.count { it.running },
                            isSelected = ui.filterAgent == m.id,
                            isHot = ui.drag.target == m.id,
                            isFocusedHolder = isFocusedHolder,
                            isFocusedParticipant = focused != null && !isFocusedHolder && m.id in focused.participants,
                            isIncomingTarget = teamOrbitIncoming(m.id, focused, preview),
                            ui = ui,
                            onNewThread = { ui.openNewThread(m.id) },
                            onNewSchedule = { ui.scheduleEditor = dev.leash.personal.core.team.TeamScheduleEditor.New(m.id) },
                            onEditRole = { ui.editingRoleFor = m },
                            onOpenSchedules = { shell.navigation.teamTab = TeamTab.Schedules },
                        )
                        val proposal = ui.orbitProposal
                        val proposed = proposal?.takeIf { it.to == m.id }?.let { p -> board.thread(p.thread)?.let { it to p } }
                        TeamPopover(proposed != null, onDismiss = { if (ui.orbitProposal?.to == m.id) ui.orbitProposal = null }) {
                            val (t, h) = proposed ?: return@TeamPopover
                            TeamHandoverPopoverContent(
                                thread = t, to = m, fromName = t.holder?.let { board.name(it) }, fresh = h.fresh, errorText = errorText,
                                confirm = { q, folder -> shell.team.handOver(h.thread, h.to, q, folder, h.fresh); ui.orbitProposal = null },
                                cancel = { ui.orbitProposal = null },
                            )
                        }
                        TeamPopover(ui.editingRoleFor?.id == m.id, onDismiss = { ui.editingRoleFor = null }, width = 280.dp) {
                            TeamRolePopoverContent(shell, m) { ui.editingRoleFor = null }
                        }
                    }
                }
            }
        }
    }
}

/** The quiet dashed rail through the nodes and the live relay arcs, with arrowheads, travelling particles and apex labels. */
@Composable
private fun OrbitArcs(memberIds: List<String>, links: List<dev.leash.personal.ui.team.OrbitLink>, animate: Boolean, modifier: Modifier) {
    val c = Leash.colors
    val seconds by produceState(0.0, animate) {
        if (!animate) {
            value = 0.0
            return@produceState
        }
        val start = withFrameNanos { it }
        while (true) withFrameNanos { value = (it - start) / 1e9 }
    }
    var widthDp by remember { mutableStateOf(0f) }
    val density = LocalDensity.current.density
    val centers = TeamOrbitGeometry.anchors(widthDp, memberIds.size)
    val arcs = TeamOrbitGeometry.arcs(memberIds, links, centers)
    Box(modifier.onSizeChanged { widthDp = it.width / density }) {
        Canvas(Modifier.fillMaxSize()) {
            val d = this.density
            if (centers.size < 2) return@Canvas
            val rail = Path()
            for (q in TeamOrbitGeometry.rail(centers)) {
                if (rail.isEmpty) rail.moveTo(q.p0.x * d, q.p0.y * d)
                rail.quadraticTo(q.ctrl.x * d, q.ctrl.y * d, q.p2.x * d, q.p2.y * d)
            }
            drawPath(rail, c.textTertiary.copy(alpha = 0.18f), style = Stroke(1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(3 * d, 5 * d))))
            for (arc in arcs) drawArc(arc, c, if (animate) seconds else 0.0, animate)
        }
        for (arc in arcs) {
            val label = arc.link.label ?: continue
            val text = when (label) {
                OrbitLinkLabel.HandOver -> TeamStrings.handOver
                OrbitLinkLabel.HandingOff -> stringResource(Res.string.team_desk_link_handing_off)
                OrbitLinkLabel.Approve -> TeamStrings.approve
                OrbitLinkLabel.Next -> stringResource(Res.string.team_desk_link_next)
                is OrbitLinkLabel.Ref -> label.ref
                is OrbitLinkLabel.Round -> TeamStrings.roundShort(label.n)
            }
            val tint = arcColors(arc, c).second
            Text(
                text,
                style = DeskType.of(10f, FontWeight.SemiBold),
                color = tint,
                maxLines = 1,
                modifier = Modifier
                    .layout { measurable, _ ->
                        val p = measurable.measure(Constraints())
                        layout(0, 0) {
                            val x = arc.apex.x.dp.roundToPx() - p.width / 2
                            val y = maxOf(10f, arc.apex.y - 4f).dp.roundToPx() - p.height / 2
                            p.place(x, y)
                        }
                    }
                    .background(c.bgBase.copy(alpha = 0.92f), LeashShapes.capsule)
                    .border(1.dp, tint.copy(alpha = 0.45f), LeashShapes.capsule)
                    .padding(horizontal = 7.dp, vertical = 2.dp),
            )
        }
    }
}

private fun arcColors(arc: OrbitArc, c: LeashDesignColors): Pair<Color, Color> =
    if (arc.link.style == OrbitLinkStyle.Approval) c.attention to c.attention
    else TeamAura.color(arc.link.from, c) to TeamAura.color(arc.link.to, c)

private fun quadPath(q: OrbitQuad, d: Float): Path = Path().apply {
    moveTo(q.p0.x * d, q.p0.y * d)
    quadraticTo(q.ctrl.x * d, q.ctrl.y * d, q.p2.x * d, q.p2.y * d)
}

/** One relay arc: a soft two-layer halo, the core stroke (dashed and flowing for a next hop), its arrowhead and particle. */
private fun DrawScope.drawArc(arc: OrbitArc, c: LeashDesignColors, seconds: Double, animate: Boolean) {
    val d = density
    val (from, to) = arcColors(arc, c)
    val q = arc.curve
    val path = quadPath(q, d)
    val brush = Brush.linearGradient(listOf(from, to), start = Offset(q.p0.x * d, q.p0.y * d), end = Offset(q.p2.x * d, q.p2.y * d))
    val lw = arc.lineWidth * d
    drawPath(path, brush, alpha = arc.baseAlpha * 0.14f, style = Stroke(lw + 7 * d, cap = StrokeCap.Round))
    drawPath(path, brush, alpha = arc.baseAlpha * 0.24f, style = Stroke(lw + 3 * d, cap = StrokeCap.Round))
    val dash = if (arc.link.style == OrbitLinkStyle.NextHop) PathEffect.dashPathEffect(floatArrayOf(6 * d, 5 * d), TeamOrbitGeometry.dashPhase(seconds) * d) else null
    drawPath(path, brush, alpha = arc.baseAlpha, style = Stroke(lw, cap = StrokeCap.Round, pathEffect = dash))
    val head = Path().apply {
        moveTo(arc.headTip.x * d, arc.headTip.y * d)
        lineTo(arc.headA.x * d, arc.headA.y * d)
        moveTo(arc.headTip.x * d, arc.headTip.y * d)
        lineTo(arc.headB.x * d, arc.headB.y * d)
    }
    drawPath(head, to.copy(alpha = arc.baseAlpha), style = Stroke(lw, cap = StrokeCap.Round))
    if (animate && TeamOrbitGeometry.hasParticle(arc)) {
        val t = TeamOrbitGeometry.particleT(arc, seconds)
        val pt = TeamOrbitGeometry.quadPoint(q, t)
        val center = Offset(pt.x * d, pt.y * d)
        val r = (if (arc.link.emphasized) 3.5f else 2.6f) * d
        val tint = lerp(from, to, t)
        drawCircle(Brush.radialGradient(listOf(tint.copy(alpha = 0.65f), tint.copy(alpha = 0f)), center, r * 2.8f), r * 2.8f, center)
        drawCircle(Color.White.copy(alpha = 0.95f), r, center)
    }
}

/** One agent's node on the stage (ios TeamOrbitNode): its glowing core, name, presence and role, a + on hover. */
@Composable
private fun TeamOrbitNode(
    member: TeamMember,
    board: TeamBoard,
    role: String,
    threadCount: Int,
    runningCount: Int,
    isSelected: Boolean,
    isHot: Boolean,
    isFocusedHolder: Boolean,
    isFocusedParticipant: Boolean,
    isIncomingTarget: Boolean,
    ui: TeamDeskUi,
    onNewThread: () -> Unit,
    onNewSchedule: () -> Unit,
    onEditRole: () -> Unit,
    onOpenSchedules: () -> Unit,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    var hovered by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    val aura = TeamAura.color(member.id, c)
    val presence = board.presence(member.id)
    val isWorking = presence == TeamPresence.Working || runningCount > 0
    val isWaiting = presence == TeamPresence.WaitingForYou
    val border = when {
        isHot || isSelected -> aura
        isWaiting -> c.attention
        isIncomingTarget -> aura.copy(alpha = 0.85f)
        isFocusedHolder -> aura.copy(alpha = 0.75f)
        isFocusedParticipant -> aura.copy(alpha = 0.45f)
        isWorking -> aura.copy(alpha = 0.35f)
        else -> c.hairline
    }
    val strokeWidth = if (isHot || isSelected || isFocusedHolder) 1.5.dp else 1.dp
    val scale by animateFloatAsState(if (isHot) 1.02f else 1f, Motion.quick())
    val fill = when {
        isHot -> aura.copy(alpha = 0.16f)
        isSelected -> aura.copy(alpha = 0.12f)
        else -> c.bgBase.copy(alpha = 0.75f)
    }
    val shape = ContinuousShape(14.dp)
    val dashed = isIncomingTarget && !isHot

    Box(
        Modifier.fillMaxWidth()
            .onGloballyPositioned { ui.drag.nodes[member.id] = it.boundsInRoot() }
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .onRightClick { menu = true }
            .onHoverChange { hovered = it }
            .pressable(scale = PressScale.Row) { ui.filterAgent = if (ui.filterAgent == member.id) null else member.id }
            .background(fill, shape)
            .drawBehind {
                val sw = strokeWidth.toPx()
                drawRoundRect(
                    border,
                    topLeft = Offset(sw / 2, sw / 2),
                    size = androidx.compose.ui.geometry.Size(size.width - sw, size.height - sw),
                    cornerRadius = CornerRadius(14.dp.toPx()),
                    style = Stroke(sw, pathEffect = if (dashed) PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 4.dp.toPx())) else null),
                )
            }
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        DisposableEffect(member.id) { onDispose { ui.drag.nodes.remove(member.id) } }
        val avatar: @Composable () -> Unit = {
            Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) {
                if (isWorking || isHot || isSelected || isIncomingTarget) {
                    val a = if (isHot) 0.28f else 0.16f
                    Canvas(Modifier.size(44.dp)) { drawCircle(Brush.radialGradient(listOf(aura.copy(alpha = a), aura.copy(alpha = 0f))), size.minDimension / 2) }
                }
                Box(Modifier.size(36.dp).background(c.bgSunken, CircleShape))
                if (isWorking && !reduced) {
                    OrbitSweepRing(aura, TeamAura.secondary(member.id, c), Modifier.size(36.dp))
                } else {
                    val ring = if (isWaiting) c.attention else if (isWorking || isHot || isSelected) aura else c.hairline
                    Box(Modifier.size(36.dp).border(if (isHot || isSelected || isWaiting) 1.8.dp else 1.dp, ring, CircleShape))
                }
                AgentIcon(member.id, 19.dp)
            }
        }
        BoxWithConstraints {
            if (maxWidth < COMPACT_NODE_WIDTH) {
                // too narrow for the side-by-side card (a small window, a wide sidebar): the avatar above, the name and
                // the status centred under it, so neither is cut to a few letters
                Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    avatar()
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(member.name, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                        if (threadCount > 0) TeamCountPill(threadCount, aura, aura.copy(alpha = 0.14f))
                    }
                    if (isHot) {
                        Text(stringResource(Res.string.team_desk_release_to_hand_over), style = DeskType.of(10.5f, FontWeight.SemiBold), color = aura, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    } else {
                        OrbitStatusBadge(presence, onOpenSchedules)
                    }
                }
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(11.dp), verticalAlignment = Alignment.CenterVertically) {
                    avatar()
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(member.name, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                            if (member.isRemote) {
                                DeskTooltip(stringResource(Res.string.team_desk_runs_elsewhere, member.name)) {
                                    Icon(Icons.Rounded.Dns, null, Modifier.size(11.dp), tint = c.textTertiary)
                                }
                            }
                            Spacer(Modifier.weight(1f))
                            if (hovered || isHot) {
                                DeskTooltip(stringResource(Res.string.team_desk_new_thread_for_help, member.name)) {
                                    Box(
                                        Modifier.size(18.dp).pressable(scale = PressScale.Compact, onClick = onNewThread).background(aura.copy(alpha = 0.14f), CircleShape),
                                        contentAlignment = Alignment.Center,
                                    ) { Icon(Icons.Rounded.Add, null, Modifier.size(12.dp), tint = aura) }
                                }
                            } else if (threadCount > 0) {
                                TeamCountPill(threadCount, aura, aura.copy(alpha = 0.14f))
                            }
                        }
                        if (isHot) {
                            Text(stringResource(Res.string.team_desk_release_to_hand_over), style = DeskType.of(10.5f, FontWeight.SemiBold), color = aura, maxLines = 1)
                        } else {
                            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                                OrbitStatusBadge(presence, onOpenSchedules)
                                if (role.isNotEmpty()) {
                                    Text("· $role", style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                        }
                    }
                }
            }
        }
        LeashMenu(menu, onDismiss = { menu = false }) {
            LeashMenuItem(stringResource(Res.string.team_desk_new_thread_for, member.name), { menu = false; onNewThread() }, icon = dev.leash.personal.ui.design.LeashIcons.squareAndPencil)
            LeashMenuItem(stringResource(Res.string.team_desk_new_schedule_for, member.name), { menu = false; onNewSchedule() }, icon = Icons.Rounded.Schedule)
            LeashMenuDivider()
            LeashMenuItem(stringResource(Res.string.team_desk_edit_role_label), { menu = false; onEditRole() }, icon = dev.leash.personal.ui.design.LeashIcons.edit)
        }
    }
}

/** Below this content width a node stacks its avatar over its name and status. */
private val COMPACT_NODE_WIDTH = 150.dp

/** What an agent is doing, as the node's second line says it. */
@Composable
private fun OrbitStatusBadge(presence: TeamPresence, onOpenSchedules: () -> Unit) {
    val c = Leash.colors
    when (presence) {
        TeamPresence.Working -> Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(5.5.dp).background(c.running, CircleShape))
            Text(TeamStrings.working, style = DeskType.of(10.5f, FontWeight.Medium), color = c.running, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        TeamPresence.WaitingForYou -> Row(horizontalArrangement = Arrangement.spacedBy(3.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Rounded.PanTool, null, Modifier.size(10.dp), tint = c.attention)
            Text(TeamStrings.waiting, style = DeskType.of(10.5f, FontWeight.SemiBold), color = c.attention, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        is TeamPresence.NextRun -> Row(
            Modifier.pressable(scale = PressScale.Text, onClick = onOpenSchedules),
            horizontalArrangement = Arrangement.spacedBy(3.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Rounded.Schedule, null, Modifier.size(10.dp), tint = c.textSecondary)
            Text(TeamStrings.nextRelative(formatShortTime(presence.atMs)), style = DeskType.of(10.5f, FontWeight.Medium).tabular(), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        TeamPresence.Idle -> Text(TeamStrings.idle, style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1)
        TeamPresence.Offline -> Text(TeamStrings.offline, style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1)
    }
}

/** A gradient ring that turns every 2.2 s around a working agent's core. */
@Composable
private fun OrbitSweepRing(color: Color, secondary: Color, modifier: Modifier) {
    val angle by rememberInfiniteTransition().animateFloat(0f, 360f, infiniteRepeatable(tween(2200, easing = LinearEasing)))
    Canvas(modifier) {
        val sw = 2.dp.toPx()
        rotate(angle) {
            drawCircle(
                Brush.sweepGradient(listOf(color.copy(alpha = 0.16f), color, secondary, color.copy(alpha = 0.16f))),
                radius = (size.minDimension - sw) / 2,
                style = Stroke(sw),
            )
        }
    }
}
