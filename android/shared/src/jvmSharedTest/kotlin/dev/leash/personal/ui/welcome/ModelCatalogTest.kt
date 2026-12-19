package dev.leash.personal.ui.welcome

import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.ConfigChoice
import dev.leash.personal.core.ConfigOption
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.SessionSummary
import kotlinx.serialization.json.JsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class ModelCatalogTest {
    private class MapStorage : CatalogStorage {
        val values = mutableMapOf<String, String>()
        override fun read(key: String) = values[key]
        override fun write(key: String, value: String) { values[key] = value }
    }

    private fun option(id: String, current: String, vararg choices: String) =
        ConfigOption(id, id, id, "select", JsonPrimitive(current), choices.map { ConfigChoice(it, it.uppercase(), null, null) })

    @Test fun seedsUntilLearnedThenTheAgentsOwnListsPersist() {
        val storage = MapStorage()
        val c = ModelCatalog(storage)
        assertEquals(listOf("default", "sonnet", "haiku"), c.models("claude", null).map { it.value })
        assertEquals(listOf("default", "auto", "turbo"), c.modes("agy", hasTurbo = true).map { it.value })

        val store = ChatStore("s").apply {
            agent = "claude"
            configOptions = listOf(option("model", "opus", "opus", "sonnet"), option("thought_level", "high", "low", "high"))
        }
        c.learn(store)
        assertEquals(listOf("opus", "sonnet"), c.models("claude", null).map { it.value })
        assertEquals("high", c.profiles.value["claude"]?.defaultEffort)
        // a fresh catalog reads what was learned
        assertEquals(listOf("low", "high"), ModelCatalog(storage).efforts("claude").map { it.value })
    }

    @Test fun orchestratorModelsHideWhileItIsOff() {
        val c = ModelCatalog(MapStorage())
        val store = ChatStore("s").apply { agent = "agy"; configOptions = listOf(option("model", "a", "a", "orchestrator-x")) }
        c.learn(store)
        assertEquals(listOf("a"), c.models("agy", orchestratorEnabled = false).map { it.value })
        assertEquals(listOf("a", "orchestrator-x"), c.models("agy", orchestratorEnabled = true).map { it.value })
    }

    @Test fun initialSelectionPrefersTheLastLaunchThenTheFirstReadyAgent() {
        val state = AppState(
            connection = LinkState.Connected,
            agents = listOf(AgentInfo("agy", "Antigravity", "down"), AgentInfo("codex", "Codex", "ready", home = "/h")),
            sessions = listOf(SessionSummary("1", "codex", "/h/workspace/x", "t", 0L, false, 0)),
        )
        val c = ModelCatalog(MapStorage())
        val first = c.initialSelection(state, WorkspaceMapper(state))
        assertEquals("codex", first.agentId)
        assertEquals("gpt-5.4", first.modelValue)
        assertEquals("~/workspace/x", first.canonicalWorkspace)
        c.recordLaunch(first.copy(agentId = "agy", modelValue = "default"))
        assertEquals("agy", c.initialSelection(state, WorkspaceMapper(state)).agentId)
        c.recordLaunch(first.copy(agentId = "gone"))
        assertEquals("codex", c.initialSelection(state, WorkspaceMapper(state)).agentId)
    }

    @Test fun effortFollowsThePickedAgent() {
        val c = ModelCatalog(MapStorage())
        assertEquals("high", c.effortAfterPicking("codex", "high"))
        assertEquals("low", c.effortAfterPicking("codex", "max"))
        assertNull(c.effortAfterPicking("agy", null))
    }
}
