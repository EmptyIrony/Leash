package dev.leash.personal.core.team

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.Clock
import dev.leash.personal.core.FileRef
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.applyTeamBoard
import dev.leash.personal.core.array
import dev.leash.personal.core.get
import dev.leash.personal.core.jsonObj
import dev.leash.personal.core.platform.Base64Codec
import dev.leash.personal.core.platform.PlatformCalendar
import dev.leash.personal.core.platform.padTwoDigits
import dev.leash.personal.core.platform.platformLanguageCode
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.ProtocolError
import dev.leash.personal.core.protocol.TeamApproveParams
import dev.leash.personal.core.protocol.TeamAttachment
import dev.leash.personal.core.protocol.TeamHandOverParams
import dev.leash.personal.core.protocol.TeamImage
import dev.leash.personal.core.protocol.TeamScheduleIdParams
import dev.leash.personal.core.protocol.TeamScheduleParams
import dev.leash.personal.core.protocol.TeamSendParams
import dev.leash.personal.core.protocol.TeamSettingsParams
import dev.leash.personal.core.protocol.TeamStartParams
import dev.leash.personal.core.protocol.TeamThreadParams
import dev.leash.personal.core.protocol.TeamThreadResult
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.core.string
import dev.leash.personal.core.team.SampleTeam.editThread
import dev.leash.personal.core.upload
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement

/**
 * Team board controller: resolves live bridge board vs scripted sample playback, manages custom roles,
 * and dispatches all Team RPC actions. Mirrors `ios/Leash/Core/Team/TeamModel.swift`.
 */
