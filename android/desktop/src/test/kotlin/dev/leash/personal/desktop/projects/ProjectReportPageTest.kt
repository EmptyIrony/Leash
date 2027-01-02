package dev.leash.personal.desktop.projects

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.currentCompositionLocalContext
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.pointer.PointerButton
import androidx.compose.ui.input.pointer.PointerButtons
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.unit.Density
import dev.leash.personal.desktop.app.DesktopPrefs
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.runShortcut
import dev.leash.personal.desktop.draw
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.design.LocalReduceMotion
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files
import java.util.Locale
import javax.imageio.ImageIO
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** A report opened from the list of a project, in the drawn window. */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class, ExperimentalCoroutinesApi::class)
class ProjectReportPageTest {
    private lateinit var home: File
    private val was = Locale.getDefault()

    @Before fun setUp() {
        Locale.setDefault(Locale.US)
        home = Files.createTempDirectory("leash-reports-").toFile()
    }

    @After fun tearDown() {
        Locale.setDefault(was)
        home.deleteRecursively()
    }

    private val report = ReportSamples.full
    private val id = report.head.id

    @Test fun aClickOpensItAndEveryWayBackLeadsToTheSamePlace() = window {
        drafts.tab = ProjectSideTab.Reports
        drafts.heroCollapsed = true
        val ways: List<Pair<String, () -> Unit>> = listOf(
            "Esc" to { scene.sendKeyEvent(KeyEvent(Key.Escape, KeyEventType.KeyDown)) },
            "Alt+Left" to { scene.sendKeyEvent(KeyEvent(Key.DirectionLeft, KeyEventType.KeyDown, isAltPressed = true)) },
            // without the focus, as the window hears it
            "Esc elsewhere" to { assertTrue(shell.runShortcut(KeyEvent(Key.Escape, KeyEventType.KeyDown))) },
            "Ctrl+[" to { assertTrue(shell.runShortcut(KeyEvent(Key.LeftBracket, KeyEventType.KeyDown, isCtrlPressed = true))) },
        )
        for ((name, leave) in ways) {
            frames()
            click(report.head.title)
            assertEquals(name, id, drafts.openReportId)
            until("the report") { id in drafts.fullReports }
            frames()
            assertNotNull("$name: the whole page", place("Who Worked When"))
            assertNull("$name: the workspace is not under it", place("Notes"))
            leave()
            frames()
            assertNull(name, drafts.openReportId)
            assertEquals(name, ProjectSideTab.Reports, drafts.tab)
            assertNotNull("$name: the list again", place(ReportSamples.one.head.title))
            assertEquals("$name: still on the project", "p1", projectShown)
        }
        assertFalse("nothing left to go back from", shell.runShortcut(KeyEvent(Key.Escape, KeyEventType.KeyDown)))

        // the button in the top row
        click(report.head.title)
        frames()
        click("Back (Esc)")
        assertNull(drafts.openReportId)
        assertEquals("p1", projectShown)
    }

    @Test fun theListComesBackWhereItWasLeft() = window(height = 420) {
        drafts.tab = ProjectSideTab.Reports
        frames()
        drafts.reportsList.scrollToItem(3, 20)
        frames()
        drafts.openReportId = id
        frames()
        scene.sendKeyEvent(KeyEvent(Key.Escape, KeyEventType.KeyDown))
        frames()
        assertTrue(drafts.reportsList.firstVisibleItemIndex > 0 || drafts.reportsList.firstVisibleItemScrollOffset > 0)
    }

    @Test fun goingElsewhereAndBackKeepsItOpen() = window {
        open()
        shell.navigation.select("demo-refactor")
        frames()
        assertNull(shell.openReport)
        shell.goBack()
        frames()
        assertEquals("p1", projectShown)
        assertEquals(id, shell.openReport)
    }

    @Test fun aTaskOnTheLanesOpensItAndLeavesTheReport() = window {
        open()
        val lane = report.lanes[1]
        click(lane.title)
        assertEquals(lane.taskId, drafts.openTaskId)
        assertEquals(ProjectSideTab.Tasks, drafts.tab)
        assertNull(drafts.openReportId)
    }

