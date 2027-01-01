package dev.leash.personal.desktop.projects

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.platform.PlatformCalendar
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectOutput
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_files_count
import dev.leash.personal.desktop.res.proj_section_outputs
import dev.leash.personal.desktop.res.rep_active_time
import dev.leash.personal.desktop.res.rep_changes
import dev.leash.personal.desktop.res.rep_checks
import dev.leash.personal.desktop.res.rep_checks_line
import dev.leash.personal.desktop.res.rep_commits
import dev.leash.personal.desktop.res.rep_effort
import dev.leash.personal.desktop.res.rep_lines
import dev.leash.personal.desktop.res.rep_no_checks
import dev.leash.personal.desktop.res.rep_title
import dev.leash.personal.desktop.res.rep_tools
import dev.leash.personal.desktop.res.rep_turns
import dev.leash.personal.desktop.res.rep_who_worked
import dev.leash.personal.desktop.res.rep_written_by
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.chat.durationText
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.markdown.MarkdownView
import dev.leash.personal.ui.projects.reportOutputOrder
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

private const val MOST_OUTPUTS = 8

/** The widest the coordinator's text gets (ios Theme.readingWidth). */
private val ReadingWidth = 700.dp

/** A report under its hero (ios ProjectReportSections): lanes, stats, outputs, the coordinator's text, and who wrote it. */
@Composable
internal fun ColumnScope.ProjectReportSections(report: ProjectReport, project: Project, drafts: ProjectDrafts, width: Dp, wide: Boolean, entrance: ReportEntrance) {
    val c = Leash.colors
    val shell = LocalDesktopShell.current
    val app = shell.model.state.collectAsState()
    val labels by remember { derivedStateOf { app.value.agents } }
    val agentLabel = remember(labels) { { agent: String -> app.value.agentLabel(agent) } }

    if (report.lanes.isNotEmpty()) {
        ReportSection(stringResource(Res.string.rep_who_worked)) {
            Box(Modifier.projectCardSurface(padding = 16.dp, radius = ReportMetrics.radius)) {
                ProjectLanesChart(
                    report.lanes, report.head.at, projectTintColor(project.tint), entrance.progress(ReportStage.All, Motion.draw()), agentLabel,
                    opens = { id -> project.tasks.any { it.id == id } }, onOpenTask = { drafts.openTask(it) },
                )
            }
        }
    }
    ProjectStatsBand(report.stats, wide)
    if (report.outputs.isNotEmpty()) {
        ReportSection(stringResource(Res.string.proj_section_outputs)) { ReportOutputs(report.outputs, project, drafts) }
    }
    if (report.body.isNotEmpty()) {
        ReportSection(stringResource(Res.string.rep_title)) {
            ProjectFileLinks(drafts, project.agent, project.coordinator.sessionId) {
                SelectionContainer(Modifier.widthIn(max = ReadingWidth)) {
                    MarkdownView(report.body, onOpenFile = { drafts.file = ProjectFile(it, project.agent, project.coordinator.sessionId) }, modifier = Modifier.fillMaxWidth())
                }
            }
        }
    }
    Text(
        stringResource(Res.string.rep_written_by, agentLabel(project.agent), PlatformCalendar.abbreviatedDateTime(report.head.at)),
        style = DeskType.meta, color = c.textTertiary,
    )
}

/** A headed part of the page; the heading sits on the page itself. */
@Composable
private fun ReportSection(title: String, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(title, Modifier.semantics { heading() }, Leash.colors.textPrimary, style = DeskType.title3)
        content()
    }
}

// MARK: outputs

@Composable
private fun ReportOutputs(outputs: List<ProjectOutput>, project: Project, drafts: ProjectDrafts) {
    val sorted = remember(outputs) { reportOutputOrder.flatMap { kind -> outputs.filter { it.kind == kind } } }
    var all by remember { mutableStateOf(false) }
    val reduced = LocalReduceMotion.current

    @Composable
    fun rows(from: Int, to: Int) {
        for (i in from until to) {
            val output = sorted[i]
            if (i == 0 || sorted[i - 1].kind != output.kind) OutputKindTitle(outputKindTitle(output.kind), sorted.count { it.kind == output.kind })
            // a file is on the computer of the agent that made it
            val maker = project.tasks.firstOrNull { task -> task.outputs.any { it.id == output.id } }
            ProjectOutputRow(output, onOpenPath = { drafts.file = ProjectFile(it, maker?.agent ?: project.agent, maker?.sessionId) })
        }
    }

    Column(Modifier.projectCardSurface(padding = 12.dp, radius = ReportMetrics.radius)) {
        val first = minOf(MOST_OUTPUTS, sorted.size)
        rows(0, first)
        if (first < sorted.size) {
            AnimatedVisibility(all, enter = Motion.layoutEnter(reduced), exit = Motion.layoutExit(reduced)) { Column { rows(first, sorted.size) } }
            if (!all) ReportShowAll(sorted.size) { all = true }
        }
    }
}

@Composable
private fun OutputKindTitle(title: String, count: Int) {
    val c = Leash.colors
    val style = DeskType.meta.copy(fontWeight = FontWeight.SemiBold)
    Row(Modifier.padding(top = 8.dp, bottom = 2.dp).semantics(mergeDescendants = true) { heading() }, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(title, style = style, color = c.textSecondary)
        Text(count.toString(), style = style.tabular(), color = c.textTertiary)
    }
}

