package dev.leash.personal.desktop.chat

import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.array
import dev.leash.personal.core.get
import dev.leash.personal.core.jsonObj
import dev.leash.personal.core.protocol.SessionFlagsPush
import dev.leash.personal.core.protocol.UpdatePush
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.core.string
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.screens.ProjectScreens
import dev.leash.personal.desktop.soak.SoakBridge
import java.io.File
import java.util.Locale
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
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The composer's model · effort and permission mode in the whole window: they show what the store holds as soon as it holds
 * it, also when nothing else of the app's state changes with it.
 */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
class ComposerControlsTest {
    /** Answers an attach when the test says so, as an agent that first has to load the conversation. */
    private class Bridge(val soak: SoakBridge) : BridgeLink by soak {
        private var seq = 6   // after the one turn of its history
        val answer = CompletableDeferred<Unit>()

        fun push(op: String, body: JsonElement, vararg more: Pair<String, JsonElement>) =
            onMessage!!(JsonObject(mapOf("op" to JsonPrimitive(op)) + body.jsonObject + more))

        fun update(u: JsonElement) = push("update", UpdatePush("agy", ID, SoakBridge.EPOCH, (++seq).toLong()).toProtocolJson(), "update" to u)

        override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
            if (method == "session/list") return agys(soak.call(method, params, timeoutMs).jsonObject)
            if (method != "bridge/attach") return soak.call(method, params, timeoutMs)
            answer.await()
            val a = soak.call(method, params, timeoutMs).jsonObject
            val usage = jsonObj("seq" to seq, "update" to jsonObj("sessionUpdate" to "usage_update", "used" to 22_000, "size" to 200_000))
            return JsonObject(a + ("events" to JsonArray(a["events"].array!! + usage)) + ("configOptions" to options("opus", "auto")))
        }

        /** The conversation is one of agy's, which has Turbo. */
        private fun agys(list: JsonObject) = JsonObject(list + ("sessions" to JsonArray(list["sessions"].array!!.map {
            if (it["sessionId"].string == ID) JsonObject(it.jsonObject + ("agent" to JsonPrimitive("agy"))) else it
        })))

        override suspend fun callOnce(method: String, params: JsonElement, timeoutMs: Long?) = call(method, params, timeoutMs)
    }

    private class Window(val shell: DesktopShell) : DroppedFilesTest.Root(shell) {
        private fun nodes(): List<SemanticsNode> {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
        }

        /** Which of the names a test gives its options the composer's controls carry. */
        fun controls(): Set<String> = nodes().filter { it.layoutInfo.isPlaced }
            .mapNotNull { it.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString("") }.filter { it in NAMES }.toSet()

        suspend fun settle() = repeat(20) { frames(2); delay(10) }
    }

    private fun play(running: Boolean = true, block: suspend (Window, AppModel, Bridge) -> Unit) = runBlocking(Dispatchers.Swing) {
        val was = Locale.getDefault()
        Locale.setDefault(Locale.US)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val bridge = Bridge(SoakBridge(scope, listOf(ProjectScreens.sampleProject()), turns = 1).apply { newest = 3 })
        val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), bridge, demoLink = { bridge })
        val w = Window(DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json")))
        try {
            model.start()
            withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
            // its turn runs already when the conversation is opened
            if (running) bridge.soak.turn(ID, true)
            w.frames(4)
            block(w, model, bridge)
        } finally {
            w.scene.close()
            scope.cancel()
            Locale.setDefault(was)
        }
    }

    private suspend fun Window.open(bridge: Bridge) {
        shell.navigation.openConversation(ID)
        settle()
        assertEquals("nothing is known of them yet", emptySet<String>(), controls())
        bridge.answer.complete(Unit)
        withTimeout(8_000) { while (shell.model.existingStore(ID)?.attached != true) { frames(1); delay(5) } }
        settle()
    }

    @Test
    fun aRunningConversationShowsThemOnceItsAnswerIsThere() = play { w, model, bridge ->
        w.open(bridge)
        val st = model.existingStore(ID)!!
        assertTrue(st.running && st.modelOption != null && st.modeOption != null)
        assertTrue("the context came with the same answer", w.shows("11%"))
        assertEquals(setOf("Opus", "Auto"), w.controls())
    }

    @Test
    fun soDoesAnIdleOne() = play(running = false) { w, _, bridge ->
        w.open(bridge)
        assertEquals(setOf("Opus", "Auto"), w.controls())
    }

    @Test
    fun theyFollowWhatTheBridgeSaysDuringATurn() = play { w, model, bridge ->
        w.open(bridge)
        bridge.update(jsonObj("sessionUpdate" to "config_option_update", "configOptions" to options("sonnet", "plan")))
        w.settle()
        assertEquals(setOf("Sonnet", "Plan"), w.controls())
        // Turbo switched on, and off again, on another device
        bridge.push("session_flags", SessionFlagsPush("agy", ID, true).toProtocolJson())
        w.settle()
        assertEquals(setOf("Sonnet", "Turbo"), w.controls())
        bridge.push("session_flags", SessionFlagsPush("agy", ID, false).toProtocolJson())
        w.settle()
        assertEquals(setOf("Sonnet", "Plan"), w.controls())
    }

    private companion object {
        const val ID = "soak-2"
        val NAMES = setOf("Opus", "Sonnet", "Auto", "Plan", "Turbo")

        fun options(model: String, mode: String): JsonArray {
            fun option(id: String, current: String, vararg names: Pair<String, String>) = jsonObj(
                "id" to id, "name" to id, "category" to id, "type" to "select", "currentValue" to current,
                "options" to names.map { (value, name) -> jsonObj("value" to value, "name" to name) },
            )
            return JsonArray(listOf(
                option("model", model, "opus" to "Opus", "sonnet" to "Sonnet"),
                option("mode", mode, "auto" to "Auto", "plan" to "Plan"),
            ))
        }
    }
}