    @Test fun anOutputOpensOverTheReportAndEscClosesOnlyThat() = window(height = 2200) {
        open()
        click("Parser.kt")
        assertEquals(ProjectFile("src/parser/Parser.kt", "claude", null), drafts.file)
        frames()
        assertFalse("Esc is the file's", shell.runShortcut(KeyEvent(Key.Escape, KeyEventType.KeyDown)))
        scene.sendKeyEvent(KeyEvent(Key.Escape, KeyEventType.KeyDown))
        frames()
        assertNull(drafts.file)
        assertEquals(id, drafts.openReportId)
    }

    /** A file over the report, and under that the hand-over sheet over a task: each key closes one of them. */
    @Test fun onlyTheTopmostIsClosed() = window {
        val task = shell.model.state.value.projectsBoard!!.projects.first { it.id == "p1" }.tasks.first().id
        for ((name, key) in listOf(
            "Esc" to KeyEvent(Key.Escape, KeyEventType.KeyDown),
            "Alt+Left" to KeyEvent(Key.DirectionLeft, KeyEventType.KeyDown, isAltPressed = true),
            "Ctrl+[" to KeyEvent(Key.LeftBracket, KeyEventType.KeyDown, isCtrlPressed = true),
        )) {
            // what the content does not take the window hears
            suspend fun press() { if (!scene.sendKeyEvent(key)) shell.runShortcut(key); frames() }
            fun open() = listOf(drafts.file != null, drafts.openReportId != null, drafts.handoff != null, drafts.openTaskId != null)
            drafts.openTask(task)
            drafts.handoff = ProjectHandoffDraft(task)
            drafts.openReportId = id
            frames()
            drafts.file = ProjectFile("docs/spec.pdf", "claude", null)
            frames()
            press()
            assertEquals("$name: the file", listOf(false, true, true, true), open())
            press()
            assertEquals("$name: the report", listOf(false, false, true, true), open())
            press()
            assertEquals("$name: the sheet", listOf(false, false, false, true), open())
            assertEquals(name, "p1", projectShown)
        }
    }

    @Test fun theShareMenuComesOnWithTheReport() {
        val hold = CompletableDeferred<Unit>()
        window {
            demo.readReport = { hold.await(); it }
            drafts.openReportId = id
            frames()
            assertTrue("nothing to share yet", off("Share"))
            hold.complete(Unit)
            // it arrives between two frames, as in a window at rest
            withTimeout(5_000) { while (id !in drafts.fullReports) delay(10) }
            frames()
            assertFalse("without a move of the mouse", off("Share"))
            click("Share")
            for (item in listOf("Copy Image", "Copy as Markdown", "Save Image…")) assertNotNull(item, place(item))
        }
    }

    @Test fun whatFailedCanBeTriedAgain() = window {
        var tries = 0
        demo.readReport = { if (++tries == 1) error("The report could not be read") else it }
        drafts.openReportId = id
        until("the failure") { place("The report could not be read") != null }
        assertNotNull("the head is known all the same", place(report.head.title))
        assertFalse("not seen yet", id in drafts.seenReports)
        click("Try Again")
        until("the report") { id in drafts.fullReports }
        frames()
        assertNull(place("Try Again"))
        assertNotNull(place("Who Worked When"))
    }

    // the entrance

    @Test fun theEntranceHasTheMacsTiming() = runTest {
        val e = ReportEntrance(still = false)
        assertEquals(ReportStage.Blank, e.stage)
        e.begin()
        assertEquals("the hero does not wait for the report", ReportStage.Hero, e.stage)
        val playing = launch { e.play() }
        fun after(ms: Long) = run { advanceTimeBy(ms); runCurrent(); e.stage }
        assertEquals(ReportStage.Hero, after(99))
        assertEquals(ReportStage.Ring, after(1))
        assertEquals(ReportStage.Ring, after(149))
        assertEquals(ReportStage.Metrics, after(1))
        assertEquals(ReportStage.Metrics, after(199))
        assertEquals(ReportStage.All, after(1))
        assertFalse("the lanes are still being drawn", e.still)
        playing.join()
        assertTrue(e.still)
    }

