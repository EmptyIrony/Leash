package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.QueuedPrompt
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull

// Display model and session config models, ported from ios Core/Chat/ChatDisplayModels.swift.

class ActivityGroup(val id: PlatformUuid, val steps: MutableList<ChatEntry> = mutableListOf()) {
    var stats: TurnStats? = null
    var turnModel: String? = null
    var live = false
    var answerFollows = false
    var planEntries: List<PlanEntry> = emptyList()
    /** A live group with nothing in it yet: the step above the user's message the agent is still at (ChatStoreCarried.kt)... */
    var carried: CarriedStep? = null
    /** ...and the group that step is listed in. */
    var carriedGroup: PlatformUuid? = null
    /** Above a message sent into the running turn: one of its steps still runs, so it is not done. */
    var working = false

    val tools: List<ToolItem> get() = steps.mapNotNull { (it as? ChatEntry.Tool)?.item }
    val subagents: List<SubagentItem> get() = steps.mapNotNull { (it as? ChatEntry.Subagent)?.item }
    val visibleTools: List<ToolItem> get() = tools.filter { !it.isStepsTool }
    val hasVisibleSteps: Boolean
        get() = steps.any {
            when (it) {
                is ChatEntry.Tool -> !it.item.isStepsTool
                is ChatEntry.Subagent -> true
                is ChatEntry.Message -> (it.item.role == MessageItem.Role.Agent || it.item.role == MessageItem.Role.Thought) && it.item.hasVisibleContent
                else -> false
            }
        }

    val checklist: List<ChecklistStep>
        get() {
            for (s in steps.asReversed()) {
                checklistSteps(s)?.let { return it }
            }
            return planEntries.mapIndexed { i, e -> ChecklistStep(i, e.content, ChecklistStep.normalize(e.status)) }
        }

    companion object {
        fun checklistSteps(entry: ChatEntry): List<ChecklistStep>? = when (entry) {
            is ChatEntry.Tool -> if (entry.item.isStepsTool) entry.item.checklist.takeIf { it.isNotEmpty() } else null
            is ChatEntry.Plan -> entry.item.entries.takeIf { it.isNotEmpty() }?.mapIndexed { i, e ->
                ChecklistStep(i, e.content, ChecklistStep.normalize(e.status))
            }
            else -> null
        }
    }

    val visibleChecklist: List<ChecklistStep>
        get() {
            val c = checklist
            if (c.isEmpty() || live) return c
            return if (c.all { it.status == "completed" || it.status == "skipped" }) c else emptyList()
        }

    val failedCount: Int get() = visibleTools.count { it.status == "failed" }

    val summary: ActivitySummary
        get() {
            val t = visibleTools
            val clauses = mutableListOf<SummaryClause>()
            val explored = t.count { it.kind == "read" || it.kind == "search" }
            val ran = t.count { it.kind == "execute" }
            val edits = t.filter { it.kind in listOf("edit", "delete", "move") }
            val editedPaths = edits.mapNotNull { it.firstDiff?.path ?: it.locations.firstOrNull() }.toSet()
            val edited = if (editedPaths.isEmpty()) edits.size else editedPaths.size
            val browsed = t.count { it.kind == "fetch" }
            val other = t.size - explored - ran - edits.size - browsed
            val agents = subagents.size
            if (agents > 0) clauses += SummaryClause(SummaryKind.Agents, agents)
            if (explored > 0) clauses += SummaryClause(SummaryKind.Explored, explored)
            if (ran > 0) clauses += SummaryClause(SummaryKind.Ran, ran)
            if (edited > 0) clauses += SummaryClause(SummaryKind.Edited, edited)
            if (browsed > 0) clauses += SummaryClause(SummaryKind.Browsed, browsed)
            if (other > 0) clauses += SummaryClause(SummaryKind.Tools, other)
            if (clauses.isEmpty()) return if (steps.isEmpty()) ActivitySummary.EMPTY else ActivitySummary(emptyList(), 0, thoughtOnly = true)
            return ActivitySummary(clauses.take(3), (clauses.size - 3).coerceAtLeast(0))
        }

