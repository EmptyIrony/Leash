package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformUuid

internal fun ChatStore.buildDisplayItems(): List<DisplayItem> {
    val out = mutableListOf<DisplayItem>()
    var group: ActivityGroup? = null
    val answers = mutableListOf<MessageItem>()
    var latestChanges: Int? = null
    var committedSince = false
    val open = openSteps().mapTo(mutableSetOf()) { it.id }

    fun demoteAnswers() {
        if (answers.isEmpty()) return
        for (a in answers) {
            if (!a.hasVisibleContent) continue
            val g = group ?: ActivityGroup(a.id.derived(1)).also { group = it }
            g.steps += ChatEntry.Message(a)
        }
        answers.clear()
    }

    fun flush(stats: TurnStats? = null) {
        var changes: TurnChanges? = null
        val visibleAnswers = answers.filter { it.hasVisibleContent }
        group?.let { g ->
            g.stats = stats ?: g.stats
            g.answerFollows = visibleAnswers.isNotEmpty()
            when {
                g.live && g.id !in expandedGroups -> out += liveTimeline(g, open)
                g.live -> out += DisplayItem.Activity(g)
                else -> for (item in finishedTimeline(g)) {
                    (item as? DisplayItem.Activity)?.group?.let { a -> a.working = a.steps.any { it.id in open } }
                    out += item
                }
            }
            if (!g.live) {
                changes = TurnChanges.from(g)
                val committed = TurnChanges.ranCommit(g.steps)
                if (changes != null) committedSince = committed else if (committed) committedSince = true
            }
        }
        for (a in visibleAnswers) out += DisplayItem.Answer(a)
        changes?.let { latestChanges = out.size; out += DisplayItem.Changes(it) }
        group = null
        answers.clear()
    }

    for (e in entries) {
        when (e) {
            is ChatEntry.Message -> {
                val m = e.item
                when (m.role) {
                    MessageItem.Role.User -> { flush(); out += DisplayItem.User(m) }
                    MessageItem.Role.Agent -> { answers += m }
                    MessageItem.Role.Thought -> {
                        if (m.hasVisibleContent) demoteAnswers()
                        val g = group ?: ActivityGroup(m.id.derived(1)).also { group = it }
                        g.steps += e
                    }
                }
            }
            is ChatEntry.Tool -> {
                if (!e.item.isStepsTool) demoteAnswers()
                val g = group ?: ActivityGroup(e.item.id.derived(1)).also { group = it }
                g.steps += e
            }
            is ChatEntry.Subagent -> {
                demoteAnswers()
                val g = group ?: ActivityGroup(e.item.id.derived(1)).also { group = it }
                g.steps += e
            }
            is ChatEntry.Plan -> {
                val g = group ?: ActivityGroup(e.item.id.derived(1)).also { group = it }
                if (e.item.entries.isNotEmpty()) {
                    g.planEntries = e.item.entries
                    g.steps += e
                } else if (e.item.markdown == null) {
                    g.planEntries = emptyList()
                }
                if (e.item.markdown != null) out += DisplayItem.PlanDoc(e.item)
            }
            is ChatEntry.Stats -> {
                flush(stats = e.item)
                out += DisplayItem.Stats(e.item)
            }
            is ChatEntry.Notice -> { flush(); out += DisplayItem.Notice(e.item) }
        }
    }
    if (running && outgoing.none { it.opensTurn }) {
        if (group == null) {
            val lastIsUser = out.lastOrNull() is DisplayItem.User
            if (lastIsUser || out.isEmpty() || answers.isNotEmpty()) group = ActivityGroup(liveGroupId)
        }
        group?.let { g ->
            g.live = true
            if (g.steps.isEmpty() && answers.isEmpty()) carriedStep?.let { carried ->
                g.carried = carried
                g.carriedGroup = out.firstNotNullOfOrNull { item ->
                    (item as? DisplayItem.Activity)?.group?.takeIf { a -> a.steps.any { it.id == carried.step.id } }?.id
                }
            }
        }
    }
    flush()
    latestChanges?.let { i -> if (!committedSince) (out[i] as? DisplayItem.Changes)?.changes?.canCommit = true }
    for (o in outgoing) out += DisplayItem.User(o.item)
    return out
}

/**
 * A finished turn collapses thoughts, tools, and subagents into expandable activity rows, while keeping
 * every visible assistant message inline in full prose so answers are never hidden inside a collapsed step rail.
 */
