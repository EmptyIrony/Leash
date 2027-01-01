package dev.leash.personal.desktop.projects

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.VerticalScrollbar
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.rememberScrollbarAdapter
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.loadProjectReport
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.leavesReport
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_try_again
import dev.leash.personal.desktop.res.rep_title
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskButton
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToolbarItems
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.Spinner
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/** The page's measures (ios ProjectReportView on macOS). */
internal object ReportMetrics {
    val pageWidth = 760.dp
    val margin = 24.dp
    val sectionGap = 26.dp

    /** From this width on, the hero and the stats stand side by side. */
    val wideFrom = 600.dp

    /** A page-level card's corners, and the least height of a text button. */
    val radius = 14.dp
    val target = 28.dp
}

/**
 * A report as a page over its project's workspace (ios MacProjectReportPage, ProjectReportView): the hero, who worked when,
 * what it came to, what was made, and the coordinator's words. The first time it is opened on this device it makes an
 * entrance; a scroll or a click ends that at once.
 */
@Composable
internal fun DesktopProjectReportPage(project: Project, reportId: String, drafts: ProjectDrafts) {
    key(drafts, reportId) { ReportPage(project, reportId, drafts) }
}

@Composable
private fun ReportPage(project: Project, reportId: String, drafts: ProjectDrafts) {
    val shell = LocalDesktopShell.current
    val app = shell.model.state.collectAsState()
    val offline by remember { derivedStateOf { !app.value.isConnected } }
    val reduced = LocalReduceMotion.current
    val entrance = remember { ReportEntrance(still = reduced || reportId in drafts.seenReports) }
    val report = drafts.fullReports[reportId]
    val head = report?.head ?: project.reports.firstOrNull { it.id == reportId }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    val scroll = rememberScrollState()
    val scope = rememberCoroutineScope()
    val focus = remember { FocusRequester() }

    LaunchedEffect(attempt) {
        error = null
        entrance.begin()
        try {
            // a report never changes
            if (reportId !in drafts.fullReports) drafts.keepReport(reportId, shell.model.loadProjectReport(project.id, reportId))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            error = desktopErrorText(e)
            return@LaunchedEffect
        }
        entrance.play()
        drafts.seenReports.mark(reportId)
    }
    DisposableEffect(Unit) {
        onDispose { if (reportId in drafts.fullReports) drafts.seenReports.mark(reportId) }
    }
    LaunchedEffect(Unit) { focus.requestFocus() }

    fun settle() {
        if (!entrance.still && reportId in drafts.fullReports) {
            entrance.settle()
            drafts.seenReports.mark(reportId)
        }
    }

    DesktopToolbarItems(head?.title?.takeIf { it.isNotBlank() } ?: stringResource(Res.string.rep_title), project.name) {
        // read here: the toolbar is drawn elsewhere, and is to hear of the report's arrival by itself
        ProjectReportMenuButton(drafts.fullReports[reportId], project)
    }

    // the page takes the workspace's place at once, and comes up quickly
    val shown = remember { Animatable(if (reduced) 1f else 0f) }
    val quick = Motion.quick<Float>()
    LaunchedEffect(Unit) { shown.animateTo(1f, quick) }

    Box(
        Modifier
            .fillMaxSize()
            .background(Desk.colors.canvas)
            .focusRequester(focus)
            .onKeyEvent { e ->
                if (shell.leavesReport(e)) return@onKeyEvent true
                val by = e.scrolls(scroll) ?: return@onKeyEvent false
                settle()
                scope.launch { scroll.animateScrollBy(by) }
                true
            }
            .focusable()
            .pointerInput(entrance) {
                awaitPointerEventScope {
                    while (!entrance.still) {
                        val e = awaitPointerEvent(PointerEventPass.Initial)
                        if (e.type == PointerEventType.Press || e.type == PointerEventType.Scroll) settle()
                    }
                }
            },
    ) {
        Column(
            Modifier.fillMaxSize().graphicsLayer { alpha = shown.value }.verticalScroll(scroll),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            BoxWithConstraints(
                Modifier
                    .padding(start = ReportMetrics.margin, end = ReportMetrics.margin, top = 12.dp, bottom = 32.dp)
                    .widthIn(max = ReportMetrics.pageWidth)
                    .fillMaxWidth(),
            ) {
                val width = maxWidth
                val wide = width >= ReportMetrics.wideFrom
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(ReportMetrics.sectionGap)) {
                    if (head != null) ProjectReportHero(head, project.name, projectTintColor(project.tint), { size -> ProjectTintBadge(project.tint, project.name, size) }, report, width, wide, entrance)
                    if (report != null) {
                        ProjectReportSections(report, project, drafts, width, wide, entrance)
                    } else {
                        ReportMissing(error, offline, Modifier.padding(top = if (head == null) 40.dp else 0.dp)) { attempt++ }
                    }
                }
            }
        }
        VerticalScrollbar(
            rememberScrollbarAdapter(scroll),
            Modifier.align(Alignment.CenterEnd).fillMaxHeight().padding(vertical = 4.dp, horizontal = 2.dp),
        )
    }
    ProjectFileSheet(drafts)
}

/** The report is on its way, or did not come. */
@Composable
private fun ReportMissing(error: String?, offline: Boolean, modifier: Modifier, onRetry: () -> Unit) {
    val c = Leash.colors
    if (error == null) {
        Box(modifier.fillMaxWidth().heightIn(min = 60.dp), contentAlignment = Alignment.Center) { Spinner(size = 18.dp) }
        return
    }
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(LeashIcons.warning, null, Modifier.size(16.dp), tint = c.danger)
            Text(error, style = DeskType.trayBody, color = c.textPrimary)
        }
        DeskButton(stringResource(Res.string.proj_try_again), onRetry, enabled = !offline)
    }
}

/** How far a key moves the page, or null when it is not one that does. */
private fun KeyEvent.scrolls(scroll: ScrollState): Float? {
    if (type != KeyEventType.KeyDown || isCtrlPressed || isAltPressed || isShiftPressed || isMetaPressed) return null
    val page = scroll.viewportSize * 0.9f
    return when (key) {
        Key.PageDown, Key.Spacebar -> page
        Key.PageUp -> -page
        Key.DirectionDown -> scroll.viewportSize * 0.08f
        Key.DirectionUp -> -scroll.viewportSize * 0.08f
        Key.MoveHome -> -scroll.value.toFloat()
        Key.MoveEnd -> (scroll.maxValue - scroll.value).toFloat()
        else -> null
    }
}
