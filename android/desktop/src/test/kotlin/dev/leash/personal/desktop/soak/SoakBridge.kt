package dev.leash.personal.desktop.soak

import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.Clock
import dev.leash.personal.core.DemoBridge
import dev.leash.personal.core.DemoFiles
import dev.leash.personal.core.DemoScript
import dev.leash.personal.core.array
import dev.leash.personal.core.get
import dev.leash.personal.core.int
import dev.leash.personal.core.jsonObj
import dev.leash.personal.core.protocol.AttachResult
import dev.leash.personal.core.protocol.MediaChunk
import dev.leash.personal.core.protocol.OkResult
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectContextResult
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.core.protocol.ProjectTaskDetail
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.ProjectsPush
import dev.leash.personal.core.protocol.SessionEntry
import dev.leash.personal.core.protocol.TurnPush
import dev.leash.personal.core.protocol.UpdatePush
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.core.string
import java.util.Random
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

/**
 * The demo bridge with as many long conversations as a soak run asks for ("soak-N", and the projects' own): text, code,
 * tables, tools with output, diffs and pictures. They are made anew from their number at every attach, so this side holds
 * nothing that could pass for a leak of the app.
 */
class SoakBridge(
    scope: CoroutineScope,
    private val projects: List<Project>,
    /** The one that has work going on while [busy] is set. */
    private val busyProject: String = projects.first().id,
    private val turns: Int = 60,
    /** A Team board of this bridge's own, empty; without it the app plays its sample board, which always works on something. */
    private val quietTeam: Boolean = false,
    private val demo: DemoBridge = DemoBridge(scope),
) : BridgeLink by demo {
    /** The newest "soak-N" in the list. */
    var newest = 0
    /** Whether anything works besides what [turn] starts: the demo's own conversations and a project. The sidebar moves for it. */
    var busy = false
    private val streamed = HashMap<String, Int>()
    private val running = HashMap<String, Long>()

    private fun soak(id: String?) = id != null && (id.startsWith("soak-") || id.startsWith("coord-") || id.startsWith("sess-"))

    override var onMessage: ((JsonElement) -> Unit)?
        get() = demo.onMessage
        set(value) {
            demo.onMessage = value?.let { to ->
                { m -> to(if (m["op"].string == "ready") JsonObject(m.jsonObject + ("projects" to board().toProtocolJson()) + quiet(m)) else m) }
            }
        }

    private fun quiet(ready: JsonElement): Map<String, JsonElement> = buildMap {
        if (!busy) { put("running", JsonArray(emptyList())); put("pending", JsonArray(emptyList())) }
        if (quietTeam) put("bridge", JsonObject(ready["bridge"]!!.jsonObject + ("team" to JsonPrimitive(true))))
    }

    private fun emit(op: String, body: JsonElement, vararg extra: Pair<String, Any?>) {
        demo.onMessage?.invoke(JsonObject(mapOf<String, JsonElement>("op" to JsonPrimitive(op)) + body.jsonObject + jsonObj(*extra)))
    }

    private fun board(): ProjectsBoard {
        val shown = projects.map { p ->
            if (busy && p.id == busyProject) p
            else p.copy(coordinator = p.coordinator.copy(running = false), tasks = p.tasks.map {
                if (it.status == ProjectTaskStatus.Working) it.copy(running = false, status = ProjectTaskStatus.Done) else it
            })
        }
        return ProjectsBoard(shown, emptyList(), shown.sumOf { it.counts.waiting }, Clock.now())
    }

    /** The bridge sends the whole board whenever anything in it moves. */
    fun pushProjects() = emit("projects", ProjectsPush(board()).toProtocolJson())

    override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
        val id = params["sessionId"].string
        return when {
            method == "session/list" -> {
                val list = demo.call(method, params, timeoutMs).jsonObject
                val own = (maxOf(0, newest - 60)..newest).map { entry("soak-$it") }
                JsonObject(list + ("sessions" to JsonArray(own.map { it.toProtocolJson() } + list["sessions"].array.orEmpty().map {
                    if (busy) it else JsonObject(it.jsonObject + ("running" to JsonPrimitive(false)) + ("pending" to JsonPrimitive(0)))
                })))
            }
            method == "bridge/media" && params["ref"].string?.startsWith("soak") == true -> media(params)
            method == "projects/task" -> {
                val task = projects.first { it.id == params["projectId"].string }.tasks.first { it.id == params["taskId"].string }
                val r = Random(task.id.hashCode().toLong())
                ProjectTaskDetail(task, (1..40).map { ProjectEntry("e$it", Clock.now() - it * 60_000L, ProjectEntryKind.Agent, agent = task.agent, text = words(r, 60)) }).toProtocolJson()
            }
            method == "projects/context" -> ProjectContextResult(words(Random(7), 900), ProjectContextInfo(3, 1800, "Notes", Clock.now(), null)).toProtocolJson()
            !soak(id) -> demo.call(method, params, timeoutMs)
            method == "bridge/attach" -> { delay(40); attach(id!!, params) }
            else -> OkResult(true).toProtocolJson()
        }
    }

    private fun entry(id: String) = SessionEntry(
        sessionId = id, agent = "claude", cwd = DemoScript.PROJECT, title = "Long conversation " + id.substringAfter('-'), updatedAt = "2026-11-26T05:00:00Z",
        running = id in running, subagents = 0, loaded = false, pending = 0, markedUnread = false,
    )

    private fun attach(id: String, params: JsonElement): JsonElement {
        val base = turns * EVENTS_PER_TURN
        val last = base + (streamed[id] ?: 0)
        val since = params["sinceSeq"].int ?: 0
        val delta = params["epoch"].string == EPOCH && since in 1..last
        val result = AttachResult(
            sessionId = id, cwd = DemoScript.PROJECT, epoch = EPOCH, lastSeq = last.toLong(), reset = !delta, running = id in running, subagents = 0,
            lastStopReason = if (id in running) null else "end_turn", turnStartedAt = running[id], bytesPerToken = 4.0, title = "Long conversation " + id.substringAfter('-'),
            autoApprove = false, phoneUse = false, extensions = emptyList(), queue = emptyList(),
        )
        return JsonObject(result.toProtocolJson().jsonObject + jsonObj(
            "events" to if (delta) emptyList() else history(id).mapIndexed { i, u -> jsonObj("seq" to i + 1, "update" to u) },
            "configOptions" to DemoScript.configOptions(), "modes" to DemoScript.modes(), "availableCommands" to DemoScript.commands, "pending" to emptyList<Any>(),
        ))
    }

    private fun history(id: String): List<JsonElement> {
        val r = Random(id.hashCode().toLong())
        return (1..turns).flatMap { t ->
            val output = buildString { repeat(40) { append(words(r, 9)).append('\n') } }
            val old = buildString { repeat(30) { append("    val ").append(words(r, 1)).append(" = ").append(r.nextInt(9999)).append('\n') } }
            val shot = if (t % 5 == 0) {
                val (w, h) = PICTURES[(t / 5) % PICTURES.size]
                jsonObj("type" to "image", "mimeType" to "image/png", "ref" to "soak$w-$id-$t", "size" to 400_000, "width" to w, "height" to h)
            } else jsonObj("type" to "text", "text" to words(r, 20))
            listOf(
                DemoScript.user("Question $t of $id: " + words(r, 25), "u$t"),
                DemoScript.thought(words(r, 60)),
                DemoScript.tool("x$t", "Run the tests $t", "execute", "completed", "rawInput" to jsonObj("command" to "./gradlew test"),
                    "content" to listOf(jsonObj("type" to "content", "content" to jsonObj("type" to "text", "text" to output)))),
                DemoScript.tool("e$t", "Edit File$t.kt", "edit", "completed", "locations" to listOf(jsonObj("path" to DemoScript.PROJECT + "/src/File$t.kt")),
                    "content" to listOf(jsonObj("type" to "diff", "path" to DemoScript.PROJECT + "/src/File$t.kt", "oldText" to old, "newText" to old.replace("val", "var")))),
                DemoScript.tool("p$t", "Screenshot $t", "other", "completed", "content" to listOf(jsonObj("type" to "content", "content" to shot))),
                DemoScript.agent(answer(r, t), "a$t"),
            )
        }
    }

    private fun answer(r: Random, t: Int) = buildString {
        append("## Result ").append(t).append("\n\n").append(words(r, 70)).append(" **").append(words(r, 3)).append("** `").append(words(r, 1)).append("`.\n\n")
        repeat(4) { append("- ").append(words(r, 12)).append('\n') }
        append("\n```kotlin\n")
        repeat(14) { append("fun f").append(r.nextInt(999)).append("(s: String): Int = s.length + ").append(r.nextInt(99)).append('\n') }
        append("```\n\n| Case | Before | After |\n|---|---|---|\n")
        repeat(4) { append("| ").append(words(r, 2)).append(" | ").append(r.nextInt(99)).append(" | ").append(r.nextInt(99)).append(" |\n") }
        append('\n').append(words(r, 50))
    }

    /** An answer of [count] pieces, one every [everyMs]. */
    suspend fun stream(id: String, count: Int, everyMs: Long = 25) {
        val r = Random(count.toLong())
        turn(id, true)
        val mid = "s" + (streamed[id] ?: 0)
        val text = buildString { while (count { it == ' ' } < count) append(answer(r, r.nextInt(99))).append("\n\n") }
        for (w in text.split(' ').take(count)) {
            val n = (streamed[id] ?: 0) + 1
            streamed[id] = n
            emit("update", UpdatePush("claude", id, EPOCH, (turns * EVENTS_PER_TURN + n).toLong()).toProtocolJson(), "update" to DemoScript.agent("$w ", mid))
            delay(everyMs)
        }
        turn(id, false)
    }

    fun turn(id: String, on: Boolean) {
        if (on) running[id] = Clock.now() else running.remove(id)
        emit("turn", TurnPush("claude", id, on, 0, if (on) null else "end_turn", running[id], if (on) null else Clock.now(), 4.0).toProtocolJson())
    }

    private fun media(params: JsonElement): JsonElement {
        val ref = params["ref"].string!!
        val base64 = pictures.getValue(ref.removePrefix("soak").substringBefore('-').toInt())
        val offset = params["offset"].int ?: 0
        return MediaChunk(ref, "image/png", offset.toLong(), base64.length.toLong(), base64.substring(offset, minOf(offset + 256 * 1024, base64.length))).toProtocolJson()
    }

    companion object {
        const val EPOCH = "soak"
        private const val EVENTS_PER_TURN = 6
        private val PICTURES = listOf(1600 to 1000, 2560 to 1440, 900 to 700)
        /** One picture per size, whatever conversation asks for it: the app cannot know. */
        private val pictures by lazy { PICTURES.associate { (w, h) -> w to java.util.Base64.getEncoder().encodeToString(DemoFiles.png(w, h, boxes = true)) } }
        private val WORDS = ("the parser reads every line before it writes anything back and then checks whether the window still shows what the user chose " +
            "会话 内存 回收 当前 窗口 cache bridge token socket render frame layout commit branch merge").split(' ')

        private fun words(r: Random, n: Int) = (1..n).joinToString(" ") { WORDS[r.nextInt(WORDS.size)] + if (r.nextInt(7) == 0) r.nextInt(9999).toString() else "" }
    }
}
