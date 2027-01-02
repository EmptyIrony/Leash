package dev.leash.personal.desktop.projects

import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.toComposeImageBitmap
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.pointer.PointerButton
import androidx.compose.ui.input.pointer.PointerButtons
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.LeashLink
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.InspectorTarget
import dev.leash.personal.desktop.draw
import dev.leash.personal.desktop.notify.ToastContent
import dev.leash.personal.desktop.ui.DesktopTheme
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Clicks on file links in the drawn window, on the project page and beside it. */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
class ProjectFilesTest {
    private lateinit var home: File

    @Before fun setUp() { home = Files.createTempDirectory("leash-project-files-").toFile() }

    @After fun tearDown() { home.deleteRecursively() }

    private val fromCoordinator = ProjectFile(FILE, "claude", ProjectFileDemo.COORDINATOR)
    private val fromTask = ProjectFile(FILE, "agy", ProjectFileDemo.TASK)

    @Test fun aFileInTheCoordinatorsChatOpensOverThePageAndClosingLeavesItAsItWas() = page {
        drafts.openTask("t1")
        drafts.replies["t1"] = "half a reply"
        until("the chat") { shell.model.store(ProjectFileDemo.COORDINATOR).attached }
        frames()
        click(CHAT_X, CHAT_YS) { drafts.file != null }
        assertEquals(fromCoordinator, drafts.file)
        until("its bytes") { demo.asked.isNotEmpty() }
        assertEquals(listOf("src/Parser.kt", "claude", ProjectFileDemo.COORDINATOR), demo.asked.single().let { listOf(it.path, it.agent, it.sessionId) })
        noInspector()

        frames()
        scene.sendKeyEvent(KeyEvent(Key.Escape, KeyEventType.KeyDown))
        frames()
        assertNull(drafts.file)
        assertEquals("Esc is the sheet's, not the page's behind it", "t1", drafts.openTaskId)
        assertEquals("half a reply", drafts.replies["t1"])
        assertEquals("p1", dev.leash.personal.desktop.app.DesktopNavigation.projectId(shell.navigation.selection))

        shell.navigation.select("demo-refactor")
        frames()
        noInspector()
    }

    @Test fun aDragOverAFileLinkSelectsAndTheNextClickStillOpensIt() = page {
        until("the chat") { shell.model.store(ProjectFileDemo.COORDINATOR).attached }
        frames()
        click(CHAT_X, CHAT_YS) { drafts.file != null }
        val from = pointer
        frames()
        scene.sendKeyEvent(KeyEvent(Key.Escape, KeyEventType.KeyDown))
        frames()
        assertNull(drafts.file)

        val to = from + Offset(40f, 0f)
        move(to)
        val before = line(from, to)
        drag(from, to)
        assertNull("the drag opened the file", drafts.file)
        assertFalse("nothing was selected", before.contentEquals(line(from, to)))
        click(from.x.toInt(), listOf(from.y.toInt())) { drafts.file != null }
        assertEquals(fromCoordinator, drafts.file)
        noInspector()
    }

    @Test fun aToastAndAWaitingRowOpenTheProjectAtItsTask() = page {
        suspend fun away() {
            shell.navigation.select("demo-refactor")
            drafts.openTaskId = null
            frames()
            assertNull(projectShown)
        }
        for ((session, task) in listOf(ProjectFileDemo.TASK to "t1", ProjectFileDemo.COORDINATOR to null)) {
            away()
            shell.model.open(ToastContent.target("leash://session?id=" + session))
            frames()
            assertEquals("p1", projectShown)
            assertEquals(task, drafts.openTaskId)
        }

        // the task asks something: its conversation comes up in the list, and leads to the task as well
        away()
        val store = shell.model.store(ProjectFileDemo.TASK)
        shell.model.attach(store)
        until("the task's conversation") { store.attached && !store.loading }
        shell.model.send(store, "Ask me some questions about the plan")
        until("its question") { shell.model.state.value.pendingFor(ProjectFileDemo.TASK).isNotEmpty() }
        frames(60)
        val title = shell.model.state.value.sessions.first { it.id == ProjectFileDemo.TASK }.title!!
        val row = checkNotNull(place(title)) { "no row says " + title }
        click(row.x.toInt(), listOf(row.y.toInt())) { projectShown != null }
        assertEquals("p1", projectShown)
        assertEquals("t1", drafts.openTaskId)
    }

