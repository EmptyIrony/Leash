package dev.leash.personal.desktop.chat

import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.text.AnnotatedString
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.array
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.get
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.protocol.BoardMember
import dev.leash.personal.core.protocol.BoardSnapshot
import dev.leash.personal.core.protocol.BoardThread
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.core.Settings
import dev.leash.personal.core.string
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.projects.ProjectFile
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.welcome_attach_files
import dev.leash.personal.desktop.res.welcome_attach_help
import dev.leash.personal.desktop.screens.ProjectScreens
import dev.leash.personal.desktop.soak.SoakBridge
import dev.leash.personal.desktop.team.teamUi
import dev.leash.personal.desktop.welcome.WelcomeEnvironment
import dev.leash.personal.ui.res.remove_photo
import dev.leash.personal.ui.res.team_choose_files
import java.awt.image.BufferedImage
import java.io.File
import java.time.LocalDateTime
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.imageio.ImageIO
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.jetbrains.compose.resources.getString
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import dev.leash.personal.ui.res.Res as SharedRes

/** The bridge's Team board has these threads now. */
internal fun SoakBridge.teamThreads(vararg ids: String) {
    val board = BoardSnapshot(
        members = listOf(BoardMember("claude", "Claude Code", ready = true, remote = false, home = "/home/me", working = false)),
        threads = ids.map {
            BoardThread(
                id = it, title = "Thread $it", createdAt = 1, updatedAt = 1, holder = "claude", usual = "claude", heldSince = 1, sessions = hashMapOf(),
                participants = listOf("claude"), retired = emptyList(), step = "", entries = emptyList(), auto = 0, running = false, waiting = false,
            )
        },
        done = emptyList(), doneToday = 0, schedules = emptyList(), autoLimit = 3, standing = hashMapOf(), updatedAt = 1,
    )
    onMessage!!(JsonObject(mapOf("op" to JsonPrimitive("team"), "board" to board.toProtocolJson())))
}

/** A session/list result without [deleted]; the higher a soak conversation's number, the later it was used. */
internal fun JsonElement.withoutSessions(deleted: Set<String>): JsonElement = JsonObject(
    jsonObject + ("sessions" to JsonArray(
        this["sessions"].array.orEmpty().filter { it["sessionId"].string !in deleted }.map {
            val n = it["sessionId"].string!!.substringAfter("soak-", "").toIntOrNull() ?: return@map it
            JsonObject(it.jsonObject + ("updatedAt" to JsonPrimitive("2026-11-26T05:%02d:00Z".format(n))))
        },
    )),
)

/** What is typed or attached and not sent stays with its conversation, wherever the user goes. In the whole window. */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
class UnsentMessageTest {
    @get:Rule val folder = TemporaryFolder()

    private class Bridge(private val soak: SoakBridge) : BridgeLink by soak {
        /** What team/send waits for. */
        var teamSend: suspend () -> Unit = {}
        var teamSends = 0
        fun threads(vararg ids: String) = soak.teamThreads(*ids)

