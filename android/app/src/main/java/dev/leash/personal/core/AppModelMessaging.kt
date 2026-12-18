package dev.leash.personal.core

import dev.leash.personal.core.protocol.AutoApproveParams
import dev.leash.personal.core.protocol.OrchestratorParams
import dev.leash.personal.core.protocol.OrchestratorResult
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.toProtocolJson
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement

internal fun AppModel.sendImpl(
    st: ChatStore,
    text: String,
    images: List<ByteArray>,
    attachments: List<JsonElement>,
    steer: Boolean,
    retried: Boolean,
) {
    val blocks = mutableListOf<JsonElement>()
    if (text.isNotEmpty()) blocks += jsonObj("type" to "text", "text" to text)
    for (img in images) blocks += jsonObj("type" to "image", "mimeType" to "image/jpeg", "data" to java.util.Base64.getEncoder().encodeToString(img))
    blocks += attachments
    val restore = (listOf(text) + attachments.mapNotNull(FileRef::linkText)).filter { it.isNotEmpty() }.joinToString("\n")
    if (blocks.isEmpty()) return
    val wasIdle = !st.running
    val echo = if (wasIdle) PendingEcho(echoItem(text, images, attachments)) else null
    val echoId = echo?.id
    if (echo != null) {
        st.pendingEcho = echo
        st.turnStartedAtMs = Clock.now()
    }
    st.running = true
    set { copy(running = running + st.sessionId) }
    if (wasIdle) turnStartedHere(st.sessionId)
    scope.launch {
        try {
            val params = linkedMapOf<String, Any?>("sessionId" to st.sessionId, "prompt" to blocks, "agent" to st.agent)
            if (steer) params["steer"] = true
            val r = link.call("session/prompt", j(params), null)
            if (r["queued"].bool == true) dropEcho(st, echoId)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val code = (e as? BridgeError)?.code
            when {
                code == BridgeError.CLOSED -> {}
                code == BridgeError.LOCKED_ELSEWHERE -> {
                    dropEcho(st, echoId)
                    st.running = false; set { copy(running = running - st.sessionId) }; hooks.turnAborted(st.sessionId)
                    st.lockedBy = e.holder ?: "other"
                    st.attached = false
                    st.unsentDraft = restore
                    if (images.isNotEmpty()) st.unsentImages = images
                    hooks.haptic(Haptic.Error)
                }
                code == BridgeError.CHANGED_ELSEWHERE && !retried -> {
                    dropEcho(st, echoId)
                    st.running = false; set { copy(running = running - st.sessionId) }
                    attach(st)
                    if (st.attached && st.lockedBy == null) {
                        send(st, text, images, attachments, steer, retried = true)
                    } else {
                        hooks.turnAborted(st.sessionId)
                        if (st.lockedBy != null) {
                            st.unsentDraft = restore
                            if (images.isNotEmpty()) st.unsentImages = images
                        }
                    }
                }
                else -> {
                    val refused = echoId == null || st.pendingEcho?.id == echoId
                    if (echoId != null && st.pendingEcho?.id == echoId) {
                        dropEcho(st, echoId)
                        if (wasIdle) { st.running = false; set { copy(running = running - st.sessionId) }; hooks.turnAborted(st.sessionId) }
                    }
                    if (refused) {
                        if (restore.isNotEmpty()) st.unsentDraft = restore
                        if (images.isNotEmpty()) st.unsentImages = images
                        st.composerError = e.toProblem()
                    }
                    hooks.haptic(Haptic.Error)
                }
            }
        }
    }
}

private fun echoItem(text: String, images: List<ByteArray>, attachments: List<JsonElement>): MessageItem {
    val item = MessageItem(MessageItem.Role.User, text, null)
    item.synthetic = true
    item.images += images.map { ChatImage.Local(it) }
    item.files += attachments.mapNotNull { FileRef.fromBlock(it) }
    return item
}

private fun dropEcho(st: ChatStore, id: UUID?) {
    if (id != null && st.pendingEcho?.id == id) st.pendingEcho = null
}

