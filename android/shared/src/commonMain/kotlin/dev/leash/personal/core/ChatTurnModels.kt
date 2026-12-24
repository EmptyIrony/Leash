package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.BridgeNotice
import dev.leash.personal.core.protocol.ContextCompaction
import dev.leash.personal.core.protocol.NoticeKind
import dev.leash.personal.core.protocol.ProtocolError
import dev.leash.personal.core.protocol.decodeProtocol
import kotlinx.serialization.json.JsonElement

class PlanEntry(val content: String, val status: String, val priority: String) {
    val id: PlatformUuid = randomUuid()
}

class PlanItem {
    val id: PlatformUuid = randomUuid()
    var entries: List<PlanEntry> = emptyList()
    var markdown: String? = null
    var path: String? = null

    companion object {
        fun entries(arr: JsonElement?): List<PlanEntry> =
            (arr.array ?: emptyList()).map { PlanEntry(it["content"].string ?: "", it["status"].string ?: "pending", it["priority"].string ?: "medium") }
    }
}

/** A notice the bridge put in the log ([BridgeNotice]); the UI words it by [kind]. [kind] is null for one it could not read. */
class NoticeItem(
    /** info | warning | error */
    val severity: String,
    val kind: NoticeKind?,
    /** the agent's own words (an error message), when there are any */
    val detail: String?,
    val compaction: ContextCompaction? = null,
) {
    val id: PlatformUuid = randomUuid()

    companion object {
        fun from(u: JsonElement): NoticeItem {
            val n = try { decodeProtocol<BridgeNotice>(u, "notice") } catch (e: ProtocolError) { null }
            return if (n != null) NoticeItem(n.severity.string, n.notice, n.description, n.compaction)
            else NoticeItem(u["severity"].string ?: "error", null, u["description"].string)
        }
    }
}

/** Per-turn numbers the bridge measures: tokens, speed, duration, cost. */
class TurnStats(u: JsonElement) {
    val id: PlatformUuid = randomUuid()
    val inputTokens = u["usage"]["inputTokens"].int
    val outputTokens = u["usage"]["outputTokens"].int
    val thoughtTokens = u["usage"]["thoughtTokens"].int
    val cachedTokens = u["usage"]["cachedReadTokens"].int
    val cachedWriteTokens = u["usage"]["cachedWriteTokens"].int
    val durationMs = u["durationMs"].int
    val generationMs = u["generationMs"].int
    val ttftMs = u["ttftMs"].int
    val tokensPerSecond = u["tokensPerSecond"].double
    val costUsd = u["costUsd"].double
    val model = u["model"].string
    val effort = u["effort"].string
    val stopReason = u["stopReason"].string

    val cacheHitRate: Double?
        get() {
            val inp = inputTokens ?: 0
            val cr = cachedTokens ?: 0
            val cw = cachedWriteTokens ?: 0
            val total = inp + cr + cw
            if (total <= 0) return null
            return cr.toDouble() / total.toDouble()
        }
}

enum class SummaryKind { Agents, Explored, Ran, Edited, Browsed, Tools }

data class SummaryClause(val kind: SummaryKind, val count: Int)

/** What a group of steps did, as data the UI words in the device language: up to three clauses, [more] left out, or only thinking. */
data class ActivitySummary(val clauses: List<SummaryClause>, val more: Int = 0, val thoughtOnly: Boolean = false) {
    val isEmpty: Boolean get() = clauses.isEmpty() && !thoughtOnly

    companion object { val EMPTY = ActivitySummary(emptyList()) }
}

/** What the agent is doing right now, for the live sub-line; the UI words it in the device language. */
sealed interface LiveAction {
    data class Running(val command: String) : LiveAction
    data class Reading(val file: String?) : LiveAction
    data object Searching : LiveAction
    data class Editing(val file: String?) : LiveAction
    data object Browsing : LiveAction
    data class Tool(val title: String, val asked: Boolean = false) : LiveAction
    data object Thinking : LiveAction
    data class Step(val title: String) : LiveAction
    data object NeedsApproval : LiveAction
    data class Subagent(val name: String?, val action: LiveAction) : LiveAction
    data class Summary(val summary: ActivitySummary) : LiveAction
}

/** A subagent's second line: what it is doing while it runs, how much it did once it is done. */
data class SubagentLine(
    val agentType: String?,
    val model: String? = null,
    val action: LiveAction? = null,
    val steps: Int? = null,
    val durationSeconds: Double? = null,
    val stopped: Boolean = false,
)

