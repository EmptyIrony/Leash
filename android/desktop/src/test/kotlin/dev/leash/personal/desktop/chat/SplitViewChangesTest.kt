package dev.leash.personal.desktop.chat

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.array
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.DemoScript
import dev.leash.personal.core.get
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.string
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.InspectorTab
import dev.leash.personal.desktop.screens.ProjectScreens
import dev.leash.personal.desktop.soak.SoakBridge
import dev.leash.personal.ui.res.commit
import dev.leash.personal.ui.res.files_changed
import java.io.File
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
import org.jetbrains.compose.resources.getPluralString
import org.jetbrains.compose.resources.getString
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import dev.leash.personal.ui.res.Res as SharedRes

/** The changes of a turn belong to the conversation they were opened in, also in Split View. In the whole window. */
class SplitViewChangesTest {
    /** soak-2 works in a folder below the others', so its files are named differently. */
    private class Bridge(private val soak: SoakBridge) : BridgeLink by soak {
        /** What was sent: the conversation and the text. */
        val prompts = mutableListOf<Pair<String?, String>>()
        override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
            if (method == "session/prompt") prompts += params["sessionId"].string to params["prompt"].array.orEmpty().mapNotNull { it["text"].string }.joinToString("")
            val r = soak.call(method, params, timeoutMs)
            return when (method) {
                "session/list" -> JsonObject(r.jsonObject + ("sessions" to JsonArray(r["sessions"].array.orEmpty().map(::inItsFolder))))
                "bridge/attach" -> inItsFolder(r)
                else -> r
            }
        }

        private fun inItsFolder(o: JsonElement): JsonElement =
            if (o["sessionId"].string == "soak-2") JsonObject(o.jsonObject + ("cwd" to JsonPrimitive(DemoScript.PROJECT + "/src"))) else o

        override suspend fun callOnce(method: String, params: JsonElement, timeoutMs: Long?) = call(method, params, timeoutMs)
    }

    private class Window(val shell: DesktopShell, val bridge: Bridge) : DroppedFilesTest.Root(shell) {
        val nav get() = shell.navigation

        private fun texts(text: String): List<SemanticsNode> {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
                .filter { n -> n.config.getOrNull(SemanticsProperties.Text)?.any { it.text == text } == true }
                .sortedBy { it.positionInWindow.x }
        }

        private fun at(n: SemanticsNode): Offset = n.boundsInWindow.center

        suspend fun until(what: suspend () -> Boolean) = withTimeout(8_000) { while (!what()) { frames(2); delay(10) } }

        /** soak-1, and soak-2 beside it. */
        suspend fun split() {
            open("soak-1")
            nav.openSplitView("soak-2")
            until { shell.model.existingStore("soak-2")?.attached == true && rows().size == 2 }
            frames(20)
        }

        private suspend fun rows() = texts(getPluralString(SharedRes.plurals.files_changed, 1, 1))

        /** Opens the changes of the last answer in the left or the right pane. */
        suspend fun changes(pane: Int = 0) {
            until { rows().size > pane }
            click(at(rows()[pane]))
            until { nav.inspectorTarget != null && nav.inspectorTab == InspectorTab.Changes && commits().isNotEmpty() }
            // a conversation that nobody shows is let go after a moment
            delay(800)
            frames(20)
        }

        private suspend fun commits() = texts(getString(SharedRes.string.commit))

        suspend fun commit() {
            click(at(commits().single()))
            runCatching { until { bridge.prompts.isNotEmpty() } }
            frames(20)
        }
    }

    private fun inWindow(test: suspend Window.() -> Unit) = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val bridge = Bridge(SoakBridge(scope, listOf(ProjectScreens.sampleProject()), turns = 1).apply { newest = 5 })
        val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), bridge, demoLink = { bridge })
        val window = Window(DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json")), bridge)
        try {
            window.frames(2)
            model.start()
            withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
            window.test()
        } finally {
            window.scene.close()
            scope.cancel()
        }
    }

    @Test
    fun commitReachesTheSecondConversationWhenTheChangesAreIts() = inWindow {
        split()
        changes(pane = 1)
        commit()
        assertEquals(listOf<String?>("soak-2"), bridge.prompts.map { it.first })
        val text = bridge.prompts.single().second
        assertTrue(text, "File1.kt" in text)
        assertFalse("named from the first conversation's folder: $text", "src/File1.kt" in text)
    }

    @Test
    fun commitReachesTheFirstConversationWhenTheChangesAreIts() = inWindow {
        split()
        changes(pane = 0)
        commit()
        assertEquals(listOf<String?>("soak-1"), bridge.prompts.map { it.first })
        assertTrue(bridge.prompts.single().second, "src/File1.kt" in bridge.prompts.single().second)
    }

    /** By another page: the panel is gone meanwhile, what it shows is not. */
    @Test
    fun changesDoNotFollowToAnotherConversationByAnotherPage() = inWindow {
        open("soak-1")
        changes()
        shell.navigation.select(DesktopNavigation.USAGE_TAG)
        frames(20)
        open("soak-1")
        assertNotNull(nav.inspectorTarget)
        shell.navigation.select(DesktopNavigation.USAGE_TAG)
        frames(20)
        open("soak-2")
        assertNull(nav.inspectorTarget)
    }
}
