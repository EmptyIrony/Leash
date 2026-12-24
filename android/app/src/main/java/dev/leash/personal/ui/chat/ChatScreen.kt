package dev.leash.personal.ui.chat

import dev.leash.personal.core.protocol.UndoKind
import android.content.Context
import android.view.accessibility.AccessibilityManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AgentCommand
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Clock
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.Problem
import dev.leash.personal.core.toProblem
import dev.leash.personal.core.upload
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.voice.AndroidVoiceInput
import dev.leash.personal.ui.components.errorWords
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.components.LocalContentGrew
import dev.leash.personal.ui.design.GlassScope
import dev.leash.personal.ui.design.GlassSource
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.SpaceBackground
import dev.leash.personal.ui.design.ToastCenter
import dev.leash.personal.ui.design.components.LeashSnackbar
import dev.leash.personal.ui.design.components.ScrollToBottomButton
import dev.leash.personal.ui.files.ProvideFiles
import dev.leash.personal.ui.newsession.StartingCapsule
import dev.leash.personal.ui.team.ChatTeamMenuItem
import dev.leash.personal.ui.team.ChatTeamStrip
import dev.leash.personal.ui.team.TeamHandoverMode
import dev.leash.personal.ui.team.TeamHandoverSheet
import dev.leash.personal.ui.voice.VoiceSettingsSheet
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * A conversation: transcript, floating top bar, trays & composer dock, and modal sheets (ios ChatView).
 */
