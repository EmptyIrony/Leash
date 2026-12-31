package dev.leash.personal.desktop.projects

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_graph_earlier
import dev.leash.personal.desktop.res.proj_graph_label
import dev.leash.personal.desktop.res.proj_graph_more
import dev.leash.personal.desktop.res.proj_graph_now
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.projects.DispatchGraphLayout
import dev.leash.personal.ui.projects.GraphCalendar
import dev.leash.personal.ui.projects.GraphPoint
import dev.leash.personal.ui.projects.GraphSize
import dev.leash.personal.ui.projects.ProjectGraphCache
import dev.leash.personal.ui.projects.ProjectGraphEvents
import dev.leash.personal.ui.projects.ProjectGraphStops
import dev.leash.personal.ui.projects.ProjectTaskTime
import dev.leash.personal.ui.projects.turnBeganMs
import java.text.DateFormat
import java.util.Calendar
import java.util.Date
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlinx.coroutines.delay
import org.jetbrains.compose.resources.stringResource

/** Local wall-clock rounding for dispatch graph clock ticks (mirrors Foundation `Calendar.current`). */
internal val JvmLocalGraphCalendar = GraphCalendar { ms, stepMinutes ->
    val cal = Calendar.getInstance()
    cal.timeInMillis = ms.toLong()
    val totalMinutes = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE)
    val floored = (totalMinutes / stepMinutes) * stepMinutes
    cal.set(Calendar.HOUR_OF_DAY, floored / 60)
    cal.set(Calendar.MINUTE, floored % 60)
    cal.set(Calendar.SECOND, 0)
    cal.set(Calendar.MILLISECOND, 0)
    cal.timeInMillis.toDouble()
}

/**
 * Hero dispatch graph card at the top of the project's Tasks tab, ported 1:1 from
 * `ios/Leash/Views/Projects/ProjectDispatchGraph.swift`, `ProjectGraphPainter.swift`, and `ProjectGraphStage.swift`.
 */
@Composable
internal fun DesktopProjectDispatchGraphHero(
    project: Project,
    drafts: ProjectDrafts,
    stale: Boolean,
    onOpenTask: (String) -> Unit,
    modifier: Modifier = Modifier,
    fixedNowMs: Long? = null,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val sixDpPx = with(LocalDensity.current) { 6.dp.roundToPx() }
    val collapsed = drafts.heroCollapsed
    var pickedId by remember(project.id) { mutableStateOf<String?>(null) }
    val pickedTask = remember(pickedId, project.tasks) {
        pickedId?.let { id -> project.tasks.firstOrNull { it.id == id } }
    }
    val hasRunning = remember(project.tasks) {
        project.tasks.any { it.status == ProjectTaskStatus.Working && it.running }
    }

    // Periodic clock for plan + bucketed layout (offline freezes time).
    val bucketClockMs = fixedNowMs ?: rememberProjectClockMs(active = !stale && !collapsed, intervalMs = if (hasRunning) 15_000L else 30_000L)
    val plan = remember(project.tasks, bucketClockMs) {
        DispatchGraphLayout.Plan.make(project.tasks, bucketClockMs.toDouble(), DispatchGraphLayout.Metrics.Hero)
    }
    val chevronDeg by animateFloatAsState(if (collapsed) 180f else 0f, Motion.layout(), label = "heroChevron")
    val quickFade = Motion.quick<Float>()

    Column(
        modifier
            .fillMaxWidth()
            .projectCardSurface(padding = 12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        // Header row: cross-fades between ProjectCountChips and hovered ProjectGraphCaption.
        Row(
            Modifier.fillMaxWidth().heightIn(min = 24.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                val preview = if (!collapsed) pickedTask else null
                AnimatedContent(
                    targetState = preview,
                    transitionSpec = { fadeIn(quickFade) togetherWith fadeOut(quickFade) },
                    label = "heroHeader",
                ) { hovered ->
                    if (hovered != null) {
                        ProjectGraphCaption(task = hovered, nowMs = bucketClockMs)
                    } else {
                        ProjectCountChips(counts = project.counts, paused = project.wakes.held)
                    }
                }
            }
            if (plan.hidden > 0 && !collapsed) {
                Text(
                    stringResource(Res.string.proj_graph_more, plan.hidden),
                    style = DeskType.meta.tabular(),
                    color = c.textTertiary,
                    maxLines = 1,
                )
            }
            Box(
                Modifier
                    .size(24.dp)
                    .pressable(
                        scale = PressScale.Compact,
                        onClickLabel = stringResource(Res.string.proj_graph_label),
                        onClick = {
                            drafts.heroCollapsed = !collapsed
                            pickedId = null
                        },
                    ),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    Icons.Rounded.KeyboardArrowUp,
                    contentDescription = stringResource(Res.string.proj_graph_label),
                    modifier = Modifier.size(16.dp).rotate(chevronDeg),
                    tint = c.textSecondary,
                )
            }
        }

        // Collapsible graph stage
        AnimatedVisibility(
            visible = !collapsed,
            enter = Motion.revealEnter(reduced, sixDpPx),
            exit = Motion.revealExit(reduced),
        ) {
            ProjectGraphHeroStage(
                project = project,
                plan = plan,
                bucketClockMs = bucketClockMs,
                hasRunning = hasRunning,
                stale = stale,
                focusedId = pickedTask?.id,
                fixedNowMs = fixedNowMs,
                onPick = { pickedId = it },
                onOpenTask = onOpenTask,
            )
        }
    }
}

