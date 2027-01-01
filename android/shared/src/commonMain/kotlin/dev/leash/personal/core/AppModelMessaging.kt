package dev.leash.personal.core

import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.BtwParams
import dev.leash.personal.core.protocol.BtwAnswer
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.core.protocol.AutoApproveParams
import dev.leash.personal.core.protocol.CancelParams
import dev.leash.personal.core.protocol.ContinueParams
import dev.leash.personal.core.protocol.OrchestratorParams
import dev.leash.personal.core.protocol.OrchestratorResult
import dev.leash.personal.core.protocol.PromptParams
import dev.leash.personal.core.protocol.ProtocolError
import dev.leash.personal.core.protocol.RequeueParams
import dev.leash.personal.core.protocol.RequeueResult
import dev.leash.personal.core.protocol.UnqueueParams
import dev.leash.personal.core.protocol.UnqueueResult
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.core.protocol.withField
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement

internal fun AppModel.askSideQuestionImpl(st: ChatStore, question: String) {
    val q = question.trim()
    if (q.isEmpty() || st.sideQuestions.size >= maxSideQuestions) return
    val item = SideQuestion(question = q)
    st.sideQuestions = st.sideQuestions + item
    scope.launch {
        try {
            val r = decodeResult<BtwAnswer>(link.call("bridge/btw", BtwParams(st.sessionId, q, st.agent).toProtocolJson(), 190_000), "bridge/btw result")
            val text = r.text.trim()
            st.resolveSideQuestion(item.id, text.ifEmpty { null }, if (text.isEmpty()) Problem("No answer came back.", Issue.NoAnswer) else null)
            hooks.haptic(if (text.isEmpty()) Haptic.Error else Haptic.Success)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            st.resolveSideQuestion(item.id, null, e.toProblem())
            hooks.haptic(Haptic.Error)
        }
    }
}

internal fun AppModel.continueTurnImpl(st: ChatStore, retried: Boolean) {
    if (!s.isReady(st.agent) || !st.attached || st.running) return
    val prevStop = st.lastStopReason
    st.lastStopReason = null
    st.turnStartedAtMs = Clock.now()
    st.running = true
    set { copy(running = running + st.sessionId) }
    userPromptedSessions += st.sessionId
    turnStartedHere(st.sessionId)
    scope.launch {
        try {
            link.call("bridge/continue", ContinueParams(sessionId = st.sessionId, agent = st.agent).toProtocolJson(), null)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val code = (e as? BridgeError)?.code
            when {
                code == BridgeError.CLOSED -> {}
                code == BridgeError.LOCKED_ELSEWHERE -> {
                    st.running = false; set { copy(running = running - st.sessionId) }; hooks.turnAborted(st.sessionId)
                    st.lastStopReason = prevStop
                    st.lockedBy = e.holder ?: "other"
                    st.attached = false
                    hooks.haptic(Haptic.Error)
                }
                code == BridgeError.CHANGED_ELSEWHERE && !retried -> {
                    st.running = false; set { copy(running = running - st.sessionId) }
                    attach(st)
                    if (st.attached && st.lockedBy == null && !st.running) continueTurn(st, retried = true)
                    else hooks.turnAborted(st.sessionId)
                }
                else -> {
                    st.running = false; set { copy(running = running - st.sessionId) }; hooks.turnAborted(st.sessionId)
                    st.lastStopReason = prevStop
                    st.composerError = e.toProblem()
                    hooks.haptic(Haptic.Error)
                }
            }
        }
    }
}

internal fun AppModel.sendQueuedImpl(st: ChatStore) {
    if (st.queued.isEmpty() || !s.isReady(st.agent) || !st.attached) return
    st.forgetRemovedQueued()
    val wasIdle = !st.running
    if (wasIdle) st.turnStartedAtMs = Clock.now()
    st.running = true
    set { copy(running = running + st.sessionId) }
    userPromptedSessions += st.sessionId
    if (wasIdle) turnStartedHere(st.sessionId)
    scope.launch {
        try {
            // no message of its own, so nothing the bridge has to keep from running twice
            val params = PromptParams(sessionId = st.sessionId, id = randomUuid().toString(), steer = true, agent = st.agent)
            link.call("session/prompt", params.toProtocolJson().withField("prompt", JsonArray(emptyList())), null)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val code = (e as? BridgeError)?.code
            when (code) {
                BridgeError.CLOSED -> {}
                BridgeError.LOCKED_ELSEWHERE -> {
                    if (wasIdle) { st.running = false; set { copy(running = running - st.sessionId) }; hooks.turnAborted(st.sessionId) }
                    st.lockedBy = e.holder ?: "other"
                    st.attached = false
                    hooks.haptic(Haptic.Error)
                }
                else -> {
                    if (wasIdle) { st.running = false; set { copy(running = running - st.sessionId) }; hooks.turnAborted(st.sessionId) }
                    if (st.queued.isNotEmpty()) st.composerError = e.toProblem()
                    hooks.haptic(Haptic.Error)
                }
            }
        }
    }
}

