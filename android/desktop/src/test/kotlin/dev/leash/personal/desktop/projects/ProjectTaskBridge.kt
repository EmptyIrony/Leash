package dev.leash.personal.desktop.projects

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.DemoBridge
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskDetail
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.ProjectsPush
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.chat.PointerScene
import dev.leash.personal.desktop.ui.DesktopTheme
import java.io.File
import java.util.Locale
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
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * The demo bridge with one project whose tasks a test changes as it likes: [change] sends the board again. What the app asks of
 * `projects/…` and `bridge/upload` is kept in [calls] and answered by [answers], else with an empty object.
 */
internal class ProjectTaskBridge(scope: CoroutineScope, tasks: List<ProjectTask>, private val demo: DemoBridge = DemoBridge(scope)) : BridgeLink by demo {
    class Call(val method: String, val params: JsonObject) {
        fun text(key: String): String? = params[key]?.jsonPrimitive?.content
    }

    val calls = mutableListOf<Call>()
    val answers = mutableMapOf<String, suspend (Call) -> JsonElement>()
    val entries = mutableMapOf<String, List<ProjectEntry>>()
    private var deliver: ((JsonElement) -> Unit)? = null
    var board: ProjectsBoard = ProjectsBoard(listOf(project(tasks)), emptyList(), 0, AT)
        private set

    fun asked(method: String) = calls.filter { it.method == method }

    fun change(edit: (List<ProjectTask>) -> List<ProjectTask>) = show(board.copy(projects = board.projects.map { it.copy(tasks = edit(it.tasks)) }))

    fun show(next: ProjectsBoard) {
        board = next
        deliver?.invoke(JsonObject(ProjectsPush(board).toProtocolJson().jsonObject + ("op" to JsonPrimitive("projects"))))
    }

    override var onMessage: ((JsonElement) -> Unit)?
        get() = demo.onMessage
        set(value) {
            deliver = value
            demo.onMessage = value?.let { to ->
                { m ->
                    if (m.jsonObject["op"]?.jsonPrimitive?.content == "ready") {
                        to(JsonObject(m.jsonObject + ("agents" to withAThird(m.jsonObject.getValue("agents").jsonArray))))
                        show(board)
                    } else {
                        to(m)
                    }
                }
            }
        }

    private fun withAThird(agents: JsonArray) =
        JsonArray(agents + JsonObject(agents.last().jsonObject + ("id" to JsonPrimitive("codex")) + ("label" to JsonPrimitive("Codex"))))

    override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
        if (!method.startsWith("projects/") && method != "bridge/upload") return demo.call(method, params, timeoutMs)
        val call = Call(method, params.jsonObject)
        calls += call
        if (method == "projects/task") {
            val task = board.projects.flatMap { it.tasks }.first { it.id == call.text("taskId") }
            return ProjectTaskDetail(task, entries[task.id].orEmpty()).toProtocolJson()
        }
        return answers[method]?.invoke(call) ?: JsonObject(emptyMap())
    }

    companion object {
        const val AT = 1_790_000_000_000L
        private val STATS = ProjectStats(1, 1, 1, 1, 1, 1, 1, 1, 0)

        fun refused(kind: CallFailure, message: String = kind.name) = BridgeError(-32047, message, problem = CallProblem(kind))

        fun task(id: String, title: String = "Task " + id, agent: String = "claude", status: ProjectTaskStatus = ProjectTaskStatus.ReadyForReview) = ProjectTask(
            id = id, title = title, agent = agent, sessionId = "session-" + id, earlier = emptyList(), status = status, statusAt = AT,
            running = false, step = "", isolation = ProjectIsolation.Shared, outputs = emptyList(), spans = emptyList(), stats = STATS, createdAt = AT, updatedAt = AT,
        )

        fun project(tasks: List<ProjectTask>, id: String = "p1") = Project(
            id = id, name = "Parser", tint = ProjectTint.entries.first(), agent = "claude", cwd = "/work",
            coordinator = ProjectCoordinator("demo-files", AT, running = false, pending = 0, step = "", crowded = false, earlier = emptyList()),
            tasks = tasks, counts = ProjectCounts(0, 0, tasks.size.toLong(), 0), stats = STATS, context = ProjectContextInfo(0, 0, ""), reports = emptyList(),
            wakes = ProjectWakes(enabled = true, used = 0, limit = 10, held = false), createdAt = AT, updatedAt = AT,
        )
    }
}

/** The window on the project's page over a [ProjectTaskBridge]. */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
internal class ProjectWindow(val bridge: ProjectTaskBridge, val shell: DesktopShell) : PointerScene() {
    val model get() = shell.model
    val drafts get() = shell.projectDrafts("p1")

    override val scene = ImageComposeScene(1100, 860, Density(1f), coroutineContext = Dispatchers.Swing) {
        DesktopTheme(dark = false) { CompositionLocalProvider(LocalClipboard provides clipboard) { DesktopRoot(shell) } }
    }

    suspend fun until(what: String, done: () -> Boolean) {
        repeat(500) {
            if (done()) return
            frames(1)
            delay(10)
        }
        throw AssertionError("waited in vain for " + what)
    }

    /** Clicks the lowest text beside the sidebar that is [text]: a button is under the title that has its words. */
    suspend fun clickOn(text: String) {
        fun at() = nodes().filter { n -> n.config.getOrNull(SemanticsProperties.Text)?.any { it.text == text } == true }.map { it.boundsInWindow.center }.filter { it.x > 320f }.maxByOrNull { it.y }
        until(text) { at() != null }
        click(at()!!)
        frames(20)
    }

    suspend fun key(key: Key, shift: Boolean = false, ctrl: Boolean = false) {
        for (type in listOf(KeyEventType.KeyDown, KeyEventType.KeyUp)) scene.sendKeyEvent(KeyEvent(key, type, isShiftPressed = shift, isCtrlPressed = ctrl))
        frames(10)
    }

    fun nodes(): List<SemanticsNode> {
        fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
        return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
    }

    /** The middle of the lowest thing called [label] (an icon's description). */
    fun icon(label: String): Offset? =
        nodes().filter { label in it.config.getOrNull(SemanticsProperties.ContentDescription).orEmpty() }.map { it.boundsInWindow.center }.maxByOrNull { it.y }

    /** Types into the field that has the cursor. */
    suspend fun type(text: String) {
        val field = nodes().first { it.config.getOrNull(SemanticsProperties.Focused) == true && SemanticsActions.SetText in it.config }
        field.config[SemanticsActions.SetText].action!!.invoke(AnnotatedString(text))
        frames(4)
    }
}

internal fun projectWindow(vararg tasks: ProjectTask, test: suspend ProjectWindow.() -> Unit) = runBlocking(Dispatchers.Swing) {
    val was = Locale.getDefault()
    Locale.setDefault(Locale.US)
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
    val bridge = ProjectTaskBridge(scope, tasks.toList())
    val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), realLink = bridge, demoLink = { bridge })
    val shell = DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json"))
    model.start()
    withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() && it.projectsBoard != null } }
    shell.navigation.openProject("p1")
    val window = ProjectWindow(bridge, shell)
    try {
        window.frames(60)
        window.test()
    } finally {
        window.scene.close()
        scope.cancel()
        Locale.setDefault(was)
    }
}
