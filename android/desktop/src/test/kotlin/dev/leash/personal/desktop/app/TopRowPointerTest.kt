package dev.leash.personal.desktop.app

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.desktop.chat.PointerScene
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.screens.ChatScreens
import dev.leash.personal.desktop.screens.ProjectFileScreens
import dev.leash.personal.desktop.ui.DesktopTheme
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The top row over the pages in the app's own root: what of it is the content's, and how it gets along with a selection dragged
 * in the page below it. Windows gives a press to the content only where [part] says Client; from there on the content has the
 * mouse (AWT captures it) until the button is up, wherever it goes.
 */
@OptIn(ExperimentalComposeUiApi::class)
class TopRowPointerTest {
    private class Window(shell: DesktopShell, val width: Int, height: Int) : PointerScene() {
        val bar = TitleBar().apply { fused = true }
        private val client = PxRect(0, 0, width, height)
        override val scene = ImageComposeScene(width, height, Density(1f), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(false) { CompositionLocalProvider(LocalTitleBar provides bar, LocalClipboard provides clipboard) { DesktopRoot(shell) } }
        }

        val menuOpen get() = scene.semanticsOwners.size > 1

        fun part(at: Offset) = windowPartAt(at.x.toInt(), at.y.toInt(), WindowFrame(client, client, maximized = true, resizable = true), bar.regions, menuOpen)

        /** What takes a click and lies, in part at least, in the top row: its name and that part. */
        fun clickable(): List<Pair<String, Rect>> {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            val row = Rect(0f, 0f, width.toFloat(), ROW)
            return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
                .filter { SemanticsActions.OnClick in it.config && it.boundsInWindow.width < width }
                .map { n -> n.config.joinToString { "${it.key.name}=${it.value}" }.take(160) to n.boundsInWindow.intersect(row) }
                .filter { (_, r) -> r.width > 1 && r.height > 1 }
        }

        /** The middle of the widest empty stretch of the top row, over the page and not over the sidebar. */
        fun emptySpot(from: Int): Offset {
            val y = ROW / 2
            var best = 0 to 0
            var start = from
            for (x in from..width) if (x == width || part(Offset(x.toFloat(), y)) != WindowPart.Caption) {
                if (x - start > best.second - best.first) best = start to x
                start = x + 1
            }
            assertTrue("no room to drag the window by", best.second - best.first >= 40)
            return Offset((best.first + best.second) / 2f, y)
        }
    }

