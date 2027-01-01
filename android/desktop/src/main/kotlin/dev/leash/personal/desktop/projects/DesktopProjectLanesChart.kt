package dev.leash.personal.desktop.projects

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import dev.leash.personal.core.protocol.ProjectLane
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_show_all_count
import dev.leash.personal.desktop.res.proj_turns_count
import dev.leash.personal.desktop.res.rep_agents_at_work
import dev.leash.personal.desktop.res.rep_at_work
import dev.leash.personal.desktop.res.rep_lanes_summary
import dev.leash.personal.desktop.res.rep_list_separator
import dev.leash.personal.desktop.res.rep_no_turns
import dev.leash.personal.desktop.res.rep_range
import dev.leash.personal.desktop.res.rep_timeline
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.FirstFit
import dev.leash.personal.ui.chat.durationText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.projects.ProjectLanesLayout
import dev.leash.personal.ui.projects.reportStatusOrder
import kotlin.math.roundToLong
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

private const val MOST_LANES = 12

/** Both plots end 7 dp before the edge: the mark of a lane that reaches the report's own time has room there. */
private val PlotInset = 7.dp
private val ActivityHeight = 44.dp
private val AxisHeight = 18.dp

/**
 * Who worked when (ios ProjectLanesChart): a step area of how many agents ran at once over one lane per task, on the same
 * time axis. Pointing at either chart names the tasks at work then. [drawn] wipes both in from the leading edge.
 */
@Composable
internal fun ProjectLanesChart(
    lanes: List<ProjectLane>,
    untilMs: Long,
    tint: Color,
    drawn: State<Float>,
    agentLabel: (String) -> String,
    opens: (String) -> Boolean,
    onOpenTask: (String) -> Unit,
) {
    val c = Leash.colors
    val layout = remember(lanes, untilMs) { ProjectLanesLayout(lanes, untilMs) }
    var all by remember { mutableStateOf(false) }
    val shown = if (all) layout.lanes.size else minOf(MOST_LANES, layout.lanes.size)
    val pointed = remember(layout) { mutableStateOf<Long?>(null) }
    val atWork by remember(layout) { derivedStateOf { pointed.value?.let { layout.rows(it).toSet() } } }
    // 1 for a row that is not at work at the time pointed at
    val dims = List(shown) { i -> key(i) { animateFloatAsState(if (atWork?.contains(i) == false) 1f else 0f, Motion.quick(), label = "laneDim") } }
    val rowsShown = animateFloatAsState(shown.toFloat(), Motion.disclose(), label = "lanesShown")
    val summary = pluralStringResource(Res.plurals.rep_lanes_summary, layout.lanes.size, layout.lanes.size, durationText(layout.activeMs / 1000.0))

    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val beside = maxWidth >= 520.dp
        val gutter = if (beside) min(180.dp, maxWidth * 0.3f) else 0.dp
        val row = if (beside) 28.dp else 40.dp
        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            LanesReadout(layout, pointed, summary)
            if (shown > 0) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        stringResource(Res.string.rep_agents_at_work), Modifier.padding(start = gutter), c.textSecondary,
                        style = DeskType.meta.copy(fontWeight = FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    Row(Modifier.fillMaxWidth().clearAndSetSemantics { }) {
                        if (beside) ActivityScale(layout.peak, Modifier.width(gutter).padding(end = 8.dp))
                        Box(Modifier.weight(1f).height(ActivityHeight)) {
                            ActivityPlot(layout, tint, pointed, Modifier.fillMaxSize().pointsAt(layout, pointed).wiped(drawn))
                            if (!beside) ActivityScale(layout.peak, Modifier)
                        }
                    }
                }
                val titles: @Composable (Modifier) -> Unit = { modifier ->
                    Column(modifier) {
                        for (i in 0 until shown) {
                            val lane = layout.lanes[i]
                            Box(
                                Modifier.fillMaxWidth().height(row).graphicsLayer { alpha = 1f - 0.55f * dims[i].value },
                                contentAlignment = if (beside) Alignment.CenterStart else Alignment.TopStart,
                            ) { LaneTitle(lane, laneText(lane, layout, agentLabel), if (opens(lane.taskId)) ({ onOpenTask(lane.taskId) }) else null) }
                        }
                    }
                }
                val height = row * rowsShown.value
                Row(Modifier.fillMaxWidth().height(height + AxisHeight)) {
                    if (beside) Box(Modifier.width(gutter).padding(end = 12.dp).height(height).clipToBounds(), contentAlignment = Alignment.TopStart) { titles(Modifier.tall(row * shown)) }
                    Box(Modifier.weight(1f).fillMaxHeight().pointsAt(layout, pointed)) {
                        val timeline = stringResource(Res.string.rep_timeline)
                        LanesPlot(
                            layout, shown, row, beside, tint, dims, pointed,
                            Modifier.fillMaxSize().semantics { contentDescription = timeline; stateDescription = summary }.wiped(drawn),
                        )
                        if (!beside) Box(Modifier.fillMaxWidth().height(height).clipToBounds(), contentAlignment = Alignment.TopStart) { titles(Modifier.tall(row * shown)) }
                    }
                }
                LaneLegend(reportStatusOrder.filter { s -> layout.lanes.any { it.status == s } }, Modifier.padding(start = gutter))
            }
            if (shown < layout.lanes.size) ReportShowAll(layout.lanes.size) { all = true }
            if (layout.idle.isNotEmpty()) {
                val names = layout.idle.joinToString(stringResource(Res.string.rep_list_separator)) { it.title }
                Text(stringResource(Res.string.rep_no_turns, names), style = DeskType.meta, color = c.textTertiary)
            }
        }
    }
}

