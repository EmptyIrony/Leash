package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.ProjectEvent
import kotlin.properties.ReadWriteProperty
import kotlin.reflect.KProperty
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive

/**
 * Per-session transcript store (ported from ios Core/Chat/ChatStore*.swift). Plain fields; every change bumps [version],
 * while structural entry/plan changes also bump [structureVersion] so [displayItems] stays memoized during rapid chunk streaming.
 */
class ChatStore(
    val sessionId: String,
    val thoughtTranslator: ThoughtTranslator? = null,
) {
    private val _version = MutableStateFlow(0L)
    val version: StateFlow<Long> = _version

    /** Call after changing a nested item (a message streaming into its row, a tool's status). */
    fun touch() { _version.value = _version.value + 1 }

    private class Tracked<T>(private var value: T, private val changed: () -> Unit) : ReadWriteProperty<Any?, T> {
        override fun getValue(thisRef: Any?, property: KProperty<*>): T = value
        override fun setValue(thisRef: Any?, property: KProperty<*>, value: T) {
            if (this.value != value) { this.value = value; changed() }
        }
    }

    private fun <T> tracked(initial: T) = Tracked(initial, ::touch)

    var agent by tracked("agy")
    var cwd: String? by tracked(null)
    var title: String? by tracked(null)
    val entries = mutableListOf<ChatEntry>()

    private var _running = false
    var running: Boolean
        get() = _running
        set(value) {
            if (_running != value) {
                val wasRunning = _running
                _running = value
                if (!wasRunning && value) {
                    resetLiveTelemetry()
                    promptSuggestions = emptyList()
                }
                if (wasRunning && !value) finalizeTrailingThought()
                touch()
            }
        }

    var shellRunning by tracked(false)
    var lastStopReason: String? by tracked(null)
    var configOptions: List<ConfigOption> by tracked(emptyList())
    var modes: List<SessionMode> by tracked(emptyList())
    var currentMode: String? by tracked(null)
    var commands: List<AgentCommand> by tracked(emptyList())
    var promptSuggestions: List<String> by tracked(emptyList())
    var usage: Pair<Int, Int>? by tracked(null)
    var autoApprove by tracked(false)
    var turnStartedAtMs: Long? by tracked(null)
    var attached by tracked(false)
    var pendingAttach = false
    var loading by tracked(false)
    var hasMoreHistory by tracked(false)
    var loadingMoreHistory by tracked(false)
    var oldestHistoryCursor: Long? = null
    var composerError: Problem? by tracked(null)
    var loadError: Problem? by tracked(null)
    var lockedBy: String? by tracked(null)
    /** Outbox messages the user gets back: the composer on screen takes them at once ([AppModel.takeBack]). */
    var givenBack: List<String> by tracked(emptyList())
    var queued: List<QueuedMessage> by tracked(emptyList())
    var removedQueued: RemovedQueued? by tracked(null)
    var removedPrompt: Deferred<List<JsonElement>?>? = null
    /** Fires once when a live `ProjectNoteKind.Events` message first arrives on this session (never on history/replay). */
    var onLiveProjectEvents: ((sessionId: String, messageId: PlatformUuid, events: List<ProjectEvent>) -> Unit)? = null
    var sideQuestions: List<SideQuestion> by tracked(emptyList())
    /** The outbox's messages drawn after the transcript ([AppModel.syncOutgoing]). */
    var outgoing: List<OutgoingMessage> by tracked(emptyList())
    /** A user's message with this `promptId` is in the transcript now. */
    internal var onEcho: ((promptId: String) -> Unit)? = null
    /** The message that made this store `running`, until the bridge says a turn runs. */
    internal var openingTurn: String? = null
    /** The running turn by the bridge's own `startedAt`, which a stop names. */
    internal var turnStamp: Long? = null
    /** A stop for the turn with this stamp did not get through ([AppModel.cancel]). */
    internal var stopWanted: Long? = null
    var expandedGroups: Set<PlatformUuid> by tracked(emptySet())
    var expandedSteps: Set<PlatformUuid> by tracked(emptySet())
    var collapsedLiveChecklists: Set<PlatformUuid> by tracked(emptySet())
    var expandedDoneChecklists: Set<PlatformUuid> by tracked(emptySet())
    var expandedLiveHeaderChecklists: Set<PlatformUuid> by tracked(emptySet())

    val liveTelemetry = LiveTurnTelemetry()

    fun isLiveChecklistExpanded(id: PlatformUuid): Boolean = id !in collapsedLiveChecklists
    fun toggleLiveChecklist(id: PlatformUuid) {
        collapsedLiveChecklists = if (id in collapsedLiveChecklists) collapsedLiveChecklists - id else collapsedLiveChecklists + id
    }

    fun isDoneChecklistExpanded(id: PlatformUuid): Boolean = id in expandedDoneChecklists
    fun toggleDoneChecklist(id: PlatformUuid) {
        expandedDoneChecklists = if (id in expandedDoneChecklists) expandedDoneChecklists - id else expandedDoneChecklists + id
    }

    fun isLiveHeaderChecklistExpanded(id: PlatformUuid): Boolean = id in expandedLiveHeaderChecklists
    fun toggleLiveHeaderChecklist(id: PlatformUuid) {
        expandedLiveHeaderChecklists = if (id in expandedLiveHeaderChecklists) expandedLiveHeaderChecklists - id else expandedLiveHeaderChecklists + id
    }

    fun forgetRemovedQueued() {
        removedQueued = null
        removedPrompt = null
    }

    fun resolveSideQuestion(id: PlatformUuid, answer: String?, error: Problem?) {
        sideQuestions = sideQuestions.map { if (it.id == id) it.copy(answer = answer, error = error) else it }
    }

    // Internal sync & display memoization state
    /** The bridge feeds it, or it holds what only this device knows: it must not be replaced by a new one. */
    internal val isInUse: Boolean
        get() = attached || attaching || pendingAttach || stopWanted != null || outgoing.isNotEmpty() || givenBack.isNotEmpty() ||
            sideQuestions.isNotEmpty() || removedQueued != null

    var epoch: String? = null
    var attaching = false
    var reattachNeeded = false
    var lastSeq = 0
    val bufferedUpdates = mutableListOf<Pair<Int, JsonElement>>()
    internal val toolIndex = mutableMapOf<String, ToolItem>()
    internal var planItem: PlanItem? = null
    internal var markdownPlanItem: PlanItem? = null
    internal val turnPlanItems = mutableListOf<PlanItem>()
    internal val subIndex = mutableMapOf<String, SubagentItem>()
    internal val liveGroupId: PlatformUuid = randomUuid()
    internal var adoptedEcho: MessageItem? = null
    internal var echoImagesToSkip = 0

    internal var structureVersion = 0L
    private data class DisplayCacheKey(
        val structureVersion: Long,
        val running: Boolean,
        val outgoing: List<OutgoingMessage>,
        val expandedGroups: Set<PlatformUuid>,
    )
    private var cachedDisplayKey: DisplayCacheKey? = null
    private var cachedDisplayItems: List<DisplayItem>? = null

    fun subagent(sessionId: String): SubagentItem? = subIndex[sessionId]
    val runningSubagents: List<SubagentItem> get() = entries.mapNotNull { (it as? ChatEntry.Subagent)?.item?.takeIf { s -> s.isRunning } }

    val modelOption: ConfigOption? get() = configOptions.firstOrNull { it.category == "model" || it.id == "model" }
    val effortOption: ConfigOption? get() = configOptions.firstOrNull { it.category == "thought_level" || it.id == "thought_level" }
    val modeOption: ConfigOption? get() = configOptions.firstOrNull { it.category == "mode" || it.id == "mode" }

    val isGemini: Boolean
        get() = isGeminiModel(agent, modelOption?.current.string, modelOption?.currentName)

    fun isGeminiTurn(group: ActivityGroup): Boolean {
        val model = group.stats?.model ?: group.turnModel
        return if (!model.isNullOrBlank()) isGeminiModel(agent, model, model) else isGemini
    }

    fun isGeminiSubagent(sub: SubagentItem): Boolean {
        val model = sub.model
        return if (!model.isNullOrBlank()) isGeminiModel(agent, model, model) else isGemini
    }

    internal fun finalizeTrailingThought() {
        if (!isGemini) return
        val lastThought = (entries.lastOrNull() as? ChatEntry.Message)?.item
            ?.takeIf { it.role == MessageItem.Role.Thought && it.hasVisibleContent } ?: return
        thoughtTranslator?.translateIfNeeded(lastThought, live = false) { touch() }
    }

    fun setLocalConfigValue(id: String, value: JsonElement) {
        configOptions = configOptions.map { if (it.id == id) it.withCurrent(value) else it }
    }

    /**
     * The agent's whole list: ACP sends all of it every time, so an option that is not in it is gone. A list without any
     * option says nothing about the conversation (it always runs on some model), so what is known stays.
     */
    fun setConfigOptions(j: JsonElement?) {
        configOptions = j.array?.mapNotNull(ConfigOption::parse)?.takeIf { it.isNotEmpty() } ?: return
    }

    /** The agent changed its mode: it may say so only here, so the mode option, which the composer shows, follows. */
    internal fun modeChanged(id: String?) {
        currentMode = id ?: return
        modeOption?.let { setLocalConfigValue(it.id, JsonPrimitive(id)) }
    }

    fun setCommands(j: JsonElement?) {
        val arr = j.array ?: return
        val seen = mutableSetOf<String>()
        commands = arr.mapNotNull { c ->
            val raw = c["name"].string ?: return@mapNotNull null
            val n = if (raw.startsWith("/")) raw.substring(1) else raw
            if (n.isEmpty() || !seen.add(n)) return@mapNotNull null
            AgentCommand(n, c["description"].string ?: "", c["input"]["hint"].string)
        }
    }

    /** Parses ACP `prompt_suggestions_update`'s `suggestions` array (also returned by `bridge/attach`). */
    fun setPromptSuggestions(j: JsonElement?) {
        if (j == null || j is JsonNull) {
            promptSuggestions = emptyList()
            return
        }
        val arr = j.array ?: return
        val seen = mutableSetOf<String>()
        promptSuggestions = arr.mapNotNull { item ->
            val blocks = item["prompt"].array ?: return@mapNotNull null
            val text = blocks.mapNotNull { b ->
                when (b["type"].string) {
                    "text" -> b["text"].string
                    "resource_link" -> b["name"].string ?: b["uri"].string
                    else -> null
                }
            }.joinToString("").trim()
            if (text.isEmpty() || !seen.add(text)) null else text
        }
    }

    fun setModes(j: JsonElement?) {
        if (j == null || j.isJsonNull) return
        (j["availableModes"].array ?: emptyList()).mapNotNull { m ->
            val id = m["id"].string ?: return@mapNotNull null
            SessionMode(id, m["name"].string ?: id)
        }.takeIf { it.isNotEmpty() }?.let { modes = it }
        j["currentModeId"].string?.let { currentMode = it }
    }

    fun reset(events: List<JsonElement>) = resetEntries(events)
    fun prependHistory(events: List<JsonElement>): Int = prependHistoryEntries(events)
    fun ingest(seq: Int, update: JsonElement, live: Boolean = false) = ingestUpdate(seq, update, live)
    fun ingestBatch(batch: List<Pair<Int, JsonElement>>, live: Boolean = true) = ingestUpdateBatch(batch, live)
    fun apply(u: JsonElement, live: Boolean = false, seq: Int? = null): Boolean = applyUpdate(u, live, seq)

    /** The bridge's count: messages it sent as one prompt (from its queue, each with its own `promptId`) are one turn. */
    fun userTurnIndex(target: MessageItem): Int? {
        var idx = 0
        var last: MessageItem? = null
        for (entry in entries) {
            val before = last
            last = null
            val m = (entry as? ChatEntry.Message)?.item ?: continue
            if (m.role != MessageItem.Role.User) continue
            val t = m.text.trimStart()
            if (t.startsWith("<bash-stdout>") || t.startsWith("<local-command-stdout>") ||
                t.startsWith("<bash-stderr>") || t.startsWith("<local-command-stderr>") ||
                t.startsWith("<bash-input>") || t.startsWith("<leash-continue>")
            ) continue
            last = m
            if (before != null && before.messageId == m.messageId) idx--
            if (m === target) return idx
            idx++
        }
        return null
    }

    fun displayItems(): List<DisplayItem> {
        val key = DisplayCacheKey(structureVersion, running, outgoing, expandedGroups)
        val cached = cachedDisplayItems
        if (cached != null && cachedDisplayKey == key) return cached
        val built = buildDisplayItems()
        cachedDisplayItems = built
        cachedDisplayKey = key
        return built
    }

    companion object {
        /** Mirrors iOS `ChatStore.isGeminiModel`: only Gemini turns translate English thoughts on-device. */
        fun isGeminiModel(agent: String, modelValue: String?, modelName: String?): Boolean {
            val a = agent.lowercase()
            if (a == "claude" || a == "codex") return false
            val combined = "${modelValue.orEmpty()} ${modelName.orEmpty()}".lowercase()
            if (listOf("claude", "gpt", "codex", "oss", "opus", "sonnet", "haiku", "fable").any { it in combined }) {
                return false
            }
            if (a == "agy" || "gemini" in a) return true
            return "gemini" in combined
        }

        fun merge(block: JsonElement, type: String?, last: MessageItem, synthetic: Boolean): Boolean {
            val text = block["text"].string
            if (type == "text" && text != null) {
                if (synthetic && last.role == MessageItem.Role.User && last.text.isNotEmpty()) last.text += "\n" + text else last.text += text
                return true
            }
            if (type == "image") {
                val image = ChatImage.parse(block)
                if (image != null) { last.images += image; return true }
            }
            if (type == "resource_link" || type == "resource") {
                val f = FileRef.fromBlock(block)
                if (f != null) { if (f !in last.files) last.files += f; return true }
            }
            return false
        }

        fun newMessage(role: MessageItem.Role, block: JsonElement, messageId: String?): MessageItem? {
            val type = block["type"].string
            val item = MessageItem(role, "", messageId)
            if (type == "text") {
                item.text = block["text"].string ?: ""
            } else if (type == "image") {
                item.images += ChatImage.parse(block) ?: return null
            } else if (type == "resource_link" || type == "resource") {
                val f = FileRef.fromBlock(block)
                if (f != null) item.files += f
                else if (type == "resource") item.text = block["resource"]["text"].string ?: ""
                else return null
            } else return null
            return item
        }
    }
}
