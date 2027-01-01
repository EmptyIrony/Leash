package dev.leash.personal.desktop.projects

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalContext
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.currentCompositionLocalContext
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_copied
import dev.leash.personal.desktop.res.proj_files_count
import dev.leash.personal.desktop.res.proj_graph_more
import dev.leash.personal.desktop.res.rep_commits
import dev.leash.personal.desktop.res.rep_copy_failed
import dev.leash.personal.desktop.res.rep_copy_image
import dev.leash.personal.desktop.res.rep_copy_markdown
import dev.leash.personal.desktop.res.rep_image_saved
import dev.leash.personal.desktop.res.rep_save_failed
import dev.leash.personal.desktop.res.rep_save_image
import dev.leash.personal.desktop.res.rep_share
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.desktop.usage.ImageSelection
import dev.leash.personal.ui.chat.durationText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.projects.ProjectLanesLayout
import dev.leash.personal.ui.projects.projectReportMarkdown
import java.awt.FileDialog
import java.awt.Frame
import java.awt.Toolkit
import java.awt.image.BufferedImage
import java.io.ByteArrayInputStream
import java.io.File
import javax.imageio.ImageIO
import kotlin.math.max
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource
import org.jetbrains.skia.EncodedImageFormat

/**
 * What can be taken out of a report (ios ProjectReportMenu), in the toolbar of its page: the picture on the clipboard or as a
 * file, and the coordinator's words. Off until the report is there.
 */
@Composable
internal fun ProjectReportMenuButton(report: ProjectReport?, project: Project) {
    val shell = LocalDesktopShell.current
    val locals = currentCompositionLocalContext
    var open by remember { mutableStateOf(false) }
    val copied = stringResource(Res.string.proj_copied)
    val copyFailed = stringResource(Res.string.rep_copy_failed)
    val saved = stringResource(Res.string.rep_image_saved)
    val saveFailed = stringResource(Res.string.rep_save_failed)
    val saveTitle = stringResource(Res.string.rep_save_image)

    fun picture(): ByteArray? = report?.let { r -> runCatching { reportPicture(locals, r, project.name, project.tint) }.getOrNull() }

    fun copyImage() {
        val ok = picture()?.let { bytes -> runCatching { Toolkit.getDefaultToolkit().systemClipboard.setContents(ImageSelection(opaque(bytes)), null) }.isSuccess } == true
        if (ok) DesktopToasts.show(copied, LeashIcons.copy, ToastTint.Success) else DesktopToasts.show(copyFailed, LeashIcons.warning, ToastTint.Danger)
    }

    fun saveImage(r: ProjectReport) {
        val bytes = picture() ?: return DesktopToasts.show(saveFailed, LeashIcons.warning, ToastTint.Danger)
        val dialog = FileDialog(null as Frame?, saveTitle.removeSuffix("…"), FileDialog.SAVE).apply {
            file = "leash-report-${reportFileStamp(r.head.at)}.png"
            isVisible = true
        }
        val dir = dialog.directory ?: return
        val name = dialog.file ?: return
        runCatching { File(dir, if (name.endsWith(".png", ignoreCase = true)) name else "$name.png").writeBytes(bytes) }
            .onSuccess { DesktopToasts.show(saved, LeashIcons.saveFile, ToastTint.Success) }
            .onFailure { DesktopToasts.show(it.message ?: saveFailed, LeashIcons.warning, ToastTint.Danger) }
    }

    Box {
        ToolbarIconButton(LeashIcons.share, stringResource(Res.string.rep_share), enabled = report != null) { open = true }
        LeashMenu(open && report != null, { open = false }) {
            if (report != null) {
                LeashMenuItem(stringResource(Res.string.rep_copy_image), { open = false; copyImage() }, icon = LeashIcons.photo)
                LeashMenuItem(stringResource(Res.string.rep_copy_markdown), { open = false; copyTextWithToast(shell, projectReportMarkdown(report)) }, icon = LeashIcons.copy)
                LeashMenuDivider()
                LeashMenuItem(saveTitle, { open = false; saveImage(report) }, icon = LeashIcons.saveFile)
            }
        }
    }
}

/** The clipboard's pictures have no transparency on Windows. */
private fun opaque(png: ByteArray): BufferedImage {
    val from = ImageIO.read(ByteArrayInputStream(png))
    return BufferedImage(from.width, from.height, BufferedImage.TYPE_INT_RGB).apply {
        createGraphics().run {
            drawImage(from, 0, 0, null)
            dispose()
        }
    }
}

private const val PICTURE_SCALE = 2f
private val CardWidth = 390.dp

/** The share card at 2x, drawn off-screen when somebody takes it, as PNG bytes. [locals] are the window's: its resources. */
internal fun reportPicture(locals: CompositionLocalContext, report: ProjectReport, name: String, tint: ProjectTint): ByteArray? {
    val width = (CardWidth.value * PICTURE_SCALE).toInt()
    var cardHeight = 0

    fun <T> draw(height: Int, use: (ImageComposeScene) -> T): T {
        val scene = ImageComposeScene(width, height, Density(PICTURE_SCALE)) {
            CompositionLocalProvider(locals) {
                CompositionLocalProvider(LocalDensity provides Density(PICTURE_SCALE), LocalReduceMotion provides true) {
                    DesktopTheme(dark = true) {
                        Box(Modifier.wrapContentHeight(Alignment.Top, unbounded = true).onSizeChanged { cardHeight = it.height }) { ProjectReportShareCard(report, name, tint) }
                    }
                }
            }
        }
        return try {
            use(scene)
        } finally {
            scene.close()
        }
    }
    draw(16) { it.render() }   // how tall it gets
    return draw(max(1, cardHeight)) { it.render().encodeToData(EncodedImageFormat.PNG)?.bytes }
}