class SubagentItem(val sessionId: String) {
    val id: PlatformUuid = randomUuid()
    var title: String? = null
    var agentType: String? = null
    var state = "unknown"
    var stopReason: String? = null
    var model: String? = null
    val entries = mutableListOf<ChatEntry>()
    var startedAtMs: Long? = null
    var endedAtMs: Long? = null
    var planItem: PlanItem? = null
    val toolIndex = mutableMapOf<String, ToolItem>()
    val outgoing = mutableSetOf<String>()

    val isRunning: Boolean get() = state == "running" || state == "requires_action"
    val needsAction: Boolean get() = state == "requires_action"
    val displayTitle: String? get() = title?.takeIf { it.isNotEmpty() } ?: agentType

    val activity: ActivityGroup
        get() = ActivityGroup(
            id,
            entries.filter {
                when (it) {
                    is ChatEntry.Message -> it.item.role != MessageItem.Role.User
                    is ChatEntry.Tool, is ChatEntry.Subagent -> true
                    else -> false
                }
            }.toMutableList(),
        )

    val stepCount: Int get() { val a = activity; return a.visibleTools.size + a.subagents.size }

    val secondaryLine: SubagentLine
        get() {
            val type = agentType?.takeIf { it.isNotEmpty() && it != title }
            if (isRunning) return SubagentLine(type, model, if (needsAction) LiveAction.NeedsApproval else activity.liveAction)
            val a = startedAtMs
            val b = endedAtMs
            return SubagentLine(type, null, null, stepCount, if (a != null && b != null) (b - a) / 1000.0 else null, stopReason == "cancelled")
        }

    val lineage: Set<String>
        get() {
            val ids = mutableSetOf(sessionId)
            for (e in entries) if (e is ChatEntry.Subagent) ids += e.item.lineage
            return ids
        }

    fun applyAnnouncement(u: JsonElement, live: Boolean) {
        u["title"]?.let { title = it.string }
        u["description"]?.let { agentType = it.string }
        val st = u["state"]
        val s = st["state"].string
        if (st != null && s != null) {
            val wasRunning = isRunning
            state = s
            stopReason = st["stopReason"].string
            if (live && wasRunning && !isRunning) endedAtMs = Clock.now()
            if (live && !wasRunning && isRunning) { startedAtMs = Clock.now(); endedAtMs = null }
        }
    }

    fun appendText(role: MessageItem.Role, block: JsonElement, messageId: String?) {
        val last = (entries.lastOrNull() as? ChatEntry.Message)?.item
        if (last != null && last.role == role && last.messageId == messageId && ChatStore.merge(block, block["type"].string, last, false)) return
        ChatStore.newMessage(role, block, messageId)?.let { entries += ChatEntry.Message(it) }
    }

    fun applySessionMessage(u: JsonElement) {
        val mid = u["messageId"].string ?: return
        val from = u["senderSessionId"].string
        if (from != null && from == sessionId) { outgoing += mid; return }
        if (!(u["recipientSessionId"].string == sessionId || u["recipientSessionId"] == null)) return
        val blocks = u["content"].array ?: return
        val text = blocks.mapNotNull { if (it["type"].string == "text") it["text"].string else null }.joinToString("\n")
        val images = ChatImage.parseAll(blocks)
        prompt(mid)?.let { it.text = text; it.images.clear(); it.images += images; return }
        entries += ChatEntry.Message(MessageItem(MessageItem.Role.User, text, mid).also { it.images += images })
    }

    fun applySessionMessageChunk(u: JsonElement) {
        val mid = u["messageId"].string ?: return
        val block = u["content"] ?: return
        if (mid in outgoing) return
        val m = prompt(mid)
        if (m != null) { ChatStore.merge(block, block["type"].string, m, false); return }
        ChatStore.newMessage(MessageItem.Role.User, block, mid)?.let { entries += ChatEntry.Message(it) }
    }

    private fun prompt(mid: String): MessageItem? =
        entries.firstNotNullOfOrNull { e -> (e as? ChatEntry.Message)?.item?.takeIf { it.role == MessageItem.Role.User && it.messageId == mid } }
}

sealed interface ChatEntry {
    val id: PlatformUuid

    class Message(val item: MessageItem) : ChatEntry { override val id get() = item.id }
    class Tool(val item: ToolItem) : ChatEntry { override val id get() = item.id }
    class Plan(val item: PlanItem) : ChatEntry { override val id get() = item.id }
    class Notice(val item: NoticeItem) : ChatEntry { override val id get() = item.id }
    class Stats(val item: TurnStats) : ChatEntry { override val id get() = item.id }
    class Subagent(val item: SubagentItem) : ChatEntry { override val id get() = item.id }
}