    @Test fun aLinkFromBeforeTheProjectsAreThereOpensItsProjectToo() {
        for ((session, task) in listOf(ProjectFileDemo.TASK to "t1", ProjectFileDemo.COORDINATOR to null)) page(started = false) {
            shell.model.open(ToastContent.target("leash://session?id=" + session))
            frames()
            shell.model.start()
            until("the projects") { shell.model.state.value.projectsBoard != null }
            frames()
            assertEquals("p1", projectShown)
            assertEquals(task, drafts.openTaskId)
            assertNull(shell.model.state.value.openRequest)
        }
    }

    @Test fun aLinkDoesNotTakeTheUserAwayFromWhereTheyWentMeanwhile() = page(started = false) {
        shell.model.open(LeashLink.Session(ProjectFileDemo.TASK, null))
        frames()
        assertNull("still waiting", shell.navigation.selection)
        shell.navigation.select("demo-refactor")
        frames()
        assertNull("given up", shell.model.state.value.openRequest)
        shell.model.start()
        until("the projects") { shell.model.state.value.projectsBoard != null }
        frames()
        assertEquals("demo-refactor", shell.navigation.selection)
    }

    @Test fun aLinkOpensThePlainConversationWhenNoProjectsCome() {
        page(started = false) {
            shell.ownerWaitMs = 300
            shell.model.open(LeashLink.Session(ProjectFileDemo.TASK, null))
            until("the conversation") { shell.navigation.selection == ProjectFileDemo.TASK }
            // the projects coming after all change nothing
            shell.model.start()
            until("the projects") { shell.model.state.value.projectsBoard != null }
            frames()
            assertEquals(ProjectFileDemo.TASK, shell.navigation.selection)
        }
        // a bridge without projects says so when it connects
        page(started = false, hasProjects = false) {
            shell.ownerWaitMs = 600_000
            shell.model.open(LeashLink.Session(ProjectFileDemo.TASK, null))
            shell.model.start()
            until("the conversation") { shell.navigation.selection == ProjectFileDemo.TASK }
        }
    }

    @Test fun withoutAConnectionOnlyALinkToAnUnknownConversationWaits() = page {
        shell.ownerWaitMs = 600_000
        demo.disconnect()
        until("the connection to end") { !shell.model.state.value.isConnected }
        shell.model.open(LeashLink.Session("demo-refactor", null))
        frames()
        assertEquals("demo-refactor", shell.navigation.selection)
        shell.model.open(LeashLink.Session(ProjectFileDemo.TASK, null))
        frames()
        assertEquals("p1", projectShown)
        assertEquals("t1", drafts.openTaskId)
        shell.model.open(LeashLink.Session("s-new", null))
        frames()
        assertEquals("p1", projectShown)
        demo.connect()
        until("the conversation") { shell.navigation.selection == "s-new" }
    }

    @Test fun aFileOnATasksPageIsReadThroughTheTasksConversation() = page {
        drafts.openTask("t1")
        frames(60)
        click(PANE_X, 230..310 step 4) { drafts.file != null }
        assertEquals(fromTask, drafts.file)
        until("its bytes") { demo.asked.isNotEmpty() }
        assertEquals(listOf("src/Parser.kt", "agy", ProjectFileDemo.TASK), demo.asked.single().let { listOf(it.path, it.agent, it.sessionId) })
        noInspector()
    }

    @Test fun aFileInATasksRowOpensToo() = page {
        click(ROW_X, listOf(272, 270, 274, 268, 276)) { drafts.file != null || drafts.openTaskId != null }
        assertEquals(fromTask, drafts.file)
        assertNull("the click was the link's", drafts.openTaskId)
    }