@Composable
fun ChatScreen(
    model: AppModel,
    sessionId: String,
    onBack: () -> Unit,
    onOpenSubagent: (root: String, child: String) -> Unit,
    onBrowseFiles: (agent: String, cwd: String) -> Unit,
    onOpenChat: (String) -> Unit,
    team: TeamController? = null,
    onOpenTeamThread: ((String) -> Unit)? = null,
) {
    val store = remember(sessionId) { model.store(sessionId) }
    val state by model.state.collectAsStateWithLifecycle()
    val version by store.version.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val context = LocalContext.current

    LaunchedEffect(store) { if (!store.attached) model.attach(store) }
    LaunchedEffect(store) { model.refreshQuotaIfStale() }
    DisposableEffect(store) {
        model.watch(store)
        onDispose { model.unwatch(store) }
    }
    LaunchedEffect(Unit) {
        val am = context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager
        model.queueUndoWindowMs = if (am?.isTouchExplorationEnabled == true) 20_000L else 6_000L
    }

    val items = remember(version, state.sessions) { store.displayItems() }
    val title = store.title ?: stringResource(R.string.conversation)
    val cwd = store.cwd
    val agent = store.agent
    val subtitle = (cwd?.let { state.shortPath(it, agent) } ?: "").let { if (state.agents.size > 1) state.agentLabel(agent) + " · " + it else it }
    val pending = state.pendingFor(sessionId)
    val blocked = pending.any { it.isPermission }
    val trayVisible = pending.isNotEmpty()
    val errors = errorWords()
    val lockedBy = store.lockedBy
    val running = store.running
    val stopReason = store.lastStopReason
    val attached = store.attached
    val queued = store.queued
    val removedQueued = store.removedQueued
    val subagents = store.runningSubagents
    val composerError = store.composerError?.let(errors::problemText)
    val agentReady = state.isReady(agent)
    val composerEnabled = ComposerLogic.enabled(agentReady, attached)

    val listState = rememberLazyListState()
    var pinned by remember { mutableStateOf(true) }
    var scrollBottomTick by remember { mutableIntStateOf(0) }
    var growTick by remember { mutableIntStateOf(0) }
    val onGrew = remember<() -> Unit> { { growTick++ } }

    var changesId by rememberSaveable { mutableStateOf<String?>(null) }
    val changesShown = items.firstNotNullOfOrNull { (it as? DisplayItem.Changes)?.changes?.takeIf { c -> c.id.toString() == changesId } }

    var draft by remember(sessionId) { mutableStateOf(TextFieldValue(state.drafts[sessionId].orEmpty()).let { it.copy(selection = TextRange(it.text.length)) }) }
    val focusRequester = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val voiceOwner = "chat.$sessionId"
    var composerFocused by remember { mutableStateOf(false) }
    val draftText by rememberUpdatedState(draft.text)
    DisposableEffect(sessionId) {
        onDispose {
            if (AndroidVoiceInput.shared.isRecording(voiceOwner)) AndroidVoiceInput.shared.stop(skipFinalDecode = true)
            model.setDraft(draftText, sessionId)
        }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, sessionId) {
        val observer = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_STOP) {
                if (AndroidVoiceInput.shared.isRecording(voiceOwner)) AndroidVoiceInput.shared.stop(skipFinalDecode = true)
                model.setDraft(draftText, sessionId)
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(draft.text.isEmpty()) { if (draft.text.isEmpty()) model.setDraft("", sessionId) }
    val unsent = store.unsentDraft
    LaunchedEffect(unsent) {
        if (!unsent.isNullOrEmpty()) {
            val t = ComposerLogic.withUnsent(draft.text, unsent)
            draft = TextFieldValue(t, TextRange(t.length))
            store.unsentDraft = null
        }
    }

    var images by remember(sessionId) { mutableStateOf<List<ByteArray>>(emptyList()) }
    var files by remember(sessionId) { mutableStateOf<List<PendingFile>>(emptyList()) }
    var uploading by remember(sessionId) { mutableStateOf(false) }
    var uploadError by remember(sessionId) { mutableStateOf<Problem?>(null) }
    val asksSideQuestions = state.asksSideQuestions(agent)
    val kind = ComposerLogic.kind(draft.text, asksSideQuestions)
    val hasAttachments = images.isNotEmpty() || files.isNotEmpty()
    val sideQuestions = store.sideQuestions
    val sideQuestionsFull = sideQuestions.size >= model.maxSideQuestions
    val shellRunning = store.shellRunning
    val canSend = ComposerLogic.canSend(composerEnabled, draft.text, kind, hasAttachments, uploading, running, shellRunning, sideQuestionsFull)
    val sideQuestionCommand = AgentCommand("btw", stringResource(R.string.btw_command_desc), stringResource(R.string.btw_command_hint))
    val imageInput = state.agent(agent)?.imageInput ?: state.imageInput
    val modeStatus = when (kind) {
        DraftKind.Shell -> when {
            shellRunning -> ModeStatus(stringResource(R.string.shell_running), LeashIcons.terminal, Leash.colors.shell, busy = true)
            running -> ModeStatus(stringResource(R.string.shell_waits), LeashIcons.waiting, Leash.colors.textSecondary)
            else -> ModeStatus(stringResource(R.string.shell_in, cwd?.let { state.shortPath(it, agent) } ?: "~"), LeashIcons.terminal, Leash.colors.shell)
        }
        DraftKind.SideQuestion ->
            if (sideQuestionsFull) ModeStatus(stringResource(R.string.btw_full), LeashIcons.waiting, Leash.colors.textSecondary)
            else ModeStatus(stringResource(R.string.btw_status), LeashIcons.sideQuestion, Leash.colors.accent)
        DraftKind.Message -> null
    }
    val commands = ComposerLogic.paletteMatches(draft.text, composerFocused, running, store.commands, sideQuestionCommand.takeIf { asksSideQuestions })
    val pickedCommand = if (kind == DraftKind.SideQuestion) null else ComposerLogic.pickedCommand(draft.text, store.commands)
    val placeholder = when (ComposerLogic.placeholder(agentReady, state.isConnected, running, state.steers(agent), agent)) {
        PlaceholderKind.AgentDown -> stringResource(R.string.placeholder_agent_down, state.agentLabel(agent))
        PlaceholderKind.Offline -> stringResource(R.string.placeholder_offline)
        PlaceholderKind.Steer -> stringResource(R.string.placeholder_steer)
        PlaceholderKind.Queue -> stringResource(R.string.placeholder_queue)
        PlaceholderKind.AskClaude -> stringResource(R.string.placeholder_claude)
        PlaceholderKind.AskCodex -> stringResource(R.string.placeholder_codex)
        PlaceholderKind.AskAgent -> stringResource(R.string.placeholder_agent)
    }
    val buzz = { h: Haptic -> model.hooks.haptic(h) }
    val appContext = LocalContext.current
    val tooLargeText = { names: List<String> -> appContext.getString(R.string.files_too_large, FileLimits.MAX_UPLOAD_TEXT, names.joinToString(", ")) }
    val unreadableText = { names: List<String> -> appContext.getString(R.string.files_unreadable, names.joinToString(", ")) }
    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(AttachmentPolicy.MAX_PHOTOS)) { uris ->
        scope.launch {
            val added = mutableListOf<ByteArray>()
            var failed = 0
            for (u in uris.take(AttachmentPolicy.room(images.size, uris.size))) AttachmentLoading.photo(appContext, u)?.let { added += it } ?: run { failed++ }
            if (added.isNotEmpty()) { images = images + added; buzz(Haptic.Selection) }
            if (failed > 0) { store.composerError = Problem(appContext.getString(R.string.photo_unreadable)); buzz(Haptic.Error) }
        }
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) scope.launch {
            val r = AttachmentLoading.files(appContext, uris)
            if (r.files.isNotEmpty()) { files = files + r.files; buzz(Haptic.Selection) }
            if (r.tooLarge.isNotEmpty()) { store.composerError = Problem(tooLargeText(r.tooLarge)); buzz(Haptic.Error) }
            else if (r.unreadable.isNotEmpty()) { store.composerError = Problem(unreadableText(r.unreadable)); buzz(Haptic.Error) }
        }
    }
    val unsentImages = store.unsentImages
    LaunchedEffect(unsentImages) {
        if (!unsentImages.isNullOrEmpty()) { images = unsentImages + images; store.unsentImages = null }
    }
    fun clearComposerError() { store.composerError = null; uploadError = null }

    var launchTick by remember { mutableIntStateOf(0) }
    var settleTick by remember { mutableIntStateOf(0) }
    var telemetrySheet by remember { mutableStateOf(false) }
    var secondOpinionOpen by remember { mutableStateOf(false) }
    var voiceSettingsOpen by remember { mutableStateOf(false) }
    var handoverSheet by remember { mutableStateOf<TeamHandoverMode?>(null) }

    fun sendDraft(steer: Boolean) {
        if (AndroidVoiceInput.shared.isRecording(voiceOwner)) AndroidVoiceInput.shared.stop(skipFinalDecode = true)
        if (!canSend || kind != DraftKind.Message) return
        clearComposerError()
        val text = draft.text.trim()
        val imgs = images
        val picked = files
        if (picked.isEmpty()) {
            model.send(store, text, imgs, steer = steer && running)
            draft = TextFieldValue("")
            images = emptyList()
            pinned = true
            launchTick++
            buzz(Haptic.Light)
            return
        }
        uploading = true
        scope.launch {
            try {
                val links = picked.map { model.upload(it, store) }
                model.send(store, text, imgs, links, steer = steer && store.running)
                if (draft.text.trim() == text) draft = TextFieldValue("")
                if (images == imgs) images = emptyList()
                files = files.filter { f -> picked.none { it.id == f.id } }
                pinned = true
                launchTick++
                buzz(Haptic.Light)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                store.composerError = e.toProblem()
                uploadError = store.composerError
                buzz(Haptic.Error)
            } finally {
                uploading = false
            }
        }
    }

    fun send() {
        if (AndroidVoiceInput.shared.isRecording(voiceOwner)) AndroidVoiceInput.shared.stop(skipFinalDecode = true)
        if (!canSend) return
        when (kind) {
            DraftKind.SideQuestion -> {
                clearComposerError()
                model.askSideQuestion(store, ComposerLogic.sideQuestion(draft.text))
                draft = TextFieldValue("")
                launchTick++
                buzz(Haptic.Light)
            }
            DraftKind.Shell -> {
                clearComposerError()
                model.runShell(store, ComposerLogic.shellCommand(draft.text))
                draft = TextFieldValue("")
                pinned = true
                launchTick++
                buzz(Haptic.Light)
            }
            DraftKind.Message -> sendDraft(false)
        }
    }
    fun stopTurn() { model.cancel(store); buzz(Haptic.Heavy) }
    fun sendQueuedNow() { store.composerError = null; model.sendQueued(store); pinned = true; buzz(Haptic.Light) }

    LaunchedEffect(running, store.turnStartedAtMs) { store.forgetRemovedQueued() }
    var lastPending by remember { mutableIntStateOf(pending.size) }
    LaunchedEffect(pending.size) { if (pending.size > lastPending) buzz(Haptic.Warning); lastPending = pending.size }
    var wasRunning by remember { mutableStateOf(running) }
    LaunchedEffect(running) {
        val started = store.turnStartedAtMs
        if (wasRunning && !running && (stopReason == null || stopReason == "end_turn")) {
            settleTick++
            if (started != null && Clock.now() - started >= 8_000) buzz(Haptic.Success)
        }
        wasRunning = running
    }

    var startingNew by remember { mutableStateOf(false) }
    var undoTarget by remember { mutableStateOf<UndoTarget?>(null) }
    val canUndoBase = state.canUndo(agent) && agentReady && attached && !running && !store.shellRunning && lockedBy == null
    val forkSupported = state.canFork(agent)
    val canFork = forkSupported && agentReady && attached && !running && !store.shellRunning && lockedBy == null && store.entries.isNotEmpty() && !startingNew
    val startFailed = stringResource(R.string.couldnt_start)
    val forkedLabel = stringResource(R.string.forked_conversation)
    fun startNewHere() {
        val folder = cwd ?: return
        if (startingNew) return
        startingNew = true
        scope.launch {
            try {
                val id = model.newSession(folder, agent)
                startingNew = false
                buzz(Haptic.Medium)
                if (model.visibleSessionId == sessionId) onOpenChat(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                startingNew = false
                buzz(Haptic.Error)
                snackbar.showSnackbar(startFailed + ": " + errors.errorText(e))
            }
        }
    }
    fun forkConversation(seq: Int? = null, messageId: String? = null) {
        if (!canFork) return
        startingNew = true
        scope.launch {
            try {
                val id = model.forkSession(store, seq, messageId)
                startingNew = false
                buzz(Haptic.Success)
                ToastCenter.show(forkedLabel, icon = LeashIcons.subagent)
                if (model.visibleSessionId == sessionId) onOpenChat(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                startingNew = false
                buzz(Haptic.Error)
                snackbar.showSnackbar(errors.errorText(e))
            }
        }
    }

    var dockPx by remember { mutableIntStateOf(0) }
    val dockHeight = with(LocalDensity.current) { dockPx.toDp() }
    val reduced = LocalReduceMotion.current
    val others = state.pending.values.filter { it.sessionId != sessionId }.sortedBy { it.key }.mapNotNull { it.sessionId }.distinct()
    val scrolled by remember { derivedStateOf { listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 0 } }

    CompositionLocalProvider(LocalChatVersion provides version, LocalContentGrew provides onGrew, LocalOpenChanges provides { changesId = it.id.toString() }) {
        ProvideFiles(model, agent, sessionId) {
            GlassScope(Modifier.fillMaxSize()) {
                GlassSource(Modifier.fillMaxSize()) {
                    SpaceBackground()
                    ChatTranscriptList(
                        model = model, state = state, store = store, sessionId = sessionId, agent = agent, cwd = cwd,
                        version = version, items = items, listState = listState, pinned = pinned,
                        scrollBottomTick = scrollBottomTick,
                        onPinnedChange = { pinned = it }, growTick = growTick, dockPx = dockPx, dockHeight = dockHeight,
                        hasOtherAttention = others.isNotEmpty(), blocked = blocked, agentReady = agentReady,
                        composerEnabled = composerEnabled, canUndoBase = canUndoBase, onUndoTarget = { undoTarget = it },
                        canForkBase = canFork, onForkAnswer = { seq, messageId -> forkConversation(seq, messageId) },
                        onOpenSubagent = onOpenSubagent, buzz = buzz,
                    )
                }

                ChatTopBar(
                    title = title, subtitle = subtitle, edgeVisible = (scrolled || items.isNotEmpty()) && others.isEmpty(),
                    cwd = cwd, agent = agent, startingNew = startingNew, agentReady = agentReady,
                    isConnected = state.isConnected, composerEnabled = composerEnabled, others = others,
                    onBack = onBack, onStartNewHere = ::startNewHere,
                    forkSupported = forkSupported, canFork = canFork, onForkConversation = { forkConversation() },
                    onBrowseFiles = onBrowseFiles,
                    onRunShellCommand = {
                        val t = if (draft.text.startsWith("!")) draft.text else "!" + draft.text
                        draft = TextFieldValue(t, TextRange(t.length))
                        focusRequester.requestFocus()
                    },
                    onOpenChat = onOpenChat, buzz = buzz,
                    modifier = Modifier.align(Alignment.TopCenter),
                    extraMenuItems = if (team != null) ({ dismiss ->
                        ChatTeamMenuItem(
                            model = model,
                            team = team,
                            sessionId = sessionId,
                            agent = agent,
                            title = title,
                            onEscalate = { mode -> dismiss(); handoverSheet = mode },
                        )
                    }) else null,
                    underBar = if (team != null && onOpenTeamThread != null) ({
                        ChatTeamStrip(model = model, team = team, sessionId = sessionId, onOpenThread = onOpenTeamThread)
                    }) else null,
                )

                val canSecondOpinion = SecondOpinion.canReview(state, store)
                ChatDock(
                    model = model, state = state, store = store, sessionId = sessionId, agent = agent,
                    pending = pending, subagents = subagents, sideQuestions = sideQuestions,
                    queued = queued, removedQueued = removedQueued, commands = commands,
                    promptSuggestions = store.promptSuggestions,
                    trayVisible = trayVisible, running = running, composerEnabled = composerEnabled,
                    composerFocused = composerFocused, draft = draft, onDraftChange = { draft = it },
                    placeholder = placeholder, canSend = canSend, kind = kind, images = images, files = files,
                    uploading = uploading, composerError = composerError, pickedCommand = pickedCommand,
                    modeStatus = modeStatus,
                    addActions = ComposerAddActions(
                        onPhoto = if (imageInput && images.size < AttachmentPolicy.MAX_PHOTOS) ({ photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }) else null,
                        onFile = { filePicker.launch(arrayOf("*/*")) },
                        onSideQuestion = if (asksSideQuestions) ({ val t = "/btw " + draft.text; draft = TextFieldValue(t, TextRange(t.length)); focusRequester.requestFocus() }) else null,
                        onSecondOpinion = if (canSecondOpinion) ({ secondOpinionOpen = true }) else null,
                    ),
                    focusRequester = focusRequester, launchTick = launchTick, settleTick = settleTick,
                    onFocusChanged = { composerFocused = it },
                    onRemoveImage = { i -> images = images.filterIndexed { j, _ -> j != i } },
                    onRemoveFile = { f ->
                        files = files.filter { it.id != f.id }
                        if (uploadError != null && store.composerError == uploadError) store.composerError = null
                        uploadError = null
                    },
                    onSend = ::send, onStop = ::stopTurn, onSendNext = { sendDraft(true) },
                    onSendQueued = ::sendQueuedNow, onDismissError = { clearComposerError() },
                    onLeaveMode = { val t = ComposerLogic.leaveMode(draft.text, kind); draft = TextFieldValue(t, TextRange(t.length)); buzz(Haptic.Selection) },
                    onOpenSubagent = onOpenSubagent, onOpenTelemetry = { telemetrySheet = true },
                    onVoiceStartCapture = { focusManager.clearFocus(); clearComposerError() },
                    onVoiceError = { msg -> ToastCenter.show(msg, icon = LeashIcons.warning, isError = true) },
                    onVoiceMissingApiKey = { voiceSettingsOpen = true },
                    onHeightChanged = { dockPx = it }, buzz = buzz,
                    modifier = Modifier.align(Alignment.BottomCenter),
                )

                AnimatedVisibility(
                    !pinned && listState.canScrollForward,
                    Modifier.align(Alignment.BottomEnd).padding(end = 12.dp, bottom = dockHeight + 8.dp),
                    enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced),
                ) { ScrollToBottomButton(stringResource(R.string.scroll_to_bottom), { pinned = true; scrollBottomTick++; buzz(Haptic.Light) }, running = running) }
                if (startingNew) StartingCapsule(Modifier.align(Alignment.Center))
                if (telemetrySheet) TelemetryDetailsSheet(store) { telemetrySheet = false }
                if (secondOpinionOpen) {
                    SecondOpinionSheet(model, store, onDismiss = { secondOpinionOpen = false }, onCreated = { newId -> secondOpinionOpen = false; onOpenChat(newId) })
                }
                if (voiceSettingsOpen) {
                    VoiceSettingsSheet(model = model, onDismiss = { voiceSettingsOpen = false })
                }
                handoverSheet?.let { mode ->
                    team?.let { t ->
                        TeamHandoverSheet(
                            model = model,
                            team = t,
                            mode = mode,
                            onDismiss = { handoverSheet = null },
                            onDone = { tid ->
                                handoverSheet = null
                                onOpenTeamThread?.invoke(tid)
                            },
                        )
                    }
                }
                changesShown?.let { ch ->
                    val commitText = stringResource(R.string.commit_message, ch.files.joinToString(", ") { it.relative(cwd) })
                    ChangesSheet(
                        ch, cwd, onDismiss = { changesId = null },
                        onCommit = if (ch.canCommit) ({ changesId = null; store.composerError = null; model.send(store, commitText); pinned = true; buzz(Haptic.Light) }) else null,
                        commitEnabled = composerEnabled && !running && pending.isEmpty(),
                    )
                }
                undoTarget?.let { target ->
                    UndoSheet(
                        model = model, store = store, target = target, onDismiss = { undoTarget = null },
                        onCompleted = { result ->
                            val msg = if (result.filesReverted && result.revertedFileCount > 0) {
                                if (result.mode == UndoKind.Rewind) context.getString(R.string.undo_toast_rewound_files, result.revertedFileCount)
                                else context.getString(R.string.undo_toast_branched_files, result.revertedFileCount)
                            } else {
                                if (result.mode == UndoKind.Rewind) context.getString(R.string.undo_toast_rewound)
                                else context.getString(R.string.undo_toast_branched)
                            }
                            ToastCenter.show(msg, icon = LeashIcons.undo)
                            val newSessionId = result.newSessionId
                            if (newSessionId != null) onOpenChat(newSessionId)
                            else focusRequester.requestFocus()
                        },
                    )
                }
                SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter).padding(bottom = dockHeight + 8.dp)) { data -> LeashSnackbar(data.visuals.message) }
            }
        }
    }
}