    private fun run(make: (CoroutineScope) -> DesktopShell = ::demo, block: suspend (DesktopShell) -> Unit) = runBlocking(Dispatchers.Swing) {
        val was = Locale.getDefault()
        Locale.setDefault(Locale.US)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        try {
            val shell = make(scope)
            shell.model.start()
            withTimeout(15_000) { shell.model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
            block(shell)
        } finally {
            scope.cancel()
            Locale.setDefault(was)
        }
    }

    private fun demo(scope: CoroutineScope) = DesktopShell(desktopModel(scope, InMemorySettingsStore(Settings(useDemo = true))), scope, coldIgnition = false)

    private suspend fun window(shell: DesktopShell, width: Int = 1100, height: Int = 860, block: suspend Window.() -> Unit) {
        val w = Window(shell, width, height)
        try {
            w.frames(20)
            delay(100)
            w.frames(20)
            w.block()
        } finally {
            w.scene.close()
        }
    }

    private suspend fun DesktopShell.everyClickableKeepsItsClicks(pages: Map<String, suspend () -> Unit>) {
        for ((name, open) in pages) for (width in listOf(760, 1100)) for (hidden in listOf(false, true)) {
            navigation.showInspector = false
            navigation.showQuickSwitcher = false
            open()
            sidebarHidden = hidden
            window(this, width, 560) {
                val found = clickable()
                assertTrue("$name, $width: only $found", found.size > WindowButton.entries.size)
                for ((what, r) in found) for (at in listOf(r.center, r.topLeft + Offset(1f, 1f), r.bottomRight - Offset(1f, 1f))) {
                    val part = part(at)
                    assertTrue("$name, $width, sidebar hidden $hidden: a click at $at drags the window: $what", part == WindowPart.Client || part.button != null)
                }
            }
        }
    }

    @Test
    fun whatIsClickableInTheTopRowNeverDragsTheWindow() = run { shell ->
        val nav = shell.navigation
        shell.everyClickableKeepsItsClicks(
            mapOf(
                "home" to { nav.select(null) },
                "chat" to { ChatScreens.open(shell, "demo-refactor") },
                "chat with its panel" to { ChatScreens.changes(shell) },
                "split view" to { ChatScreens.split(shell) },
                "team" to { nav.openTeam() },
                "team schedules" to { nav.openTeam(TeamTab.Schedules) },
                "team thread" to { nav.openThread("44") },
                "usage" to { nav.openUsage() },
            ),
        )
    }

    @Test
    fun norOnTheProjectPages() = run({ ProjectFileScreens.shell(it) }) { shell ->
        withTimeout(15_000) { shell.model.state.first { it.projectsBoard != null } }
        shell.everyClickableKeepsItsClicks(
            mapOf("projects" to { shell.navigation.select(DesktopNavigation.PROJECTS_TAG) }, "project" to { shell.navigation.openProject("p1") }),
        )
    }

    /** A selection dragged from [from] up into the top row, over it and beyond the window, and back into the row. */
    private suspend fun Window.dragUpFrom(from: Offset, spot: Offset) {
        assertEquals("the press is the content's", WindowPart.Client, part(from))
        t += 1_000_000_000L
        press(from)
        moveTo(from, spot)
        moveTo(spot, Offset(spot.x, -60f))
        frames(200)   // the list scrolls to its start meanwhile
        moveTo(Offset(spot.x, -60f), spot)
        frames(20)
        release(spot)
    }

    @Test
    fun aSelectionGoesOnIntoTheTopRowAndNoneStartsThere() = run { shell ->
        ChatScreens.open(shell, "demo-refactor")
        window(shell, height = 560) {
            val first = "Refactor the parser so blank input is rejected"
            val spot = emptySpot(from = shell.sidebarWidth.toInt() + 10)
            val owners = scene.semanticsOwners.size
            val word = "tests pass"   // the answer's last line, and the conversation is at its end
            dragUpFrom(end(word), spot)
            val copied = copy()
            assertTrue("$copied", copied != null && copied.startsWith(first) && copied.endsWith(word))
            assertEquals("the release over the row opened nothing", owners, scene.semanticsOwners.size)

            // the selection's menu: while it is open a click in the empty row is the content's, and closes it
            assertEquals(WindowPart.Caption, part(spot))
            val beside = middle("blank")   // the list is at its start now
            assertEquals(WindowPart.Client, part(beside))
            rightClick(beside)
            assertTrue(menuOpen)
            assertEquals(WindowPart.Client, part(spot))
            click(spot)
            frames(20)
            assertFalse(menuOpen)
            assertEquals(WindowPart.Caption, part(spot))
            assertEquals("the selection is still there", copied, copy())

            // a click in the page ends it; then drags that begin in the row, in its empty part (a native title bar lets them
            // through) and on a button, select nothing in the page
            click(beside)
            assertNull(copy())
            drag(spot, beside)
            assertNull("from the empty row", copy())
            val inspector = shell.navigation.showInspector
            val button = clickable().map { it.second }.filter { part(it.center) == WindowPart.Client && it.left > spot.x }.maxBy { it.left }
            drag(button.center, beside)
            assertNull("from a button", copy())
            assertEquals("a drag off a button is no click", inspector, shell.navigation.showInspector)
        }
    }

    @Test
    fun theSameInATeamThread() = run { shell ->
        delay(500)
        shell.navigation.openThread("44")
        window(shell, height = 800) {
            val spot = emptySpot(from = shell.sidebarWidth.toInt() + 10)
            dragUpFrom(end("按请求 id 去重"), spot)
            val copied = copy()
            assertTrue("$copied", copied != null && copied.contains("结算接口加了服务端校验") && copied.endsWith("按请求 id 去重"))
            click(end("按请求 id 去重"))
            assertNull(copy())
            drag(spot, end("按请求 id 去重"))
            assertNull(copy())
        }
    }

    private companion object {
        const val ROW = 46f
    }
}