internal fun AppModel.unqueueImpl(st: ChatStore, q: QueuedMessage) {
    st.queued = st.queued.filter { it.id != q.id }
    // when the answer gets lost, the copy here comes back once the bridge says that it let go of the message
    q.promptId?.let { outbox.wantBack(it) }
    scope.launch {
        try {
            val blocks = unqueuePrompt(st, q)
            q.promptId?.let(outbox::remove)
            putBack(st, blocks)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val code = (e as? BridgeError)?.code
            if (!answerLost(e)) q.promptId?.let { outbox.wantBack(it, false) }
            // otherwise it went out with the turn that just ended
            if (code != BridgeError.ALREADY_SENT) st.composerError = e.toProblem()
        }
    }
}

/** What was asked for may have been done all the same. */
private fun answerLost(e: Exception) = (e as? BridgeError)?.code.let { it == BridgeError.CLOSED || it == BridgeError.TIMEOUT }

/**
 * The content of a message taken out of the bridge's queue is the user's again. Attached files are already on the host: they come
 * back as "[@name](file://…)" links (what Claude Code itself sends).
 */
private fun AppModel.putBack(st: ChatStore, blocks: List<JsonElement>) {
    val text = (blocks.filter { it["type"].string == "text" }.mapNotNull { it["text"].string } + blocks.mapNotNull(FileRef::linkText)).joinToString("\n")
    putBack(st, text, blocks.filter { it["type"].string == "image" }.mapNotNull { it["data"].string }.mapNotNull(::decodeBase64))
}

/** `bridge/unqueue`: the queued message's prompt blocks, loose ACP JSON beside the typed [UnqueueResult]. */
private suspend fun AppModel.unqueuePrompt(st: ChatStore, q: QueuedMessage): List<JsonElement> {
    val r = link.call("bridge/unqueue", UnqueueParams(sessionId = st.sessionId, id = q.id, agent = st.agent).toProtocolJson())
    decodeProtocol<UnqueueResult>(r, "bridge/unqueue result") ?: throw ProtocolError("bridge/unqueue result", IllegalArgumentException("no result"))
    return r["prompt"].array ?: emptyList()
}

internal fun AppModel.removeQueuedImpl(st: ChatStore, q: QueuedMessage) {
    val index = st.queued.indexOfFirst { it.id == q.id }.let { if (it < 0) st.queued.size else it }
    st.queued = st.queued.filter { it.id != q.id }
    val removed = RemovedQueued(q, index)
    st.removedQueued = removed
    st.removedPrompt = scope.async {
        try {
            return@async unqueuePrompt(st, q)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if ((e as? BridgeError)?.code != BridgeError.ALREADY_SENT) st.composerError = e.toProblem()
        }
        if (st.removedQueued?.token == removed.token) st.forgetRemovedQueued()
        null
    }
    scope.launch {
        delay(queueUndoWindowMs)
        if (st.removedQueued?.token != removed.token) return@launch
        // for good now (one removed earlier is dropped by the bridge's answer at the next attach)
        if (st.removedPrompt?.await() != null) q.promptId?.let(outbox::remove)
        if (st.removedQueued?.token == removed.token) st.forgetRemovedQueued()
    }
}

internal fun AppModel.undoRemoveQueuedImpl(st: ChatStore) {
    val removed = st.removedQueued ?: return
    val taken = st.removedPrompt ?: return
    st.forgetRemovedQueued()
    val q = removed.message
    if (st.queued.none { it.id == q.id }) st.queued = st.queued.toMutableList().also { it.add(minOf(removed.index, it.size), q) }
    scope.launch {
        val blocks = taken.await()
        if (blocks.isNullOrEmpty()) {
            // it had already gone out, or the answer got lost: then the next attach says whether it is out
            st.queued = st.queued.filter { it.id != q.id }
            q.promptId?.let { outbox.wantBack(it) }
            return@launch
        }
        try {
            val params = RequeueParams(sessionId = st.sessionId, id = q.id, index = removed.index.toLong(), agent = st.agent)
            val r = link.call("bridge/requeue", params.toProtocolJson().withField("prompt", JsonArray(blocks)))
            decodeProtocol<RequeueResult>(r, "bridge/requeue result") ?: throw ProtocolError("bridge/requeue result", IllegalArgumentException("no result"))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            st.queued = st.queued.filter { it.id != q.id }
            st.composerError = e.toProblem()
            hooks.haptic(Haptic.Error)
            // the bridge does not have it any more, unless only its answer got lost
            val id = q.promptId
            if (answerLost(e) && id != null && outbox.item(id) != null) outbox.wantBack(id)
            else { id?.let(outbox::remove); putBack(st, blocks) }
        }
    }
}