class TeamController(
    val model: AppModel,
    private val isChinese: () -> Boolean = { platformLanguageCode() == "zh" },
) {
    private val _sample = MutableStateFlow(SampleTeam.board())
    val sampleState: StateFlow<TeamBoard> = _sample

    private var scriptJob: Job? = null
    private var viewers = 0
    private var nextStep = 0
    private val sampleFolders = mutableSetOf<String>()
    private val sampleUndo = mutableMapOf<String, TeamThread>()

    private fun isZh(): Boolean = isChinese()

    fun isSample(state: AppState = model.state.value): Boolean =
        state.teamSampleBoard || !state.teamSupported

    fun board(state: AppState = model.state.value, sample: TeamBoard = _sample.value): TeamBoard {
        if (isSample(state)) return sample.copy(done = sample.threads.filter { it.merged })
        return TeamModelParsing.parseLiveBoard(state.teamBoard, state, isZh())
    }
    fun role(member: TeamMember, state: AppState = model.state.value): String {
        val custom = state.teamCustomRoles[member.id]?.trim()
        return if (!custom.isNullOrEmpty()) custom else member.role
    }

    fun setRole(text: String, agentId: String) = model.setTeamCustomRole(agentId, text)

    fun appeared() {
        viewers += 1
        if (viewers == 1) playSampleIfNeeded()
    }

    fun disappeared() {
        viewers = (viewers - 1).coerceAtLeast(0)
        if (viewers == 0) {
            scriptJob?.cancel()
            scriptJob = null
        }
    }

    fun replaySample() {
        scriptJob?.cancel()
        scriptJob = null
        _sample.value = SampleTeam.board()
        nextStep = 0
        sampleFolders.clear()
        sampleUndo.clear()
        if (viewers > 0) playSampleIfNeeded()
    }

    private fun playSampleIfNeeded() {
        if (!isSample() || scriptJob != null || nextStep >= SampleTeam.steps.size) return
        scriptJob = model.scope.launch {
            while (nextStep < SampleTeam.steps.size) {
                val step = SampleTeam.steps[nextStep]
                delay((step.afterSeconds * 1000.0).toLong())
                val now = Clock.now()
                _sample.update { step.apply(it, now).copy(updatedAtMs = now) }
                nextStep += 1
            }
            scriptJob = null
        }
    }

    suspend fun refreshBoard() {
        val st = model.state.value
        if (!st.teamSupported || !st.isConnected) return
        val res = runCatching { model.teamCall("team/board") }.getOrNull() ?: return
        model.applyTeamBoard(res)
    }

    // MARK: Actions

    suspend fun handOver(
        id: String,
        to: String,
        question: String,
        folder: String? = null,
        fresh: Boolean = false,
        images: List<ByteArray> = emptyList(),
        attachments: List<JsonElement> = emptyList(),
    ) {
        val q = question.trim()
        if (isSample()) { sampleHandOver(id, to, q, folder, fresh); return }
        val params = TeamHandOverParams(
            threadId = id, to = to, question = q, cwd = folder?.ifEmpty { null }, fresh = if (fresh) true else null,
            images = teamImages(images), attachments = teamAttachments(attachments),
        )
        model.teamChange("team/handOver", params.toProtocolJson())
    }

    suspend fun send(
        text: String,
        images: List<ByteArray> = emptyList(),
        attachments: List<JsonElement> = emptyList(),
        threadId: String,
    ) {
        val t = text.trim()
        if (t.isEmpty() && images.isEmpty() && attachments.isEmpty()) return
        if (isSample()) {
            val holder = _sample.value.threads.firstOrNull { it.id == threadId }?.holder ?: return
            _sample.update { SampleTeam.applySend(it, threadId, t, attachments.mapNotNull { b -> FileRef.fromBlock(b) }, images.size, Clock.now()) }
            sampleReply(threadId, holder, "收到，按你说的改。", 2_000L)
            return
        }
        val params = TeamSendParams(threadId = threadId, text = t, images = teamImages(images), attachments = teamAttachments(attachments))
        model.teamChange("team/send", params.toProtocolJson())
    }

    suspend fun start(
        agent: String,
        folder: String?,
        title: String? = null,
        text: String,
        sessionId: String? = null,
    ): String? {
        val name = title?.trim().orEmpty()
        if (isSample()) {
            val conv = sessionId?.let { s -> model.state.value.sessions.firstOrNull { it.id == s }?.displayTitle }
            return sampleStart(agent, text, name.ifEmpty { conv })
        }
        val params = TeamStartParams(agent = agent, text = text, title = name.ifEmpty { null }, cwd = folder?.ifEmpty { null }, sessionId = sessionId)
        val res = model.teamChange("team/start", params.toProtocolJson())
        return decodeProtocol<TeamThreadResult>(res, "team/start result")?.thread?.id
    }

    suspend fun promoteAndHandOver(sessionId: String, fromAgent: String, to: String, question: String, folder: String? = null): String {
        val tid = board().threadForSession(sessionId)?.id
            ?: start(agent = fromAgent, folder = null, text = "", sessionId = sessionId)
            ?: throw BridgeError(-1, if (isZh()) "无法从该对话创建线程。" else "Couldn't start a thread from this conversation.")
        handOver(tid, to = to, question = question, folder = folder)
        return tid
    }

    suspend fun uploadForTeam(file: PendingFile, agent: String, sessionId: String): JsonElement {
        if (isSample()) return jsonObj("type" to "resource_link", "uri" to "file:///sample/${file.name}", "name" to file.name)
        val st = model.existingStore(sessionId) ?: ChatStore(sessionId).apply { this.agent = agent }
        return model.upload(file, st)
    }

    // MARK: Schedules & Settings

    suspend fun saveSchedule(draft: TeamSchedule) {
        if (isSample()) { _sample.update { SampleTeam.applySaveSchedule(it, draft) }; return }
        // every day is all seven weekdays (no days changes nothing)
        val params = TeamScheduleParams(
            id = draft.id.ifEmpty { null }, agent = draft.agent, text = draft.text,
            time = "${padTwoDigits(draft.hour)}:${padTwoDigits(draft.minute)}",
            days = (draft.days ?: (0..6).toList()).map { it.toLong() }, cwd = draft.folder, title = draft.title, enabled = draft.enabled,
        )
        model.teamChange("team/schedule", params.toProtocolJson())
    }

    suspend fun setScheduleEnabled(id: String, enabled: Boolean) {
        if (isSample()) {
            _sample.update { b ->
                b.copy(schedules = b.schedules.map { s ->
                    if (s.id != id) s else s.copy(enabled = enabled, nextMs = if (enabled) TeamSchedule.firstRunMs(s.hour, s.minute, s.days) else null)
                })
            }
            return
        }
        model.teamChange("team/schedule", TeamScheduleParams(id = id, enabled = enabled).toProtocolJson())
    }

    suspend fun deleteSchedule(id: String) {
        if (isSample()) { _sample.update { b -> b.copy(schedules = b.schedules.filterNot { it.id == id }) }; return }
        model.teamChange("team/unschedule", TeamScheduleIdParams(id).toProtocolJson())
    }

    suspend fun runSchedule(id: String) {
        if (isSample()) {
            val s = _sample.value.schedules.firstOrNull { it.id == id } ?: return
            val day = PlatformCalendar.shortDate(Clock.now())
            sampleStart(s.agent, s.text, "${s.title} · $day", scheduled = true)
            return
        }
        model.teamChange("team/runSchedule", TeamScheduleIdParams(id).toProtocolJson())
    }

    suspend fun approve(id: String, to: String? = null, folder: String? = null) {
        if (isSample()) return
        model.teamCall("team/approve", TeamApproveParams(threadId = id, to = to, cwd = folder?.ifEmpty { null }).toProtocolJson())
    }

    suspend fun decline(id: String) {
        if (isSample()) return
        model.teamCall("team/decline", TeamThreadParams(id).toProtocolJson())
    }

    suspend fun setAutoLimit(limit: Int) {
        if (isSample()) { _sample.update { it.copy(autoLimit = limit) }; return }
        model.teamChange("team/settings", TeamSettingsParams(autoLimit = limit.toLong()).toProtocolJson())
    }

    suspend fun setStanding(changes: Map<String, String>) {
        if (isSample() || changes.isEmpty()) return
        model.teamChange("team/settings", TeamSettingsParams(standing = HashMap(changes)).toProtocolJson())
    }

    suspend fun cancelHandOver(id: String) {
        if (isSample()) { sampleCancel(id); return }
        model.teamChange("team/cancelHandOver", TeamThreadParams(id).toProtocolJson())
    }

    suspend fun markDone(id: String) {
        if (isSample()) {
            _sample.update { b -> b.editThread(id) { it.copy(merged = true) }.copy(doneToday = b.doneToday + 1, updatedAtMs = Clock.now()) }
            return
        }
        model.teamChange("team/done", TeamThreadParams(id).toProtocolJson())
    }

    suspend fun reopen(id: String) {
        if (isSample()) {
            _sample.update { b -> b.editThread(id) { it.copy(merged = false) }.copy(doneToday = (b.doneToday - 1).coerceAtLeast(0), updatedAtMs = Clock.now()) }
            return
        }
        model.teamChange("team/reopen", TeamThreadParams(id).toProtocolJson())
    }

    fun answerPrompt(promptId: String, allow: Boolean) {
        if (isSample()) { _sample.update { SampleTeam.applyAnswer(it, promptId, allow, isZh(), Clock.now()) }; return }
        val p = model.state.value.pending[promptId] ?: return
        val options = p.params["options"].array.orEmpty()
        val kinds = if (allow) listOf("allow_once", "allow_always") else listOf("reject_once", "reject_always")
        val pick = kinds.firstNotNullOfOrNull { k -> options.firstOrNull { it["kind"].string == k } }
        model.answerPermission(p, optionId = pick?.get("optionId").string, kind = pick?.get("kind").string ?: "")
    }

    // MARK: Async Sample Helpers

    private fun sampleHandOver(id: String, to: String, question: String, folder: String?, fresh: Boolean) {
        val current = _sample.value
        val t = current.threads.firstOrNull { it.id == id } ?: return
        if ((t.holder == to && !fresh) || t.handoff != null) return
        val source = t.holder
        if (to in SampleTeam.remote && to !in t.participants && to !in sampleFolders) {
            if (folder.isNullOrBlank()) {
                val msg = if (isZh()) "${current.name(to)} 运行在另一台电脑上：请填写该项目在对方电脑上的目录"
                else "${current.name(to)} works on another computer: say which folder there has this project"
                throw BridgeError(TEAM_NEEDS_FOLDER_CODE, msg)
            }
            sampleFolders += to
        }
        sampleUndo[id] = t
        val now = Clock.now()
        val kind = if (fresh && source == to) TeamEntry.Kind.Restart(to, question) else TeamEntry.Kind.Handoff(source, to, question)
        val pickingUp = if (isZh()) "正在接手" else "Picking up"

        _sample.update { b ->
            val nextStates = b.states.toMutableMap()
            val updated = b.editThread(id) { th ->
                val participants = if (to in th.participants) th.participants else th.participants + to
                if (source != null) {
                    val home = th.borrowedFrom ?: source
                    nextStates[source] = TeamPresence.Working
                    if (nextStates[to] != TeamPresence.Working) nextStates[to] = TeamPresence.Idle
                    th.copy(
                        entries = th.entries + SampleTeam.newEntry(kind, now),
                        participants = participants, holder = to, from = source, heldSinceMs = now, ask = null,
                        borrowedFrom = if (to == home) null else home, handoff = TeamHandoff.Writing(source, question),
                    )
                } else {
                    nextStates[to] = TeamPresence.Working
                    th.copy(
                        entries = th.entries + SampleTeam.newEntry(kind, now),
                        participants = participants, holder = to, from = null, heldSinceMs = now, ask = null,
                        step = question.ifEmpty { pickingUp },
                    )
                }
            }
            updated.copy(states = nextStates, updatedAtMs = now)
        }
        if (source == null) return
        model.scope.launch {
            delay(3_500L)
            val snap = _sample.value
            val cur = snap.threads.firstOrNull { it.id == id } ?: return@launch
            val writing = cur.handoff as? TeamHandoff.Writing ?: return@launch
            val doneAt = Clock.now()
            val noteText = SampleTeam.handoffNote(cur, writing.from, writing.question, snap)
            _sample.update { b ->
                val next = b.editThread(id) { th ->
                    th.copy(
                        handoff = null,
                        entries = th.entries + SampleTeam.newEntry(TeamEntry.Kind.Agent(writing.from, noteText, null, note = true), doneAt),
                        step = writing.question.ifEmpty { pickingUp },
                    )
                }
                val fromState = if (next.lane(writing.from, doneAt).isEmpty()) TeamPresence.Idle else TeamPresence.Working
                next.copy(states = next.states + (to to TeamPresence.Working) + (writing.from to fromState), updatedAtMs = doneAt)
            }
            sampleUndo.remove(id)
            sampleReply(id, to, "看完了交接文档，接着做。" + if (writing.question.isEmpty()) "" else "先看你说的：${writing.question}", 2_500L)
        }
    }

    private fun sampleCancel(id: String) {
        val cur = _sample.value.threads.firstOrNull { it.id == id } ?: return
        if (cur.handoff == null) return
        val back = sampleUndo.remove(id) ?: return
        val msg = if (isZh()) "你停止了交接。" else "You stopped the hand-over."
        val now = Clock.now()
        _sample.update { b ->
            b.editThread(id) { back.copy(entries = cur.entries + SampleTeam.newEntry(TeamEntry.Kind.Problem(msg), now), error = msg) }
                .copy(updatedAtMs = now)
        }
    }

    private fun sampleStart(agent: String, text: String, conversation: String?, scheduled: Boolean = false): String {
        val words = text.trim()
        val title = conversation ?: words.lineSequence().firstOrNull()?.take(60).orEmpty()
        val now = Clock.now()
        val id = randomUuid().toString()
        val thread = TeamThread(
            id = id, title = title, holder = agent, usual = agent, step = words.take(80), heldSinceMs = now,
            participants = listOf(agent),
            entries = if (words.isNotEmpty()) listOf(SampleTeam.newEntry(TeamEntry.Kind.You(words), now)) else emptyList(),
            running = true, scheduled = scheduled,
        )
        _sample.update { b -> b.copy(threads = b.threads + thread, states = b.states + (agent to TeamPresence.Working), updatedAtMs = now) }
        sampleReply(id, agent, "好的，开始做了。", 2_000L)
        return id
    }

    private fun sampleReply(id: String, agent: String, text: String, afterMs: Long) {
        model.scope.launch {
            delay(afterMs)
            val now = Clock.now()
            val work = if (isZh()) "工作了 1分钟" else "Worked 1m"
            _sample.update { b ->
                val cur = b.threads.firstOrNull { it.id == id } ?: return@update b
                if (cur.holder != agent || cur.handoff != null) return@update b
                b.editThread(id) { th ->
                    th.copy(entries = th.entries + SampleTeam.newEntry(TeamEntry.Kind.Agent(agent, text, work, note = false), now), step = text)
                }.copy(updatedAtMs = now)
            }
        }
    }
}

/** Pictures (JPEG) going with words to a Team thread or a project's task. */
internal fun teamImages(images: List<ByteArray>): List<TeamImage>? =
    images.takeIf { it.isNotEmpty() }?.map { TeamImage(mimeType = "image/jpeg", data = Base64Codec.encode(it)) }

/** The resource links [AppModel.upload] gave back, as the bridge reads them. */
internal fun teamAttachments(blocks: List<JsonElement>): List<TeamAttachment>? =
    blocks.takeIf { it.isNotEmpty() }?.map { decodeProtocol<TeamAttachment>(it, "attachment") ?: throw ProtocolError("attachment", IllegalArgumentException("null")) }
