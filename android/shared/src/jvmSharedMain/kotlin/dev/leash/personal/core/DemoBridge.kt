package dev.leash.personal.core

import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.FileData
import dev.leash.personal.core.protocol.FileText
import dev.leash.personal.core.protocol.FileChunk
import dev.leash.personal.core.protocol.UploadResult
import dev.leash.personal.core.protocol.ShellParams
import dev.leash.personal.core.protocol.ShellPush
import dev.leash.personal.core.protocol.ShellResult
import dev.leash.personal.core.protocol.BtwAnswer
import dev.leash.personal.core.protocol.AgentState
import dev.leash.personal.core.protocol.AttachParams
import dev.leash.personal.core.protocol.AttachResult
import dev.leash.personal.core.protocol.AgentSummary
import dev.leash.personal.core.protocol.AgentUpdate
import dev.leash.personal.core.protocol.AgentUpdatePush
import dev.leash.personal.core.protocol.AgentUpdateResult
import dev.leash.personal.core.protocol.AgentUpdateStage
import dev.leash.personal.core.protocol.AutoApproveResult
import dev.leash.personal.core.protocol.BridgeHost
import dev.leash.personal.core.protocol.BridgeInfo
import dev.leash.personal.core.protocol.CancelParams
import dev.leash.personal.core.protocol.OkResult
import dev.leash.personal.core.protocol.PromptHandling
import dev.leash.personal.core.protocol.PromptOutcome
import dev.leash.personal.core.protocol.PromptParams
import dev.leash.personal.core.protocol.PromptState
import dev.leash.personal.core.protocol.PromptStatus
import dev.leash.personal.core.protocol.QueuePush
import dev.leash.personal.core.protocol.QueuedPrompt
import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaBudgetMode
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.protocol.UsageBudgetParams
import dev.leash.personal.core.protocol.UsageBudgetResult
import dev.leash.personal.core.protocol.UsageQueryParams
import dev.leash.personal.core.protocol.RequeueResult
import dev.leash.personal.core.protocol.ResolveReason
import dev.leash.personal.core.protocol.ResolvedPush
import dev.leash.personal.core.protocol.SessionCreatedPush
import dev.leash.personal.core.protocol.SessionEntry
import dev.leash.personal.core.protocol.SessionList
import dev.leash.personal.core.protocol.TurnPush
import dev.leash.personal.core.protocol.UnqueueResult
import dev.leash.personal.core.protocol.UnsendParams
import dev.leash.personal.core.protocol.UnsendResult
import dev.leash.personal.core.protocol.UpdatePush
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.core.protocol.toProtocolJson
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

/**
 * A fake bridge behind the BridgeLink interface (Android debug builds, the desktop app's demo mode and its screenshots): answers the calls the app makes from scripted
 * conversations, streams a turn for session/prompt, and keeps a queue, permission requests and questions, so UI can be
 * checked without a reachable bridge. Nothing here touches the network.
 */
class DemoBridge(private val scope: CoroutineScope) : BridgeLink {
    override var state: LinkState = LinkState.Idle
        private set(v) { if (field != v) { field = v; onState?.invoke(v) } }
    override var onMessage: ((JsonElement) -> Unit)? = null
    override var onState: ((LinkState) -> Unit)? = null
    override var visible: Boolean = false

    private class Sess(val id: String, val agent: String, var title: String?, val updatedAt: String, val lockedBy: String? = null) {
        val events = mutableListOf<JsonElement>()
        var seq = 0
        var running = false
            set(v) { if (field != v) { field = v; startedAt = Clock.now() } }
        /** The running turn's start, which a stop names. */
        var startedAt = 0L
        var subscribed = false
        val queue = mutableListOf<QueuedPrompt>()
        var job: Job? = null
        var nextQueue = 1
        var changedOnce = false
        var model = "sonnet"
        var effort = "medium"
        var mode = "default"
    }

    /** A prompt on its way to the scripted agent: its text and the id the app gave it (none for the scripted queue's own). */
    private class Prompt(val text: String, val id: String?)

    /** What became of each prompt, by the app's id: one runs once, as with the real bridge. */
    private val sent = HashMap<String, PromptState>()
    /** Messages taken out of the queue, by their id there: `bridge/requeue` puts one in again. */
    private val takenBack = HashMap<String, String>()
    private val sessions = LinkedHashMap<String, Sess>()
    private val media = DemoMedia()
    private val pending = LinkedHashMap<String, JsonElement>()
    private val answers = HashMap<String, CompletableDeferred<JsonElement>>()
    private var generation = 0
    private var nextKey = 100
    private var nextSession = 1

