package dev.leash.personal.ui.chat

import dev.leash.personal.core.ActivityGroup
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.SubagentItem
import dev.leash.personal.core.derived

/** A subagent's transcript as display rows: keeps all visible agent prose inline and lifts thoughts (ios SubagentTranscript.fold). */
fun foldSubagent(s: SubagentItem): List<DisplayItem> {
    val out = mutableListOf<DisplayItem>()
    var group: ActivityGroup? = null
    val answers = mutableListOf<MessageItem>()
    fun flushGroup() {
        group?.let { g ->
            if (g.live || g.hasVisibleSteps || g.checklist.isNotEmpty()) out += DisplayItem.Activity(g)
        }
        group = null
    }
    fun flush() {
        flushGroup()
        for (a in answers) if (a.hasVisibleContent) out += DisplayItem.Answer(a)
        answers.clear()
    }
    for (e in s.entries) {
        when (e) {
            is ChatEntry.Message -> when (e.item.role) {
                MessageItem.Role.User -> { flush(); out += DisplayItem.User(e.item) }
                MessageItem.Role.Agent -> {
                    if (group != null) flushGroup()
                    answers += e.item
                }
                MessageItem.Role.Thought -> {
                    if (e.item.hasVisibleContent) {
                        flush()
                        out += DisplayItem.Thought(e.item)
                    }
                }
            }
            is ChatEntry.Tool, is ChatEntry.Subagent -> {
                if (answers.isNotEmpty()) flush()
                val g = group ?: ActivityGroup(e.id.derived(1)).also { group = it }
                g.steps += e
            }
            is ChatEntry.Plan -> {
                val g = group ?: ActivityGroup(e.item.id.derived(1)).also { group = it }
                g.planEntries = e.item.entries
                g.steps += e
            }
            is ChatEntry.Notice -> { flush(); out += DisplayItem.Notice(e.item) }
            is ChatEntry.Stats -> {}
        }
    }
    if (s.isRunning) {
        val g = group ?: ActivityGroup(s.id.derived(3)).also { group = it }
        g.live = true
    }
    flush()
    return out
}
