package dev.leash.personal.core

import dev.leash.personal.core.protocol.LeashMeta
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.protocol.ProtocolError
import dev.leash.personal.core.protocol.leashMetaOf
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull

internal fun ChatStore.resetEntries(events: List<JsonElement>) {
    val began = toolIndex.mapValues { it.value.startedAtMs }
    entries.clear()
    toolIndex.clear()
    resetTurnPlans()
    subIndex.clear()
    promptSuggestions = emptyList()
    for (e in events) applyUpdate(e["update"] ?: JsonNull, seq = e["seq"].int)
    for ((id, at) in began) toolIndex[id]?.startedAtMs = at
    adoptedEcho = null
    echoImagesToSkip = 0
    structureVersion++
    touch()
}

internal fun ChatStore.prependHistoryEntries(events: List<JsonElement>): Int {
    if (events.isEmpty()) return 0
    val temp = ChatStore(sessionId).also {
        it.agent = agent
        it.configOptions = configOptions
    }
    for (e in events) temp.applyUpdate(e["update"] ?: JsonNull, seq = e["seq"].int)
    temp.loadError?.let { loadError = it }
    if (temp.entries.isEmpty()) return 0

    val toInsert = mutableListOf<ChatEntry>()
    for (entry in temp.entries) {
        when (entry) {
            is ChatEntry.Tool -> {
                if (entry.item.toolCallId in toolIndex) continue
                toolIndex[entry.item.toolCallId] = entry.item
                toInsert += entry
            }
            is ChatEntry.Subagent -> {
                val older = entry.item
                val existing = subIndex[older.sessionId]
                if (existing != null) {
                    if (existing.title == null) existing.title = older.title
                    if (existing.agentType == null) existing.agentType = older.agentType
                    if (existing.model == null) existing.model = older.model
                    if (older.entries.isNotEmpty()) {
                        val merged = older.entries.filter { e ->
                            when (e) {
                                is ChatEntry.Tool -> e.item.toolCallId !in existing.toolIndex
                                is ChatEntry.Subagent -> e.item.sessionId !in subIndex
                                else -> true
                            }
                        }
                        for (e in merged) {
                            if (e is ChatEntry.Tool) existing.toolIndex[e.item.toolCallId] = e.item
                            if (e is ChatEntry.Subagent) subIndex[e.item.sessionId] = e.item
                        }
                        existing.entries.addAll(0, merged)
                    }
                    continue
                }
                subIndex[older.sessionId] = older
                toInsert += entry
            }
            else -> toInsert += entry
        }
    }
    for ((cid, s) in temp.subIndex) if (cid !in subIndex) subIndex[cid] = s
    for ((tid, t) in temp.toolIndex) if (tid !in toolIndex) toolIndex[tid] = t
    if (toInsert.isEmpty()) return 0
    entries.addAll(0, toInsert)
    structureVersion++
    touch()
    return toInsert.size
}

internal fun ChatStore.ingestUpdate(seq: Int, update: JsonElement, live: Boolean) {
    if (seq <= lastSeq) return
    val prevThought = if (live && isGemini) trailingThought() else null
    lastSeq = seq
    if (applyUpdate(update, live, seq)) structureVersion++
    if (live && isGemini) syncLiveThoughtTranslation(prevThought)
    touch()
}

internal fun ChatStore.ingestUpdateBatch(batch: List<Pair<Int, JsonElement>>, live: Boolean) {
    var appliedAny = false
    var structural = false
    val prevThought = if (live && isGemini) trailingThought() else null
    for ((seq, update) in batch) {
        if (seq <= lastSeq) continue
        lastSeq = seq
        appliedAny = true
        if (applyUpdate(update, live, seq)) structural = true
    }
    if (structural) structureVersion++
    if (appliedAny && live && isGemini) syncLiveThoughtTranslation(prevThought)
    if (appliedAny) touch()
}

private fun ChatStore.trailingThought(): MessageItem? =
    (entries.lastOrNull() as? ChatEntry.Message)?.item?.takeIf { it.role == MessageItem.Role.Thought }

private fun ChatStore.syncLiveThoughtTranslation(prevThought: MessageItem?) {
    val translator = thoughtTranslator ?: return
    val curThought = trailingThought()
    if (prevThought != null && prevThought !== curThought && prevThought.hasVisibleContent) {
        translator.translateIfNeeded(prevThought, live = false) { touch() }
    }
    if (curThought != null && curThought.hasVisibleContent) {
        if (running) translator.translateCompletedParagraphsIfNeeded(curThought) { touch() }
        else translator.translateIfNeeded(curThought, live = false) { touch() }
    }
}

