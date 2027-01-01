package dev.leash.personal.desktop.projects

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Error
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectMetric
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectReportHead
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTone
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_count_review
import dev.leash.personal.desktop.res.proj_count_waiting
import dev.leash.personal.desktop.res.proj_count_working
import dev.leash.personal.desktop.res.rep_done
import dev.leash.personal.desktop.res.rep_done_of
import dev.leash.personal.desktop.res.rep_list_separator
import dev.leash.personal.desktop.res.rep_title
import dev.leash.personal.desktop.res.rep_tone_attention
import dev.leash.personal.desktop.res.rep_tone_bad
import dev.leash.personal.desktop.res.rep_tone_good
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.projects.countOf
import dev.leash.personal.ui.projects.projectRingArcs
import dev.leash.personal.ui.projects.reportStatusOrder
import dev.leash.personal.ui.projects.total
import org.jetbrains.compose.resources.stringResource

/** In a report done is what was achieved, so it leads in green and review is its lighter step; on a board done steps back. */
@Composable
internal fun reportStatusColor(status: ProjectTaskStatus): Color = when (status) {
    ProjectTaskStatus.Done -> Leash.colors.success
    ProjectTaskStatus.ReadyForReview -> Leash.colors.success.copy(alpha = 0.45f)
    ProjectTaskStatus.Working, ProjectTaskStatus.WaitingOnYou -> projectStatusColor(status)
}

/**
 * The top of a report (ios ProjectReportHero): whose it is, what it comes to, how the tasks stand, and the coordinator's own
 * numbers. Without [report], which is on its way, a dashed ring and empty tiles.
 */
@Composable
internal fun ProjectReportHero(
    head: ProjectReportHead,
    name: String,
    tint: Color,
    badge: @Composable (Dp) -> Unit,
    report: ProjectReport?,
    width: Dp,
    wide: Boolean,
    entrance: ReportEntrance,
) {
    val c = Leash.colors
    val shape = ContinuousShape(ReportMetrics.radius)
    val reduced = LocalReduceMotion.current
    val arrived = entrance.progress(ReportStage.Hero, Motion.layout())
    Column(
        Modifier
            .fillMaxWidth()
            .graphicsLayer {
                alpha = arrived.value.coerceIn(0f, 1f)
                if (!reduced) translationY = -6.dp.toPx() * (1 - arrived.value)
            }
            .clip(shape)
            .background(c.bgRaised)
            .drawBehind {
                drawRect(Brush.radialGradient(listOf(tint.copy(alpha = 0.10f), tint.copy(alpha = 0f)), center = Offset(size.width, 0f), radius = 320.dp.toPx()))
            }
            .border(1.dp, c.hairline, shape)
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        if (wide) {
            Row(horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                HeroWords(head, name, badge, Modifier.weight(1f))
                HeroStanding(report?.counts, entrance)
            }
        } else {
            HeroWords(head, name, badge, Modifier.fillMaxWidth())
            HeroStanding(report?.counts, entrance)
        }
        val columns = if (wide) 3 else 2
        if (report == null) {
            ProjectMetricGrid(List(3) { null }, columns, width - 40.dp, entrance)
        } else if (report.metrics.isNotEmpty()) {
            ProjectMetricGrid(report.metrics, minOf(columns, report.metrics.size), width - 40.dp, entrance)
        }
    }
}