    @Test fun leavingThePageClosesTheFile() = page {
        drafts.file = fromCoordinator
        until("its bytes") { demo.asked.isNotEmpty() }
        shell.navigation.select("demo-refactor")
        frames()
        assertNull(drafts.file)
        shell.navigation.openProject("p1")
        frames()
        assertNull(drafts.file)
        noInspector()
    }

    @Test fun aFileThatIsNotThereSaysSoAndCanBeTriedAgain() = page {
        drafts.file = ProjectFile("docs/gone.png", "claude", ProjectFileDemo.COORDINATOR)
        until("the first try") { demo.asked.size == 1 }
        frames(60)
        delay(200)
        frames()
        // Try Again, in the middle of the sheet
        click(550, listOf(371, 367, 375)) { demo.asked.size == 2 }
        assertEquals(2, demo.asked.size)
        assertEquals("docs/gone.png", drafts.file?.path)
    }

    @Test fun inAConversationOfItsOwnAFileStillOpensInTheInspector() = page {
        shell.navigation.openConversation(ProjectFileDemo.COORDINATOR)
        until("the chat") { shell.model.store(ProjectFileDemo.COORDINATOR).attached }
        frames(60)
        // its column is centred in the wider room
        for (x in 300..460 step 40) if (shell.navigation.inspectorTarget == null) click(x, CHAT_YS) { shell.navigation.inspectorTarget != null }
        assertEquals(InspectorTarget.File(FILE), shell.navigation.inspectorTarget)
        assertTrue(shell.navigation.showInspector)
        assertNull(drafts.file)
        until("its bytes") { demo.asked.isNotEmpty() }
        assertEquals(ProjectFileDemo.COORDINATOR, demo.asked.first().sessionId)
    }

    @Test fun inSplitViewAFileIsReadThroughTheConversationThatNamesIt() = page {
        shell.navigation.openConversation("demo-refactor")
        shell.navigation.openSplitView(ProjectFileDemo.COORDINATOR)
        until("the second chat") { shell.model.store(ProjectFileDemo.COORDINATOR).attached }
        frames(60)
        // Click the laid-out link directly rather than sweeping across Split View's session-picker header.
        val link = checkNotNull(placeText(FILE)) { "no file link for " + FILE }
        click(link.x.toInt(), listOf(link.y.toInt())) { shell.navigation.inspectorTarget != null }
        assertEquals(InspectorTarget.File(FILE, ProjectFileDemo.COORDINATOR), shell.navigation.inspectorTarget)
        // the first conversation reads its pictures
        fun asked() = demo.asked.firstOrNull { it.path == "src/Parser.kt" }
        until("its bytes") { asked() != null }
        assertEquals("claude" to ProjectFileDemo.COORDINATOR, asked()!!.let { it.agent to it.sessionId })
        // the next conversation does not keep it
        shell.navigation.select("demo-changes")
        frames()
        assertNull(shell.navigation.inspectorTarget)
    }

    private class Page(val demo: ProjectFileDemo, val shell: DesktopShell, val scene: ImageComposeScene) {
        private var t = 0L
        val drafts get() = shell.projectDrafts("p1")
        val projectShown get() = dev.leash.personal.desktop.app.DesktopNavigation.projectId(shell.navigation.selection)

        suspend fun frames(n: Int = 30) = repeat(n) {
            scene.draw(t)
            t += 16_000_000L
            delay(1)
        }

        suspend fun until(what: String, done: () -> Boolean) {
            repeat(500) {
                if (done()) return
                frames(1)
                delay(10)
            }
            throw AssertionError("waited in vain for " + what)
        }

        /** Where the mouse last was. */
        var pointer = Offset.Zero
            private set

        suspend fun move(to: Offset, pressed: Boolean = false) {
            pointer = to
            scene.sendPointerEvent(PointerEventType.Move, to, timeMillis = t / 1_000_000L, buttons = PointerButtons(isPrimaryPressed = pressed))
            frames(1)
        }