    @Test fun settlingEndsItThereAndThen() = runTest {
        val e = ReportEntrance(still = false)
        e.begin()
        val playing = launch { e.play() }
        advanceTimeBy(120)
        e.settle()
        assertEquals(ReportStage.All, e.stage)
        assertTrue(e.still)
        playing.join()
        assertEquals(ReportStage.All, e.stage)
    }

    @Test fun itPlaysOnceAndOnlyUntilTheReaderScrollsOrClicks() {
        for (how in listOf(PointerEventType.Scroll, PointerEventType.Press)) page {
            until("the report") { id in drafts.fullReports }
            assertFalse("it is playing", id in drafts.seenReports)
            scene.sendPointerEvent(how, Offset(500f, 300f), scrollDelta = Offset(0f, 1f), buttons = PointerButtons(isPrimaryPressed = how == PointerEventType.Press), button = PointerButton.Primary.takeIf { how == PointerEventType.Press })
            assertTrue("$how ends it", id in drafts.seenReports)
        }
    }

    @Test fun aReportAtRestDrawsNoFrames() {
        // after its entrance, when it was seen before, and with Reduce Motion
        for ((seen, reduced) in listOf(false to false, true to false, false to true)) page(seen, reduced) {
            until("the report") { id in drafts.fullReports }
            var last = 0
            for (i in 1..400) {
                frames(1)
                delay(5)
                if (scene.hasInvalidations()) last = i
            }
            println("seen $seen, reduced $reduced: the last frame asked for is $last")
            assertTrue("seen $seen, reduced $reduced: still drawing at frame $last", last < 360)
            if (seen || reduced) assertTrue("seen $seen, reduced $reduced: it moved for $last frames", last < 60)
            assertTrue(id in drafts.seenReports)
            // and pointing at the chart is over when the pointer has left
            val lane = checkNotNull(place(report.lanes[0].title))
            scene.sendPointerEvent(PointerEventType.Move, lane + Offset(240f, 0f))
            frames(40)
            assertNotNull("the time pointed at is named", places().firstOrNull { it.endsWith(" at work") })
            scene.sendPointerEvent(PointerEventType.Exit, Offset(-1f, -1f))
            frames(60)
            assertNull(places().firstOrNull { it.endsWith(" at work") })
            assertFalse("at rest again", scene.hasInvalidations())
        }
    }

    @Test fun whatWasSeenIsRememberedOnThisDevice() {
        val file = File(home, "desktop.json").toPath()
        val seen = SeenReports(DesktopPrefs(file))
        assertFalse("r1" in seen)
        repeat(203) { seen.mark("r$it") }
        seen.mark("r202")
        val again = SeenReports(DesktopPrefs(file))
        assertTrue("r202" in again && "r3" in again)
        assertFalse("only the last 200", "r2" in again)
    }

    @Test fun thePictureIsTheCardAtTwiceItsSize() = page {
        until("the report") { id in drafts.fullReports }
        for (r in ReportSamples.all) {
            val image = ImageIO.read(ByteArrayInputStream(picture(r)))
            assertEquals(780, image.width)
            assertTrue("${r.head.id}: ${image.height}", image.height in 500..2600)
            // dark to its last row: nothing was cut and nothing is left over
            for (y in listOf(4, image.height - 5)) assertTrue("row $y", java.awt.Color(image.getRGB(30, y)).run { red + green + blue } in 1..180)
        }
    }

    // the window, and the page alone