@Composable
private fun ProjectGraphCaption(task: ProjectTask, nowMs: Long) {
    val c = Leash.colors
    val visual = projectStatusVisual(task.status, task.wait?.reason)
    val elapsed = when (task.status) {
        ProjectTaskStatus.Working -> projectSpanDurationText(task.turnBeganMs ?: task.statusAt, nowMs)
        ProjectTaskStatus.WaitingOnYou -> projectSpanDurationText(task.wait?.at ?: task.statusAt, nowMs)
        ProjectTaskStatus.ReadyForReview, ProjectTaskStatus.Done -> projectRelativeAgeText(task.statusAt, nowMs)
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        AgentIcon(agent = task.agent, size = 14.dp)
        Text(
            task.title,
            style = DeskType.trayTitle,
            color = c.textPrimary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false),
        )
        Icon(visual.icon, null, Modifier.size(12.dp), tint = visual.color)
        Text(
            "${visual.label} · $elapsed",
            style = DeskType.meta.tabular(),
            color = c.textSecondary,
            maxLines = 1,
        )
    }
}

@Composable
private fun ProjectGraphHeroStage(
    project: Project,
    plan: DispatchGraphLayout.Plan,
    bucketClockMs: Long,
    hasRunning: Boolean,
    stale: Boolean,
    focusedId: String?,
    fixedNowMs: Long?,
    onPick: (String?) -> Unit,
    onOpenTask: (String) -> Unit,
) {
    val c = Leash.colors
    val dark = c.dark
    val reduced = LocalReduceMotion.current
    val density = LocalDensity.current
    val textMeasurer = rememberTextMeasurer()
    val cache = remember { ProjectGraphCache() }

    val nowLabel = stringResource(Res.string.proj_graph_now)
    val earlierLabel = stringResource(Res.string.proj_graph_earlier)
    val timeFmt = remember { DateFormat.getTimeInstance(DateFormat.SHORT) }

    val targetHeight by animateDpAsState(
        targetValue = DispatchGraphLayout.Metrics.heroHeight(plan.lanes).dp,
        animationSpec = Motion.layout(),
        label = "heroGraphHeight",
    )

    // Track short-lived grow / lane-shift / finish transitions (ios `ProjectGraphEvents`).
    var events by remember { mutableStateOf(ProjectGraphEvents()) }
    var prevMarks by remember { mutableStateOf<ProjectGraphEvents.Marks?>(null) }
    var transitionGen by remember { mutableStateOf(0) }

    val currentMarks = remember(project.id, plan) {
        ProjectGraphEvents.Marks(
            projectId = project.id,
            openOrder = plan.open.map { it.id },
            doneIds = plan.done.mapTo(HashSet()) { it.id },
        )
    }

    LaunchedEffect(currentMarks) {
        val old = prevMarks
        prevMarks = currentMarks
        if (old == null) return@LaunchedEffect
        if (old.projectId != currentMarks.projectId) {
            events = ProjectGraphEvents()
            return@LaunchedEffect
        }
        if (reduced || fixedNowMs != null) return@LaunchedEffect
        val next = events.transition(old, currentMarks, cache.layout, Clock.now())
        if (next != events) {
            events = next
            transitionGen += 1
        }
    }

    LaunchedEffect(transitionGen) {
        if (transitionGen == 0) return@LaunchedEffect
        delay(ProjectGraphEvents.DRAW_TIME_MS + 80L)
        events = events.pruned(Clock.now())
    }

    // Drive frame clock ONLY when a transition is playing OR running heads breathe (and not reduced/stale/fixed).
    val canAnimate = !stale && !reduced && fixedNowMs == null
    val isTransitioning = canAnimate && !events.isEmpty
    val shouldBreathe = canAnimate && hasRunning
    val animClockMs = remember { mutableLongStateOf(fixedNowMs ?: Clock.now()) }

    LaunchedEffect(isTransitioning, shouldBreathe, fixedNowMs) {
        if (fixedNowMs != null) {
            animClockMs.longValue = fixedNowMs
            return@LaunchedEffect
        }
        if (!isTransitioning && !shouldBreathe) {
            animClockMs.longValue = Clock.now()
            return@LaunchedEffect
        }
        while (true) {
            withFrameNanos {
                animClockMs.longValue = Clock.now()
            }
        }
    }

    val cardSurface = Desk.colors.cardBg
    val hairlineColor = Desk.colors.hairline
    val tickNowStyle = remember { DeskType.of(11f, FontWeight.Medium).tabular() }
    val tickOtherStyle = remember { DeskType.of(11f, FontWeight.Normal).tabular() }
    val donePillStyle = remember { DeskType.of(11f, FontWeight.Medium).tabular() }

    BoxWithConstraints(
        Modifier
            .fillMaxWidth()
            .height(targetHeight)
            .alpha(if (stale) 0.55f else 1f)
            .pointerHoverIcon(if (focusedId != null) PointerIcon.Hand else PointerIcon.Default)
            .pointerInput(project.id) {
                awaitPointerEventScope {
                    while (true) {
                        val ev = awaitPointerEvent()
                        val pos = ev.changes.firstOrNull()?.position
                        when (ev.type) {
                            PointerEventType.Move -> if (pos != null) {
                                val pt = GraphPoint(pos.x / density.density, pos.y / density.density)
                                onPick(cache.layout?.branchAt(pt)?.id)
                            }
                            PointerEventType.Exit -> onPick(null)
                            PointerEventType.Release -> if (pos != null) {
                                val pt = GraphPoint(pos.x / density.density, pos.y / density.density)
                                cache.layout?.branchAt(pt)?.id?.let(onOpenTask)
                            }
                            else -> Unit
                        }
                    }
                }
            },
    ) {
        val widthDp = maxWidth.value
        val heightDp = maxHeight.value
        val layout = remember(project.tasks, bucketClockMs, widthDp, heightDp, dark, focusedId) {
            if (widthDp > 40f && heightDp > 20f) {
                cache.resolved(
                    all = project.tasks,
                    nowMs = bucketClockMs.toDouble(),
                    size = GraphSize(widthDp, heightDp),
                    metrics = DispatchGraphLayout.Metrics.Hero,
                    dark = dark,
                    highContrast = false,
                    focused = focusedId,
                    calendar = JvmLocalGraphCalendar,
                )
            } else null
        }

        if (layout != null) {
            val statusColors = remember(project.tasks, c) {
                project.tasks.associate { t ->
                    val col = when {
                        t.status == ProjectTaskStatus.WaitingOnYou &&
                            (t.wait?.reason == dev.leash.personal.core.protocol.ProjectWaitReason.Failed ||
                                t.wait?.reason == dev.leash.personal.core.protocol.ProjectWaitReason.AgentDown) -> c.danger
                        t.status == ProjectTaskStatus.WaitingOnYou -> c.attention
                        t.status == ProjectTaskStatus.Working -> c.running
                        t.status == ProjectTaskStatus.ReadyForReview -> c.success
                        else -> c.textTertiary
                    }
                    t.id to col
                }
            }

            // Static + draw-phase animated Canvas (reads animClockMs inside draw lambda only -> 0 recompositions/frame).
            Canvas(Modifier.fillMaxSize()) {
                val dp = density.density
                val drawNowMs = if (isTransitioning || shouldBreathe) animClockMs.longValue else bucketClockMs
                val m = layout.metrics
                val trunkY = layout.trunkY * dp
                val x0 = layout.axis.x0 * dp
                val x1 = layout.axis.x1 * dp

                // 1. Vertical grid lines
                val gridColor = hairlineColor.copy(alpha = 0.78f)
                val nowLineColor = c.textTertiary.copy(alpha = 0.24f)
                val gridDash = PathEffect.dashPathEffect(floatArrayOf(2f * dp, 3.5f * dp))
                for (tick in layout.ticks) {
                    if (tick.kind == DispatchGraphLayout.Tick.Kind.Earlier || tick.x <= layout.axis.x0 + 2f) continue
                    val tx = tick.x * dp
                    val isNow = tick.kind == DispatchGraphLayout.Tick.Kind.Now
                    drawLine(
                        color = if (isNow) nowLineColor else gridColor,
                        start = Offset(tx, 4f * dp),
                        end = Offset(tx, trunkY),
                        strokeWidth = 0.75f * dp,
                        pathEffect = if (isNow) null else gridDash,
                    )
                }

                // 2. Coordinator trunk along the bottom
                val trunkOp = if (dark) 0.34f else 0.42f
                val splitX = layout.axis.splitX
                if (splitX != null) {
                    val sx = splitX * dp
                    drawLine(
                        color = c.textTertiary.copy(alpha = trunkOp * 0.72f),
                        start = Offset(x0, trunkY),
                        end = Offset(max(x0, sx - 4f * dp), trunkY),
                        strokeWidth = m.trunkWidth * dp,
                        cap = StrokeCap.Round,
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(2f * dp, 3f * dp)),
                    )
                    drawLine(
                        color = c.textTertiary.copy(alpha = trunkOp),
                        start = Offset(min(x1, sx + 2f * dp), trunkY),
                        end = Offset(x1, trunkY),
                        strokeWidth = m.trunkWidth * dp,
                        cap = StrokeCap.Round,
                    )
                } else {
                    drawLine(
                        color = c.textTertiary.copy(alpha = trunkOp),
                        start = Offset(x0, trunkY),
                        end = Offset(x1, trunkY),
                        strokeWidth = m.trunkWidth * dp,
                        cap = StrokeCap.Round,
                    )
                }
                val capCol = if (project.coordinator.pending > 0L) c.attention else c.textTertiary.copy(alpha = trunkOp + 0.12f)
                drawCircle(color = capCol, radius = 2.4f * dp, center = Offset(x1, trunkY))

                // 3. Done marks on the trunk
                val doneStroke = c.textTertiary.copy(alpha = 0.65f)
                for (mark in layout.doneMarks) {
                    val op = mark.taskIds.mapNotNull { events.finished[it] }
                        .minOfOrNull { events.easeProgress(it, drawNowMs, ProjectGraphEvents.DRAW_TIME_MS, isTransitioning, reduced) }
                        ?: 1f
                    val mx = mark.x * dp
                    if (mark.count == 1) {
                        val r = 4.2f * dp
                        drawCircle(color = cardSurface.copy(alpha = op), radius = r, center = Offset(mx, trunkY))
                        drawCircle(color = doneStroke.copy(alpha = doneStroke.alpha * op), radius = r, center = Offset(mx, trunkY), style = Stroke(1.2f * dp))
                    } else {
                        val w = 22f * dp
                        val h = 13.5f * dp
                        val topLeft = Offset(mx - w / 2f, trunkY - h / 2f)
                        val rad = CornerRadius(6.75f * dp, 6.75f * dp)
                        drawRoundRect(color = cardSurface.copy(alpha = op), topLeft = topLeft, size = Size(w, h), cornerRadius = rad)
                        drawRoundRect(color = doneStroke.copy(alpha = doneStroke.alpha * op), topLeft = topLeft, size = Size(w, h), cornerRadius = rad, style = Stroke(1.1f * dp))
                        val res = textMeasurer.measure("✓${mark.count}", style = donePillStyle)
                        drawText(
                            res,
                            color = c.textTertiary.copy(alpha = op),
                            topLeft = Offset(mx - res.size.width / 2f, trunkY - res.size.height / 2f),
                        )
                    }
                }

                // 4. Open task strands + heads (newest drawn last so lane 0 stays on top)
                val pathMeasure = PathMeasure()
                for (b in layout.branches.asReversed()) {
                    val t = cache.tasks[b.id] ?: continue
                    val selected = focusedId == b.id
                    val dimmed = focusedId != null && !selected
                    val yDp = events.animatedY(b, drawNowMs, isTransitioning, reduced)
                    val y = yDp * dp
                    val grown = events.easeProgress(events.grown[b.id], drawNowMs, ProjectGraphEvents.DRAW_TIME_MS, isTransitioning, reduced)
                    val endXDp = max(b.land, b.head - m.headRadius + 0.5f)
                    val endX = endXDp * dp

                    val fullPath = Path().apply {
                        if (b.entersAtEdge) {
                            moveTo(x0, y)
                            lineTo(endX, y)
                        } else {
                            val run = max(0f, b.land - b.fork)
                            val fx = b.fork * dp
                            val lx = b.land * dp
                            moveTo(fx, trunkY)
                            cubicTo(
                                (b.fork + run * DispatchGraphLayout.Branch.C1_FRAC) * dp, trunkY,
                                (b.land - run * DispatchGraphLayout.Branch.C2_FRAC) * dp, y,
                                lx, y,
                            )
                            if (endXDp > b.land + 0.5f) lineTo(endX, y)
                        }
                    }

                    val strokePath = if (grown < 0.999f) {
                        val trimmed = Path()
                        pathMeasure.setPath(fullPath, false)
                        pathMeasure.getSegment(0f, pathMeasure.length * grown, trimmed, true)
                        trimmed
                    } else {
                        fullPath
                    }

                    val gradStart = (if (b.entersAtEdge) layout.axis.x0 else b.fork) * dp
                    val gradEnd = max(gradStart + dp, endX)
                    val rawStops = cache.stops[b.id] ?: ProjectGraphStops.makeStops(t, b, layout.axis, dark, false, dimmed, selected)
                    val colorStops = rawStops.map { s -> s.location to Color(s.r, s.g, s.b, s.alpha) }.toTypedArray()
                    drawPath(
                        path = strokePath,
                        brush = Brush.linearGradient(
                            colorStops = colorStops,
                            start = Offset(gradStart, 0f),
                            end = Offset(gradEnd, 0f),
                        ),
                        style = Stroke(width = m.strandWidth * dp, cap = StrokeCap.Round, join = StrokeJoin.Round),
                    )

                    val headAlpha = (grown * 2.5f - 1.5f).coerceIn(0f, 1f) * (if (dimmed) 0.50f else 1.0f)
                    if (headAlpha <= 0.01f) continue

                    val col = statusColors[t.id] ?: c.accent
                    val waits = t.status == ProjectTaskStatus.WaitingOnYou
                    val working = t.status == ProjectTaskStatus.Working && t.running

                    // Wait dashed tail
                    if (waits) {
                        val tailStart = (b.head + m.headRadius + 2.5f) * dp
                        val tailEnd = (layout.axis.x1 - 7.5f) * dp
                        if (tailEnd - tailStart >= 2.5f * dp) {
                            val pat = if ((tailEnd - tailStart) < 11f * dp) floatArrayOf(2.0f * dp, 2.5f * dp) else floatArrayOf(3.0f * dp, 3.5f * dp)
                            drawLine(
                                color = col.copy(alpha = 0.95f * headAlpha),
                                start = Offset(tailStart, y),
                                end = Offset(tailEnd, y),
                                strokeWidth = 1.5f * dp,
                                cap = StrokeCap.Round,
                                pathEffect = PathEffect.dashPathEffect(pat),
                            )
                        }
                    }

                    // Head circle + breathing ring
                    val at = Offset(b.head * dp, y)
                    val r = m.headRadius * dp
                    val breath = if (shouldBreathe && working) {
                        val secs = (drawNowMs % 86_400_000L) / 1000.0
                        (0.86 + 0.14 * (0.5 + 0.5 * sin(secs * 2.4 + b.lane * 0.9))).toFloat()
                    } else 1f
                    val strength = ((if (selected) 1.0 else ProjectGraphStops.workStrength(t.status, false)).toFloat() * breath).coerceIn(0f, 1f)
                    drawCircle(color = cardSurface.copy(alpha = headAlpha), radius = r, center = at)
                    if (waits) {
                        drawCircle(color = col.copy(alpha = (if (dark) 0.20f else 0.14f) * headAlpha), radius = r, center = at)
                    }
                    val rw = (if (waits || selected) 1.85f else 1.4f) * dp
                    val dashEffect = if (t.handoff != null) PathEffect.dashPathEffect(floatArrayOf(2.5f * dp, 2f * dp)) else null
                    drawCircle(
                        color = col.copy(alpha = strength * headAlpha),
                        radius = r - rw / 2f,
                        center = at,
                        style = Stroke(width = rw, pathEffect = dashEffect),
                    )
                }

                // 5. Collision-free clock ticks along the bottom
                val top = trunkY + 3f * dp
                val usedSpans = mutableListOf<ClosedFloatingPointRange<Float>>()
                for (tick in layout.ticks.sortedBy { it.priority }) {
                    val isNow = tick.kind == DispatchGraphLayout.Tick.Kind.Now
                    val labelText = when (val k = tick.kind) {
                        DispatchGraphLayout.Tick.Kind.Now -> nowLabel
                        DispatchGraphLayout.Tick.Kind.Earlier -> earlierLabel
                        is DispatchGraphLayout.Tick.Kind.Clock -> timeFmt.format(Date(k.ms.toLong()))
                    }
                    val measured = textMeasurer.measure(labelText, style = if (isNow) tickNowStyle else tickOtherStyle)
                    val w = measured.size.width.toFloat()
                    val tx = tick.x * dp
                    val minX = when {
                        isNow -> tx - w
                        tick.x <= layout.axis.x0 + 4f -> tx
                        else -> tx - w / 2f
                    }
                    if (minX < 0f) continue
                    val span = (minX - 3f * dp)..(minX + w + 3f * dp)
                    if (usedSpans.any { it.start <= span.endInclusive && span.start <= it.endInclusive }) continue
                    usedSpans += span
                    if (tick.kind != DispatchGraphLayout.Tick.Kind.Earlier) {
                        drawLine(
                            color = c.textTertiary.copy(alpha = 0.45f),
                            start = Offset(tx, top),
                            end = Offset(tx, top + 3f * dp),
                            strokeWidth = 0.9f * dp,
                        )
                    }
                    drawText(
                        measured,
                        color = if (isNow) c.textSecondary else c.textTertiary,
                        topLeft = Offset(minX, top + 5f * dp),
                    )
                }
            }

            // Lightweight head icons + wait/review badges placed in graphicsLayer (no recomposition during frames).
            for (b in layout.branches.asReversed()) {
                val t = cache.tasks[b.id] ?: continue
                val dimmed = focusedId != null && focusedId != b.id
                val dp = density.density
                Box(
                    Modifier
                        .size(10.dp)
                        .graphicsLayer {
                            val drawNowMs = if (isTransitioning) animClockMs.longValue else bucketClockMs
                            val yPx = events.animatedY(b, drawNowMs, isTransitioning, reduced) * dp
                            val grown = events.easeProgress(events.grown[b.id], drawNowMs, ProjectGraphEvents.DRAW_TIME_MS, isTransitioning, reduced)
                            alpha = (grown * 2.5f - 1.5f).coerceIn(0f, 1f) * (if (dimmed) 0.50f else 1.0f)
                            translationX = b.head * dp - size.width / 2f
                            translationY = yPx - size.height / 2f
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    AgentIcon(agent = t.agent, size = 8.5.dp)
                }

                if (t.status == ProjectTaskStatus.WaitingOnYou) {
                    val reason = t.wait?.reason
                    val icon = projectStatusIcon(t.status, reason)
                    val tint = projectStatusColor(t.status, reason)
                    Box(
                        Modifier
                            .size(11.dp)
                            .graphicsLayer {
                                val drawNowMs = if (isTransitioning) animClockMs.longValue else bucketClockMs
                                val yPx = events.animatedY(b, drawNowMs, isTransitioning, reduced) * dp
                                val grown = events.easeProgress(events.grown[b.id], drawNowMs, ProjectGraphEvents.DRAW_TIME_MS, isTransitioning, reduced)
                                alpha = (grown * 2.5f - 1.5f).coerceIn(0f, 1f) * (if (dimmed) 0.50f else 1.0f)
                                translationX = layout.axis.x1 * dp - size.width / 2f
                                translationY = yPx - size.height / 2f
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(icon, null, Modifier.size(9.5.dp), tint = tint)
                    }
                } else if (t.status == ProjectTaskStatus.ReadyForReview &&
                    layout.axis.x1 - (b.head + layout.metrics.headRadius) >= 13f
                ) {
                    Box(
                        Modifier
                            .size(11.dp)
                            .graphicsLayer {
                                val drawNowMs = if (isTransitioning) animClockMs.longValue else bucketClockMs
                                val yPx = events.animatedY(b, drawNowMs, isTransitioning, reduced) * dp
                                val grown = events.easeProgress(events.grown[b.id], drawNowMs, ProjectGraphEvents.DRAW_TIME_MS, isTransitioning, reduced)
                                alpha = (grown * 2.5f - 1.5f).coerceIn(0f, 1f) * (if (dimmed) 0.50f else 1.0f)
                                translationX = (b.head + layout.metrics.headRadius + 6.5f) * dp - size.width / 2f
                                translationY = yPx - size.height / 2f
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.Outlined.CheckCircle, null, Modifier.size(9.5.dp), tint = c.success.copy(alpha = 0.75f))
                    }
                }
            }
        }
    }
}
