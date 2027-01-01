package dev.leash.personal.desktop.chat

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.Settings
import dev.leash.personal.core.array
import dev.leash.personal.core.get
import dev.leash.personal.core.string
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.screens.ProjectScreens
import dev.leash.personal.desktop.soak.SoakBridge
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** What is kept for a conversation that no pane shows, and until when. */
class UnsentMessagesTest {
    private class Bridge(val soak: SoakBridge) : BridgeLink by soak {
        val deleted = mutableSetOf<String>()
        var change: (JsonElement) -> JsonElement = { it }
        override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
            val r = soak.call(method, params, timeoutMs)
            return if (method == "session/list") r.withoutSessions(deleted).let(change) else r
        }
    }

    private val photo = byteArrayOf(1)
    private val file = DeskAttachment.Upload(PendingFile("a.txt", byteArrayOf(2)))

    private fun test(run: suspend (AppModel, UnsentMessages, Bridge) -> Unit) = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val bridge = Bridge(SoakBridge(scope, listOf(ProjectScreens.sampleProject()), turns = 1).apply { newest = 3 })
        val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), bridge, demoLink = { bridge })
        try {
            model.start()
            withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.any { s -> s.id == "soak-1" } } }
            run(model, UnsentMessages(model), bridge)
        } finally {
            scope.cancel()
        }
    }

    private fun UnsentMessages.visit(id: String, work: (UnsentMessage) -> Unit = {}) {
        val m = of(id)
        shown(m)
        work(m)
        left(m)
    }

    @Test
    fun onlyAttachmentsAreKept() = test { model, all, _ ->
        all.visit("soak-1") { it.setText("text") }
        assertTrue("the text is the model's", all.sessionIds.isEmpty())
        assertEquals("text", model.state.value.drafts["soak-1"])
        all.visit("soak-2") { it.images = listOf(photo); it.files = listOf(file) }
        assertEquals(setOf("soak-2"), all.sessionIds)
        all.visit("soak-2") {
            assertSame(photo, it.images.single())
            assertSame(file, it.files.single())
            it.images = emptyList()
        }
        assertEquals(setOf("soak-2"), all.sessionIds)
        all.visit("soak-2") { it.files = emptyList() }
        assertTrue(all.sessionIds.isEmpty())
    }

    @Test
    fun theyGoWithTheirConversation() = test { model, all, bridge ->
        var open: UnsentMessage? = null
        for (id in listOf("soak-1", "soak-2")) all.attach(id, listOf(photo), emptyList())
        all.of("soak-3").let { all.shown(it); it.images = listOf(photo); open = it }
        // one the list never had says nothing by not being there
        all.attach("elsewhere", listOf(photo), emptyList())
        bridge.deleted += listOf("soak-1", "soak-3")
        model.refreshSessions()
        assertFalse(model.state.value.sessions.any { it.id == "soak-1" })
        all.sessionsChanged()
        assertEquals("a pane still shows soak-3", setOf("soak-2", "soak-3", "elsewhere"), all.sessionIds)
        all.left(open!!)
        assertEquals(setOf("soak-2", "elsewhere"), all.sessionIds)
    }

    @Test
    fun aLostConnectionTakesNothing() = test { model, all, _ ->
        all.attach("soak-1", listOf(photo), emptyList())
        model.setUseDemo(false)
        assertTrue(model.state.value.sessions.isEmpty())
        all.sessionsChanged()
        assertEquals(setOf("soak-1"), all.sessionIds)
    }

    /** The saved texts after the bridge's list was read again. */
    private suspend fun AppModel.listedAgain(all: UnsentMessages): Set<String> {
        refreshSessions()
        all.sessionsChanged()
        return state.value.drafts.keys
    }

    @Test
    fun theTextOfADeletedConversationGoes() = test { model, all, bridge ->
        val others = setOf("soak-2", "home.composer", DesktopNavigation.threadTag("soak-1"), "never listed")
        for (key in others + "soak-1") model.setDraft("text", key)
        assertEquals(others + "soak-1", model.listedAgain(all))
        bridge.deleted += "soak-1"
        assertEquals(others, model.listedAgain(all))
    }

    // what the bridge lists is cut at its oldest end, and a conversation nothing was sent in is not listed for long
    @Test
    fun aConversationThatIsOnlyMissingKeepsItsText() = test { model, all, bridge ->
        fun rows() = model.state.value.sessions
        model.listedAgain(all)
        val agent = rows().first { it.id == "soak-1" }.agent
        val oldest = rows().filter { it.agent == agent }.minBy { it.updatedAtMs!! }.id
        for (key in rows().map { it.id }) model.setDraft("text", key)
        val before = model.listedAgain(all)
        bridge.deleted += oldest
        assertEquals("the oldest", before, model.listedAgain(all))
        bridge.deleted += rows().filter { it.agent == agent }.map { it.id }
        assertEquals("all of an agent's", before, model.listedAgain(all))
        bridge.deleted += rows().map { it.id }
        assertEquals("all there are", before, model.listedAgain(all))
        assertTrue(rows().isEmpty())
    }

    @Test
    fun aConversationWithoutATitleKeepsItsText() = test { model, all, bridge ->
        bridge.change = { list ->
            JsonObject(list.jsonObject + ("sessions" to JsonArray(list["sessions"].array.orEmpty().map {
                if (it["sessionId"].string == "soak-1") JsonObject(it.jsonObject - "title") else it
            })))
        }
        for (key in listOf("soak-1", "soak-2")) model.setDraft("text", key)
        assertEquals(setOf("soak-1", "soak-2"), model.listedAgain(all))
        bridge.deleted += listOf("soak-1", "soak-2")
        assertEquals(setOf("soak-1"), model.listedAgain(all))
    }

    @Test
    fun anotherBridgesListTakesNoText() = test { model, all, bridge ->
        model.setDraft("text", "soak-1")
        model.listedAgain(all)
        bridge.deleted += "soak-1"
        model.setConnection("other", 1, "token")
        all.sessionsChanged()
        withTimeout(15_000) { model.state.first { it.sessions.isNotEmpty() } }
        assertEquals(setOf("soak-1"), model.listedAgain(all))
        assertTrue(model.state.value.sessions.isNotEmpty())
    }

    @Test
    fun anotherBridgesBoardTakesNoTeamThreadsMessage() = test { model, all, bridge ->
        bridge.soak.teamThreads("one", "two")
        all.teamBoardChanged()
        for (id in listOf("one", "two")) model.setDraft("text", DesktopNavigation.threadTag(id))
        model.setUseDemo(false)
        all.teamBoardChanged()
        assertEquals("no board", 2, model.state.value.drafts.size)
        model.setConnection("other", 1, "token")
        bridge.soak.teamThreads("three")
        assertEquals("three", model.state.value.teamBoard?.threads?.single()?.id)
        all.teamBoardChanged()
        assertEquals("another bridge's", 2, model.state.value.drafts.size)
    }

    @Test
    fun wordsDictatedLastComeAfterTheConversationWasLeft() = test { model, all, _ ->
        var dictate: (String) -> Unit = {}
        all.visit("soak-1") { dictate = it::dictate; it.setText("one tow") }
        dictate("one two")
        assertEquals("one two", model.state.value.drafts["soak-1"])
        assertTrue(all.sessionIds.isEmpty())
        all.visit("soak-1") { assertEquals("one two", it.draft.text) }
    }

    @Test
    fun whatTheModelWasGivenMeanwhileIsShown() = test { model, all, _ ->
        all.visit("soak-1") { it.setText("old"); it.images = listOf(photo) }
        model.setDraft("new", "soak-1")
        all.visit("soak-1") {
            assertEquals("new", it.draft.text)
            assertEquals(1, it.images.size)
        }
    }
}