// MARK: stats

/**
 * What the work came to (ios ProjectStatsBand): lines changed, checks, effort. One surface in three columns, stacked when
 * narrow, so it reads as a line of the page.
 */
@Composable
private fun ProjectStatsBand(stats: ProjectStats, wide: Boolean) {
    val line = Leash.colors.hairline
    val parts = listOf<@Composable (Modifier) -> Unit>({ StatsChanges(stats, it) }, { StatsChecks(stats, it) }, { StatsEffort(stats, it) })
    if (wide) {
        Row(Modifier.projectCardSurface(padding = 16.dp).height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            parts.forEachIndexed { i, part ->
                if (i > 0) Box(Modifier.width(1.dp).fillMaxHeight().background(line))
                part(Modifier.weight(1f))
            }
        }
    } else {
        Column(Modifier.projectCardSurface(padding = 16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            parts.forEachIndexed { i, part ->
                if (i > 0) Box(Modifier.fillMaxWidth().height(1.dp).background(line))
                part(Modifier.fillMaxWidth())
            }
        }
    }
}

private val figures = DeskType.trayBody.tabular()

@Composable
private fun StatsColumn(title: String, modifier: Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(7.dp)) {
        Text(title, Modifier.semantics { heading() }, Leash.colors.textSecondary, style = DeskType.meta.copy(fontWeight = FontWeight.SemiBold))
        content()
    }
}

@Composable
private fun StatsChanges(stats: ProjectStats, modifier: Modifier) = StatsColumn(stringResource(Res.string.rep_changes), modifier) {
    val c = Leash.colors
    val files = pluralStringResource(Res.plurals.proj_files_count, stats.files.toInt(), stats.files.toInt())
    val commits = pluralStringResource(Res.plurals.rep_commits, stats.commits.toInt(), stats.commits.toInt())
    Text("$files · $commits", style = figures, color = c.textPrimary)
    if (stats.adds + stats.dels > 0) {
        val says = stringResource(Res.string.rep_lines, stats.adds.toInt(), stats.dels.toInt())
        Row(Modifier.clearAndSetSemantics { contentDescription = says }, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            StatsFigure(Icons.Rounded.Add, c.success, stats.adds)
            StatsFigure(Icons.Rounded.Remove, c.danger, stats.dels)
        }
        ShareBar(stats.adds, stats.dels)
    }
}

@Composable
private fun StatsChecks(stats: ProjectStats, modifier: Modifier) = StatsColumn(stringResource(Res.string.rep_checks), modifier) {
    val c = Leash.colors
    if (stats.checksPassed + stats.checksFailed == 0L) {
        Text(stringResource(Res.string.rep_no_checks), style = figures, color = c.textTertiary)
    } else {
        Text(stringResource(Res.string.rep_checks_line, stats.checksPassed.toInt(), stats.checksFailed.toInt()), style = figures, color = c.textPrimary)
        Row(Modifier.clearAndSetSemantics { }, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            StatsFigure(Icons.Rounded.Verified, c.success, stats.checksPassed)
            if (stats.checksFailed > 0) StatsFigure(Icons.Rounded.Cancel, c.danger, stats.checksFailed)
        }
        ShareBar(stats.checksPassed, stats.checksFailed)
    }
}

@Composable
private fun StatsEffort(stats: ProjectStats, modifier: Modifier) = StatsColumn(stringResource(Res.string.rep_effort), modifier) {
    StatsPair(stringResource(Res.string.rep_turns), stats.turns.toString())
    StatsPair(stringResource(Res.string.rep_tools), stats.tools.toString())
    StatsPair(stringResource(Res.string.rep_active_time), durationText(stats.activeMs / 1000.0))
}

@Composable
private fun StatsFigure(icon: ImageVector, tint: Color, value: Long) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        Icon(icon, null, Modifier.size(13.dp), tint = tint)
        Text(value.toString(), style = figures, color = Leash.colors.textSecondary, maxLines = 1)
    }
}

@Composable
private fun StatsPair(label: String, value: String) {
    val c = Leash.colors
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
        Text(label, style = figures, color = c.textSecondary, maxLines = 1)
        Spacer(Modifier.weight(1f).widthIn(min = 12.dp))
        Text(value, style = figures.copy(fontWeight = FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Two parts of a whole, 2 dp of surface between them; the smaller part stays visible. */
@Composable
private fun ShareBar(good: Long, bad: Long) {
    val c = Leash.colors
    Canvas(Modifier.fillMaxWidth().height(6.dp)) {
        val both = good > 0 && bad > 0
        val gap = if (both) 2.dp.toPx() else 0f
        val room = (size.width - gap).coerceAtLeast(0f)
        val share = room * (good.toDouble() / (good + bad).coerceAtLeast(1)).toFloat()
        val lead = if (both && room > size.height * 2) share.coerceIn(size.height, room - size.height) else share
        val round = CornerRadius(size.height / 2)
        if (good > 0) drawRoundRect(c.success, size = Size(lead, size.height), cornerRadius = round)
        if (bad > 0) drawRoundRect(c.danger, Offset(lead + gap, 0f), Size(room - lead, size.height), round)
    }
}
