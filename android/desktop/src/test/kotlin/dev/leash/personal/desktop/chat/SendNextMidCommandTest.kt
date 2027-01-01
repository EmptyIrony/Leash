package dev.leash.personal.desktop.chat

import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextLayoutResult
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.array
import dev.leash.personal.core.bool
import dev.leash.personal.core.get
import dev.leash.personal.core.jsonObj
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
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Send Next while a command runs, in the whole window and through the composer's own menu: from the click until the command
 * ends, no frame shows it as over, or the agent as only thinking (core ChatStoreCarried.kt).
 */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
class SendNextMidCommandTest {
    /** The message sent with Send Next is echoed when the test says so, as on a slow link. */
    private class Bridge(val soak: SoakBridge) : BridgeLink by soak {
        private var seq = 6   // after the one turn of its history
        val echo = CompletableDeferred<Unit>()

        fun update(u: JsonElement) {
            seq++
            val push = UpdatePush("claude", ID, SoakBridge.EPOCH, seq.toLong()).toProtocolJson().jsonObject
            onMessage!!(JsonObject(mapOf("op" to JsonPrimitive("update")) + push + mapOf("update" to u)))
        }

        override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
            if (method != "session/prompt" || params["steer"].bool != true) return soak.call(method, params, timeoutMs)
            echo.await()
            update(user(params["prompt"].array!!.first()["text"].string!!, params["id"].string))
            delay(30)
            return jsonObj("outcome" to "steered")
        }

        override suspend fun callOnce(method: String, params: JsonElement, timeoutMs: Long?) = call(method, params, timeoutMs)
    }

    private class Window(shell: DesktopShell) : DroppedFilesTest.Root(shell) {
        private fun nodes(): List<SemanticsNode> {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
        }

        /** The running turn's texts with their heights, the capsule over the composer with them. */
        fun turn(): List<Pair<Float, String>> {
            val all = nodes().mapNotNull { n ->
                val out = mutableListOf<TextLayoutResult>()
                n.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(out)
                out.firstOrNull()?.let { n.positionInWindow to it.layoutInput.text.text }
            }
            val from = all.first { it.second == "go" }.first
            val to = nodes().filter { SemanticsActions.SetText in it.config }.maxOf { it.positionInWindow.y }
            return all.filter { (at, _) -> at.x > SIDEBAR && at.y > from.y && at.y < to - 5 }.map { (at, text) -> at.y to text }
        }

        /** Draws for [ms] and hands every frame's texts to [check]. */
        suspend fun watch(ms: Long, check: (List<Pair<Float, String>>) -> Unit) {
            val end = System.currentTimeMillis() + ms
            while (System.currentTimeMillis() < end) {
                frames(1)
                check(turn())
                delay(8)
            }
        }

        suspend fun until(what: () -> Boolean) = withTimeout(8_000) { while (!what()) { frames(1); delay(5) } }

        suspend fun sendNext(text: String) {
            nodes().filter { SemanticsActions.SetText in it.config }.maxBy { it.positionInWindow.y }.config[SemanticsActions.SetText].action!!(AnnotatedString(text))
            frames(4)
            val send = nodes().filter { it.config.getOrNull(SemanticsProperties.ContentDescription)?.contains("Send") == true }.maxBy { it.positionInWindow.y }
            rightClick(send.boundsInWindow.center)
            until { shows("Send next") }
            click(middle("Send next"))
        }
    }

    /** [line] is what the running step [id] reads as; [then] came after it began. */
    private fun play(id: String, line: String, kind: String = "execute", vararg then: JsonElement) = runBlocking(Dispatchers.Swing) {
        val was = Locale.getDefault()
        Locale.setDefault(Locale.US)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val bridge = Bridge(SoakBridge(scope, listOf(ProjectScreens.sampleProject()), turns = 1).apply { newest = 3 })
        val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), bridge, demoLink = { bridge })
        val w = Window(DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json")))
        try {
            model.start()
            withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
            w.open(ID)
            bridge.soak.turn(ID, true)
            bridge.update(user("go"))
            bridge.update(tool(id, kind, "in_progress"))
            val began = System.currentTimeMillis()
            then.forEach(bridge::update)
            w.watch(300) {}

            fun runs(texts: List<Pair<Float, String>>) {
                val t = texts.map { it.second }
                assertTrue("the step is gone: $t", line in t)
                assertFalse("the step reads as done: $t", t.any { it.startsWith("Ran ") || it.startsWith("Used ") || it.startsWith("Worked ") })
                assertFalse("only thinking: $t", t.any { it.startsWith("Thinking") })
            }
            w.sendNext("also this")
            w.watch(2_600, ::runs)   // longer than the message waits for its bubble
            assertTrue(w.shows("also this"))
            bridge.echo.complete(Unit)
            w.until { w.shows(NEXT) || model.existingStore(ID)!!.outgoing.isEmpty() }
            var seconds = 0
            w.watch(1_500) { texts ->
                runs(texts)
                assertTrue("$texts", texts.any { it.second == NEXT })
                assertTrue("$texts", texts.any { it.second == "Working" })
                // the step's own time, beside its name; the capsule says the name too
                val row = texts.first { it.second == line }.first
                val now = texts.filter { kotlin.math.abs(it.first - row) < 6 }.firstNotNullOf { SECONDS.matchEntire(it.second) }.groupValues[1].toInt()
                assertTrue("its time started over: $now after $seconds", now >= seconds && now >= (System.currentTimeMillis() - began) / 1000 - 2)
                seconds = now
            }

            bridge.update(tool(id, kind, "completed"))
            w.watch(1_000) { texts ->
                assertFalse("the row that fades is another one: $texts", texts.any { it.second == "Thinking…" })
                assertFalse("$texts", texts.any { it.second == "Working" })
            }
            assertEquals(1, w.turn().count { it.second == "Thinking" && it.first < w.start("Thinking").y + 20 })
            assertFalse(w.shows(NEXT))
            bridge.update(chunk("agent_message_chunk", "All done."))
            w.until { w.shows("All done.") }
            w.watch(300) { texts -> assertFalse("$texts", texts.any { it.second == NEXT || it.second == line }) }
        } finally {
            w.scene.close()
            scope.cancel()
            Locale.setDefault(was)
        }
    }

    @Test
    fun aCommand() = play("make all", "Running make all…")

    @Test
    fun aCommandOfTheWorkspace() = play("mcp__leash_workspace__Bash", "mcp__leash_workspace__Bash…", "other")

    @Test
    fun aCommandTheAgentThoughtAfter() = play("make all", "Running make all…", then = arrayOf(chunk("agent_thought_chunk", "Waiting for it.")))

    @Test
    fun aCommandTheAgentWroteAfter() = play("make all", "Running make all…", then = arrayOf(chunk("agent_message_chunk", "It runs now.")))

    private companion object {
        const val ID = "soak-1"
        const val NEXT = "Your message is next, after this step"
        const val SIDEBAR = 300
        val SECONDS = Regex("(\\d+)s")

        fun chunk(kind: String, text: String, meta: JsonElement? = null) =
            jsonObj("sessionUpdate" to kind, "content" to jsonObj("type" to "text", "text" to text), "_meta" to meta)
        fun user(text: String, id: String? = null) = chunk("user_message_chunk", text, jsonObj("leash" to jsonObj("synthetic" to true, "promptId" to id)))
        fun tool(command: String, kind: String, status: String) =
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to command, "title" to command, "kind" to kind, "status" to status, "rawInput" to jsonObj("command" to command))
    }
}
