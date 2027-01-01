package dev.leash.personal.desktop.projects

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.DemoBridge
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.jsonArr
import dev.leash.personal.core.jsonObj
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectOutput
import dev.leash.personal.core.protocol.ProjectOutputKind
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskDetail
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.ProjectsPush
import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.core.protocol.toProtocolJson
import kotlinx.coroutines.CoroutineScope
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * The demo bridge with one project on it, whose coordinator's answer ([answer]) and whose task's result ([result]) name
 * files. [workspace]: the desktop folder both conversations work in. [asked] keeps what was asked for with
 * `bridge/readFileChunk`. Without [hasProjects] it is a bridge that has none.
 */
internal class ProjectFileDemo(
    scope: CoroutineScope,
    private val workspace: SessionWorkspaceRef? = null,
    private val answer: String = "Both pictures are ready:\n\n- `docs/flow.png`\n- `docs/gone.png`\n\nThe parser entry point is in `src/Parser.kt:12`.",
    private val result: String = "The capture is in `docs/big-shot.png`.",
    private val demo: DemoBridge = DemoBridge(scope),
    private val hasProjects: Boolean = true,
    /** The coordinator's reports, newest first, whose tasks the project has as well. */
    private val reports: List<ProjectReport> = emptyList(),
    name: String = "Parser",
) : BridgeLink by demo {
    class Asked(val path: String, val agent: String, val sessionId: String?)

    val asked = mutableListOf<Asked>()

    /** How a report is answered: as it is, unless a test holds it up or has it fail. */
    var readReport: suspend (ProjectReport) -> ProjectReport = { it }

    val task = ProjectTask(
        id = "t1", title = "Draw the parser flow", agent = "agy", sessionId = TASK, earlier = emptyList(),
        status = ProjectTaskStatus.ReadyForReview, statusAt = AT, running = false, step = "", summary = result, isolation = ProjectIsolation.Shared,
        outputs = listOf(ProjectOutput("o1", ProjectOutputKind.File, "spec.pdf", "docs/spec.pdf", AT)), spans = emptyList(), stats = STATS, createdAt = AT, updatedAt = AT,
    )
    val project = Project(
        id = "p1", name = name, tint = ProjectTint.entries.first(), agent = "claude", cwd = workspace?.root ?: "/work", workspace = workspace,
        coordinator = ProjectCoordinator(COORDINATOR, AT, running = false, pending = 0, step = "", crowded = false, earlier = emptyList()),
        tasks = listOf(task) + reports.flatMap { it.lanes }.distinctBy { it.taskId }.map { lane ->
            task.copy(id = lane.taskId, title = lane.title, agent = lane.agent, status = lane.status, sessionId = null, outputs = emptyList(), spans = lane.spans)
        }, counts = ProjectCounts(0, 0, 1, 0), stats = STATS, context = ProjectContextInfo(0, 0, ""), reports = reports.map { it.head },
        wakes = ProjectWakes(enabled = true, used = 0, limit = 10, held = false), createdAt = AT, updatedAt = AT,
    )

    override var onMessage: ((JsonElement) -> Unit)?
        get() = demo.onMessage
        set(value) {
            demo.onMessage = value?.let { deliver ->
                { m ->
                    deliver(m)
                    if (hasProjects && m.jsonObject["op"]?.jsonPrimitive?.content == "ready") {
                        val push = ProjectsPush(ProjectsBoard(listOf(project), emptyList(), 0, AT)).toProtocolJson().jsonObject
                        deliver(JsonObject(push + ("op" to JsonPrimitive("projects"))))
                    }
                }
            }
        }

    override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
        val p = params.jsonObject
        fun text(key: String) = (p[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
        if (method == "projects/report") return readReport(reports.first { it.head.id == text("reportId") }).toProtocolJson()
        if (method == "projects/task") return ProjectTaskDetail(task, emptyList()).toProtocolJson()
        if (method == "bridge/readFileChunk") asked += Asked(text("path")!!, text("agent")!!, text("sessionId"))
        val r = demo.call(method, params, timeoutMs)
        return when {
            method == "session/list" && workspace != null -> JsonObject(r.jsonObject + ("sessions" to JsonArray(r.jsonObject.getValue("sessions").jsonArray.map { s ->
                if (s.jsonObject["sessionId"]?.jsonPrimitive?.content in listOf(COORDINATOR, TASK)) JsonObject(s.jsonObject + ("workspace" to workspace.toProtocolJson())) else s
            })))
            method == "bridge/attach" && text("sessionId") == COORDINATOR -> JsonObject(r.jsonObject + jsonObj(
                "lastSeq" to 2,
                "events" to jsonArr(
                    jsonObj("seq" to 1, "update" to jsonObj("sessionUpdate" to "user_message_chunk", "messageId" to "u1", "content" to jsonObj("type" to "text", "text" to "Where are the pictures?"))),
                    jsonObj("seq" to 2, "update" to jsonObj("sessionUpdate" to "agent_message_chunk", "messageId" to "a1", "content" to jsonObj("type" to "text", "text" to answer))),
                ),
            ))
            else -> r
        }
    }

    fun model(scope: CoroutineScope) = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), realLink = demo, demoLink = { this })

    companion object {
        const val COORDINATOR = "demo-files"
        const val TASK = "demo-changes"
        private const val AT = 1_790_000_000_000L
        private val STATS = ProjectStats(1, 1, 1, 1, 1, 1, 1, 1, 0)
    }
}