    init {
        fun add(id: String, agent: String, title: String?, at: String, locked: String? = null, events: List<JsonElement> = emptyList()): Sess {
            val s = Sess(id, agent, title, at, locked)
            events.forEach { s.events += it; s.seq++ }
            sessions[id] = s
            return s
        }
        add("demo-refactor", "claude", "Refactor the parser", "2026-11-26T01:00:00Z", events = DemoScript.refactorHistory())
        add("demo-permission", "claude", "Clean up the build directory", "2026-11-26T02:00:00Z", events = DemoScript.permissionHistory()).running = true
        add("demo-queue", "agy", "Migrate the database schema", "2026-11-26T02:10:00Z", events = DemoScript.queueHistory()).also { s ->
            s.running = true
            s.queue += QueuedPrompt(id = "agy:q1", text = "Also add an index on user_id", imageCount = 0, fileCount = 0, at = Clock.now() - 60_000)
            s.queue += QueuedPrompt(id = "agy:q2", text = "Then run the tests", imageCount = 1, fileCount = 0, at = Clock.now() - 30_000)
        }
        add("demo-subagent", "claude", "Audit the build scripts", "2026-11-25T20:00:00Z", events = DemoScript.subagentHistory())
        add("demo-locked", "claude", "Open in the terminal", "2026-11-25T10:00:00Z", locked = "cli")
        // a folder with more than a handful of conversations, for the list's "Show all"
        for (n in 1..5) add("demo-old-$n", "claude", "Older conversation $n", "2026-11-2" + (5 - n) + "T09:00:00Z", events = listOf(DemoScript.user("An older question $n", "u1"), DemoScript.agent("An older answer $n.", "a1")))
        add("demo-empty", "agy", null, "2026-11-24T10:00:00Z")
        add("demo-files", "claude", "Review the attached spec", "2026-11-26T01:30:00Z", events = DemoScript.filesHistory())
        add("demo-changes", "claude", "Rename the helpers", "2026-11-26T01:40:00Z", events = DemoScript.changesHistory())
        add("demo-embed", "agy", "Chart the benchmark results", "2026-11-26T01:50:00Z", events = DemoScript.embedHistory())
        add("demo-subagent-live", "claude", "Index the repository", "2026-11-26T02:20:00Z", events = DemoScript.subagentLiveHistory()).running = true
        sessions.values.filter { it.running }.forEach { it.startedAt -= 20_000 }
        pending["claude:3"] = DemoScript.permissionRequest("claude:3", "demo-subagent-live", "claude", subagent = true)
        pending["claude:1"] = DemoScript.permissionRequest("claude:1", "demo-permission", "claude")
        pending["claude:2"] = DemoScript.questionRequest("claude:2", "demo-permission", "claude")
    }

    private fun emit(m: JsonElement) { onMessage?.invoke(m) }

    // MARK: connection

    override fun configure(host: String, port: Int, token: String) {}

    override fun connect() {
        val gen = ++generation
        state = LinkState.Connecting
        scope.launch {
            delay(150)
            if (gen != generation) return@launch
            state = LinkState.Connected
            emit(ready())
        }
    }

    override fun ensureConnected() { if (state != LinkState.Connected && state != LinkState.Connecting) connect() }

    override fun check() = ensureConnected()
    override fun networkChanged() {}   // the device's network changing means nothing here

    override fun disconnect() {
        generation++
        sessions.values.forEach { it.subscribed = false }
        state = LinkState.Idle
    }

    private fun agent(id: String, label: String, name: String, turbo: Boolean, btw: Boolean, quota: JsonElement) = AgentSummary(
        id = id, label = label, state = AgentState.Ready, name = name, imageInput = true, home = DemoScript.HOME, steering = true, turbo = turbo,
        btw = btw, phoneUse = false, fork = false, canUpdate = true, quota = decodeProtocol<QuotaInfo>(quota, "demo quota"),
    )

