package dev.leash.personal.desktop.screens

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.currentCompositionLocalContext
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toComposeImageBitmap
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.projects.ProjectFileDemo
import dev.leash.personal.desktop.projects.ProjectSideTab
import dev.leash.personal.desktop.projects.ReportSamples
import dev.leash.personal.desktop.projects.reportPicture
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.awaitCancellation
import org.jetbrains.skia.Image as SkiaImage

/** A project's reports: the page at its sizes and with little or much in it, the list, and the picture to send. */
internal object ReportScreens {
    fun demo(scope: CoroutineScope, read: suspend (ProjectReport) -> ProjectReport = { it }): DesktopShell {
        val demo = ProjectFileDemo(scope, reports = ReportSamples.all, name = "星图笔记").apply { readReport = read }
        return DesktopShell(demo.model(scope), scope, coldIgnition = false)
    }

    private fun page(name: String, report: ProjectReport = ReportSamples.full, size: IntSize = IntSize(1100, 860), scale: Float = 1f, read: suspend (ProjectReport) -> ProjectReport = { it }) =
        ScreenSpec(name, size = size, scale = scale, waitMs = 1_600, shell = { demo(it, read) }, prepare = {
            it.navigation.openProject("p1")
            it.projectDrafts("p1").openReportId = report.head.id
        })

    val all = listOf(
        page("report-page"),
        // the whole of it, at the usual width, at the window's least, and on a wide screen
        page("report-whole", size = IntSize(1100, 2160)),
        page("report-narrow", size = IntSize(760, 2500)),
        page("report-wide", size = IntSize(2560, 1400)),
        page("report-150", size = IntSize(1100, 860), scale = 1.5f),
        page("report-200", size = IntSize(760, 860), scale = 2f),
        page("report-mixed", ReportSamples.mixed, IntSize(1100, 1700)),
        page("report-plain", ReportSamples.plain),
        page("report-one", ReportSamples.one, IntSize(1100, 1300)),
        page("report-many", ReportSamples.many, IntSize(1100, 1700)),
        page("report-loading") { awaitCancellation() },
        page("report-error") { error("The report could not be read") },
        ScreenSpec("report-list", shell = { demo(it) }, waitMs = 600, prepare = {
            it.navigation.openProject("p1")
            it.projectDrafts("p1").apply {
                tab = ProjectSideTab.Reports
                seenReports.mark(ReportSamples.mixed.head.id)
            }
        }),
        ScreenSpec("report-picture", size = IntSize(390, 1000), scale = 2f) { Picture() },
    )

    @Composable
    private fun Picture() {
        val locals = currentCompositionLocalContext
        val image = remember { SkiaImage.makeFromEncoded(reportPicture(locals, ReportSamples.full, "星图笔记", ProjectTint.Indigo)!!) }
        Box { Image(image.toComposeImageBitmap(), null, Modifier.size((image.width / 2).dp, (image.height / 2).dp)) }
    }
}