    val liveAction: LiveAction
        get() {
            carried?.let { return it.action }
            val last = steps.lastOrNull()
            if (last != null) {
                when {
                    last is ChatEntry.Tool && (last.item.status == "in_progress" || last.item.status == "pending" || last.item.status.isEmpty()) -> {
                        val t = last.item
                        return when (t.kind) {
                            "execute" -> LiveAction.Running(t.commandPreview ?: t.title)
                            "read" -> LiveAction.Reading(t.locations.firstOrNull()?.let(::lastPathComponent))
                            "search" -> LiveAction.Searching
                            "edit", "delete", "move" -> LiveAction.Editing((t.firstDiff?.path ?: t.locations.firstOrNull())?.let(::lastPathComponent))
                            "fetch" -> LiveAction.Browsing
                            else -> LiveAction.Tool(t.title, t.asked)
                        }
                    }
                    last is ChatEntry.Message && last.item.role == MessageItem.Role.Thought -> return LiveAction.Thinking
                    last is ChatEntry.Subagent && last.item.isRunning ->
                        return LiveAction.Subagent(last.item.displayTitle, if (last.item.needsAction) LiveAction.NeedsApproval else last.item.activity.liveAction)
                }
            }
            checklist.firstOrNull { it.status == "in_progress" }?.let { return LiveAction.Step(it.title) }
            return LiveAction.Thinking
        }
}

class TurnChanges private constructor(val id: PlatformUuid, val files: List<File>) {
    class File(val path: String, val created: Boolean) {
        val tools = mutableListOf<ToolItem>()
        var adds = 0
        var dels = 0
        var deleted = false

        fun relative(cwd: String?): String {
            if (cwd.isNullOrEmpty()) return path
            val base = cwd.trimEnd('/', '\\').length
            return if (path.getOrNull(base).let { it == '/' || it == '\\' } && isInsideFolder(path, cwd)) path.substring(base + 1) else path
        }
    }

    val adds: Int = files.sumOf { it.adds }
    val dels: Int = files.sumOf { it.dels }
    var canCommit = false

    companion object {
        fun from(g: ActivityGroup): TurnChanges? {
            val order = mutableListOf<String>()
            val byPath = mutableMapOf<String, File>()
            for (t in tools(g.steps)) {
                if (t.kind !in listOf("edit", "delete", "move") || t.status in listOf("failed", "pending", "in_progress")) continue
                val p = t.editedPath ?: continue
                val f = byPath.getOrPut(p) {
                    order += p
                    File(p, t.created)
                }
                f.tools += t
                f.adds += t.diffAdds
                f.dels += t.diffDels
                f.deleted = t.kind == "delete"
            }
            if (order.isEmpty()) return null
            return TurnChanges(g.id.derived(3), order.mapNotNull { byPath[it] })
        }

        fun tools(steps: List<ChatEntry>): List<ToolItem> = steps.flatMap { e ->
            when (e) {
                is ChatEntry.Tool -> listOf(e.item)
                is ChatEntry.Subagent -> tools(e.item.entries)
                else -> emptyList()
            }
        }

        /** The steps ran a git commit that finished (the bridge's note on each tool). */
        fun ranCommit(steps: List<ChatEntry>): Boolean = tools(steps).any { it.commit }
    }
}

class StepSegment(val id: PlatformUuid, val steps: List<ChatEntry>, val liveLine: LiveAction? = null) {
    val summary: ActivitySummary get() = ActivityGroup(id, steps.toMutableList()).summary
    val failedCount: Int get() = ActivityGroup(id, steps.toMutableList()).failedCount
}

data class LiveChecklist(val id: PlatformUuid, val steps: List<ChecklistStep>, var isLatest: Boolean = true)

class StepRowModel(val id: PlatformUuid, val kind: Kind) {
    sealed interface Kind {
        class Thought(val item: MessageItem) : Kind
        class Note(val item: MessageItem) : Kind
        class Tool(val item: ToolItem) : Kind
        class Reads(val items: List<ToolItem>) : Kind
        class Subagent(val item: SubagentItem) : Kind
    }