/** At its own height from the top, whatever part of it there is room for. */
private fun Modifier.tall(height: Dp): Modifier = fillMaxWidth().wrapContentHeight(Alignment.Top, unbounded = true).height(height)

/** One line that keeps its height, so nothing moves under the pointer. */
@Composable
private fun LanesReadout(layout: ProjectLanesLayout, pointed: State<Long?>, summary: String) {
    val c = Leash.colors
    val style = DeskType.meta.tabular()
    Row(Modifier.fillMaxWidth().clearAndSetSemantics { }, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        val at = pointed.value
        if (at == null) {
            Text(summary, style = style, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        } else {
            val rows = layout.rows(at)
            Text(reportAxisTime(at, layout.spansDays), style = style.copy(fontWeight = FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
            Text(stringResource(Res.string.rep_at_work, rows.size), style = style, color = c.textSecondary, maxLines = 1)
            Text(
                rows.joinToString(stringResource(Res.string.rep_list_separator)) { layout.lanes[it].title }, Modifier.weight(1f),
                style = style, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun ActivityScale(peak: Int, modifier: Modifier) {
    val c = Leash.colors
    val style = DeskType.of(10.5f).tabular()
    Column(modifier.height(ActivityHeight), verticalArrangement = Arrangement.SpaceBetween, horizontalAlignment = Alignment.End) {
        Text(peak.toString(), style = style, color = c.textTertiary, maxLines = 1)
        Text("0", style = style, color = c.textTertiary, maxLines = 1)
    }
}

@Composable
private fun LaneTitle(lane: ProjectLane, says: String, onOpen: (() -> Unit)?) {
    DeskTooltip(lane.title) {
        Row(
            (if (onOpen != null) Modifier.pressable(scale = PressScale.Text, onClick = onOpen) else Modifier)
                .semantics(mergeDescendants = true) { contentDescription = says }
                .padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            AgentIcon(lane.agent, 12.dp)
            Text(lane.title, Modifier.clearAndSetSemantics { }, Leash.colors.textPrimary, style = DeskType.trayDetail, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun laneText(lane: ProjectLane, layout: ProjectLanesLayout, agentLabel: (String) -> String): String {
    val turns = lane.spans.size
    val from = reportAxisTime(lane.spans.firstOrNull()?.start ?: layout.start, layout.spansDays)
    val to = reportAxisTime(lane.spans.lastOrNull()?.end ?: layout.end, layout.spansDays)
    return listOf(
        lane.title, agentLabel(lane.agent), projectStatusVisual(lane.status).label,
        pluralStringResource(Res.plurals.proj_turns_count, turns, turns), stringResource(Res.string.rep_range, from, to),
    ).joinToString(stringResource(Res.string.rep_list_separator))
}

/** "Show All 20" under a list that was cut. */
@Composable
internal fun ReportShowAll(count: Int, onClick: () -> Unit) {
    Box(Modifier.pressable(scale = PressScale.Text, onClick = onClick).heightIn(min = ReportMetrics.target), contentAlignment = Alignment.CenterStart) {
        Text(stringResource(Res.string.proj_show_all_count, count), style = DeskType.meta.copy(fontWeight = FontWeight.SemiBold), color = Leash.colors.accent, maxLines = 1)
    }
}

// MARK: the two plots

/** Uncovers what is drawn from the leading edge, once (ios ProjectWipe). */
private fun Modifier.wiped(drawn: State<Float>): Modifier = drawWithContent {
    val p = drawn.value
    if (p >= 1f) {
        drawContent()
    } else if (p > 0f) {
        val over = 20.dp.toPx()
        clipRect(-over, -over, (size.width + 2 * over) * p - over, size.height + over) { this@drawWithContent.drawContent() }
    }
}

/** Keeps [pointed] the time under the pointer while it is over a plot. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun Modifier.pointsAt(layout: ProjectLanesLayout, pointed: MutableState<Long?>): Modifier {
    val inset = with(LocalDensity.current) { PlotInset.toPx() }
    fun timeAt(x: Float, width: Int): Long {
        val share = (x / (width - inset).coerceAtLeast(1f)).coerceIn(0f, 1f)
        return layout.start + ((layout.end - layout.start) * share.toDouble()).roundToLong()
    }
    return this
        .onPointerEvent(PointerEventType.Enter) { pointed.value = timeAt(it.changes.first().position.x, size.width) }
        .onPointerEvent(PointerEventType.Move) { pointed.value = timeAt(it.changes.first().position.x, size.width) }
        .onPointerEvent(PointerEventType.Exit) { pointed.value = null }
}

/** Where a time is on a plot, from its leading edge. */
private fun DrawScope.timeX(layout: ProjectLanesLayout, at: Long): Float =
    (size.width - PlotInset.toPx()) * ((at - layout.start).toDouble() / (layout.end - layout.start)).toFloat()

private fun DrawScope.timeRule(layout: ProjectLanesLayout, at: Long?, height: Float, color: Color) {
    if (at == null) return
    val x = timeX(layout, at)
    drawLine(color, Offset(x, 0f), Offset(x, height), 1.dp.toPx())
}

private fun DrawScope.dashes() = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 4.dp.toPx()))

@Composable
private fun ActivityPlot(layout: ProjectLanesLayout, tint: Color, pointed: State<Long?>, modifier: Modifier) {
    val rule = Leash.colors.textTertiary
    val grid = Desk.colors.hairline
    Canvas(modifier) {
        val right = size.width - PlotInset.toPx()
        val dashes = dashes()
        for (y in listOf(0f, size.height)) drawLine(grid, Offset(0f, y), Offset(right, y), 1.dp.toPx(), pathEffect = dashes)
        val line = Path()
        var y = size.height
        layout.steps.forEachIndexed { i, step ->
            val x = timeX(layout, step.at)
            val to = size.height * (1 - step.count.toFloat() / layout.peak)
            if (i == 0) line.moveTo(x, to) else { line.lineTo(x, y); line.lineTo(x, to) }
            y = to
        }
        val area = Path().apply {
            addPath(line)
            lineTo(right, size.height)
            lineTo(0f, size.height)
            close()
        }
        drawPath(area, tint.copy(alpha = 0.25f))
        drawPath(line, tint, style = Stroke(1.5.dp.toPx(), join = StrokeJoin.Round))
        timeRule(layout, pointed.value, size.height, rule)
    }
}

/** The lanes' bars and end marks over a few round times. A bar sits in the middle of its row, or at its foot under the title. */
@Composable
private fun LanesPlot(
    layout: ProjectLanesLayout,
    shown: Int,
    row: Dp,
    centred: Boolean,
    tint: Color,
    dims: List<State<Float>>,
    pointed: State<Long?>,
    modifier: Modifier,
) {
    val rule = Leash.colors.textTertiary
    val grid = Desk.colors.hairline
    val surface = Leash.colors.bgRaised
    val colors = reportStatusOrder.associateWith { laneMarkColor(it) }
    val measurer = rememberTextMeasurer()
    val labelStyle = DeskType.of(10.5f).tabular().copy(color = Leash.colors.textTertiary)
    val density = LocalDensity.current
    val ticks = remember(layout, density, labelStyle) {
        layout.ticks(offsetMs = ::zoneOffsetMs).map { it to measurer.measure(reportAxisTime(it, layout.spansDays), labelStyle, maxLines = 1, softWrap = false) }
    }
    Canvas(modifier) {
        val plot = size.height - AxisHeight.toPx()
        val dashes = dashes()
        var free = 0f
        for ((at, label) in ticks) {
            val x = timeX(layout, at)
            drawLine(grid, Offset(x, 0f), Offset(x, plot), 1.dp.toPx(), pathEffect = dashes)
            // a label begins at its line; one without room there is left out
            if (x >= free && x + label.size.width <= size.width) {
                drawText(label, topLeft = Offset(x, size.height - label.size.height))
                free = x + label.size.width + 8.dp.toPx()
            }
        }
        fun centre(i: Int) = row.toPx() * (i + if (centred) 0.5f else 1f) - if (centred) 0f else 9.dp.toPx()
        clipRect(left = -PlotInset.toPx(), right = size.width, top = 0f, bottom = plot) {
            for (bar in layout.bars) {
                if (bar.row >= shown) break
                val from = timeX(layout, bar.start)
                drawRoundRect(
                    tint.copy(alpha = 0.85f - 0.55f * dims[bar.row].value), Offset(from, centre(bar.row) - 5.dp.toPx()),
                    Size(timeX(layout, bar.end) - from, 10.dp.toPx()), CornerRadius(3.dp.toPx()),
                )
            }
            for (end in layout.ends) {
                if (end.row >= shown) break
                laneMark(end.status, colors.getValue(end.status), surface, Offset(timeX(layout, end.at), centre(end.row)), 9.dp.toPx(), 1f - 0.55f * dims[end.row].value)
            }
        }
        timeRule(layout, pointed.value, plot, rule)
    }
}

// MARK: how a lane ended

@Composable
private fun laneMarkColor(status: ProjectTaskStatus): Color =
    if (status == ProjectTaskStatus.Done || status == ProjectTaskStatus.ReadyForReview) Leash.colors.success else projectStatusColor(status)

/** A status as a shape and a colour, on a ring of [surface] so it stands off its bar (ios ProjectLaneMark). */
private fun DrawScope.laneMark(status: ProjectTaskStatus, color: Color, surface: Color, at: Offset, size: Float, alpha: Float = 1f) {
    drawCircle(surface, size / 2 + 2.dp.toPx(), at, alpha)
    when (status) {
        ProjectTaskStatus.Done -> drawCircle(color, size / 2, at, alpha)
        ProjectTaskStatus.ReadyForReview -> drawCircle(color, size / 2 - 1.dp.toPx(), at, alpha, Stroke(2.dp.toPx()))
        ProjectTaskStatus.Working -> {
            val side = size * 0.72f
            rotate(45f, at) { drawRect(color, at - Offset(side / 2, side / 2), Size(side, side), alpha) }
        }
        ProjectTaskStatus.WaitingOnYou -> {
            // rounded corners, by a stroke around a smaller triangle
            val soft = size * 0.18f
            val r = size / 2 - soft / 2
            val triangle = Path().apply {
                moveTo(at.x, at.y - r * 0.9f)
                lineTo(at.x + r, at.y + r * 0.85f)
                lineTo(at.x - r, at.y + r * 0.85f)
                close()
            }
            drawPath(triangle, color, alpha, Fill)
            drawPath(triangle, color, alpha, Stroke(soft, join = StrokeJoin.Round))
        }
    }
}

@Composable
private fun LaneLegend(statuses: List<ProjectTaskStatus>, modifier: Modifier) {
    FirstFit(3, modifier.clearAndSetSemantics { }) { variant, _ ->
        when (variant) {
            0 -> Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) { for (s in statuses) LegendItem(s) }
            1 -> Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                for (column in 0..1) Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    statuses.filterIndexed { i, _ -> i % 2 == column }.forEach { LegendItem(it) }
                }
            }
            else -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) { for (s in statuses) LegendItem(s) }
        }
    }
}

@Composable
private fun LegendItem(status: ProjectTaskStatus) {
    val c = Leash.colors
    val color = laneMarkColor(status)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Canvas(Modifier.size(12.dp)) { laneMark(status, color, c.bgRaised, center, 8.dp.toPx()) }
        Text(projectStatusVisual(status).label, style = DeskType.meta, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