private fun ChatStore.appendText(
    role: MessageItem.Role,
    block: JsonElement,
    messageId: String?,
    seq: Int?,
    synthetic: Boolean,
    promptId: String? = null,
): Boolean {
    val type = block["type"].string
    val sent = if (promptId != null) outgoing.firstOrNull { it.id == promptId } else null
    if (sent != null) {
        adopt(sent, block, type, messageId, seq, synthetic)
        return true
    }
    if (promptId != null) onEcho?.invoke(promptId)
    val last = (entries.lastOrNull() as? ChatEntry.Message)?.item
    val another = promptId != null && last?.promptId != null && last.promptId != promptId
    if (last != null && last.role == role && last.messageId == messageId && !another) {
        if (type == "image" && last === adoptedEcho && echoImagesToSkip > 0) { echoImagesToSkip -= 1; return false }
        val wasVisible = last.hasVisibleContent
        if (ChatStore.merge(block, type, last, synthetic)) {
            if (last.firstSeq == null && seq != null) last.firstSeq = seq
            return !wasVisible && last.hasVisibleContent
        }
    }
    val item = ChatStore.newMessage(role, block, messageId) ?: return false
    item.firstSeq = seq
    item.synthetic = synthetic
    item.promptId = promptId
    entries += ChatEntry.Message(item)
    return true
}

/** The echo of a message this app sent: its bubble becomes the transcript's row in place. */
private fun ChatStore.adopt(sent: OutgoingMessage, block: JsonElement, type: String?, messageId: String?, seq: Int?, synthetic: Boolean) {
    val item = sent.item
    item.promptId = sent.id
    item.messageId = messageId
    item.firstSeq = seq
    item.synthetic = synthetic
    echoImagesToSkip = item.images.size
    val text = block["text"].string
    if (type == "text" && text != null) item.text = text
    else if (type == "image" && echoImagesToSkip > 0) echoImagesToSkip -= 1
    else if (type == "resource" && FileRef.fromBlock(block) == null) item.text = block["resource"]["text"].string ?: item.text
    else ChatStore.merge(block, type, item, synthetic)
    adoptedEcho = item
    entries += ChatEntry.Message(item)
    outgoing = outgoing.filter { it !== sent }
    onEcho?.invoke(sent.id)
}

internal fun ChatStore.applyUpdate(u: JsonElement, live: Boolean = false, seq: Int? = null): Boolean {
    // the bridge's own part of the update, read once: a malformed one is not shown as something else (Apple does the same)
    val leash = try { leashMetaOf(u) } catch (e: ProtocolError) { loadError = e.toProblem(); return false }
    val child = leash?.subagent
    if (child != null) { applyChild(child, u, leash, live); return true }
    val synthetic = leash?.synthetic == true
    return when (u["sessionUpdate"].string) {
        "subagent_update" -> { announce(u, null, live); true }
        "user_message_chunk" -> {
            val shell = leash?.shell == true
            if (!shell) resetTurnPlans()
            appendText(MessageItem.Role.User, u["content"] ?: JsonNull, u["messageId"].string, seq, synthetic, promptId = leash?.promptId).also {
                val note = leash?.project
                val sent = (entries.lastOrNull() as? ChatEntry.Message)?.item
                if (note != null && sent != null && sent.role == MessageItem.Role.User) {
                    val isFirst = sent.project == null
                    sent.project = note
                    val evs = note.events
                    if (live && isFirst && note.kind == ProjectNoteKind.Events && !evs.isNullOrEmpty()) {
                        onLiveProjectEvents?.invoke(sessionId, sent.id, evs)
                    }
                }
            }
        }
        "agent_message_chunk" -> {
            if (live) recordLiveChunk(u["content"])
            appendText(MessageItem.Role.Agent, u["content"] ?: JsonNull, u["messageId"].string, seq, false)
        }
        "agent_thought_chunk" -> {
            if (live) recordLiveChunk(u["content"])
            appendText(MessageItem.Role.Thought, u["content"] ?: JsonNull, u["messageId"].string, seq, false)
        }
        "tool_call" -> {
            val id = u["toolCallId"].string ?: return false
            toolIndex[id]?.let { it.apply(u, leash); return true }
            addTool(id, u, leash, live)
            true
        }
        "tool_call_update" -> {
            val id = u["toolCallId"].string ?: return false
            val t = toolIndex[id]
            if (t != null) t.apply(u, leash) else addTool(id, u, leash, live)
            true
        }
        "plan" -> applyPlanEntries(u["entries"].array ?: emptyList())
        "plan_update" -> {
            val plan = u["plan"]
            if (plan["type"].string == "markdown") {
                val p = markdownPlanItem ?: planItem ?: newPlan()
                markdownPlanItem = p
                p.markdown = plan["content"].string
                p.path = plan["path"].string
                true
            } else {
                applyPlanEntries(plan["entries"].array ?: emptyList())
            }
        }
        "plan_removed" -> {
            if (turnPlanItems.isNotEmpty()) {
                val removed = turnPlanItems.toList()
                entries.removeAll { e -> e is ChatEntry.Plan && removed.any { it === e.item } }
                resetTurnPlans()
            }
            true
        }
        "config_option_update" -> { setConfigOptions(u["configOptions"]); false }
        "current_mode_update" -> { currentMode = u["currentModeId"].string; false }
        "session_info_update" -> { u["title"].string?.let { title = it }; false }
        "available_commands_update" -> { setCommands(u["availableCommands"]); false }
        "prompt_suggestions_update" -> { setPromptSuggestions(u["suggestions"]); false }
        "usage_update" -> {
            val used = u["used"].int
            val size = u["size"].int
            if (used != null && size != null) usage = used to size
            recordUsageUpdate(u)
            false
        }
        "leash_turn_stats" -> {
            resetTurnPlans()
            entries += ChatEntry.Stats(TurnStats(u))
            true
        }
        "leash_auto_approved" -> {
            u["toolCallId"].string?.let { toolIndex[it]?.autoApproved = true }
            true
        }
        "notice" -> { appendNotice(u); true }
        else -> false
    }
}

