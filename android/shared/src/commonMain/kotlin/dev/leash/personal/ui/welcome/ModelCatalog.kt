package dev.leash.personal.ui.welcome

import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.ConfigChoice
import dev.leash.personal.core.string
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json

/** Where [ModelCatalog] keeps its two JSON values (the Mac: UserDefaults; Windows: desktop.json). */
interface CatalogStorage {
    fun read(key: String): String?
    fun write(key: String, value: String)
}

/**
 * The models, efforts and permission modes of every agent, learned from their conversations, with seed lists before an
 * agent's first one, and the selection last used to start a conversation from Welcome (ios MacModelCatalog).
 */
class ModelCatalog(private val storage: CatalogStorage) {
    @Serializable
    data class CachedChoice(val value: String, val name: String, val description: String? = null, val group: String? = null) {
        constructor(c: ConfigChoice) : this(c.value, c.name, c.description, c.group)
    }

    @Serializable
    data class AgentConfigCache(
        val modelConfigId: String = "model",
        val models: List<CachedChoice> = emptyList(),
        val defaultModel: String? = null,
        val effortConfigId: String = "thought_level",
        val efforts: List<CachedChoice> = emptyList(),
        val defaultEffort: String? = null,
        val modeConfigId: String? = null,
        val modes: List<CachedChoice> = emptyList(),
        val defaultMode: String? = null,
    )

    /** What Welcome starts the next conversation with. */
    @Serializable
    data class LaunchSelection(
        val agentId: String,
        val modelValue: String,
        val modelName: String,
        val effortValue: String? = null,
        val modeValue: String? = null,
        val canonicalWorkspace: String? = null,
    )

    private val _profiles = MutableStateFlow(decode(storage.read(CACHE_KEY), profilesSerializer) ?: emptyMap())
    /** Each agent's learned lists, by agent id. */
    val profiles: StateFlow<Map<String, AgentConfigCache>> = _profiles

    var lastSelection: LaunchSelection? = decode(storage.read(LAST_SELECTION_KEY), LaunchSelection.serializer())
        private set

    /** Learns [store]'s agent's models, efforts and modes (and the first current value of each as its default). */
    fun learn(store: ChatStore) {
        val before = _profiles.value[store.agent] ?: AgentConfigCache()
        var p = before
        store.modelOption?.takeIf { it.choices.isNotEmpty() }?.let { m ->
            p = p.copy(modelConfigId = m.id, models = m.choices.map(::CachedChoice))
            m.current.string?.takeIf { it.isNotEmpty() && p.defaultModel == null }?.let { p = p.copy(defaultModel = it) }
        }
        store.effortOption?.takeIf { it.choices.isNotEmpty() }?.let { e ->
            p = p.copy(effortConfigId = e.id, efforts = e.choices.map(::CachedChoice))
            e.current.string?.takeIf { it.isNotEmpty() && p.defaultEffort == null }?.let { p = p.copy(defaultEffort = it) }
        }
        val mo = store.modeOption?.takeIf { it.choices.isNotEmpty() }
        if (mo != null) {
            p = p.copy(modeConfigId = mo.id, modes = mo.choices.map(::CachedChoice))
            mo.current.string?.takeIf { it.isNotEmpty() && p.defaultMode == null }?.let { p = p.copy(defaultMode = it) }
        } else if (store.modes.isNotEmpty()) {
            p = p.copy(modes = store.modes.map { CachedChoice(it.id, it.name) })
        }
        if (p != before) {
            _profiles.value = _profiles.value + (store.agent to p)
            storage.write(CACHE_KEY, json.encodeToString(profilesSerializer, _profiles.value))
        }
    }

    /** Remembers [selection] as the next default. */
    fun recordLaunch(selection: LaunchSelection) {
        lastSelection = selection
        storage.write(LAST_SELECTION_KEY, json.encodeToString(LaunchSelection.serializer(), selection))
    }

    /** The agent's models, its seeds before it was learned; without Orchestrator models while that is off. */
    fun models(agentId: String, orchestratorEnabled: Boolean?): List<CachedChoice> {
        val raw = _profiles.value[agentId]?.models?.takeIf { it.isNotEmpty() } ?: seedModels(agentId)
        if (orchestratorEnabled != false) return raw
        val filtered = raw.filter { !it.value.contains("orchestrator", ignoreCase = true) && !it.name.contains("orchestrator", ignoreCase = true) }
        return filtered.ifEmpty { raw }
    }