/** Stops the turn on screen, not one that started since. A stop lost with the connection waits for the next attach. */
internal fun AppModel.cancelImpl(st: ChatStore) {
    val turn = st.turnStamp
    scope.launch {
        try {
            link.call("session/cancel", CancelParams(sessionId = st.sessionId, turnStartedAt = turn, agent = st.agent).toProtocolJson())
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if ((e as? BridgeError)?.code == BridgeError.CLOSED) st.stopWanted = turn
        }
    }
}

internal fun AppModel.setConfigImpl(st: ChatStore, option: ConfigOption, value: JsonElement) {
    st.setLocalConfigValue(option.id, value)
    scope.launch {
        val params = linkedMapOf<String, Any?>("sessionId" to st.sessionId, "configId" to option.id, "value" to value, "agent" to st.agent)
        if (option.type == "boolean") params["type"] = "boolean"
        try {
            val r = link.call("session/set_config_option", j(params))
            st.setConfigOptions(r["configOptions"])
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // not taken: the control goes back to what is set, unless something else was chosen or said since
            if (st.configOptions.any { it.id == option.id && it.current == value }) st.setLocalConfigValue(option.id, option.current)
            st.composerError = e.toProblem()
        }
    }
}

internal fun AppModel.chooseImpl(mode: String, st: ChatStore) {
    val turbo = mode == "turbo" && s.hasTurbo(st.agent)
    if (turbo != st.autoApprove) {
        st.autoApprove = turbo
        scope.launch {
            try {
                link.call("bridge/setAutoApprove", AutoApproveParams(st.sessionId, turbo, st.agent).toProtocolJson())
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (st.autoApprove == turbo) st.autoApprove = !turbo
                st.composerError = e.toProblem()
            }
        }
    }
    val target = if (turbo) "auto" else mode
    val opt = st.modeOption
    if (opt != null) {
        if (opt.current.string != target && opt.choices.any { it.value == target }) setConfig(st, opt, j(target))
    } else if (st.currentMode != target && st.modes.any { it.id == target }) {
        setMode(st, target)
    }
    hooks.haptic(if (turbo || AppModel.approvesAll(mode)) Haptic.Heavy else Haptic.Selection)
}

internal fun AppModel.setModeImpl(st: ChatStore, mode: String) {
    scope.launch {
        try {
            link.call("session/set_mode", jsonObj("sessionId" to st.sessionId, "modeId" to mode, "agent" to st.agent))
            st.currentMode = mode
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            st.composerError = e.toProblem()
        }
    }
}

internal fun AppModel.setOrchestratorImpl(enabled: Boolean, agent: String) {
    val prev = s.agent(agent)?.orchestrator
    set { copy(agents = agents.map { if (it.id == agent) it.copy(orchestrator = enabled) else it }) }
    scope.launch {
        try {
            val r = decodeProtocol<OrchestratorResult>(link.call("bridge/setOrchestrator", OrchestratorParams(agent, enabled).toProtocolJson()), "bridge/setOrchestrator result")
            if (r != null) {
                set { copy(agents = agents.map { if (it.id == agent) it.copy(orchestrator = r.orchestrator) else it }) }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            if (prev != null) set { copy(agents = agents.map { if (it.id == agent) it.copy(orchestrator = prev) else it }) }
        }
    }
}

internal fun AppModel.answerPermissionImpl(p: PendingRequest, optionId: String?, kind: String) {
    val outcome = if (optionId != null) jsonObj("outcome" to "selected", "optionId" to optionId) else jsonObj("outcome" to "cancelled")
    try {
        link.reply(p.key, jsonObj("outcome" to outcome))
        set { copy(pending = pending - p.key) }
        refreshPendingCounts()
    } catch (_: BridgeError) {
        hooks.haptic(Haptic.Error)
        return
    }
    hooks.haptic(
        when (kind) {
            "allow_once" -> Haptic.Medium
            "allow_always" -> Haptic.Heavy
            "reject_once", "reject_always" -> Haptic.Soft
            else -> Haptic.Light
        },
    )
}

internal fun AppModel.answerElicitationImpl(p: PendingRequest, action: String, content: Map<String, JsonElement>?) {
    val r = linkedMapOf<String, Any?>("action" to action)
    if (content != null) r["content"] = content
    try {
        link.reply(p.key, j(r))
        set { copy(pending = pending - p.key) }
        refreshPendingCounts()
    } catch (_: BridgeError) {
        hooks.haptic(Haptic.Error)
        return
    }
    hooks.haptic(if (action == "accept") Haptic.Medium else Haptic.Soft)
}