private val Ink = Color.White.copy(alpha = 0.95f)
private val Soft = Color.White.copy(alpha = 0.68f)
private val Faint = Color.White.copy(alpha = 0.46f)
private const val CARD_LANES = 12
private const val CARD_METRICS = 6

/**
 * A report as a picture to send (ios ProjectReportShareCard): always dark, on the Debrief card's obsidian surface, without
 * the long text. Never on screen.
 */
@Composable
private fun ProjectReportShareCard(report: ProjectReport, name: String, tint: ProjectTint) {
    val color = projectTintColor(tint)
    val layout = remember(report) { ProjectLanesLayout(report.lanes, report.head.at) }
    val still = remember { ReportEntrance(still = true) }
    Column(
        Modifier.width(CardWidth).obsidian(color).border(1.dp, Color.White.copy(alpha = 0.10f)).padding(22.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            Box(Modifier.size(6.dp).background(color, CircleShape))
            Text("LEASH // PROJECT REPORT", style = DeskType.of(10f, FontWeight.Bold, mono = true).copy(letterSpacing = 1.4.sp), color = Ink, maxLines = 1)
            Spacer(Modifier.weight(1f))
            Text(reportDay(report.head.at), style = DeskType.of(10f, FontWeight.Medium, mono = true), color = Soft, maxLines = 1)
        }
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                ProjectTintBadge(tint, name, 20.dp)
                Text(name, style = DeskType.of(13f, FontWeight.Medium), color = Soft, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text(report.head.title, style = DeskType.of(22f, FontWeight.Bold), color = Ink, maxLines = 3, overflow = TextOverflow.Ellipsis)
            if (report.head.headline.isNotEmpty()) Text(report.head.headline, style = DeskType.of(15f), color = Soft, maxLines = 4, overflow = TextOverflow.Ellipsis)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
            ProjectStatusRing(report.counts, 92.dp)
            ProjectStatusLegend(report.counts, DeskType.trayDetail)
        }
        if (report.metrics.isNotEmpty()) ProjectMetricGrid(report.metrics.take(CARD_METRICS), columns = 2, CardWidth - 44.dp, still)
        if (layout.lanes.isNotEmpty()) CardLanes(layout, color)
        Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.12f)))
        Text(cardLine(report), style = DeskType.of(11f, mono = true), color = Soft)
        Text("LEASH", Modifier.fillMaxWidth(), Faint, style = DeskType.of(10f, FontWeight.Bold, mono = true).copy(letterSpacing = 2.4.sp), textAlign = TextAlign.Center)
    }
}

private fun Modifier.obsidian(tint: Color): Modifier = drawBehind {
    drawRect(Brush.linearGradient(listOf(Color(0.085f, 0.098f, 0.145f), Color(0.055f, 0.063f, 0.095f), Color(0.035f, 0.041f, 0.064f)), Offset.Zero, Offset(size.width, size.height)))
    drawRect(Brush.radialGradient(listOf(tint.copy(alpha = 0.26f), tint.copy(alpha = 0f)), Offset(size.width, 0f), 320.dp.toPx()))
    val step = 14.dp.toPx()
    val dot = 0.6.dp.toPx()
    var y = 10.dp.toPx() + dot
    while (y < size.height) {
        var x = 10.dp.toPx() + dot
        while (x < size.width) {
            drawCircle(Color.White.copy(alpha = 0.032f), dot, Offset(x, y))
            x += step
        }
        y += step
    }
}

@Composable
private fun CardLanes(layout: ProjectLanesLayout, tint: Color) {
    Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
        layout.lanes.take(CARD_LANES).forEachIndexed { row, lane ->
            val status = reportStatusColor(lane.status)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                AgentIcon(lane.agent, 11.dp)
                Text(lane.title, Modifier.width(112.dp), Soft, style = DeskType.of(11f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Canvas(Modifier.weight(1f).height(12.dp)) {
                    val room = size.width - 10.dp.toPx()
                    fun x(at: Long) = room * ((at - layout.start).toDouble() / (layout.end - layout.start)).toFloat()
                    val mid = size.height / 2
                    val thick = 8.dp.toPx()
                    drawRect(Color.White.copy(alpha = 0.08f), Offset(0f, mid - 0.5.dp.toPx()), Size(size.width, 1.dp.toPx()))
                    var last = 0f
                    for (bar in layout.bars) if (bar.row == row) {
                        val from = x(bar.start)
                        val long = max(2.dp.toPx(), x(bar.end) - from)
                        drawRoundRect(tint.copy(alpha = 0.85f), Offset(from, mid - thick / 2), Size(long, thick), CornerRadius(2.5.dp.toPx()))
                        last = max(last, from + long)
                    }
                    drawCircle(status, thick / 2, Offset(last - 1.dp.toPx() + thick / 2, mid))
                }
            }
        }
        val more = layout.lanes.size - CARD_LANES
        if (more > 0) Text(stringResource(Res.string.proj_graph_more, more), style = DeskType.of(11f), color = Faint)
    }
}

/** "12 files · +340 −25 · 3 commits · ✓ 8 ✗ 1 · 59 min". */
@Composable
private fun cardLine(report: ProjectReport): String {
    val s = report.stats
    return listOfNotNull(
        pluralStringResource(Res.plurals.proj_files_count, s.files.toInt(), s.files.toInt()),
        "+${s.adds} −${s.dels}",
        pluralStringResource(Res.plurals.rep_commits, s.commits.toInt(), s.commits.toInt()),
        if (s.checksPassed + s.checksFailed > 0) "✓ ${s.checksPassed} ✗ ${s.checksFailed}" else null,
        durationText(s.activeMs / 1000.0),
    ).joinToString(" · ")
}
