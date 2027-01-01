package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.protocol.UndoPreview
import dev.leash.personal.core.protocol.UndoResult
import dev.leash.personal.core.protocol.MediaParams
import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.protocol.AgentParams
import dev.leash.personal.core.protocol.AgentUpdate
import dev.leash.personal.core.protocol.AgentUpdateFailure
import dev.leash.personal.core.protocol.AgentUpdateResult
import dev.leash.personal.core.protocol.AgentUpdateStage
import dev.leash.personal.core.protocol.DetachParams
import dev.leash.personal.core.protocol.NoticedParams
import dev.leash.personal.core.protocol.ReadParams
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.toProtocolJson
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/**
 * The app-scoped model (ported from ios Core/App/): connection, conversations list, pending requests,
 * one [ChatStore] per conversation. Owned by the Application so the UI and foreground service share one
 * connection. [scope] must run on one thread (Main): everything here and link callbacks are confined to it.
 */
class AppModel(
    internal val scope: CoroutineScope,
    private val settings: SettingsStore,
    private val realLink: BridgeLink,
    private val demoLink: (() -> BridgeLink)? = null,
    var hooks: AppHooks = object : AppHooks {},
    val tailnet: TailnetController? = null,
    val thoughtTranslator: ThoughtTranslator = ThoughtTranslator(scope, UnsupportedThoughtTranslationBackend),
    outboxStore: OutboxStore = InMemoryOutboxStore(),
) {
    private val _state = MutableStateFlow(AppState())
    val state: StateFlow<AppState> = _state
    internal val s: AppState get() = _state.value
    internal inline fun set(f: AppState.() -> AppState) { _state.update { it.f() } }

    var link: BridgeLink = realLink
    // a desktop's attendance (deskChanged), handed to whichever link is current
    private var desk: Boolean? = null
    private var deskWhy: String? = null
        private set
    /** Desktop shell hooks for handling local workspace requests/cancellations over the bridge WebSocket. */
    var onWorkspaceRequest: ((dev.leash.personal.core.protocol.WorkspaceRequestPush) -> Unit)? = null
    var onWorkspaceCancel: ((dev.leash.personal.core.protocol.WorkspaceCancelPush) -> Unit)? = null
    var onBridgeReadyForWorkspace: (() -> Unit)? = null

    fun sendWorkspaceAnnounce(frame: dev.leash.personal.core.protocol.WorkspaceAnnounceFrame) {
        val obj = frame.toProtocolJson() as? JsonObject ?: return
        runCatching { link.send(JsonObject(obj + ("op" to kotlinx.serialization.json.JsonPrimitive("workspace_announce")))) }
    }

    fun sendWorkspaceResponse(frame: dev.leash.personal.core.protocol.WorkspaceResponseFrame) {
        val obj = frame.toProtocolJson() as? JsonObject ?: return
        runCatching { link.send(JsonObject(obj + ("op" to kotlinx.serialization.json.JsonPrimitive("workspace_response")))) }
    }

    val demoAvailable: Boolean get() = demoLink != null

    val images = ImageDownloads(scope, { ref, sessionId, agent, offset ->
        link.call("bridge/media", MediaParams(sessionId, ref, offset.toLong(), agent).toProtocolJson(), ImageDownloads.CHUNK_TIMEOUT_MS)
    })
    private val _attachGeneration = MutableStateFlow(0)
    val attachGeneration: StateFlow<Int> = _attachGeneration
    internal fun bumpAttachGeneration() { _attachGeneration.value++ }

    internal val stores = mutableMapOf<String, ChatStore>()
    var visibleSessionId: String? = null
    var sceneActive = false
        private set
    internal val turnStarts = mutableMapOf<String, Long>()
    /** Sessions the user wrote into directly on this device (so a task conversation behaves like an ordinary one). */
    internal val userPromptedSessions = mutableSetOf<String>()
    internal var projectAlertState = ProjectAlertPolicy.AlertState()
    /** Live project thread animation hooks (never fired on initial load, reconnect, refresh, or history). */
    var onLiveBoardTasksAdded: ((projectId: String, taskIds: List<String>, project: dev.leash.personal.core.protocol.Project) -> Unit)? = null
    var onLiveProjectEvents: ((sessionId: String, messageId: dev.leash.personal.core.platform.PlatformUuid, events: List<dev.leash.personal.core.protocol.ProjectEvent>) -> Unit)? = null
    fun turnStartedAtMs(sessionId: String): Long? = turnStarts[sessionId]
    internal var listVersion = 0
    var queueUndoWindowMs = 4_000L
    private val persistLock = Mutex()
    internal var quotaRefreshedAtMs: Long? = null
    val maxSideQuestions = 3
    private val watchers = mutableMapOf<String, Int>()
    /** Conversations that were left, the latest last ([forgetOldTranscripts]). */
    private val left = linkedSetOf<String>()
    internal fun isWatched(sessionId: String) = (watchers[sessionId] ?: 0) > 0

    private val realOutbox = Outbox(scope, outboxStore)
    /** What the user sent and the bridge has not confirmed; the demo bridge has one of its own. */
    internal var outbox = realOutbox
        private set
    internal var outboxTimer: kotlinx.coroutines.Job? = null
    /** Conversations attached only for what the outbox still has to do in them. */
    internal val outboxVisits = mutableSetOf<String>()
    /** Of transcripts, on this network. */
    internal val pageSize = PageSize()
    /** Discarded messages the bridge is being told of. */
    internal val unsending = mutableSetOf<String>()

    internal val bufferedChunks = mutableMapOf<String, MutableList<Pair<Int, JsonElement>>>()
    internal var chunkFlushJob: kotlinx.coroutines.Job? = null

    // MARK: lifecycle and settings

    fun start() {
        tailnet?.start()
        scope.launch {
            val st = settings.load()
            tailnet?.awaitLoaded()
            realOutbox.load()
            val demo = st.useDemo && demoLink != null
            val configured = demo || (st.host.isNotEmpty() && st.token.isNotEmpty())
            val needsGate = tailnet != null && tailnet.enabled && configured && !demo &&
                tailnet.state.value.status !is TailnetStatus.Connected
            set {
                copy(
                    settingsLoaded = true, host = st.host, port = st.port, token = st.token, bridgeName = st.bridgeName, useDemo = demo,
                    drafts = st.drafts, turboConfirmed = st.turboConfirmed, bypassConfirmed = st.bypassConfirmed,
                    keepAlive = st.keepAlive, notificationsAsked = st.notificationsAsked,
                    hapticsEnabled = st.hapticsEnabled, ignitionEnabled = st.ignitionEnabled,
                    translateThoughts = st.translateThoughts,
                    translateTargetLang = st.translateTargetLang, lastNewAgent = st.lastNewAgent,
                    agentFilter = st.agentFilter, expandedFolders = st.expandedFolders,
                    teamTabs = st.teamTabs, showThreadSessions = st.showThreadSessions,
                    teamSampleBoard = st.teamSampleBoard, teamCustomRoles = st.teamCustomRoles,
                    voiceApiKey = st.voiceApiKey, voiceMode = st.voiceMode,
                    voiceLocale = st.voiceLocale, voiceCustomVocabulary = st.voiceCustomVocabulary,
                    tailnetGateDismissed = !needsGate,
                )
            }
            thoughtTranslator.configure(st.translateThoughts, st.translateTargetLang)
            select(s.useDemo)
            if (s.isConfigured) reconfigure() else tailnet?.warmUp()
        }
    }

    private fun resetLive() {
        chunkFlushJob?.cancel(); chunkFlushJob = null; bufferedChunks.clear()
        stores.clear(); turnStarts.clear(); watchers.clear(); left.clear(); quotaRefreshedAtMs = null
        outbox.linkDown(); outboxVisits.clear(); outboxTimer?.cancel()
        hooks.reset()
        set {
            copy(
                linkPath = null, linkLatencyMs = null,
                agentState = "unknown", agentError = null, agentName = null, bridgeHome = null, bridgeHostname = null, bridgePlatform = null,
                deskAttended = false, imageInput = false, sessions = emptyList(), sessionsLoading = false, sessionsError = null,
                pending = emptyMap(), running = emptySet(), lastAttention = null, agents = emptyList(), quotas = emptyMap(), quotaErrors = emptyMap(),
                usageSupported = false, usageReports = emptyMap(), usageLoading = false, usageError = null, quotaBudgetDrafts = emptyMap(),
                teamSupported = false, teamBoard = null, teamBoardError = null,
                workspacePeers = emptyList(),
                openRequest = null,
            )
        }
    }

    internal fun persist() {
        scope.launch {
            persistLock.withLock {
                val x = s
                settings.save(
                    Settings(
                        host = x.host, port = x.port, token = x.token, bridgeName = x.bridgeName, useDemo = x.useDemo,
                        drafts = x.drafts, turboConfirmed = x.turboConfirmed, bypassConfirmed = x.bypassConfirmed,
                        keepAlive = x.keepAlive, notificationsAsked = x.notificationsAsked,
                        hapticsEnabled = x.hapticsEnabled, ignitionEnabled = x.ignitionEnabled,
                        translateThoughts = x.translateThoughts,
                        translateTargetLang = x.translateTargetLang, lastNewAgent = x.lastNewAgent,
                        agentFilter = x.agentFilter, expandedFolders = x.expandedFolders,
                        teamTabs = x.teamTabs, showThreadSessions = x.showThreadSessions,
                        teamSampleBoard = x.teamSampleBoard, teamCustomRoles = x.teamCustomRoles,
                        voiceApiKey = x.voiceApiKey, voiceMode = x.voiceMode,
                        voiceLocale = x.voiceLocale, voiceCustomVocabulary = x.voiceCustomVocabulary,
                    ),
                )
            }
        }
    }

    private fun select(demo: Boolean) {
        val next = if (demo) demoLink?.invoke() ?: realLink else realLink
        if (next !== link) {
            link.onMessage = null; link.onState = null; link.onLatency = null
            link.disconnect()
            link = next
        }
        outbox = if (link === realLink) realOutbox else Outbox(scope)
        link.onState = { st ->
            if (st is LinkState.Failed && s.connection != st) hooks.haptic(Haptic.Error)
            val wentDown = s.isConnected && st != LinkState.Connected
            set {
                if (st == LinkState.Connected) copy(connection = st)
                else copy(connection = st, linkPath = null, linkLatencyMs = null)
            }
            if (wentDown) outboxLinkDown()
        }
        link.onLatency = { ms ->
            if (s.linkLatencyMs != ms) set { copy(linkLatencyMs = ms) }
        }
        link.onMessage = { m -> handleMessage(m) }
        link.agentLabel = { id -> s.agentLabel(id) }
        link.visible = sceneActive
        link.desk = desk
        link.deskWhy = deskWhy
    }

    fun reconfigure() {
        val t = tailnet
        if (t != null) {
            t.configChanged()
            link.route = { host, port -> t.proxyPort(host, port) }
        }
        link.configure(s.host, s.port, s.token)
        if (s.isConfigured) link.connect() else t?.warmUp()
    }

    fun setUseDemo(on: Boolean) {
        if (demoLink == null || on == s.useDemo) return
        link.disconnect()
        resetLive()
        set { copy(useDemo = on, connection = LinkState.Idle, tailnetGateDismissed = if (on) true else tailnetGateDismissed) }
        persist()
        select(on)
        if (s.isConfigured) reconfigure()
    }

    fun setConnection(host: String, port: Int, token: String, name: String? = null) {
        val h = host.trim()
        link.disconnect()
        resetLive()
        set { copy(host = h, port = port, token = token.trim(), bridgeName = name?.trim()?.takeIf { it.isNotEmpty() } ?: h, useDemo = false, connection = LinkState.Idle) }
        persist()
        select(false)
        reconfigure()
    }

    // MARK: built-in Tailscale & pairing

    fun dismissTailnetGate() { if (!s.tailnetGateDismissed) set { copy(tailnetGateDismissed = true) } }
    fun retryTailnet() { tailnet?.stop(); reconfigure() }
    fun setTailnetEnabled(on: Boolean) { val t = tailnet ?: return; if (!on) dismissTailnetGate(); scope.launch { t.setEnabled(on); reconfigure() } }
    fun saveTailnet(authKey: String, controlUrl: String) { val t = tailnet ?: return; scope.launch { t.saveConfig(authKey, controlUrl); reconfigure() } }
    fun tailnetLogout() { val t = tailnet ?: return; dismissTailnetGate(); scope.launch { t.logout(); reconfigure() } }
    fun pair(info: PairingInfo) = setConnection(info.host, info.port, info.token, info.name)

    fun unpair() {
        link.disconnect()
        tailnet?.stop()
        dismissTailnetGate()
        resetLive()
        set { copy(host = "", token = "", bridgeName = "", port = LeashLink.DEFAULT_PORT, useDemo = false, connection = LinkState.Idle) }
        persist()
        select(false)
    }

    fun open(l: LeashLink) {
        when (l) {
            is LeashLink.Pair -> pair(l.info)
            is LeashLink.Session -> {
                val st = store(l.id)
                if (l.agent != null && knownAgent(l.id) == null) st.agent = l.agent
                set { copy(openRequest = OpenRequest(sessionId = l.id)) }
            }
            is LeashLink.Thread -> set { copy(openRequest = OpenRequest(threadId = l.id)) }
            is LeashLink.Project -> set { copy(openRequest = OpenRequest(projectId = l.id, taskId = l.taskId)) }
            LeashLink.Open -> {}
        }
    }

    internal fun turnStartedHere(sessionId: String) {
        hooks.turnStarted(sessionId)
        if (!s.notificationsAsked && hooks.askNotificationPermission()) { set { copy(notificationsAsked = true) }; persist() }
    }

    fun openHandled(request: OpenRequest) { if (s.openRequest == request) set { copy(openRequest = null) } }

    /**
     * A desktop app: someone is at it and can see Leash or its alerts ([attended]), else [why] not (for the bridge's log).
     * Sent with the presence, so the bridge alerts here and holds the phones back (ios AppModel+Mac refreshActivity).
     */
    fun deskChanged(attended: Boolean, why: String?) {
        desk = attended
        deskWhy = why
        link.desk = attended
        link.deskWhy = why
        if (s.localDeskAttended != attended) set { copy(localDeskAttended = attended) }
    }

    fun sceneChanged(active: Boolean) {
        sceneActive = active
        link.visible = active
        if (active) {
            foreground()
            visibleSessionId?.let { sid -> if (s.openRequest == null) markSeen(sid) }
        }
    }

    /** A desktop app's windows: a Leash window is in front ([activityChanged]). */
    private var appInFront = false

    /**
     * A desktop app (ios AppModel+Mac refreshActivity), where Android's one [sceneChanged] is two things: [appActive] a Leash
     * window is in front, [inView] its chat is on screen and someone is at the PC to see it (what [sceneActive] means). Only
     * the app coming forward reconnects and refreshes ([foreground]); someone back at an unlocked PC only makes the open chat
     * count as seen.
     */
    fun activityChanged(appActive: Boolean, inView: Boolean) {
        val cameForward = appActive && !appInFront
        val couldSee = sceneActive
        appInFront = appActive
        sceneActive = inView
        link.visible = inView
        if (cameForward) foreground()
        if (inView && !couldSee) visibleSessionId?.let { sid -> if (s.openRequest == null) markSeen(sid) }
    }

    fun setKeepAlive(on: Boolean) { if (on != s.keepAlive) { set { copy(keepAlive = on) }; persist() } }
    fun setHapticsEnabled(on: Boolean) { if (on != s.hapticsEnabled) { set { copy(hapticsEnabled = on) }; persist() } }
    fun setIgnitionEnabled(on: Boolean) { if (on != s.ignitionEnabled) { set { copy(ignitionEnabled = on) }; persist() } }
    fun setTranslateThoughts(on: Boolean) {
        if (on != s.translateThoughts) {
            set { copy(translateThoughts = on) }
            persist()
        }
        thoughtTranslator.setEnabled(on)
    }
    fun setTranslateTargetLang(lang: String) {
        val resolved = ThoughtTranslatorText.resolveTargetLanguage(lang)
        if (resolved != s.translateTargetLang) {
            set { copy(translateTargetLang = resolved) }
            persist()
        }
        thoughtTranslator.setTargetLanguage(resolved)
    }
    fun setLastNewAgent(agentId: String) { if (agentId != s.lastNewAgent) { set { copy(lastNewAgent = agentId) }; persist() } }
    fun setAgentFilter(filter: String) { if (filter != s.agentFilter) { set { copy(agentFilter = filter) }; persist() } }
    fun setExpandedFolders(raw: String?) { if (raw != s.expandedFolders) { set { copy(expandedFolders = raw) }; persist() } }
    fun setTeamTabs(on: Boolean) { if (on != s.teamTabs) { set { copy(teamTabs = on) }; persist() } }
    fun setShowThreadSessions(on: Boolean) { if (on != s.showThreadSessions) { set { copy(showThreadSessions = on) }; persist() } }
    fun setTeamSampleBoard(on: Boolean) { if (on != s.teamSampleBoard) { set { copy(teamSampleBoard = on) }; persist() } }
    fun setTeamCustomRole(agentId: String, role: String) {
        val trimmed = role.trim()
        val next = if (trimmed.isEmpty()) s.teamCustomRoles - agentId else s.teamCustomRoles + (agentId to trimmed)
        if (next != s.teamCustomRoles) { set { copy(teamCustomRoles = next) }; persist() }
    }
    fun setVoiceApiKey(key: String) { if (key != s.voiceApiKey) { set { copy(voiceApiKey = key) }; persist() } }
    fun setVoiceMode(mode: String) { if (mode != s.voiceMode) { set { copy(voiceMode = mode) }; persist() } }
    fun setVoiceLocale(locale: String) { if (locale != s.voiceLocale) { set { copy(voiceLocale = locale) }; persist() } }
    fun setVoiceCustomVocabulary(raw: String) { if (raw != s.voiceCustomVocabulary) { set { copy(voiceCustomVocabulary = raw) }; persist() } }

    /** A Team call with its params (core/protocol's Team*Params); the board that follows comes as {op: "team"}. */
    suspend fun teamCall(method: String, params: JsonElement = JsonObject(emptyMap())): JsonElement =
        link.call(method, params, 30_000)

    /** [teamCall] for one that changes something: done once, also when the connection goes before its answer. */
    suspend fun teamChange(method: String, params: JsonElement): JsonElement = link.callOnce(method, params, 30_000)

    fun networkChanged() {
        pageSize.reset()
        if (s.isConfigured) link.networkChanged()
    }

    fun releaseConnection() {
        if (sceneActive || link.state == LinkState.Idle) return
        link.disconnect()
        tailnet?.stop()
        set { copy(connection = LinkState.Idle) }
    }

    suspend fun awaitSettings() { _state.first { it.settingsLoaded } }

    fun foreground() {
        if (!s.isConfigured) { if (s.settingsLoaded) tailnet?.warmUp(); return }
        link.check()
        expireOutbox()
        if (s.isConnected) {
            scope.launch { refreshSessions() }
            scope.launch { refreshQuota() }
        }
    }

    // MARK: quota, usage & files

    suspend fun refreshQuota(force: Boolean = false) = refreshQuotaImpl(force)
    suspend fun refreshQuotaIfStale(olderThanMs: Long = 120_000L) {
        val last = quotaRefreshedAtMs
        if (last == null || Clock.now() - last >= olderThanMs) refreshQuota(force = false)
    }
    suspend fun refreshQuota(agent: String, force: Boolean = false) = refreshQuotaForAgentImpl(agent, force)
    suspend fun refreshUsage(period: UsagePeriod, agent: String? = null): UsageReport? = refreshUsageImpl(period, agent)
    fun previewQuotaBudget(key: String, adjustment: QuotaBudgetAdjustment) { set { copy(quotaBudgetDrafts = quotaBudgetDrafts + (key to adjustment)) } }
    suspend fun commitQuotaBudget(key: String, adjustment: QuotaBudgetAdjustment) = commitQuotaBudgetImpl(key, adjustment)
    suspend fun browse(path: String?, agent: String = "agy", sessionId: String? = null): BrowseResult = browseImpl(path, agent, sessionId)
    /** [sessionId] only for a file in that conversation's own folder on a desktop (see [fileSession]). */
    suspend fun readFile(path: String, agent: String = "agy", sessionId: String? = null): Triple<String?, Boolean, Boolean> = readFileImpl(path, agent, sessionId)
    fun restartAgent(id: String = "agy") { scope.launch { runCatching { link.call("bridge/restartAgent", AgentParams(id).toProtocolJson()) } } }

    fun updateAgent(id: String = "agy") {
        val current = s.agent(id) ?: return
        if (current.isUpdating) return
        val optimistic = AgentUpdate(state = AgentUpdateStage.Updating, at = Clock.now())
        set { copy(agents = agents.map { if (it.id == id) it.copy(update = optimistic) else it }) }
        scope.launch {
            runCatching { decodeProtocol<AgentUpdateResult>(link.call("bridge/updateAgent", AgentParams(id).toProtocolJson()), "bridge/updateAgent result") }
                .onSuccess { res ->
                    res?.let { r -> set { copy(agents = agents.map { if (it.id == id) it.copy(update = r.update) else it }) } }
                }
                .onFailure { err ->
                    if (err is CancellationException) throw err
                    // the call itself failed (not the update): its error, as the bridge or the link says it
                    val failed = AgentUpdate(state = AgentUpdateStage.Failed, failure = AgentUpdateFailure.Error, detail = err.toProblem().message, at = Clock.now())
                    set { copy(agents = agents.map { if (it.id == id) it.copy(update = failed) else it }) }
                }
        }
    }

    // MARK: sessions

    suspend fun refreshSessions() = refreshSessionsImpl()

    fun setDraft(text: String, sessionId: String) {
        val next = text.takeIf { it.isNotBlank() }
        if (s.drafts[sessionId] != next) {
            set { copy(drafts = if (next == null) drafts - sessionId else drafts + (sessionId to next)) }
            persist()
        }
    }

    fun isUnread(row: SessionSummary): Boolean {
        if (row.markedUnread) return true
        val end = row.turnEndedAtMs
        if (row.running || end == null) return false
        return end > (row.seenAtMs ?: Long.MIN_VALUE)
    }

    fun markSeen(sessionId: String) {
        hooks.conversationSeen(sessionId)
        val row = s.sessions.firstOrNull { it.id == sessionId } ?: return
        if (!isUnread(row)) return
        set {
            copy(sessions = sessions.map { r ->
                if (r.id != sessionId) r
                else r.copy(markedUnread = false, seenAtMs = r.turnEndedAtMs?.let { maxOf(it, r.seenAtMs ?: it) } ?: r.seenAtMs)
            })
        }
        sendRead(sessionId, false)
    }

    fun setUnread(sessionId: String, unread: Boolean) {
        if (!unread) return markSeen(sessionId)
        set { copy(sessions = sessions.map { if (it.id == sessionId) it.copy(markedUnread = true) else it }) }
        sendRead(sessionId, true)
    }

    private fun sendRead(sessionId: String, unread: Boolean) {
        scope.launch { runCatching { link.call("bridge/read", ReadParams(sessionId, unread).toProtocolJson(), 10_000) } }
    }

    fun existingStore(id: String): ChatStore? = stores[id]

    fun store(id: String): ChatStore {
        stores[id]?.let { existing ->
            if (!existing.attached && id !in s.running) existing.running = false
            return existing
        }
        val st = ChatStore(id, thoughtTranslator)
        s.sessions.firstOrNull { it.id == id }?.let { st.cwd = it.cwd; st.title = it.title }
        knownAgent(id)?.let { st.agent = it }
        st.running = id in s.running
        st.onEcho = { promptId -> echoed(st, promptId) }
        st.onLiveProjectEvents = { sid, mid, evs -> onLiveProjectEvents?.invoke(sid, mid, evs) }
        stores[id] = st
        syncOutgoing(st)
        return st
    }

    /** Whose conversation it is, by what the bridge has said so far: the list comes after the Team board, and may lack it. */
    private fun knownAgent(id: String): String? =
        s.sessions.firstOrNull { it.id == id }?.agent
            ?: s.teamBoard?.agentOfSession(id)
            ?: s.pending.values.firstOrNull { it.sessionId == id }?.agentId

    /**
     * Stores made before the bridge had said whose they are take their agent now (a conversation never changes it); the
     * transcript stays. One that waited for the wrong agent, or asked it in vain, attaches again.
     */
    internal fun settleAgents() {
        for ((id, st) in stores.toList()) {
            val agent = knownAgent(id) ?: continue
            if (agent == st.agent) continue
            st.agent = agent
            if (st.attaching) st.reattachNeeded = true
            else if (st.pendingAttach || (st.loadError != null && (watchers[id] ?: 0) > 0)) scope.launch { attach(st) }
        }
    }

    suspend fun undoPreview(st: ChatStore, seq: Int?, messageId: String?, userIndex: Int?): UndoPreview =
        undoPreviewImpl(st, seq, messageId, userIndex)

    suspend fun performUndo(st: ChatStore, seq: Int?, messageId: String?, userIndex: Int?, revertFiles: Boolean): UndoResult =
        performUndoImpl(st, seq, messageId, userIndex, revertFiles)

    suspend fun forkSession(st: ChatStore, seq: Int? = null, messageId: String? = null): String =
        forkSessionImpl(st, seq, messageId)

    suspend fun attach(st: ChatStore) = attachImpl(st)
    suspend fun loadMoreHistory(st: ChatStore): Boolean = loadMoreHistoryImpl(st)

    fun watch(st: ChatStore) {
        watchers[st.sessionId] = (watchers[st.sessionId] ?: 0) + 1
        left -= st.sessionId
        visibleSessionId = st.sessionId
        if (sceneActive) markSeen(st.sessionId)
    }

    fun unwatch(st: ChatStore) {
        val n = maxOf(0, (watchers[st.sessionId] ?: 1) - 1)
        if (n != 0) {
            watchers[st.sessionId] = n
            return
        }
        watchers -= st.sessionId
        withdraw(st, st.givenBack)   // no composer to take it: it stays in the transcript
        if (sceneActive) markSeen(st.sessionId)
        scope.launch {
            delay(600)
            if ((watchers[st.sessionId] ?: 0) != 0) return@launch
            if (visibleSessionId == st.sessionId) visibleSessionId = null
            // what is still to be sent goes first ([outboxMoved] detaches then)
            if (outbox.isBusy(st.sessionId)) outboxVisits += st.sessionId else detach(st)
        }
    }

    fun detach(st: ChatStore) {
        st.attached = false
        st.pendingAttach = false
        outbox.conversationLeft(st.sessionId)
        if (stores[st.sessionId] === st) {
            left -= st.sessionId
            left += st.sessionId
            forgetOldTranscripts()
        }
        scope.launch { runCatching { link.call("bridge/detach", DetachParams(st.sessionId, st.agent).toProtocolJson()) } }
    }

    /**
     * Only the conversations left last keep their transcript, so that going back to one is instant; an older one is loaded
     * again when it is opened. One that is in use, or holds what only this device knows, stays as it is.
     */
    private fun forgetOldTranscripts() {
        for (id in left.toList()) {
            if (left.size <= KEPT_TRANSCRIPTS) return
            val st = stores[id]
            if (st != null && (isWatched(id) || outbox.isBusy(id) || st.isInUse)) continue
            left -= id
            stores -= id
        }
    }

    suspend fun newSession(
        cwd: String,
        agent: String = "agy",
        workspace: dev.leash.personal.core.protocol.SessionWorkspaceRef? = null,
    ): String = newSessionImpl(cwd, agent, workspace)

    // MARK: messaging, modes & requests

    /**
     * Sends a message, now or (written offline, or lost with the connection) as soon as the conversation is back on a working
     * link. [files] are uploaded on the way; [attachments] are `resource_link` blocks for files the agent opens where they are.
     */
    fun send(
        st: ChatStore, text: String, images: List<ByteArray> = emptyList(), files: List<PendingFile> = emptyList(),
        attachments: List<JsonElement> = emptyList(), steer: Boolean = false,
    ) = sendImpl(st, text, images, files, attachments, steer)
    /** Send and Discard under a message that is not sent ([OutgoingMessage.id]). */
    fun sendAgain(st: ChatStore, id: String) = sendAgainImpl(st, id)
    /** For a composer when [ChatStore.givenBack] is not empty: what it takes over, in front of what is typed there. */
    suspend fun takeBack(st: ChatStore): Outbox.Returned? = takeBackImpl(st)
    fun discard(st: ChatStore, id: String) = discardImpl(st, id)
    fun runShell(st: ChatStore, command: String) = runShellImpl(st, command)
    fun askSideQuestion(st: ChatStore, question: String) = askSideQuestionImpl(st, question)
    fun closeSideQuestion(st: ChatStore, id: PlatformUuid) { st.sideQuestions = st.sideQuestions.filter { it.id != id } }
    fun continueTurn(st: ChatStore, retried: Boolean = false) = continueTurnImpl(st, retried)
    fun sendQueued(st: ChatStore) = sendQueuedImpl(st)
    fun unqueue(st: ChatStore, q: QueuedMessage) = unqueueImpl(st, q)
    fun removeQueued(st: ChatStore, q: QueuedMessage) = removeQueuedImpl(st, q)
    fun undoRemoveQueued(st: ChatStore) = undoRemoveQueuedImpl(st)
    fun cancel(st: ChatStore) = cancelImpl(st)
    fun setConfig(st: ChatStore, option: ConfigOption, value: JsonElement) = setConfigImpl(st, option, value)
    fun needsApproveAllConfirmation(mode: String): Boolean = approvesAll(mode) && !(if (mode == "bypassPermissions") s.bypassConfirmed else s.turboConfirmed)
    fun confirmApproveAll(mode: String) { set { if (mode == "bypassPermissions") copy(bypassConfirmed = true) else copy(turboConfirmed = true) }; persist() }
    fun choose(mode: String, st: ChatStore) = chooseImpl(mode, st)
    fun setMode(st: ChatStore, mode: String) = setModeImpl(st, mode)
    fun setOrchestrator(enabled: Boolean, agent: String = "agy") = setOrchestratorImpl(enabled, agent)
    fun answerPermission(p: PendingRequest, optionId: String?, kind: String = "") = answerPermissionImpl(p, optionId, kind)
    fun answerElicitation(p: PendingRequest, action: String, content: Map<String, JsonElement>? = null) = answerElicitationImpl(p, action, content)

    // MARK: remote (notification actions, links)

    suspend fun awaitConnection(timeoutMs: Long = 8_000): Boolean = awaitConnectionImpl(timeoutMs)
    suspend fun answer(key: String, optionId: String?): RemoteOutcome = answerImpl(key, optionId)
    fun noticed(key: String) {
        val p = s.pending[key] ?: return
        val params = NoticedParams(key = key, agent = p.agentId, sessionId = p.sessionId)
        scope.launch { runCatching { link.call("bridge/noticed", params.toProtocolJson(), 10_000) } }
    }

    companion object {
        /** How many conversations that are not open keep their transcript. */
        internal const val KEPT_TRANSCRIPTS = 20
        fun approvesAll(id: String) = id == "turbo" || id == "bypassPermissions"
    }
}