    fun efforts(agentId: String): List<CachedChoice> = _profiles.value[agentId]?.efforts?.takeIf { it.isNotEmpty() } ?: seedEfforts(agentId)

    /** The agent's permission modes, with Turbo added when the agent has it. */
    fun modes(agentId: String, hasTurbo: Boolean): List<CachedChoice> {
        val list = _profiles.value[agentId]?.modes?.takeIf { it.isNotEmpty() } ?: seedModes(agentId)
        return if (hasTurbo && list.none { it.value == TURBO }) list + CachedChoice(TURBO, "Turbo · approve all") else list
    }

    /** The effort to keep after picking a model of [agentId]: [current] when that agent has it, else its default or first. */
    fun effortAfterPicking(agentId: String, current: String?): String? {
        val next = efforts(agentId)
        if (current == null || next.any { it.value == current }) return current
        return _profiles.value[agentId]?.defaultEffort ?: next.firstOrNull()?.value
    }

    /** The last selection while its agent is there, else the first ready agent's first model in the most recent workspace. */
    fun initialSelection(state: AppState, mapper: WorkspaceMapper): LaunchSelection {
        val available = if (state.agents.isEmpty()) listOf("agy") else state.agents.map { it.id }
        lastSelection?.takeIf { it.agentId in available }?.let { return it }
        val agent = state.agents.firstOrNull { it.isReady }?.id ?: available.firstOrNull() ?: "agy"
        val first = models(agent, state.agent(agent)?.orchestrator).firstOrNull()
        return LaunchSelection(
            agentId = agent,
            modelValue = first?.value ?: "",
            modelName = first?.name ?: state.agentLabel(agent),
            effortValue = _profiles.value[agent]?.defaultEffort,
            modeValue = _profiles.value[agent]?.defaultMode,
            canonicalWorkspace = mapper.recentWorkspaces().firstOrNull()?.canonicalPath,
        )
    }

    companion object {
        const val CACHE_KEY = "aggregatedModelCatalog.v1"
        const val LAST_SELECTION_KEY = "lastHomeLaunchSelection.v1"
        const val TURBO = "turbo"
        private val json = Json { ignoreUnknownKeys = true }
        private val profilesSerializer = MapSerializer(String.serializer(), AgentConfigCache.serializer())

        private fun <T> decode(text: String?, serializer: kotlinx.serialization.KSerializer<T>): T? =
            text?.let { runCatching { json.decodeFromString(serializer, it) }.getOrNull() }

        // Curated seeds before an agent's first conversation returns its own lists.
        fun seedModels(agentId: String): List<CachedChoice> = when (agentId) {
            "claude" -> listOf(CachedChoice("default", "Claude Opus (Default)"), CachedChoice("sonnet", "Claude Sonnet"), CachedChoice("haiku", "Claude Haiku"))
            "codex" -> listOf(CachedChoice("gpt-5.4", "GPT-5.4"), CachedChoice("gpt-5.3-codex", "GPT-5.3 Codex"))
            else -> listOf(CachedChoice("default", "Default (Recommended)"))
        }

        fun seedEfforts(agentId: String): List<CachedChoice> = when (agentId) {
            "claude", "codex" -> listOf(CachedChoice("low", "Low"), CachedChoice("medium", "Medium"), CachedChoice("high", "High"))
            else -> emptyList()
        }

        fun seedModes(agentId: String): List<CachedChoice> = when (agentId) {
            "claude" -> listOf(CachedChoice("default", "Manual"), CachedChoice("acceptEdits", "Accept edits"), CachedChoice("plan", "Plan"), CachedChoice("bypassPermissions", "Bypass permissions"))
            "codex" -> listOf(CachedChoice("workspace-write", "Workspace access"), CachedChoice("read-only", "Read-only"), CachedChoice("agent-full-access", "Full access"))
            else -> listOf(CachedChoice("default", "Ask"), CachedChoice("auto", "Auto"))
        }
    }
}