        var refuses = false
        var prompts = 0
        var startsNothing = false
        /** What session/new waits for. */
        var start: suspend () -> Unit = {}
        var starts = 0
        val prompted = mutableListOf<String?>()
        val deleted = mutableSetOf<String>()
        override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
            if (method == "session/prompt") {
                prompts++
                prompted += params["sessionId"].string
                if (refuses) throw BridgeError(-32000, "agent is down")
            }
            if (method == "team/send") {
                teamSends++
                teamSend()
                return JsonObject(emptyMap())
            }
            if (method == "session/new") {
                starts++
                start()
                if (startsNothing) throw BridgeError(-32000, "no room")
            }
            val r = soak.call(method, params, timeoutMs)
            return if (method == "session/list") r.withoutSessions(deleted) else r
        }
        override suspend fun callOnce(method: String, params: JsonElement, timeoutMs: Long?) = call(method, params, timeoutMs)
    }

    private inner class Window(val shell: DesktopShell, val bridge: Bridge, val settings: InMemorySettingsStore) :
        DroppedFilesTest.Root(shell, WelcomeEnvironment({ null }, { null }, { null }, LocalDateTime::now, pickFiles = { openDialog() })) {
        private fun nodes(): List<SemanticsNode> {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
        }

        /** The composers, from the left: they are the lowest fields of the window. */
        private fun composers(): List<SemanticsNode> {
            val fields = nodes().filter { SemanticsActions.SetText in it.config }
            val low = fields.maxOf { it.positionInWindow.y }
            return fields.filter { it.positionInWindow.y > low - 60 }.sortedBy { it.positionInWindow.x }
        }

        fun typed(pane: Int = 0): String = composers()[pane].config[SemanticsProperties.EditableText].text

        suspend fun type(text: String, pane: Int = 0) {
            composers()[pane].config[SemanticsActions.SetText].action!!(AnnotatedString(text))
            frames(4)
            assertEquals(text, typed(pane))
        }

        suspend fun dropped(file: File) {
            assertTrue(drop(file))
            until { shows(file.name) }
        }

        suspend fun photos(): Int {
            val label = getString(SharedRes.string.remove_photo)
            return nodes().count { it.config.getOrNull(SemanticsProperties.ContentDescription)?.contains(label) == true }
        }

        /** The keyboard to the lowest field. */
        suspend fun focus() {
            composers()[0].config[SemanticsActions.RequestFocus].action!!()
            frames(2)
        }

        suspend fun enter() {
            for (type in listOf(KeyEventType.KeyDown, KeyEventType.KeyUp)) scene.sendKeyEvent(KeyEvent(Key.Enter, type))
            frames(4)
        }

        /** Attach > Choose Files… on the home page. */
        suspend fun chooseFiles() {
            val attach = getString(Res.string.welcome_attach_help)
            val item = getString(Res.string.welcome_attach_files)
            nodes().first { it.config.getOrNull(SemanticsActions.OnClick)?.label == attach }.config[SemanticsActions.OnClick].action!!()
            until { shows(item) }
            frames(20)
            click(middle(item))
            until { !shows(item) }   // an open menu takes the keys
            frames(20)
        }

        /** The attach button of a Team thread; no menu. */
        suspend fun chooseThreadFiles() {
            val attach = getString(SharedRes.string.team_choose_files)
            nodes().first { it.config.getOrNull(SemanticsActions.OnClick)?.label == attach }.config[SemanticsActions.OnClick].action!!()
            frames(4)
        }

        suspend fun thread(id: String) = go(DesktopNavigation.threadTag(id))

        /** The names in the order they are shown in. */
        fun inOrder(vararg names: String) = names.sortedWith(compareBy({ start(it).y }, { start(it).x }))

        suspend fun go(page: String?) {
            shell.navigation.selection = page
            frames(20)
        }

        suspend fun until(what: suspend () -> Boolean) = withTimeout(8_000) { while (!what()) { frames(2); delay(10) } }
    }

    /** What the user picks in the system's Open dialog; not on the window's thread. */
    private var openDialog: () -> List<File> = { emptyList() }

    private fun inWindow(drafts: Map<String, String> = emptyMap(), test: suspend Window.() -> Unit) = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val bridge = Bridge(SoakBridge(scope, listOf(ProjectScreens.sampleProject()), turns = 1).apply { newest = 5 })
        val settings = InMemorySettingsStore(Settings(useDemo = true, drafts = drafts))
        val model = AppModel(scope, settings, bridge, demoLink = { bridge })
        val window = Window(DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json")), bridge, settings)
        try {
            window.frames(2)   // the window is there before the settings are read
            model.start()
            withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
            window.test()
        } finally {
            window.scene.close()
            scope.cancel()
        }
    }

    private fun text(name: String) = folder.newFile(name).apply { writeText("hello") }
    private fun picture(name: String) = folder.newFile(name).also { ImageIO.write(BufferedImage(40, 30, BufferedImage.TYPE_INT_RGB), "png", it) }

    @Test
    fun eachConversationKeepsItsText() = inWindow {
        open("soak-1")
        type("for one\n  and more ")
        open("soak-2")
        assertEquals("", typed())
        open("soak-1")
        assertEquals("for one\n  and more ", typed())
        open("soak-2")
        type("for two")
        open("soak-1")
        assertEquals("for one\n  and more ", typed())
        open("soak-2")
        assertEquals("for two", typed())
    }

    @Test
    fun theTextIsThereAgainAfterAnotherPage() = inWindow {
        val project = DesktopNavigation.projectTag(ProjectScreens.sampleProject().id)
        open("soak-1")
        type("for one")
        go(project)
        until { runCatching { typed() }.isSuccess }
        assertEquals("", typed())
        type("for the coordinator")
        go(DesktopNavigation.USAGE_TAG)
        open("soak-1")
        assertEquals("for one", typed())
        go(project)
        assertEquals("for the coordinator", typed())
    }

    @Test
    fun theSecondPaneKeepsItsTextAndTheTwoChangePlaces() = inWindow {
        open("soak-1")
        shell.navigation.openSplitView("soak-2")
        until { shell.model.existingStore("soak-2")?.attached == true && runCatching { typed(1) }.isSuccess }
        type("for one", 0)
        type("for two", 1)
        // at once, as the button in the pane's header does
        shell.navigation.splitSessionId = "soak-1"
        shell.navigation.select("soak-2")
        frames(20)
        assertEquals("for two", typed(0))
        assertEquals("for one", typed(1))
        shell.navigation.splitSessionId = "soak-3"
        frames(20)
        assertEquals("for two", typed(0))
        assertEquals("", typed(1))
        shell.navigation.splitSessionId = "soak-1"
        frames(20)
        assertEquals("for one", typed(1))
    }

    @Test
    fun attachmentsStayInTheirOrder() = inWindow {
        open("soak-1")
        for (f in listOf(text("b.txt"), text("a.txt"), text("c.txt"))) dropped(f)
        assertTrue(drop(picture("p.png")))
        until { photos() == 1 }
        suspend fun whole() {
            assertEquals(1, photos())
            assertEquals(listOf("b.txt", "a.txt", "c.txt"), inOrder("a.txt", "b.txt", "c.txt"))
        }
        whole()
        open("soak-2")
        assertEquals(0, photos())
        for (n in listOf("a.txt", "b.txt", "c.txt")) assertNull(place(n))
        open("soak-1")
        whole()
        go(DesktopNavigation.USAGE_TAG)
        open("soak-1")
        whole()
    }

    @Test
    fun aFileStillBeingReadGoesToTheConversationItWasDroppedOn() = inWindow {
        open("soak-1")
        assertTrue(drop(picture("p.png")))
        go(DesktopNavigation.USAGE_TAG)
        delay(500)
        open("soak-2")
        assertEquals(0, photos())
        open("soak-1")
        assertEquals(1, photos())
    }

    @Test
    fun whatWasSentOrEmptiedDoesNotComeBack() = inWindow {
        open("soak-1")
        assertTrue(drop(picture("p.png")))
        until { photos() == 1 }
        type("send me")
        enter()
        until { bridge.prompts == 1 }
        assertEquals("", typed())
        assertEquals(0, photos())
        open("soak-2")
        type("never mind")
        open("soak-1")
        assertEquals("", typed())
        assertEquals(0, photos())
        open("soak-2")
        type("")
        open("soak-1")
        open("soak-2")
        assertEquals("", typed())
        assertTrue(shell.model.state.value.drafts.isEmpty())
    }

    @Test
    fun aMessageGivenBackIsThereOnceAndStays() = inWindow {
        bridge.refuses = true
        open("soak-1")
        assertTrue(drop(picture("p.png")))
        until { photos() == 1 }
        type("send me")
        enter()
        until { bridge.prompts == 1 && typed() == "send me" && photos() == 1 }
        assertTrue(shell.model.existingStore("soak-1")!!.outgoing.isEmpty())
        open("soak-2")
        assertEquals("", typed())
        assertEquals(0, photos())
        open("soak-1")
        assertEquals("send me", typed())
        assertEquals(1, photos())
    }

    @Test
    fun attachmentsGoWithADeletedConversation() = inWindow {
        for (id in listOf("soak-1", "soak-2")) {
            open(id)
            assertTrue(drop(picture("$id.png")))
            until { photos() == 1 }
        }
        open("soak-3")
        bridge.deleted += "soak-1"
        shell.model.refreshSessions()
        frames(20)
        // back in the list only to look
        bridge.deleted.clear()
        shell.model.refreshSessions()
        open("soak-1")
        assertEquals(0, photos())
        open("soak-2")
        assertEquals(1, photos())
    }

    @Test
    fun theHomePageKeepsItsMessage() = inWindow {
        go(null)
        type("start this")
        openDialog = { listOf(text("b.txt"), text("a.txt")) }
        chooseFiles()
        until { shows("b.txt") && shows("a.txt") }
        suspend fun whole() {
            go(null)
            assertEquals("start this", typed())
            assertEquals(listOf("b.txt", "a.txt"), inOrder("a.txt", "b.txt"))
        }
        open("soak-1")
        assertEquals("", typed())
        assertNull(place("a.txt"))
        whole()
        go(DesktopNavigation.USAGE_TAG)
        whole()
        type("")
        open("soak-1")
        go(null)
        assertEquals("", typed())
        assertTrue("the files were not removed", shows("a.txt"))
    }

    @Test
    fun aFileStillBeingReadGoesToTheHomePageItWasPickedOn() = inWindow {
        go(null)
        val left = CountDownLatch(1)
        val file = text("a.txt")
        openDialog = { left.await(8, TimeUnit.SECONDS); listOf(file) }
        chooseFiles()
        open("soak-1")
        left.countDown()
        delay(300)
        frames(4)
        assertNull(place("a.txt"))
        go(null)
        assertTrue(shows("a.txt"))
    }

    @Test
    fun aConversationThatDoesNotStartLeavesTheHomePagesMessage() = inWindow {
        bridge.startsNothing = true
        go(null)
        type("start this")
        openDialog = { listOf(text("a.txt")) }
        chooseFiles()
        until { shows("a.txt") }
        focus()
        enter()
        until { shows("no room") }
        open("soak-1")
        go(null)
        assertEquals("start this", typed())
        assertTrue(shows("a.txt"))
        // and when it does start, the message goes
        bridge.startsNothing = false
        focus()
        enter()
        until { shell.navigation.selection != null }
        go(null)
        assertEquals("", typed())
        assertNull(place("a.txt"))
        assertNull(shell.model.state.value.drafts["home.composer"])
    }

    /** Sends [text] from the home page; the bridge has not started the conversation until the result is completed. */
    private suspend fun Window.startSlowly(text: String): CompletableDeferred<Unit> {
        val started = CompletableDeferred<Unit>()
        bridge.start = { started.await() }
        go(null)
        type(text)
        focus()
        val before = bridge.starts
        enter()
        until { bridge.starts == before + 1 }
        return started
    }

    @Test
    fun aConversationStartsAlsoWhenTheHomePageWasLeft() = inWindow {
        val before = shell.model.state.value.sessions.map { it.id }.toSet()
        val started = startSlowly("start this")
        open("soak-1")
        type("for one")
        started.complete(Unit)
        until { bridge.prompts > 0 }
        frames(20)
        assertEquals("soak-1", shell.navigation.selection)
        assertEquals("for one", typed())
        val new = shell.model.state.value.sessions.map { it.id }.single { it !in before }
        assertEquals(listOf<String?>(new), bridge.prompted)
        assertEquals(1, bridge.starts)
        go(null)
        assertEquals("", typed())
        assertNull(shell.model.state.value.drafts["home.composer"])
    }

    @Test
    fun whatIsWrittenOnTheHomePageWhileAConversationStartsIsANewMessage() = inWindow {
        val first = startSlowly("one")
        open("soak-1")
        go(null)
        assertEquals("", typed())
        type("two")
        first.complete(Unit)
        until { bridge.prompts == 1 }
        frames(20)
        assertNull("taken away while writing", shell.navigation.selection)
        assertEquals("two", typed())
        // two at once, and nothing new on the page: the one that is there opens
        val second = startSlowly("two")
        go(DesktopNavigation.USAGE_TAG)
        go(null)
        assertEquals("", typed())
        second.complete(Unit)
        until { shell.navigation.selection != null }
        until { bridge.prompts == 2 }
        assertEquals(bridge.prompted.last(), shell.navigation.selection)
        assertTrue(shell.model.state.value.drafts.isEmpty())
    }

    @Test
    fun aStartThatFailsAfterTheHomePageWasLeftIsToldThere() = inWindow {
        bridge.startsNothing = true
        go(null)
        openDialog = { listOf(text("a.txt")) }
        chooseFiles()
        until { shows("a.txt") }
        val first = startSlowly("one")
        open("soak-1")
        first.complete(Unit)
        frames(20)
        assertEquals("", typed())
        assertTrue(!shows("no room"))
        go(null)
        assertTrue(shows("no room"))
        assertEquals("one", typed())
        assertTrue(shows("a.txt"))
        // and when something new was written there meanwhile, that stays too
        val second = startSlowly("one")
        open("soak-1")
        go(null)
        assertEquals("", typed())
        assertNull(place("a.txt"))
        type("two")
        openDialog = { listOf(text("b.txt")) }
        chooseFiles()
        until { shows("b.txt") }
        second.complete(Unit)
        until { shows("no room") }
        assertEquals("one\ntwo", typed())
        assertEquals(listOf("a.txt", "b.txt"), inOrder("a.txt", "b.txt"))
        assertEquals(0, bridge.prompts)
    }

    @Test
    fun theHomePagesTextSurvivesARestart() {
        var saved = emptyMap<String, String>()
        inWindow {
            go(null)
            type("start this")
            until { settings.value.drafts.isNotEmpty() }
            saved = settings.value.drafts
        }
        inWindow(saved) {
            go(null)
            assertEquals("start this", typed())
            open("soak-1")
            assertEquals("", typed())
            go(null)
            assertEquals("start this", typed())
        }
    }

    // the threads are named like a conversation and like the home page's message: each has its own all the same
    @Test
    fun eachTeamThreadKeepsItsMessage() = inWindow {
        bridge.threads("soak-1", "home.composer")
        open("soak-1")
        type("for the conversation")
        go(null)
        type("for the home page")
        thread("soak-1")
        assertEquals("", typed())
        type("for one")
        openDialog = { listOf(text("b.txt"), text("a.txt")) }
        chooseThreadFiles()
        suspend fun one() {
            thread("soak-1")
            assertEquals("for one", typed())
            assertEquals(listOf("b.txt", "a.txt"), inOrder("a.txt", "b.txt"))
        }
        one()
        thread("home.composer")
        assertEquals("", typed())
        assertNull(place("a.txt"))
        type("for two")
        one()
        go(DesktopNavigation.USAGE_TAG)
        one()
        thread("home.composer")
        assertEquals("for two", typed())
        type("")
        one()
        thread("home.composer")
        assertEquals("", typed())
        open("soak-1")
        assertEquals("for the conversation", typed())
        go(null)
        assertEquals("for the home page", typed())
    }

    /** The panel moves the conversation to another place in the window, and the sheet lies over the thread. */
    @Test
    fun aFileThatIsLookedAtLeavesTheMessage() = inWindow {
        open("soak-1")
        type("for one")
        dropped(text("b.txt"))
        for (show in listOf({ shell.navigation.inspectFile("docs/plan.md") }, { shell.navigation.showInspector = false })) {
            show()
            frames(20)
            assertEquals("for one", typed())
            assertTrue(shows("b.txt"))
        }
        bridge.threads("one")
        thread("one")
        type("for the thread")
        openDialog = { listOf(text("a.txt")) }
        chooseThreadFiles()
        for (file in listOf(ProjectFile("docs/plan.md", "claude", "soak-1"), null)) {
            shell.teamUi.file = file
            frames(20)
            assertEquals("for the thread", typed())
            assertTrue(shows("a.txt"))
        }
    }

    @Test
    fun aTeamThreadsMessageGoesWhenItIsSentAlsoAfterTheThreadWasLeft() = inWindow {
        bridge.threads("one", "two")
        thread("one")
        type("send me")
        bridge.teamSend = { throw BridgeError(-32000, "no way") }
        focus()
        enter()
        until { shows("no way") }
        thread("two")
        thread("one")
        assertEquals("send me", typed())
        val arrived = CompletableDeferred<Unit>()
        bridge.teamSend = { arrived.await() }
        focus()
        enter()
        until { bridge.teamSends == 2 }
        thread("two")
        thread("one")
        focus()
        enter()
        assertEquals("on its way already", 2, bridge.teamSends)
        thread("two")
        arrived.complete(Unit)
        frames(10)
        thread("one")
        assertEquals("", typed())
        assertEquals(2, bridge.teamSends)
        assertTrue(shell.model.state.value.drafts.isEmpty())
    }

    @Test
    fun aDeletedTeamThreadTakesItsMessageAlong() = inWindow {
        bridge.threads("one", "two", "three")
        for (id in listOf("one", "two", "three")) {
            thread(id)
            type("for $id")
            openDialog = { listOf(text("$id.txt")) }
            chooseThreadFiles()
            assertTrue(shows("$id.txt"))
        }
        // three is on screen
        bridge.threads("two")
        frames(20)
        bridge.threads("one", "two", "three")
        for (id in listOf("one", "three")) {
            thread(id)
            assertEquals("", typed())
            assertNull(place("$id.txt"))
        }
        thread("two")
        assertEquals("for two", typed())
        assertTrue(shows("two.txt"))
        assertEquals(1, shell.model.state.value.drafts.size)
    }

    @Test
    fun theTextOfADeletedConversationGoesFromTheSettings() = inWindow {
        for (id in listOf("soak-1", "soak-2", "soak-3")) {
            open(id)
            type("for $id")
        }
        go(null)
        type("for the home page")
        // soak-3 is on screen
        open("soak-3")
        bridge.deleted += listOf("soak-1", "soak-3")
        shell.model.refreshSessions()
        frames(20)
        assertEquals("for soak-3", typed())
        assertEquals(setOf("soak-2", "soak-3", "home.composer"), shell.model.state.value.drafts.keys)
        go(DesktopNavigation.USAGE_TAG)
        until { settings.value.drafts == mapOf("soak-2" to "for soak-2", "home.composer" to "for the home page") }
    }

    @Test
    fun theTextIsSavedSoonAfterTheLastKey() = inWindow {
        open("soak-1")
        type("not sent")
        until { settings.value.drafts["soak-1"] == "not sent" }
        type("")
        until { settings.value.drafts.isEmpty() }
    }
}
