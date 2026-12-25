package dev.leash.personal.core

import dev.leash.personal.core.protocol.AgentState
import dev.leash.personal.core.protocol.AgentSummary
import dev.leash.personal.core.protocol.BridgeHost
import dev.leash.personal.core.protocol.BridgeInfo
import dev.leash.personal.core.protocol.PromptState
import dev.leash.personal.core.protocol.RequeueResult
import dev.leash.personal.core.protocol.ShellResult
import dev.leash.personal.core.protocol.UnqueueResult
import dev.leash.personal.core.protocol.UploadResult
import dev.leash.personal.core.protocol.toProtocolJson
import kotlinx.coroutines.CompletableDeferred
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

/**
 * What the bridge does with messages (bridge-rs hub/sent.rs), behind a [FakeLink] that goes at the worst moment: it runs an id
 * once and tells afterwards what ran. One conversation, "a", of Claude Code.
 */
class FakeBridge(private val link: FakeLink) {
    /** What the agent got, in order; [shells]: the commands that ran; [uploads]: the files stored; [stops]: `turnStartedAt` of each stop. */
    val ran = mutableListOf<String>()
    val shells = mutableListOf<String>()
    val uploads = mutableListOf<String>()
    val stops = mutableListOf<Long?>()
    val sent = LinkedHashMap<String, PromptState>()
    var attached = false
    /** The link goes before the next message or command reaches the bridge, or after it did and before any answer. */
    var loseNextFrame = false
    var loseNextAnswer = false
    var refusesRequeue = false
    /** The size of the last page asked for. */
    var pageBytes: Long? = null

    private class Queued(val id: String, val text: String)
    private val queue = mutableListOf<Queued>()
    private val events = mutableListOf<JsonElement>()
    private var epoch = 1
    private var boot = 1
    private var running: String? = null
    private var turnStartedAt = 0L
    private var othersWroteAt = 0
    /** Where the running turn starts in the log. */
    private var turnAt = 0
    private val open = mutableListOf<CompletableDeferred<JsonElement>>()

    init {
        link.on("session/list") { jsonObj("sessions" to emptyList<JsonElement>(), "failed" to emptyList<String>()) }
        link.on("bridge/quota") { jsonObj("quota" to null) }
        link.on("bridge/detach") { attached = false; jsonObj("ok" to true) }
        link.on("bridge/attach", ::attach)
        link.on("session/prompt", ::prompt)
        link.on("bridge/upload") { p ->
            uploads += p["name"].string!!
            UploadResult("/up/" + uploads.last(), "file:///up/" + uploads.last(), uploads.last(), 1, "text/plain").toProtocolJson()
        }
        link.on("bridge/unsend") { p ->
            val id = p["id"].string!!
            val state = sent[id]
            if (state == null || state == PromptState.Queued) { queue.removeAll { it.id == id }; sent[id] = PromptState.Dropped; pushQueue() }
            jsonObj("state" to sent.getValue(id).string)
        }
        link.on("bridge/unqueue") { p ->
            val q = queue.firstOrNull { "q-" + it.id == p["id"].string } ?: throw BridgeError(BridgeError.ALREADY_SENT, "ran already")
            queue -= q
            sent[q.id] = PromptState.Dropped
            pushQueue()
            answers(JsonObject(UnqueueResult(p["id"].string!!).toProtocolJson().jsonObject + jsonObj("prompt" to listOf(jsonObj("type" to "text", "text" to q.text))).jsonObject))
        }
        link.on("bridge/requeue") { p ->
            if (refusesRequeue) throw BridgeError(-32603, "refused")
            val q = Queued(p["id"].string!!.removePrefix("q-"), p["prompt"][0]["text"].string!!)
            queue += q
            sent[q.id] = PromptState.Queued
            pushQueue()
            answers(RequeueResult("q-" + q.id, 0).toProtocolJson())
        }
        link.on("bridge/shell") { p ->
            takes()
            if (REFUSE in p["command"].string!!) throw BridgeError(-32603, "refused")
            val id = p["id"].string!!
            if (id in sent) throw BridgeError(BridgeError.ALREADY_SENT, "ran already")
            sent[id] = PromptState.Done
            shells += p["command"].string!!
            answers(ShellResult(0, timedOut = false, truncated = false, prompted = false).toProtocolJson())
        }
        link.on("session/cancel") { p ->
            takes()
            stops += p["turnStartedAt"].long
            jsonObj("ok" to true)
        }
    }

    // MARK: the link

    fun up() {
        link.set(LinkState.Connected)
        link.emit(JsonObject(mapOf<String, JsonElement>("op" to JsonPrimitive("ready")) + BridgeInfo(
            bridge = BridgeHost(version = "1", protocolVersion = 1, hostname = "studio", home = "/Users/me", platform = "darwin", multiAgent = true, team = false, usage = false, boot = "b$boot"),
            agents = listOf(AgentSummary(id = "claude", label = "Claude Code", state = AgentState.Ready, imageInput = true, home = "/Users/me", steering = true, turbo = false, btw = true, phoneUse = false, fork = false, canUpdate = false)),
            running = listOfNotNull("a".takeIf { running != null }), desk = false,
        ).toProtocolJson().jsonObject + jsonObj("pending" to emptyList<JsonElement>()).jsonObject))
    }