internal fun AppModel.runShellImpl(st: ChatStore, command: String) {
    val cmd = command.trim().replace('“', '"').replace('”', '"').replace('‘', '\'').replace('’', '\'').replace("—", "--")
    if (cmd.isEmpty() || st.shellRunning) return
    st.shellRunning = true
    scope.launch {
        try {
            val r = link.call("bridge/shell", jsonObj("sessionId" to st.sessionId, "command" to cmd, "agent" to st.agent), 160_000)
            val code = r["exitCode"].int
            if (code != null && code != 0) hooks.haptic(Haptic.Warning)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if ((e as? BridgeError)?.code != BridgeError.CLOSED) {
                st.composerError = e.toProblem()
                hooks.haptic(Haptic.Error)
            }
        }
        st.shellRunning = false
    }
}

internal fun AppModel.askSideQuestionImpl(st: ChatStore, question: String) {
    val q = question.trim()
    if (q.isEmpty() || st.sideQuestions.size >= maxSideQuestions) return
    val item = SideQuestion(question = q)
    st.sideQuestions = st.sideQuestions + item
    scope.launch {
        try {
            val r = link.call("bridge/btw", jsonObj("sessionId" to st.sessionId, "question" to q, "agent" to st.agent), 190_000)
            val text = (r["text"].string ?: "").trim()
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
    turnStartedHere(st.sessionId)
    scope.launch {
        try {
            link.call("bridge/continue", jsonObj("sessionId" to st.sessionId, "agent" to st.agent), null)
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
    if (wasIdle) turnStartedHere(st.sessionId)
    scope.launch {
        try {
            link.call("session/prompt", jsonObj("sessionId" to st.sessionId, "prompt" to emptyList<Any>(), "steer" to true, "agent" to st.agent), null)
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
    scope.launch {
        try {
            val r = link.call("bridge/unqueue", jsonObj("sessionId" to st.sessionId, "id" to q.id, "agent" to st.agent))
            val blocks = r["prompt"].array ?: emptyList()
            val links = blocks.mapNotNull(FileRef::linkText)
            val text = (blocks.filter { it["type"].string == "text" }.mapNotNull { it["text"].string } + links).joinToString("\n")
            val imgs = blocks.filter { it["type"].string == "image" }.mapNotNull { it["data"].string }.mapNotNull(::decodeBase64)
            if (text.isNotEmpty()) {
                val prev = st.unsentDraft
                st.unsentDraft = if (prev.isNullOrEmpty()) text else "$prev\n$text"
            }
            if (imgs.isNotEmpty()) st.unsentImages = (st.unsentImages ?: emptyList()) + imgs
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if ((e as? BridgeError)?.code != BridgeError.ALREADY_SENT) st.composerError = e.toProblem()
        }
    }
}

internal fun AppModel.removeQueuedImpl(st: ChatStore, q: QueuedMessage) {
    val index = st.queued.indexOfFirst { it.id == q.id }.let { if (it < 0) st.queued.size else it }
    st.queued = st.queued.filter { it.id != q.id }
    val removed = RemovedQueued(q, index)
    st.removedQueued = removed
    st.removedPrompt = scope.async {
        try {
            return@async link.call("bridge/unqueue", jsonObj("sessionId" to st.sessionId, "id" to q.id, "agent" to st.agent)).get("prompt").array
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
            st.queued = st.queued.filter { it.id != q.id }
            return@launch
        }
        try {
            link.call("bridge/requeue", jsonObj("sessionId" to st.sessionId, "id" to q.id, "prompt" to blocks, "index" to removed.index, "agent" to st.agent))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            st.queued = st.queued.filter { it.id != q.id }
            st.composerError = e.toProblem()
            hooks.haptic(Haptic.Error)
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
            st.composerError = e.toProblem()
        }
    }
}

internal fun AppModel.chooseImpl(mode: String, st: ChatStore) {
    val turbo = mode == "turbo" && s.hasTurbo(st.agent)
    if (turbo != st.autoApprove) {
        st.autoApprove = turbo
        scope.launch { runCatching { link.call("bridge/setAutoApprove", AutoApproveParams(st.sessionId, turbo, st.agent).toProtocolJson()) } }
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
