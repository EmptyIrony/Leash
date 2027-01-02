package dev.leash.personal.desktop.app

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.desktop.SettingsWindowSize
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.draw
import dev.leash.personal.desktop.projects.ReportSamples
import dev.leash.personal.desktop.screens.ProjectFileScreens
import dev.leash.personal.desktop.screens.ReportScreens
import dev.leash.personal.desktop.settings.SettingsTab
import dev.leash.personal.desktop.ui.DesktopTheme
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The top row as the pages really lay it out, on the demo bridge at the smallest window: nothing of a page lies under the
 * window's buttons, and there is room left to drag the window by.
 */
class TitleBarLayoutTest {
    private val pages: List<Pair<String, (DesktopShell) -> Unit>> = listOf(
        "home" to { it.navigation.select(null) },
        "chat" to { it.navigation.openConversation(it.model.state.value.sessions.first().id) },
        "chat with its panel" to {
            it.navigation.openConversation(it.model.state.value.sessions.first().id)
            it.navigation.showInspector = true
        },
        "split view" to {
            it.navigation.openConversation(it.model.state.value.sessions.first().id)
            it.navigation.openSplitView()
        },
        "team" to { it.navigation.openTeam() },
        "team thread" to { it.navigation.openThread("44") },
        "usage" to { it.navigation.openUsage() },
    )

    private fun run(shell: suspend (CoroutineScope) -> DesktopShell, check: suspend (DesktopShell) -> Unit) = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        try {
            check(shell(scope))
        } finally {
            scope.cancel()
        }
    }

    private suspend fun demo(scope: CoroutineScope): DesktopShell {
        val model = desktopModel(scope, InMemorySettingsStore(Settings(useDemo = true)))
        model.start()
        withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
        return DesktopShell(model, scope, coldIgnition = false)
    }

    private suspend fun regions(width: Int, height: Int, scale: Float, content: @androidx.compose.runtime.Composable () -> Unit): TitleBarRegions {
        val bar = TitleBar().apply { fused = true }
        val scene = ImageComposeScene((width * scale).roundToInt(), (height * scale).roundToInt(), Density(scale), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(false) { CompositionLocalProvider(LocalTitleBar provides bar) { content() } }
        }
        try {
            repeat(12) { scene.draw(it * 16_000_000L); yield() }
            return bar.regions
        } finally {
            scene.close()
        }
    }

    private fun TitleBarRegions.check(where: String, width: Int, buttonCount: Int) {
        assertEquals("$where: buttons", buttonCount, buttons.size)
        assertEquals("$where: close is in the corner", width, buttons.getValue(WindowButton.Close).right)
        assertEquals("$where: at the top edge", 0, buttons.values.minOf { it.top })
        val first = buttons.values.minOf { it.left }
        val row = buttons.values.first().bottom
        for (c in controls.filter { it.right > it.left && it.top < row }) assertTrue("$where: $c lies under the window's buttons (from $first)", c.right <= first)
        // somewhere in the row the window can be taken, for at least a pointer's width
        val client = PxRect(0, 0, width, 2000)
        val frame = WindowFrame(client, client, maximized = true, resizable = true)
        val y = row / 2
        val free = (0 until first).count { windowPartAt(it, y, frame, this) == WindowPart.Caption }
        assertTrue("$where: only $free px to drag by", free >= 40)
    }

    @Test fun noPageReachesUnderTheButtons() = run(::demo) { shell ->
        for (locale in listOf(Locale.US, Locale.SIMPLIFIED_CHINESE)) for (scale in listOf(1f, 1.25f, 1.5f, 2f)) for ((name, open) in pages) for (sidebar in listOf(true, false)) {
            Locale.setDefault(locale)
            shell.navigation.showInspector = false
            shell.sidebarWidth = DesktopShell.SIDEBAR_MAX
            open(shell)
            shell.sidebarHidden = !sidebar
            regions(760, 560, scale) { DesktopRoot(shell) }.check("$name, $locale, $scale, sidebar $sidebar", (760 * scale).roundToInt(), 3)
        }
    }

    @Test fun aReportsPageNeither() = run({ ReportScreens.demo(it) }) { shell ->
        shell.model.start()
        withTimeout(15_000) { shell.model.state.first { it.projectsBoard != null } }
        shell.navigation.openProject("p1")
        shell.projectDrafts("p1").openReportId = ReportSamples.full.head.id
        shell.sidebarWidth = DesktopShell.SIDEBAR_MAX
        for (locale in listOf(Locale.US, Locale.SIMPLIFIED_CHINESE)) for (scale in listOf(1f, 1.25f, 1.5f, 2f)) for (sidebar in listOf(true, false)) {
            Locale.setDefault(locale)
            shell.sidebarHidden = !sidebar
            val regions = regions(760, 560, scale) { DesktopRoot(shell) }
            regions.check("report, $locale, $scale, sidebar $sidebar", (760 * scale).roundToInt(), 3)
            assertTrue("back and the share menu take their clicks", regions.controls.size >= 2)
        }
    }

    @Test fun theProjectPageNeither() = run({ ProjectFileScreens.shell(it) }) { shell ->
        shell.model.start()
        withTimeout(15_000) { shell.model.state.first { it.projectsBoard != null } }
        for (scale in listOf(1f, 1.5f)) for (sidebar in listOf(true, false)) for (page in listOf("home", "project")) {
            if (page == "home") shell.navigation.select(DesktopNavigation.PROJECTS_TAG) else shell.navigation.openProject("p1")
            shell.sidebarWidth = DesktopShell.SIDEBAR_MAX
            shell.sidebarHidden = !sidebar
            regions(760, 560, scale) { DesktopRoot(shell) }.check("project $page, $scale, sidebar $sidebar", (760 * scale).roundToInt(), 3)
        }
    }

    @Test fun theSettingsTabsNeither() = run(::demo) { shell ->
        val w = SettingsWindowSize.width.value.toInt()
        for (locale in listOf(Locale.US, Locale.SIMPLIFIED_CHINESE)) for (scale in listOf(1f, 1.25f, 1.5f, 2f)) {
            Locale.setDefault(locale)
            regions(w, SettingsWindowSize.height.value.toInt(), scale) { DesktopSettingsRoot(shell, SettingsTab.General) }
                .check("settings, $locale, $scale", (w * scale).roundToInt(), 1)
        }
    }
}
