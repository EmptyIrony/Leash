package dev.leash.personal.desktop.projects

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.VerticalScrollbar
import androidx.compose.foundation.rememberScrollbarAdapter
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Assessment
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectReportHead
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.rep_empty_body
import dev.leash.personal.desktop.res.rep_empty_title
import dev.leash.personal.desktop.res.rep_not_opened
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import org.jetbrains.compose.resources.stringResource

/** Every report of a project, newest first (ios ProjectReportsList); one opens as a page over the workspace. */
@Composable
internal fun ProjectReportsPane(project: Project, drafts: ProjectDrafts) {
    if (project.reports.isEmpty()) return NoReports()
    val now = rememberProjectClockMs(intervalMs = 60_000L)
    val list = drafts.reportsList
    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.fillMaxSize(), list, contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp), horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            items(project.reports, key = { it.id }) { head ->
                ProjectReportCard(head, projectTintColor(project.tint), unseen = head.id !in drafts.seenReports, now, Modifier.widthIn(max = ReportMetrics.pageWidth)) { drafts.openReportId = head.id }
            }
        }
        VerticalScrollbar(rememberScrollbarAdapter(list), Modifier.align(Alignment.CenterEnd).fillMaxHeight().padding(vertical = 4.dp, horizontal = 2.dp))
    }
}

/** A report in a list (ios ProjectReportCard): its title and what it comes to, with a dot until it was opened on this device. */
@Composable
private fun ProjectReportCard(head: ProjectReportHead, tint: Color, unseen: Boolean, nowMs: Long, modifier: Modifier, onOpen: () -> Unit) {
    val c = Leash.colors
    Row(
        modifier.pressable(scale = PressScale.Row, onClick = onOpen).projectCardSurface(padding = 0.dp).deskHover(DeskRadius.card).padding(12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        ProjectReportTile(tint)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(head.title, Modifier.weight(1f, fill = false), c.textPrimary, style = DeskType.trayTitle, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (unseen) {
                    val says = stringResource(Res.string.rep_not_opened)
                    Box(Modifier.padding(top = 5.dp).size(8.dp).background(c.accent, CircleShape).semantics { contentDescription = says })
                }
            }
            if (head.headline.isNotEmpty()) {
                Text(head.headline, style = DeskType.trayBody, color = c.textSecondary, maxLines = 3, overflow = TextOverflow.Ellipsis)
            }
            Text(projectRelativeAgeText(head.at, nowMs), style = DeskType.meta, color = c.textTertiary, maxLines = 1)
        }
        Icon(LeashIcons.chevronRight, null, Modifier.padding(top = 2.dp).size(16.dp), tint = c.textTertiary)
    }
}

/** The report's mark on its project's tint. */
@Composable
private fun ProjectReportTile(tint: Color, size: Dp = 32.dp) {
    Box(Modifier.size(size).background(tint.copy(alpha = 0.16f), ContinuousShape(size * 0.28f)), contentAlignment = Alignment.Center) {
        Icon(Icons.Rounded.Assessment, null, Modifier.size(size * 0.58f), tint = tint)
    }
}

@Composable
private fun NoReports() {
    val c = Leash.colors
    Box(Modifier.fillMaxSize().padding(20.dp), contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 300.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(Icons.Rounded.Assessment, null, Modifier.size(28.dp), tint = c.textTertiary)
            Text(stringResource(Res.string.rep_empty_title), style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary)
            Text(stringResource(Res.string.rep_empty_body), style = DeskType.trayDetail, color = c.textSecondary, textAlign = TextAlign.Center)
        }
    }
}