@Composable
private fun HeroWords(head: ProjectReportHead, name: String, badge: @Composable (Dp) -> Unit, modifier: Modifier) {
    val c = Leash.colors
    SelectionContainer(modifier) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                if (name.isNotEmpty()) {
                    badge(20.dp)
                    Text(name, Modifier.weight(1f, fill = false), c.textPrimary, style = DeskType.meta.copy(fontWeight = FontWeight.Medium), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("·", color = c.textTertiary, style = DeskType.meta)
                }
                Text(stringResource(Res.string.rep_title), color = c.textSecondary, style = DeskType.meta, maxLines = 1)
                Text("·", color = c.textTertiary, style = DeskType.meta)
                Text(reportDayTime(head.at), color = c.textSecondary, style = DeskType.meta.tabular(), maxLines = 1)
            }
            Text(head.title, Modifier.semantics { heading() }, c.textPrimary, style = DeskType.of(22f, FontWeight.SemiBold), maxLines = 3, overflow = TextOverflow.Ellipsis)
            if (head.headline.isNotEmpty()) {
                Text(head.headline, color = c.textSecondary, style = DeskType.of(15.5f), maxLines = 4, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
private fun HeroStanding(counts: ProjectCounts?, entrance: ReportEntrance) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
        ProjectStatusRing(counts, drawn = entrance.progress(ReportStage.Ring, Motion.draw()), rolled = if (entrance.still) null else entrance.stage >= ReportStage.Ring)
        if (counts != null) ProjectStatusLegend(counts)
    }
}

// MARK: the ring

/**
 * How a project's tasks stand (ios ProjectStatusRing): one arc per status, swept to its length with [drawn], "done of total"
 * in the middle. [counts] null draws a dashed track. [rolled]: whether the number has rolled up from 0 yet; null: it does not.
 */
@Composable
internal fun ProjectStatusRing(counts: ProjectCounts?, size: Dp = 96.dp, drawn: State<Float> = remember { mutableFloatStateOf(1f) }, rolled: Boolean? = null) {
    val c = Leash.colors
    val line = size * 0.105f
    val arcs = remember(counts, size) { counts?.let { projectRingArcs(it, size.value.toDouble(), line.value.toDouble()) }.orEmpty() }
    val colors = reportStatusOrder.associateWith { reportStatusColor(it) }
    val says = counts?.let { ringText(it) }.orEmpty()
    Box(Modifier.size(size).clearAndSetSemantics { if (says.isNotEmpty()) contentDescription = says }, contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) {
            val stroke = line.toPx()
            val inset = stroke / 2
            val radius = (this.size.width - stroke) / 2
            if (counts == null) {
                drawCircle(c.textTertiary.copy(alpha = 0.4f), radius, style = Stroke(2.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 5.dp.toPx()))))
                return@Canvas
            }
            drawCircle(c.hairline, radius, style = Stroke(stroke))
            val p = drawn.value.coerceIn(0f, 1f)
            if (p > 0f) for (arc in arcs) {
                drawArc(
                    colors.getValue(arc.status), startAngle = (arc.from * 360 - 90).toFloat(), sweepAngle = ((arc.to - arc.from) * 360).toFloat() * p, useCenter = false,
                    topLeft = Offset(inset, inset), size = Size(radius * 2, radius * 2), alpha = p, style = Stroke(stroke, cap = StrokeCap.Round),
                )
            }
        }
        if (counts != null) {
            val room = size - line * 2 - 10.dp
            val text = "${counts.done}/${counts.total}"
            val style = fittedStyle(text, DeskType.of(size.value * 0.235f, FontWeight.Bold).tabular(), room, 0.6f)
            Column(Modifier.width(room), horizontalAlignment = Alignment.CenterHorizontally) {
                if (rolled == null) {
                    Text(text, style = style, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                } else {
                    // rolls about the middle, for as long as the arcs are swept
                    val slide = Motion.draw<IntOffset>()
                    val fade = Motion.draw<Float>()
                    AnimatedContent(
                        if (rolled) counts.done else 0, Modifier.fillMaxWidth(), contentAlignment = Alignment.Center, label = "ringCount",
                        transitionSpec = {
                            (slideInVertically(slide) { it / 2 } + fadeIn(fade)) togetherWith (slideOutVertically(slide) { -it / 2 } + fadeOut(fade)) using SizeTransform(clip = false)
                        },
                    ) { done -> Text("$done/${counts.total}", Modifier.fillMaxWidth(), style = style, color = c.textPrimary, textAlign = TextAlign.Center, maxLines = 1) }
                }
                Text(stringResource(Res.string.rep_done), style = DeskType.of(size.value * 0.12f, FontWeight.Medium), color = c.textSecondary, maxLines = 1)
            }
        }
    }
}

@Composable
private fun ringText(counts: ProjectCounts): String = listOfNotNull(
    stringResource(Res.string.rep_done_of, counts.done.toInt(), counts.total.toInt()),
    if (counts.review > 0) stringResource(Res.string.proj_count_review, counts.review.toInt()) else null,
    if (counts.working > 0) stringResource(Res.string.proj_count_working, counts.working.toInt()) else null,
    if (counts.waiting > 0) stringResource(Res.string.proj_count_waiting, counts.waiting.toInt()) else null,
).joinToString(stringResource(Res.string.rep_list_separator))