private fun finishedTimeline(g: ActivityGroup): List<DisplayItem> {
    val hasInlineAgentMessage = g.steps.any {
        it is ChatEntry.Message && it.item.role == MessageItem.Role.Agent && it.item.hasVisibleContent
    }
    if (!hasInlineAgentMessage) return listOf(DisplayItem.Activity(g))

    val items = mutableListOf<DisplayItem>()
    var run = mutableListOf<ChatEntry>()
    var lastActivityIndex: Int? = null

    fun flushRun() {
        val first = run.firstOrNull() ?: return
        val sub = ActivityGroup(first.id.derived(1), run)
        if (sub.hasVisibleSteps) {
            lastActivityIndex = items.size
            items += DisplayItem.Activity(sub)
        }
        run = mutableListOf()
    }

    for (s in g.steps) {
        when {
            s is ChatEntry.Message && s.item.role == MessageItem.Role.Agent -> {
                if (s.item.hasVisibleContent) {
                    flushRun()
                    items += DisplayItem.Answer(s.item)
                }
            }
            s is ChatEntry.Tool && s.item.isStepsTool -> continue
            s is ChatEntry.Plan -> continue
            else -> run += s
        }
    }
    flushRun()

    val finalChecklistEntries = g.visibleChecklist.map { PlanEntry(it.title, it.status, "medium") }
    val idx = lastActivityIndex
    if (idx != null) {
        val lastGroup = (items[idx] as DisplayItem.Activity).group
        lastGroup.stats = g.stats
        lastGroup.planEntries = finalChecklistEntries
        lastGroup.answerFollows = g.answerFollows
    } else if (finalChecklistEntries.isNotEmpty()) {
        val planGroup = ActivityGroup(g.id).also {
            it.stats = g.stats
            it.planEntries = finalChecklistEntries
            it.answerFollows = g.answerFollows
        }
        items.add(0, DisplayItem.Activity(planGroup))
    }
    val model = g.stats?.model
    if (!model.isNullOrEmpty()) {
        for (i in items.indices) {
            if (i == lastActivityIndex) continue
            (items[i] as? DisplayItem.Activity)?.group?.turnModel = model
        }
    }
    return items
}

/**
 * A live turn reads as it happens: the header, then thoughts, interim agent messages, and refreshed plan
 * checklists in full with each run of tools/subagents between them folded to one expandable segment line.
 * The line of a run with one of the [open] steps is live also while the agent writes after it.
 */
private fun liveTimeline(g: ActivityGroup, open: Set<PlatformUuid>): List<DisplayItem> {
    val items = mutableListOf<DisplayItem>(DisplayItem.Activity(g))
    var run = mutableListOf<ChatEntry>()
    var lastChecklistIndex: Int? = null
    var lastChecklistSteps: List<ChecklistStep>? = null
    var visibleSinceLastChecklist = false

    fun flushRun(last: Boolean) {
        val first = run.firstOrNull() ?: return
        val listed = StepRowModel.build(run).isNotEmpty()
        val busy = run.any { e ->
            when (e) {
                is ChatEntry.Tool -> !e.item.isStepsTool && (e.item.status == "in_progress" || e.item.status == "pending" || e.item.status.isEmpty())
                is ChatEntry.Subagent -> e.item.isRunning
                else -> false
            }
        }
        val openStep = run.lastOrNull { it.id in open }   // of several at once, the last may be done already
        val active = (last || busy) && !g.answerFollows || openStep != null
        if (!active && !listed) { run = mutableListOf(); return }
        val id = first.id.derived(2)
        val steps = run.toList()
        val segGroup = ActivityGroup(id, steps.toMutableList()).also { it.planEntries = g.planEntries }
        val liveLine = when {
            !active -> null
            openStep != null -> ActivityGroup(openStep.id, mutableListOf(openStep)).liveAction
            busy || !listed -> segGroup.liveAction
            else -> LiveAction.Summary(segGroup.summary)
        }
        items += DisplayItem.Segment(StepSegment(id, steps, liveLine))
        visibleSinceLastChecklist = true
        run = mutableListOf()
    }

    for (s in g.steps) {
        when {
            s is ChatEntry.Message && s.item.role == MessageItem.Role.Agent -> {
                if (s.item.hasVisibleContent) {
                    flushRun(false)
                    items += DisplayItem.Answer(s.item)
                    visibleSinceLastChecklist = true
                }
            }
            s is ChatEntry.Message && s.item.role == MessageItem.Role.Thought -> {
                if (s.item.hasVisibleContent) {
                    flushRun(false)
                    items += DisplayItem.Thought(s.item)
                    visibleSinceLastChecklist = true
                }
            }
            else -> {
                val steps = ActivityGroup.checklistSteps(s)
                if (steps != null) {
                    if (steps == lastChecklistSteps) continue
                    flushRun(false)
                    val prevIdx = lastChecklistIndex
                    if (!visibleSinceLastChecklist && prevIdx != null && items[prevIdx] is DisplayItem.Checklist) {
                        val prev = (items[prevIdx] as DisplayItem.Checklist).checklist
                        items[prevIdx] = DisplayItem.Checklist(LiveChecklist(prev.id, steps, isLatest = true))
                    } else {
                        if (prevIdx != null && items[prevIdx] is DisplayItem.Checklist) {
                            (items[prevIdx] as DisplayItem.Checklist).checklist.isLatest = false
                        }
                        lastChecklistIndex = items.size
                        items += DisplayItem.Checklist(LiveChecklist(s.id.derived(8), steps, isLatest = true))
                    }
                    lastChecklistSteps = steps
                    visibleSinceLastChecklist = false
                } else if (s is ChatEntry.Tool && s.item.isStepsTool) {
                    continue
                } else if (s is ChatEntry.Plan) {
                    continue
                } else {
                    run += s
                }
            }
        }
    }
    flushRun(true)
    return items
}

/** True while [item] is the live tail message still open to incoming chunks (mirrors iOS ChatView+Transcript). */
fun ChatStore.isStreamingMessage(item: MessageItem): Boolean {
    if (!running || loading || outgoing.any { it.opensTurn }) return false
    val last = entries.lastOrNull() as? ChatEntry.Message ?: return false
    return last.item === item
}