/** A notice of the bridge. A compaction's takes the place of the tool call that showed it running. */
private fun ChatStore.appendNotice(u: JsonElement) {
    val notice = NoticeItem.from(u)
    val id = notice.compaction?.toolCallId
    val running = if (id != null) toolIndex.remove(id) else null
    if (running != null) {
        entries.removeAll { it is ChatEntry.Tool && it.item === running }
    }
    entries += ChatEntry.Notice(notice)
}

private fun ChatStore.addTool(id: String, u: JsonElement, leash: LeashMeta?, live: Boolean) {
    val t = ToolItem(id)
    t.apply(u, leash)
    if (live) t.startedAtMs = Clock.now()
    toolIndex[id] = t
    entries += ChatEntry.Tool(t)
}

private fun ChatStore.announce(u: JsonElement, parent: SubagentItem?, live: Boolean) {
    val cid = u["sessionId"].string ?: return
    val s = subIndex[cid] ?: SubagentItem(cid).also {
        subIndex[cid] = it
        if (parent != null) parent.entries += ChatEntry.Subagent(it) else entries += ChatEntry.Subagent(it)
    }
    s.applyAnnouncement(u, live)
}

private fun ChatStore.applyChild(cid: String, u: JsonElement, leash: LeashMeta, live: Boolean) {
    val s = subIndex[cid] ?: SubagentItem(cid).also {
        subIndex[cid] = it
        entries += ChatEntry.Subagent(it)
    }
    when (u["sessionUpdate"].string) {
        "agent_message_chunk" -> s.appendText(MessageItem.Role.Agent, u["content"] ?: JsonNull, u["messageId"].string)
        "agent_thought_chunk" -> s.appendText(MessageItem.Role.Thought, u["content"] ?: JsonNull, u["messageId"].string)
        "user_message_chunk" -> { s.planItem = null; s.appendText(MessageItem.Role.User, u["content"] ?: JsonNull, u["messageId"].string) }
        "session_message" -> { s.planItem = null; s.applySessionMessage(u) }
        "session_message_chunk" -> s.applySessionMessageChunk(u)
        "tool_call", "tool_call_update" -> {
            val id = u["toolCallId"].string ?: return
            s.toolIndex[id]?.let { it.apply(u, leash); return }
            val t = ToolItem(id)
            t.apply(u, leash)
            s.toolIndex[id] = t
            s.entries += ChatEntry.Tool(t)
        }
        "leash_auto_approved" -> u["toolCallId"].string?.let { s.toolIndex[it]?.autoApproved = true }
        "subagent_update" -> announce(u, s, live)
        "config_option_update" ->
            (u["configOptions"].array ?: emptyList()).mapNotNull(ConfigOption::parse).firstOrNull { it.category == "model" || it.id == "model" }?.let { s.model = it.currentName }
        "plan" -> {
            val p = s.planItem ?: PlanItem().also { s.planItem = it; s.entries += ChatEntry.Plan(it) }
            p.entries = PlanItem.entries(u["entries"])
        }
        "notice" -> s.entries += ChatEntry.Notice(NoticeItem.from(u))
        else -> {}
    }
}

internal fun ChatStore.resetTurnPlans() {
    planItem = null
    markdownPlanItem = null
    turnPlanItems.clear()
}

private fun ChatStore.applyPlanEntries(raw: List<JsonElement>): Boolean {
    val parsed = raw.map { PlanEntry(it["content"].string ?: "", it["status"].string ?: "pending", it["priority"].string ?: "medium") }
    if (parsed.isEmpty()) {
        if (turnPlanItems.isEmpty()) return false
        for (p in turnPlanItems) p.entries = emptyList()
        return true
    }
    val nextSteps = parsed.mapIndexed { i, e -> ChecklistStep(i, e.content, ChecklistStep.normalize(e.status)) }
    val cur = planItem
    if (cur != null) {
        val curSteps = cur.entries.mapIndexed { i, e -> ChecklistStep(i, e.content, ChecklistStep.normalize(e.status)) }
        if (curSteps == nextSteps) return false
        val lastEntry = entries.lastOrNull()
        if (lastEntry is ChatEntry.Plan && lastEntry.item === cur) {
            cur.entries = parsed
            return true
        }
    }
    val fresh = newPlan()
    fresh.entries = parsed
    return true
}

private fun ChatStore.newPlan(): PlanItem {
    val p = PlanItem()
    planItem = p
    turnPlanItems += p
    entries += ChatEntry.Plan(p)
    return p
}