    private fun ready(): JsonElement {
        val info = BridgeInfo(
            bridge = BridgeHost(version = "demo", protocolVersion = 1, hostname = "demo-bridge", home = DemoScript.HOME, platform = "darwin", multiAgent = true, team = false, usage = true, boot = "demo"),
            agents = listOf(
                agent("agy", "Antigravity", "Antigravity (demo)", turbo = true, btw = false, quota = quota()),
                agent("claude", "Claude Code", "Claude Code (demo)", turbo = false, btw = true, quota = DemoScript.claudeQuota()),
            ),
            running = sessions.values.filter { it.running }.map { it.id },
            desk = false,
        )
        return push("ready", info.toProtocolJson(), "pending" to pending.values.map { JsonObject(it.jsonObject - "op") })
    }

    /** A push as the bridge sends it: `{op, ...the struct's fields}`. */
    private fun push(op: String, body: JsonElement, vararg extra: Pair<String, Any?>): JsonElement =
        JsonObject(mapOf<String, JsonElement>("op" to JsonPrimitive(op)) + body.jsonObject + jsonObj(*extra))

    private fun quota() = QuotaInfo(planTier = "demo", fetchedAt = Clock.now(), pools = listOf(
        QuotaPool(id = "gemini", label = "Gemini", countsInSummary = true, buckets = listOf(
            QuotaBucket(id = "g5", window = "5h", remainingFraction = 0.62, resetMs = Clock.now() + DemoUsage.AGY_5H_RESET_MS, baselineCapUsd = 20.0),
            QuotaBucket(id = "gw", window = "weekly", remainingFraction = 0.85, resetMs = Clock.now() + DemoUsage.AGY_WEEK_RESET_MS, baselineCapUsd = 140.0))))).toProtocolJson()

    /** The windows given a USD value by bridge/usageBudget, by key. */
    private val budgets = mutableMapOf<String, Double>()

    private fun usageBudget(params: JsonElement): JsonElement {
        val p = decodeProtocol<UsageBudgetParams>(params, "demo usageBudget params") ?: throw BridgeError(-32602, "bad usageBudget params")
        val usd = p.usd
        if (p.mode == QuotaBudgetMode.Custom && usd != null && usd > 0.0) budgets[p.key] = usd else budgets.remove(p.key)
        return UsageBudgetResult(p.key, p.mode, budgets[p.key]).toProtocolJson()
    }

    // MARK: calls