/** The ring's key: one row per status that has tasks. A screen reader hears it from the ring. */
@Composable
internal fun ProjectStatusLegend(counts: ProjectCounts, style: TextStyle = DeskType.meta) {
    val c = Leash.colors
    val present = reportStatusOrder.filter { counts.countOf(it) > 0 }
    val line = with(LocalDensity.current) { style.lineHeight.toDp() }
    Row(Modifier.clearAndSetSemantics { }, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
            for (s in present) Box(Modifier.size(8.dp, line), contentAlignment = Alignment.Center) { Box(Modifier.size(8.dp).background(reportStatusColor(s), CircleShape)) }
        }
        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
            for (s in present) Text(projectStatusVisual(s).label, style = style, color = c.textSecondary, maxLines = 1)
        }
        Column(verticalArrangement = Arrangement.spacedBy(5.dp), horizontalAlignment = Alignment.End) {
            for (s in present) Text(counts.countOf(s).toString(), style = style.copy(fontWeight = FontWeight.SemiBold).tabular(), color = c.textPrimary, maxLines = 1)
        }
    }
}

// MARK: the coordinator's numbers

/** Tiles of one height per row; an unfinished last row keeps its columns. A null metric is one on its way. */
@Composable
internal fun ProjectMetricGrid(metrics: List<ProjectMetric?>, columns: Int, width: Dp, entrance: ReportEntrance) {
    val tile = (width - 8.dp * (columns - 1)) / columns
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        metrics.chunked(columns).forEachIndexed { row, list ->
            Row(Modifier.fillMaxWidth().height(IntrinsicSize.Max), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                list.forEachIndexed { i, metric ->
                    val each = Modifier.weight(1f).fillMaxHeight()
                    if (metric == null) {
                        EmptyMetricTile(each)
                    } else {
                        val p = entrance.progress(ReportStage.Metrics, Motion.layout(), waitMs = if (Motion.reduced) 0 else 50L * minOf(row * columns + i, 8))
                        ProjectMetricTile(metric, tile, each.graphicsLayer {
                            alpha = p.value.coerceIn(0f, 1f)
                            scaleX = 0.9f + 0.1f * p.value
                            scaleY = scaleX
                        })
                    }
                }
                repeat(columns - list.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

@Composable
private fun ProjectMetricTile(metric: ProjectMetric, width: Dp, modifier: Modifier) {
    val c = Leash.colors
    val tone = when (metric.tone) {
        ProjectTone.Good -> Triple(Icons.Rounded.CheckCircle, c.success, stringResource(Res.string.rep_tone_good))
        ProjectTone.Attention -> Triple(Icons.Rounded.Error, c.attention, stringResource(Res.string.rep_tone_attention))
        ProjectTone.Bad -> Triple(Icons.Rounded.Cancel, c.danger, stringResource(Res.string.rep_tone_bad))
        ProjectTone.Neutral -> null
    }
    val room = width - 20.dp - if (tone != null) 21.dp else 0.dp
    Column(
        modifier.background(c.bgSunken, ContinuousShape(DeskRadius.row)).padding(10.dp).semantics(mergeDescendants = true) {},
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            tone?.let { (icon, color, says) -> Icon(icon, says, Modifier.size(16.dp), tint = color) }
            Text(
                metric.value, style = fittedStyle(metric.value, DeskType.of(18f, FontWeight.SemiBold).tabular(), room, 0.7f),
                color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        Text(metric.label, style = DeskType.meta, color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun EmptyMetricTile(modifier: Modifier) {
    val c = Leash.colors
    val bar = c.textTertiary.copy(alpha = 0.18f)
    Column(modifier.background(c.bgSunken, ContinuousShape(DeskRadius.row)).padding(10.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Box(Modifier.height(23.dp), contentAlignment = Alignment.CenterStart) { Box(Modifier.size(24.dp, 15.dp).background(bar, ContinuousShape(3.dp))) }
        Box(Modifier.height(15.dp), contentAlignment = Alignment.CenterStart) { Box(Modifier.size(64.dp, 9.dp).background(bar, ContinuousShape(3.dp))) }
    }
}

/**
 * [style], smaller by as much as [text] needs to fit [room] on one line, down to [least] of its size (SwiftUI's
 * `minimumScaleFactor`); what still does not fit ends in an ellipsis.
 */
@Composable
internal fun fittedStyle(text: String, style: TextStyle, room: Dp, least: Float): TextStyle {
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    return remember(measurer, density, text, style, room, least) {
        val needs = measurer.measure(text, style, maxLines = 1, softWrap = false).size.width + 1
        val has = with(density) { room.toPx() }
        if (needs <= has) style else style.copy(fontSize = style.fontSize * (has / needs).coerceAtLeast(least))
    }
}