        suspend fun drag(from: Offset, to: Offset) {
            move(from)
            scene.sendPointerEvent(PointerEventType.Press, from, timeMillis = t / 1_000_000L, buttons = PointerButtons(isPrimaryPressed = true), button = PointerButton.Primary)
            frames(1)
            for (i in 1..5) move(from + (to - from) * (i / 5f), pressed = true)
            scene.sendPointerEvent(PointerEventType.Release, to, timeMillis = t / 1_000_000L, buttons = PointerButtons(), button = PointerButton.Primary)
            frames()
        }

        /** The picture's pixels between [from] and [to], a line high. */
        fun line(from: Offset, to: Offset): IntArray {
            val pixels = scene.render(t).toComposeImageBitmap().toPixelMap()
            return (from.y.toInt() - 9..from.y.toInt() + 9).flatMap { y -> (from.x.toInt()..to.x.toInt()).map { x -> pixels[x, y].toArgb() } }.toIntArray()
        }

        /** The middle of the first text that is [text]. */
        fun place(text: String): Offset? {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
                .firstOrNull { n -> n.config.getOrNull(SemanticsProperties.Text)?.any { it.text == text } == true }?.boundsInWindow?.center
        }

        /** The middle of the first visible character of [text] (stays on the link even if it wraps), or its node's centre. */
        fun placeText(text: String): Offset? {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            val node = scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
                .firstOrNull { n -> n.config.getOrNull(SemanticsProperties.Text)?.any { it.text == text } == true } ?: return null
            val out = mutableListOf<TextLayoutResult>()
            val layout = out.takeIf { node.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(it) == true }?.firstOrNull()
                ?: return node.boundsInWindow.center
            val first = layout.layoutInput.text.text.indexOfFirst { it.category != CharCategory.FORMAT }.takeIf { it >= 0 }
                ?: return node.boundsInWindow.center
            return node.positionInWindow + layout.getBoundingBox(first).center
        }

        /** Clicks down the lines [ys] at [x] until [done]: where the line is exactly depends on the fonts here. */
        suspend fun click(x: Int, ys: Iterable<Int>, done: () -> Boolean) {
            for (y in ys) {
                val at = Offset(x.toFloat(), y.toFloat())
                pointer = at
                scene.sendPointerEvent(PointerEventType.Move, at, timeMillis = t / 1_000_000L)
                frames(1)
                scene.sendPointerEvent(PointerEventType.Press, at, timeMillis = t / 1_000_000L, buttons = PointerButtons(isPrimaryPressed = true), button = PointerButton.Primary)
                frames(1)
                scene.sendPointerEvent(PointerEventType.Release, at, timeMillis = t / 1_000_000L, buttons = PointerButtons(), button = PointerButton.Primary)
                frames(4)
                if (done()) return
            }
        }

        fun noInspector() {
            assertNull(shell.navigation.inspectorTarget)
            assertFalse(shell.navigation.showInspector)
        }
    }

    /** The window on the project's page; not [started], it is a window whose app has not connected yet. */
    private fun page(started: Boolean = true, hasProjects: Boolean = true, test: suspend Page.() -> Unit) = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val named = "`" + FILE + "`"
        val demo = ProjectFileDemo(scope, answer = named, result = named, hasProjects = hasProjects)
        val shell = DesktopShell(demo.model(scope), scope, coldIgnition = false, workspaceConfig = File(home, "workspace.json"))
        if (started) {
            shell.model.start()
            withTimeout(15_000) { shell.model.state.first { it.agentReady && it.sessions.isNotEmpty() && it.projectsBoard != null } }
            shell.navigation.openProject("p1")
        }
        val scene = ImageComposeScene(1100, 860, Density(1f), coroutineContext = Dispatchers.Swing) { DesktopTheme(dark = false) { DesktopRoot(shell) } }
        try {
            Page(demo, shell, scene).apply { frames(60) }.test()
        } finally {
            scene.close()
            scope.cancel()
        }
    }

    private companion object {
        const val FILE = "src/Parser.kt:12"
        const val CHAT_X = 330
        val CHAT_YS = 112..220 step 4
        const val PANE_X = 780
        const val ROW_X = 830
    }
}