    fun down() {
        attached = false
        link.set(LinkState.Waiting("gone"))
        val waiting = open.toList()
        open.clear()
        waiting.forEach { it.completeExceptionally(closed()) }
    }

    /**
     * The bridge process stops and starts: it loses its queue, and reads the conversation from the agent again. A message that did
     * not get to the agent in time ([arrived]) is not in there, and the bridge cannot account for it.
     */
    fun restart(arrived: Boolean = true) {
        down()
        for (q in queue) sent.remove(q.id)
        queue.clear()
        running?.let { sent[it] = if (arrived) PromptState.Done else PromptState.Unsure }
        if (running != null && !arrived) { while (events.size > turnAt) events.removeAt(events.size - 1); epoch++ }
        running = null
        boot++
    }

    private fun closed() = BridgeError(BridgeError.CLOSED, "Connection closed", issue = Issue.Closed)

    private fun takes() { if (loseNextFrame) { loseNextFrame = false; down(); throw closed() } }

    /** [r], unless the link goes first. */
    private fun answers(r: JsonElement): JsonElement {
        if (loseNextAnswer) { loseNextAnswer = false; down(); throw closed() }
        return r
    }

    // MARK: the conversation

    private fun log(update: JsonElement) {
        events += update
        if (attached && !loseNextAnswer) link.emit(jsonObj("op" to "update", "agentId" to "claude", "sessionId" to "a", "epoch" to "e$epoch", "seq" to events.size, "update" to update))
    }

    private fun user(text: String, id: String?) = log(jsonObj(
        "sessionUpdate" to "user_message_chunk", "messageId" to "u" + events.size, "content" to jsonObj("type" to "text", "text" to text),
        "_meta" to jsonObj("leash" to if (id == null) jsonObj("synthetic" to true) else jsonObj("synthetic" to true, "promptId" to id)),
    ))

    private fun items() = queue.map { jsonObj("id" to "q-" + it.id, "text" to it.text, "imageCount" to 0, "fileCount" to 0, "at" to 1, "promptId" to it.id) }

    private fun pushQueue() { if (attached && !loseNextAnswer) link.emit(jsonObj("op" to "queue", "agentId" to "claude", "sessionId" to "a", "items" to items())) }

    private fun pushTurn() {
        if (attached && !loseNextAnswer) link.emit(jsonObj(
            "op" to "turn", "agentId" to "claude", "sessionId" to "a", "running" to (running != null), "subagents" to 0, "bytesPerToken" to 4.0,
            "startedAt" to turnStartedAt.takeIf { running != null }, "stopReason" to "end_turn".takeIf { running == null },
        ))
    }

    private fun start(id: String, text: String) {
        running = id
        turnStartedAt = Clock.now()
        sent[id] = PromptState.Running
        ran += text
        turnAt = events.size
        user(text, id)
        pushTurn()
    }

    /** Another device starts a turn, or just wrote something. */
    fun othersTurn() { start("theirs", "theirs"); ran.clear(); othersWroteAt = events.size }
    fun othersWrote(text: String) { user(text, null); othersWroteAt = events.size }

    fun endTurn() {
        sent[running!!] = PromptState.Done
        running = null
        pushTurn()
        val answers = open.toList()
        open.clear()
        answers.forEach { it.complete(jsonObj("stopReason" to "end_turn")) }
        queue.removeFirstOrNull()?.let { pushQueue(); start(it.id, it.text) }
    }

    private suspend fun prompt(p: JsonElement): JsonElement {
        takes()
        val id = p["id"].string!!
        val text = p["prompt"][0]["text"].string.orEmpty()
        sent[id]?.let { return jsonObj("outcome" to "alreadySent", "state" to it.string) }
        val after = p["after"]
        if (after != null && (after["epoch"].string!!.isEmpty() || othersWroteAt > after["seq"].int!!)) return jsonObj("outcome" to "movedOn")
        if (REFUSE in text) throw BridgeError(-32603, "refused")
        if (running != null) {
            queue += Queued(id, text)
            sent[id] = PromptState.Queued
            pushQueue()
            return answers(jsonObj("outcome" to "queued", "id" to "q-$id"))
        }
        start(id, text)
        val turn = CompletableDeferred<JsonElement>().also { open += it }
        answers(jsonObj())
        return turn.await()
    }

    private fun attach(p: JsonElement): JsonElement {
        val since = p["sinceSeq"].int ?: 0
        pageBytes = p["pageBytes"].long
        val reset = p["epoch"].string != "e$epoch"
        val from = if (reset) 0 else since
        attached = true
        return jsonObj(
            "sessionId" to "a", "cwd" to "/Users/me/proj", "epoch" to "e$epoch", "lastSeq" to events.size, "reset" to reset,
            "events" to events.drop(from).mapIndexed { i, e -> jsonObj("seq" to from + i + 1, "update" to e) },
            "running" to (running != null), "turnStartedAt" to turnStartedAt.takeIf { running != null }, "subagents" to 0, "bytesPerToken" to 4.0,
            "title" to "A", "autoApprove" to false, "phoneUse" to false, "extensions" to emptyList<String>(), "queue" to items(), "pending" to emptyList<JsonElement>(),
            "outbox" to p["outbox"].array?.map { jsonObj("id" to it.string, "state" to (sent[it.string!!] ?: PromptState.Unknown).string) },
        )
    }

    companion object {
        /** A message or command with this in it is refused. */
        const val REFUSE = "[refuse]"
    }
}