    companion object {
        fun build(steps: List<ChatEntry>): List<StepRowModel> {
            val out = mutableListOf<StepRowModel>()
            var reads = mutableListOf<ToolItem>()
            fun flushReads() {
                if (reads.size == 1) out += StepRowModel(reads[0].id, Kind.Tool(reads[0]))
                else if (reads.size > 1) out += StepRowModel(reads[0].id, Kind.Reads(reads))
                reads = mutableListOf()
            }
            for (s in steps) {
                when (s) {
                    is ChatEntry.Tool -> {
                        val t = s.item
                        if (t.isStepsTool) continue
                        if (t.kind == "read" && t.status != "failed") { reads += t; continue }
                        flushReads(); out += StepRowModel(t.id, Kind.Tool(t))
                    }
                    is ChatEntry.Message -> {
                        if (!s.item.hasVisibleContent) continue
                        flushReads()
                        out += StepRowModel(s.item.id, if (s.item.role == MessageItem.Role.Thought) Kind.Thought(s.item) else Kind.Note(s.item))
                    }
                    is ChatEntry.Subagent -> { flushReads(); out += StepRowModel(s.item.id, Kind.Subagent(s.item)) }
                    else -> {}
                }
            }
            flushReads()
            return out
        }
    }
}

sealed interface DisplayItem {
    val id: PlatformUuid

    class User(val item: MessageItem) : DisplayItem { override val id get() = item.id }
    class Activity(val group: ActivityGroup) : DisplayItem { override val id get() = group.id }
    class Segment(val segment: StepSegment) : DisplayItem { override val id get() = segment.id }
    class Checklist(val checklist: LiveChecklist) : DisplayItem { override val id get() = checklist.id }
    class Thought(val item: MessageItem) : DisplayItem { override val id get() = item.id }
    class Answer(val item: MessageItem) : DisplayItem { override val id get() = item.id }
    class Stats(val stats: TurnStats) : DisplayItem { override val id get() = stats.id }
    class Notice(val notice: NoticeItem) : DisplayItem { override val id get() = notice.id }
    class PlanDoc(val plan: PlanItem) : DisplayItem { override val id get() = plan.id }
    class Changes(val changes: TurnChanges) : DisplayItem { override val id get() = changes.id }
}

data class ConfigChoice(val value: String, val name: String, val description: String?, val group: String?)

data class ConfigOption(
    val id: String,
    val name: String,
    val category: String?,
    val type: String,
    val current: JsonElement,
    val choices: List<ConfigChoice>,
) {
    fun withCurrent(v: JsonElement) = copy(current = v)

    val currentName: String
        get() {
            val v = current.string ?: ""
            return choices.firstOrNull { it.value == v }?.name ?: v
        }

    companion object {
        fun parse(j: JsonElement): ConfigOption? {
            val id = j["id"].string ?: return null
            val out = mutableListOf<ConfigChoice>()
            for (o in j["options"].array ?: emptyList()) {
                val group = o["group"].string ?: o["name"].string
                val sub = o["options"].array
                if (group != null && sub != null) {
                    for (s in sub) {
                        val v = s["value"].string ?: continue
                        out += ConfigChoice(v, s["name"].string ?: v, s["description"].string, group)
                    }
                } else {
                    val v = o["value"].string ?: continue
                    out += ConfigChoice(v, o["name"].string ?: v, o["description"].string, null)
                }
            }
            return ConfigOption(id, j["name"].string ?: id, j["category"].string, j["type"].string ?: "select", j["currentValue"] ?: JsonNull, out)
        }
    }
}

data class SessionMode(val id: String, val name: String)

/**
 * A message of the [Outbox] drawn after the transcript, until the agent's echo makes its [item] a row of it. [id] is the
 * item's in the outbox.
 */
data class OutgoingMessage(
    val id: String,
    val item: MessageItem,
    val state: OutboxItem.State,
    /** On its way right now. */
    val underWay: Boolean = false,
    /** It starts the turn the store shows as running: that turn's work is drawn only once the message is in the transcript. */
    val opensTurn: Boolean = false,
)

data class QueuedMessage(val id: String, val text: String, val imageCount: Int, val fileCount: Int = 0, val promptId: String? = null) {
    companion object {
        /** A queue item from the bridge (`queue` push, `bridge/attach`). */
        fun of(q: QueuedPrompt) = QueuedMessage(q.id, q.text, q.imageCount.toInt(), q.fileCount.toInt(), q.promptId)
    }
}

class RemovedQueued(val message: QueuedMessage, val index: Int) {
    val token: PlatformUuid = randomUuid()
}

data class AgentCommand(val name: String, val description: String, val hint: String?)

data class SideQuestion(val id: PlatformUuid = randomUuid(), val question: String, val answer: String? = null, val error: Problem? = null) {
    val pending: Boolean get() = answer == null && error == null
}