    override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
        if (state != LinkState.Connected) throw BridgeError.notConnected()
        delay(40)
        val s = params["sessionId"].string?.let { sessions[it] }
        return when (method) {
            "initialize" -> jsonObj("protocolVersion" to 1, "agentInfo" to jsonObj("name" to "demo", "version" to "0"), "agentCapabilities" to jsonObj("loadSession" to true))
            "session/list" -> SessionList(sessions.values.map { listed(it) }, failed = emptyList()).toProtocolJson()
            "bridge/attach" -> attach(s ?: throw BridgeError(-32004, "unknown session"), params)
            "bridge/media" -> media.media(params)
            "bridge/detach" -> { s?.subscribed = false; OkResult(true).toProtocolJson() }
            "session/new" -> newSession(params)
            "session/prompt" -> prompt(s ?: throw BridgeError(-32004, "attach to the session before prompting"), params)
            "session/cancel" -> {
                val turn = decodeResult<CancelParams>(params, "demo cancel params").turnStartedAt
                if (s != null && (turn == null || turn == s.startedAt)) cancel(s)
                OkResult(true).toProtocolJson()
            }
            "bridge/unsend" -> unsend(s ?: throw BridgeError(-32004, "unknown session"), decodeResult(params, "demo unsend params"))
            "session/set_config_option" -> {
                val value = params["value"].string ?: "sonnet"
                s?.let { if (params["configId"].string == "thought_level") it.effort = value else it.model = value }
                jsonObj("configOptions" to DemoScript.configOptions(s?.model ?: "sonnet", s?.effort ?: "medium"))
            }
            "session/set_mode" -> { s?.mode = params["modeId"].string ?: "default"; jsonObj() }
            "bridge/setAutoApprove" -> AutoApproveResult(params["enabled"].bool == true).toProtocolJson()
            "bridge/unqueue" -> unqueue(s ?: throw BridgeError(-32004, "unknown session"), params["id"].string)
            "bridge/requeue" -> requeue(s ?: throw BridgeError(-32004, "unknown session"), params)
            "bridge/usage" -> {
                val p = decodeProtocol<UsageQueryParams>(params, "demo usage params") ?: throw BridgeError(-32602, "bad usage params")
                DemoUsage.report(p.period, p.agent, Clock.now(), budgets).toProtocolJson()
            }
            "bridge/usageBudget" -> usageBudget(params)
            "bridge/quota" -> jsonObj("quota" to (if (params["agent"].string == "claude") DemoScript.claudeQuota() else quota()))
            "bridge/noticed", "bridge/restartAgent" -> OkResult(true).toProtocolJson()
            "bridge/updateAgent" -> {
                val id = params["agent"].string ?: "agy"
                val updating = AgentUpdate(state = AgentUpdateStage.Updating, at = System.currentTimeMillis())
                emit(push("agent_update", AgentUpdatePush(id, updating).toProtocolJson()))
                scope.launch {
                    delay(800)
                    val done = AgentUpdate(state = AgentUpdateStage.UpToDate, version = "demo", at = System.currentTimeMillis())
                    emit(push("agent_update", AgentUpdatePush(id, done).toProtocolJson()))
                }
                AgentUpdateResult(updating, alreadyUpdating = false).toProtocolJson()
            }
            "bridge/browse" -> BrowseResult(params["path"].string ?: DemoScript.HOME, DemoScript.HOME.takeIf { params["path"].string != null },
                isGit = true, dirs = listOf("workspace", "Documents"), files = listOf("notes.md")).toProtocolJson()
            "bridge/readFile" -> readFile(params)
            "bridge/readFileChunk" -> readFileChunk(params)
            "bridge/upload" -> upload(params)
            "bridge/shell" -> shell(s ?: throw BridgeError(-32004, "unknown session"), params)
            "bridge/btw" -> btw(params)
            else -> throw BridgeError(-32601, "method not allowed: " + method)
        }
    }

    override suspend fun replyConfirmed(key: String, result: JsonElement, timeoutMs: Long): JsonElement {
        delay(40)
        if (!resolve(key, result, ResolveReason.Answered)) throw BridgeError(BridgeError.ALREADY_RESOLVED, "already resolved")
        return jsonObj("ok" to true)
    }

    override fun reply(key: String, result: JsonElement) {
        if (state != LinkState.Connected) throw BridgeError.notConnected()
        resolve(key, result, ResolveReason.Answered)
    }

    private fun resolve(key: String, result: JsonElement, reason: ResolveReason): Boolean {
        val req = pending.remove(key) ?: return false
        answers.remove(key)?.complete(result)
        emit(push("resolved", ResolvedPush(key = key, sessionId = req["sessionId"].string ?: "", reason = reason).toProtocolJson(), "result" to result))
        return true
    }

    private fun listed(s: Sess) = SessionEntry(
        sessionId = s.id, agent = s.agent, cwd = DemoScript.PROJECT, title = s.title, updatedAt = s.updatedAt, running = s.running, subagents = 0,
        loaded = s.subscribed, pending = pending.values.count { it["sessionId"].string == s.id }.toLong(), lockedBy = s.lockedBy,
        stopReason = if (s.running) null else "end_turn", turnEndedAt = if (s.running) null else Clock.now() - 3_600_000, markedUnread = false,
    )

    private fun attach(s: Sess, params: JsonElement): JsonElement {
        s.lockedBy?.let { throw BridgeError.lockedElsewhere(it) }
        s.subscribed = true
        val asked = decodeResult<AttachParams>(params, "demo attach params").outbox
        val since = params["sinceSeq"].int ?: 0
        val delta = params["epoch"].string == DemoScript.EPOCH && since > 0 && since <= s.seq
        val result = AttachResult(
            sessionId = s.id, cwd = DemoScript.PROJECT, epoch = DemoScript.EPOCH, lastSeq = s.seq.toLong(), reset = !delta, running = s.running, subagents = 0,
            lastStopReason = "end_turn", turnStartedAt = if (s.running) s.startedAt else null, bytesPerToken = 4.0, title = s.title,
            autoApprove = false, phoneUse = false, extensions = emptyList(), queue = s.queue.toList(),
            outbox = asked?.map { PromptStatus(it, sent[it] ?: PromptState.Unknown) },
        )
        // ACP content rides beside the typed fields, as the bridge sends it
        return JsonObject(result.toProtocolJson().jsonObject + jsonObj(
            "events" to s.events.mapIndexed { i, u -> jsonObj("seq" to i + 1, "update" to media.strip(u)) }.filter { !delta || it["seq"].int!! > since },
            "configOptions" to DemoScript.configOptions(s.model, s.effort), "modes" to DemoScript.modes(s.mode),
            "availableCommands" to DemoScript.commands, "pending" to pending.values.filter { it["sessionId"].string == s.id }.map { JsonObject(it.jsonObject - "op") }))
    }

    private fun newSession(params: JsonElement): JsonElement {
        val id = "demo-new-" + nextSession++
        val agent = params["agent"].string ?: "agy"
        sessions[id] = Sess(id, agent, null, "2026-11-26T03:00:00Z").also { it.subscribed = true }
        emit(push("session_created", SessionCreatedPush(agentId = agent, sessionId = id, cwd = params["cwd"].string).toProtocolJson()))
        return jsonObj("sessionId" to id, "epoch" to DemoScript.EPOCH, "lastSeq" to 0, "configOptions" to DemoScript.configOptions(), "modes" to DemoScript.modes())
    }

    // MARK: files, shell, side questions

    private fun readFile(params: JsonElement): JsonElement {
        val path = params["path"].string ?: throw BridgeError(-32602, "path required")
        val entry = DemoFiles.find(path) ?: throw BridgeError(-32006, "ENOENT: no such file or directory, open '" + path + "'", problem = CallProblem(CallFailure.FileNotFound, path = path))
        val abs = DemoFiles.absolute(path)
        if (params["mode"].string == "base64") {
            if (DemoFiles.tooLargeForDownload(path) || entry.bytes.size > (params["maxBytes"].int ?: Int.MAX_VALUE)) throw BridgeError(FileLimits.FILE_TOO_LARGE, "file too large (limit 32 MB)", problem = CallProblem(CallFailure.FileTooLarge, size = entry.bytes.size.toLong(), limit = FileLimits.MAX_DOWNLOAD_BYTES.toLong()))
            return FileData(abs, entry.bytes.size.toLong(), entry.mime, entry.binary, java.util.Base64.getEncoder().encodeToString(entry.bytes)).toProtocolJson()
        }
        val n = minOf(entry.bytes.size, 512 * 1024)
        return FileText(abs, entry.bytes.size.toLong(), DemoFiles.tooLargeForDownload(path) || entry.bytes.size > n, entry.binary,
            if (entry.binary) null else String(entry.bytes, 0, n, Charsets.UTF_8)).toProtocolJson()
    }

    private fun readFileChunk(params: JsonElement): JsonElement {
        val path = params["path"].string ?: throw BridgeError(-32602, "path required")
        val entry = DemoFiles.find(path) ?: throw BridgeError(-32006, "ENOENT: no such file or directory, open '" + path + "'", problem = CallProblem(CallFailure.FileNotFound, path = path))
        val abs = DemoFiles.absolute(path)
        val offset = params["offset"].int ?: 0
        val length = (params["length"].int ?: (1024 * 1024)).coerceIn(1, 4 * 1024 * 1024)
        if (offset < 0 || offset > entry.bytes.size) throw BridgeError(-32602, "offset out of range")
        val end = minOf(entry.bytes.size, offset + length)
        val slice = entry.bytes.copyOfRange(offset, end)
        return FileChunk(
            path = abs,
            size = entry.bytes.size.toLong(),
            offset = offset.toLong(),
            bytes = slice.size.toLong(),
            eof = end >= entry.bytes.size || slice.isEmpty(),
            mimeType = entry.mime,
            binary = offset == 0 && entry.binary,
            data = java.util.Base64.getEncoder().encodeToString(slice),
        ).toProtocolJson()
    }

    /** The phone's file lands under the host's uploads folder, and can be read back from there. */
    private fun upload(params: JsonElement): JsonElement {
        val bytes = try { java.util.Base64.getDecoder().decode(params["data"].string ?: "") } catch (e: IllegalArgumentException) { throw BridgeError(-32602, "data (base64) required") }
        if (bytes.size > MAX_UPLOAD) throw BridgeError(FileLimits.FILE_TOO_LARGE, "file too large", problem = CallProblem(CallFailure.FileTooLarge, size = bytes.size.toLong(), limit = MAX_UPLOAD.toLong()))
        val name = (params["name"].string ?: "file").replace(Regex("[\\s\\[\\]]+"), "_")
        val path = DemoScript.HOME + "/.leash/uploads/" + (params["sessionId"].string ?: "misc") + "/" + name
        val mime = DemoFiles.mimeFor(name)
        DemoFiles.store(path, bytes, mime)
        return UploadResult(path, "file://" + path, name, bytes.size.toLong(), mime).toProtocolJson()
    }

    /** "!" shell mode: the command and its output go into the transcript the way Claude Code writes them. */
    private suspend fun shell(s: Sess, params: JsonElement): JsonElement {
        val p = decodeResult<ShellParams>(params, "demo shell params")
        val cmd = p.command.trim()
        if (cmd.isEmpty()) throw BridgeError(-32602, "command required")
        if (s.running) throw BridgeError(-32022, "the agent is working; run shell commands between turns")
        if (p.id in sent) throw BridgeError(BridgeError.ALREADY_SENT, "the bridge had this command before", problem = CallProblem(CallFailure.AlreadySent))
        sent[p.id] = PromptState.Done
        emit(push("shell", ShellPush(s.agent, s.id, running = true).toProtocolJson()))
        delay(700)
        val (out, err, code) = when {
            cmd == "pwd" -> Triple(DemoScript.PROJECT + "\n", "", 0)
            cmd.startsWith("ls") -> Triple("README.md\nbuild.gradle.kts\ndocs\nsrc\n", "", 0)
            cmd.startsWith("echo ") -> Triple(cmd.removePrefix("echo ").trim('"', '\'') + "\n", "", 0)
            cmd == "false" -> Triple("", "", 1)
            else -> Triple("", "demo: " + cmd.substringBefore(' ') + ": command not found\n", 127)
        }
        fun esc(t: String) = t.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        record(s, DemoScript.user("<bash-input>" + esc(cmd) + "</bash-input>", "sh-in-" + s.seq, p.id))
        record(s, DemoScript.user("<bash-stdout>" + esc(out) + "</bash-stdout><bash-stderr>" + esc(err) + "</bash-stderr>" + (if (code != 0) "<bash-exit-code>$code</bash-exit-code>" else ""), "sh-out-" + s.seq, p.id))
        emit(push("shell", ShellPush(s.agent, s.id, running = false).toProtocolJson()))
        return ShellResult(code.toLong(), timedOut = false, truncated = false, prompted = false).toProtocolJson()
    }

    /** /btw: a side answer; "long" in the question makes it taller than the card, "fail" refuses. */
    private suspend fun btw(params: JsonElement): JsonElement {
        val q = (params["question"].string ?: "").lowercase()
        delay(900)
        if ("fail" in q) throw BridgeError(-32000, "The demo can't answer that")
        val text = if ("long" in q) (1..14).joinToString("\n\n") { "**Point $it.** The parser reads its input once, tokenises it and hands the tokens to the next stage, which is why blank input has to be rejected before it starts." }
        else "It is a **scripted** side answer from the demo bridge, with `inline code` and a list:\n\n- one\n- two"
        return BtwAnswer(text, 800, "demo").toProtocolJson()
    }

    // MARK: turns

    private fun record(s: Sess, update: JsonElement) {
        s.events += update
        s.seq++
        if (s.subscribed) emit(push("update", UpdatePush(agentId = s.agent, sessionId = s.id, epoch = DemoScript.EPOCH, seq = s.seq.toLong()).toProtocolJson(), "update" to media.strip(update)))
    }

    private fun broadcastTurn(s: Sess, running: Boolean, stopReason: String? = null) =
        emit(push("turn", TurnPush(agentId = s.agent, sessionId = s.id, running = running, subagents = 0, stopReason = if (running) null else stopReason,
            startedAt = if (running) s.startedAt else null, turnEndedAt = if (running) null else Clock.now(), bytesPerToken = 4.0).toProtocolJson()))

    private fun broadcastQueue(s: Sess) = emit(push("queue", QueuePush(agentId = s.agent, sessionId = s.id, items = s.queue.toList()).toProtocolJson()))

    private fun promptText(params: JsonElement) =
        (params["prompt"].array ?: emptyList()).filter { it["type"].string == "text" }.joinToString("\n") { it["text"].string ?: "" }

    private fun takeQueue(s: Sess): List<Prompt> = s.queue.map { Prompt(it.text, it.promptId) }.also { s.queue.clear(); broadcastQueue(s) }

    /** Each prompt is echoed as its own message, with the id its app gave it. */
    private fun echo(s: Sess, items: List<Prompt>, messageId: String, extra: List<JsonElement> = emptyList()) {
        items.forEachIndexed { i, p ->
            p.id?.let { sent[it] = PromptState.Running }
            if (p.text.isNotEmpty()) record(s, DemoScript.user(p.text, messageId, p.id))
            // photos and files come with the prompt that started the turn
            if (i == items.lastIndex) extra.forEach { record(s, DemoScript.userBlock(it, messageId, p.id)) }
        }
    }

    private fun unsend(s: Sess, p: UnsendParams): JsonElement {
        val state = sent[p.id]
        if (state == null || state == PromptState.Queued) {
            sent[p.id] = PromptState.Dropped
            if (s.queue.removeAll { it.promptId == p.id }) broadcastQueue(s)
        }
        return UnsendResult(sent.getValue(p.id)).toProtocolJson()
    }

    private suspend fun prompt(s: Sess, params: JsonElement): JsonElement {
        val p = decodeResult<PromptParams>(params, "demo prompt params")
        if (p.id.isEmpty()) throw BridgeError(-32602, "id required")
        sent[p.id]?.let { return PromptHandling(PromptOutcome.AlreadySent, state = it).toProtocolJson() }
        val text = promptText(params)
        val blocks = params["prompt"].array ?: emptyList()
        // error states for UI checks: the words in the message pick what the demo answers with
        val low = text.lowercase()
        if ("locked elsewhere" in low) throw BridgeError.lockedElsewhere("cli")
        if ("changed elsewhere" in low && !s.changedOnce) { s.changedOnce = true; throw BridgeError(BridgeError.CHANGED_ELSEWHERE, "The conversation changed elsewhere") }
        if ("refuse" in low) throw BridgeError(-32000, "The demo agent refuses this message")
        if ("moved on" in low) return PromptHandling(PromptOutcome.MovedOn).toProtocolJson()
        if ("not sure" in low) return PromptHandling(PromptOutcome.AlreadySent, state = PromptState.Unsure).toProtocolJson()
        val mine = listOfNotNull(Prompt(text, p.id).takeIf { blocks.isNotEmpty() })
        if (!s.running) {
            val items = takeQueue(s) + mine
            if (items.isEmpty()) throw BridgeError(-32602, "prompt required")
            return runTurn(s, items, blocks.filter { it["type"].string != "text" })
        }
        if (params["steer"].bool == true) {
            val items = takeQueue(s) + mine
            if (items.isEmpty()) throw BridgeError(-32602, "prompt required")
            echo(s, items, "u-steer-" + s.seq)
            return PromptHandling(PromptOutcome.Steered).toProtocolJson()
        }
        if (blocks.isEmpty()) throw BridgeError(-32602, "prompt required")
        val id = s.agent + ":q" + s.nextQueue++
        s.queue += QueuedPrompt(id = id, text = text, imageCount = 0, fileCount = 0, at = Clock.now(), promptId = p.id)
        sent[p.id] = PromptState.Queued
        broadcastQueue(s)
        return PromptHandling(PromptOutcome.Queued, id).toProtocolJson()
    }

    /** One scripted turn; returns when it ends (the real bridge answers session/prompt then). */
    private suspend fun runTurn(s: Sess, prompts: List<Prompt>, extra: List<JsonElement> = emptyList()): JsonElement {
        val items = prompts.map { it.text }
        val done = CompletableDeferred<JsonElement>()
        s.running = true
        s.job = scope.launch {
            var stop = "end_turn"
            try {
                broadcastTurn(s, true)
                echo(s, prompts, "u-" + s.seq, extra)
                delay(300)
                record(s, DemoScript.thought("Let me look at "))
                delay(250)
                record(s, DemoScript.thought("what this needs."))
                delay(300)
                val rid = "t-r" + s.seq
                record(s, DemoScript.tool(rid, "Read Parser.kt", "read", "in_progress", "locations" to listOf(jsonObj("path" to DemoScript.PROJECT + "/src/Parser.kt"))))
                delay(350)
                record(s, DemoScript.toolUpdate(rid, "completed"))
                // "slow": time to leave the app before the request arrives and before the turn ends
                val slow = items.any { it.contains("slow", ignoreCase = true) }
                if (slow) delay(SLOW_MS)
                if (items.any { it.contains("questions", ignoreCase = true) }) {
                    val key = s.agent + ":" + nextKey++
                    val req = DemoScript.formRequest(key, s.id, s.agent)
                    pending[key] = req
                    val answer = CompletableDeferred<JsonElement>().also { answers[key] = it }
                    emit(req)
                    answer.await()
                }
                if (items.any { it.contains("permission", ignoreCase = true) }) {
                    val key = s.agent + ":" + nextKey++
                    val req = DemoScript.permissionRequest(key, s.id, s.agent, withDiff = items.any { it.contains("diff", ignoreCase = true) })
                    pending[key] = req
                    val answer = CompletableDeferred<JsonElement>().also { answers[key] = it }
                    emit(req)
                    val outcome = answer.await()["outcome"]
                    if (outcome["outcome"].string == "cancelled" || outcome["optionId"].string == "deny") {
                        record(s, DemoScript.agent("Okay, I skipped it.", "a-" + s.seq))
                        return@launch
                    }
                }
                if (slow) delay(SLOW_MS)
                val diff = DemoScript.diffTool
                record(s, DemoScript.tool("t-e" + s.seq, "Edit Parser.kt", "edit", "completed", "locations" to diff["locations"], "content" to diff["content"]))
                delay(300)
                val mid = "a-" + s.seq
                for (w in DemoScript.replyWords) { record(s, DemoScript.agent(w, mid)); delay(25) }
                record(s, DemoScript.stats())
            } catch (e: CancellationException) {
                stop = "cancelled"
                throw e
            } finally {
                s.running = false
                prompts.forEach { p -> p.id?.let { sent[it] = PromptState.Done } }
                if (s.title == null) s.title = items.first().take(40)
                broadcastTurn(s, false, stop)
                done.complete(jsonObj("stopReason" to stop, "usage" to jsonObj("inputTokens" to 1000, "outputTokens" to 40)))
                // anything queued during the turn goes out as the next one
                if (stop == "end_turn" && s.queue.isNotEmpty()) {
                    val next = takeQueue(s)
                    scope.launch { runTurn(s, next) }
                }
            }
        }
        return done.await()
    }

    private fun cancel(s: Sess) {
        pending.entries.filter { it.value["sessionId"].string == s.id }.map { it.key }.forEach { resolve(it, jsonObj("outcome" to jsonObj("outcome" to "cancelled")), ResolveReason.Cancelled) }
        val j = s.job
        if (j != null) j.cancel()
        else if (s.running) { s.running = false; broadcastTurn(s, false, "cancelled") }   // a scripted "already running" conversation
    }

    private fun unqueue(s: Sess, id: String?): JsonElement {
        val i = s.queue.indexOfFirst { it.id == id }
        if (i < 0) throw BridgeError(BridgeError.ALREADY_SENT, "already sent")
        val q = s.queue.removeAt(i)
        q.promptId?.let { sent[it] = PromptState.Dropped; takenBack[q.id] = it }
        broadcastQueue(s)
        // a queued message that held a photo gives it back with its text
        val photos = (0 until q.imageCount.toInt()).map { jsonObj("type" to "image", "mimeType" to "image/png", "data" to java.util.Base64.getEncoder().encodeToString(DemoFiles.png(160, 120, boxes = true))) }
        return JsonObject(UnqueueResult(q.id).toProtocolJson().jsonObject + jsonObj("prompt" to listOf(jsonObj("type" to "text", "text" to q.text)) + photos))
    }

    private fun requeue(s: Sess, params: JsonElement): JsonElement {
        val text = (params["prompt"].array ?: emptyList()).firstOrNull { it["type"].string == "text" }["text"].string ?: ""
        val id = params["id"].string ?: (s.agent + ":q" + s.nextQueue++)
        val index = minOf(params["index"].int ?: s.queue.size, s.queue.size)
        val promptId = takenBack.remove(id)?.also { sent[it] = PromptState.Queued }
        s.queue.add(index, QueuedPrompt(id = id, text = text, imageCount = 0, fileCount = 0, at = Clock.now(), promptId = promptId))
        broadcastQueue(s)
        return RequeueResult(id, index.toLong()).toProtocolJson()
    }
}

private const val SLOW_MS = 8_000L
private const val MAX_UPLOAD = 25 * 1024 * 1024