    private open inner class Scene(val demo: ProjectFileDemo, val shell: DesktopShell, val scene: ImageComposeScene) {
        private var t = 0L
        val drafts get() = shell.projectDrafts("p1")
        val projectShown get() = dev.leash.personal.desktop.app.DesktopNavigation.projectId(shell.navigation.selection)
        lateinit var picture: (dev.leash.personal.core.protocol.ProjectReport) -> ByteArray

        suspend fun frames(n: Int = 30) = repeat(n) {
            scene.draw(t)
            t += 16_000_000L
            delay(1)
        }

        suspend fun until(what: String, done: () -> Boolean) {
            repeat(500) {
                if (done()) return
                frames(1)
                delay(5)
            }
            throw AssertionError("waited in vain for $what")
        }

        suspend fun open() {
            drafts.openReportId = id
            until("the report") { id in drafts.fullReports }
            frames()
        }

        private fun nodes(): List<SemanticsNode> {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
        }

        fun places(): List<String> = nodes().flatMap { it.config.getOrNull(SemanticsProperties.Text).orEmpty() }.map { it.text }

        /** The middle of what says [text], or is named so; the last one, as a page's title is in the top row as well. */
        fun place(text: String): Offset? = nodes().lastOrNull { n ->
            n.config.getOrNull(SemanticsProperties.Text)?.any { it.text == text } == true ||
                n.config.getOrNull(SemanticsProperties.ContentDescription)?.any { it == text || it.startsWith("$text, ") } == true
        }?.boundsInWindow?.center

        /** Whether the control named [text] is switched off. */
        fun off(text: String): Boolean = nodes().any { n ->
            SemanticsProperties.Disabled in n.config && (listOf(n) + n.children).any { it.config.getOrNull(SemanticsProperties.ContentDescription)?.contains(text) == true }
        }

        suspend fun click(text: String) {
            val at = checkNotNull(place(text)) { "nothing says $text" }
            scene.sendPointerEvent(PointerEventType.Move, at, timeMillis = t / 1_000_000L)
            frames(1)
            scene.sendPointerEvent(PointerEventType.Press, at, timeMillis = t / 1_000_000L, buttons = PointerButtons(isPrimaryPressed = true), button = PointerButton.Primary)
            frames(1)
            scene.sendPointerEvent(PointerEventType.Release, at, timeMillis = t / 1_000_000L, buttons = PointerButtons(), button = PointerButton.Primary)
            frames(12)
        }
    }

    private fun window(height: Int = 860, test: suspend Scene.() -> Unit) = scene(height, { DesktopRoot(it) }) { frames(60); test() }

    /** Only the page, without the window around it. */
    private fun page(seen: Boolean = false, reduced: Boolean = false, test: suspend Scene.() -> Unit) {
        var picture: ((dev.leash.personal.core.protocol.ProjectReport) -> ByteArray)? = null
        scene(900, { shell ->
            CompositionLocalProvider(LocalDesktopShell provides shell, LocalReduceMotion provides reduced) {
                val locals = currentCompositionLocalContext
                val project = shell.model.state.value.projectsBoard!!.projects.first()
                picture = { checkNotNull(reportPicture(locals, it, project.name, project.tint)) }
                DesktopProjectReportPage(project, id, shell.projectDrafts("p1").apply { if (seen) seenReports.mark(id) })
            }
        }) {
            frames(1)
            this.picture = { picture!!(it) }
            test()
        }
    }

    private fun scene(height: Int, content: @androidx.compose.runtime.Composable (DesktopShell) -> Unit, test: suspend Scene.() -> Unit) = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val demo = ProjectFileDemo(scope, reports = ReportSamples.all)
        val shell = DesktopShell(demo.model(scope), scope, coldIgnition = false, workspaceConfig = File(home, "workspace.json"))
        shell.model.start()
        withTimeout(15_000) { shell.model.state.first { it.agentReady && it.sessions.isNotEmpty() && it.projectsBoard != null } }
        shell.navigation.openProject("p1")
        val scene = ImageComposeScene(1100, height, Density(1f), coroutineContext = Dispatchers.Swing) { DesktopTheme(dark = false) { content(shell) } }
        try {
            Scene(demo, shell, scene).test()
        } finally {
            scene.close()
            scope.cancel()
        }
    }
}
