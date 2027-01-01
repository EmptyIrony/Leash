package dev.leash.personal.desktop.chat

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AgentCommand
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.j
import dev.leash.personal.core.Problem
import dev.leash.personal.core.protocol.UndoKind
import dev.leash.personal.core.workspaceOf
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.core.folderShown
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.projects.LocalProjectThreads
import dev.leash.personal.desktop.projects.projectThreadCapsuleAnchor
import dev.leash.personal.desktop.res.chatd_btw_command_hint
import dev.leash.personal.desktop.res.chatd_btw_full
import dev.leash.personal.desktop.res.chatd_btw_status
import dev.leash.personal.desktop.res.chatd_choose_files_title
import dev.leash.personal.desktop.res.chatd_couldnt_start
import dev.leash.personal.desktop.res.chatd_files_too_large
import dev.leash.personal.desktop.res.chatd_files_unreadable
import dev.leash.personal.desktop.res.chatd_folder_upload
import dev.leash.personal.desktop.res.chatd_forked_conversation
import dev.leash.personal.desktop.res.chatd_placeholder_agent
import dev.leash.personal.desktop.res.chatd_placeholder_agent_down
import dev.leash.personal.desktop.res.chatd_placeholder_claude
import dev.leash.personal.desktop.res.chatd_placeholder_codex
import dev.leash.personal.desktop.res.chatd_placeholder_offline
import dev.leash.personal.desktop.res.chatd_placeholder_queue
import dev.leash.personal.desktop.res.chatd_placeholder_steer
import dev.leash.personal.desktop.res.chatd_shell_in
import dev.leash.personal.desktop.res.chatd_shell_running
import dev.leash.personal.desktop.res.chatd_shell_waits
import dev.leash.personal.desktop.res.chatd_undo_toast_branched
import dev.leash.personal.desktop.res.chatd_undo_toast_branched_files
import dev.leash.personal.desktop.res.chatd_undo_toast_rewound
import dev.leash.personal.desktop.res.chatd_undo_toast_rewound_files
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.chat.AttachmentPolicy
import dev.leash.personal.ui.chat.CommandPalette
import dev.leash.personal.ui.chat.ComposerLogic
import dev.leash.personal.ui.chat.DraftKind
import dev.leash.personal.ui.chat.LiveTelemetryPill
import dev.leash.personal.ui.chat.LocalOpenChanges
import dev.leash.personal.ui.chat.ModeStatus
import dev.leash.personal.ui.chat.PlaceholderKind
import dev.leash.personal.ui.chat.queueRows
import dev.leash.personal.ui.chat.QueueTray
import dev.leash.personal.ui.chat.RequestTray
import dev.leash.personal.ui.chat.SideQuestionTray
import dev.leash.personal.ui.chat.SubagentsTray
import dev.leash.personal.ui.chat.UndoTarget
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.markdown.LocalLinkMenu
import dev.leash.personal.ui.markdown.LocalReturnFocus
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.stringResource

/** How long after the last key the text is saved. */
private const val DRAFT_SAVE_DELAY_MS = 500L

/** What a conversation pane needs from the host around it (the toolbar is the primary pane's). */
internal class ChatPaneActions(
    val startNewHere: () -> Unit,
    val fork: () -> Unit,
    val canFork: Boolean,
    val forkSupported: Boolean,
    val startingNew: Boolean,
    val runShell: () -> Unit,
)

/**
 * One conversation (ios ChatView on the Mac): the transcript, the docked trays and the composer card, and the sheets it
 * opens. The host shows one for the selection and, in Split View, a second one in the inspector; [primary] says which.
 */
@Composable
internal fun DesktopChatView(
    sessionId: String,
    primary: Boolean,
    openSession: (String) -> Unit,
    modifier: Modifier = Modifier,
    toolbar: @Composable (ChatPaneActions) -> Unit = {},
) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val nav = shell.navigation
    val store = remember(sessionId) { model.store(sessionId) }
    val state by model.state.collectAsState()
    val version by store.version.collectAsState()
    val scope = rememberCoroutineScope()

    LaunchedEffect(store) { if (!store.attached) model.attach(store) }
    LaunchedEffect(store) { model.refreshQuotaIfStale() }
    DisposableEffect(store) {
        model.watch(store)
        onDispose { model.unwatch(store) }
    }

    val items = remember(store, version, state.sessions) { store.displayItems() }
    val cwd = store.cwd
    val agent = store.agent
    val pending = state.pendingFor(sessionId)
    val permissions = pending.filter { it.isPermission }
    val questions = pending.filter { !it.isPermission }
    val blocked = permissions.isNotEmpty()
    val trayVisible = pending.isNotEmpty()
    val running = store.running
    val attached = store.attached
    val lockedBy = store.lockedBy
    val queued = store.queued
    val removedQueued = store.removedQueued
    val subagents = store.runningSubagents
    val sideQuestions = store.sideQuestions
    val agentReady = state.isReady(agent)
    val composerEnabled = ComposerLogic.enabled(agentReady, attached)
    val canWrite = ComposerLogic.canWrite(agentReady, state.isConnected, attached, lockedBy != null, store.loadError != null)
    val ctx = remember(state.bridgeHome, state.bridgeHostname, state.bridgePlatform, agent, state.agents) { hostContext(state, agent) }

    // the composer, one per conversation; what it holds is kept when the pane moves on
    val cs = remember(sessionId) { DeskComposerState(shell.unsent.of(sessionId)) }
    DisposableEffect(cs) {
        shell.unsent.shown(cs.unsent)
        onDispose { shell.unsent.left(cs.unsent) }
    }
    // also while it stays open: an update of the app ends it without a word
    LaunchedEffect(cs) {
        snapshotFlow { cs.draft.text }.collectLatest {
            delay(DRAFT_SAVE_DELAY_MS)
            model.setDraft(it, sessionId)
        }
    }
    LaunchedEffect(cs.draft.text.isEmpty()) { if (cs.draft.text.isEmpty()) model.setDraft("", sessionId) }
    val givenBack = store.givenBack
    LaunchedEffect(givenBack) {
        val back = model.takeBack(store) ?: return@LaunchedEffect
        if (back.text.isNotEmpty()) {
            cs.setText(ComposerLogic.withUnsent(cs.draft.text, back.text))
            model.setDraft(cs.draft.text, sessionId)   // its only copy now
        }
        cs.images = back.images + cs.images
        cs.files = back.files.map { DeskAttachment.Upload(it) } + cs.files
    }
    // the primary pane takes the keyboard when the conversation opens
    LaunchedEffect(sessionId) { if (primary) cs.requestFocus() }

    val asksSideQuestions = state.asksSideQuestions(agent)
    val kind = ComposerLogic.kind(cs.draft.text, asksSideQuestions)
    val sideQuestionsFull = sideQuestions.size >= model.maxSideQuestions
    val shellRunning = store.shellRunning
    val canSend = ComposerLogic.canSend(if (kind == DraftKind.Message) canWrite else composerEnabled, cs.draft.text, kind, cs.hasAttachments, running, shellRunning, sideQuestionsFull)
    val imageInput = state.agent(agent)?.imageInput ?: state.imageInput
    val modeStatus = when (kind) {
        DraftKind.Shell -> when {
            shellRunning -> ModeStatus(stringResource(Res.string.chatd_shell_running), LeashIcons.terminal, Leash.colors.shell, busy = true)
            running -> ModeStatus(stringResource(Res.string.chatd_shell_waits), LeashIcons.waiting, Leash.colors.textSecondary)
            else -> ModeStatus(stringResource(Res.string.chatd_shell_in, state.folderShown(store) ?: "~"), LeashIcons.terminal, Leash.colors.shell)
        }
        DraftKind.SideQuestion ->
            if (sideQuestionsFull) ModeStatus(stringResource(Res.string.chatd_btw_full), LeashIcons.waiting, Leash.colors.textSecondary)
            else ModeStatus(stringResource(Res.string.chatd_btw_status), LeashIcons.sideQuestion, Leash.colors.accent)
        DraftKind.Message -> null
    }
    val sideQuestionCommand = AgentCommand("btw", stringResource(Res.string.chatd_btw_status), stringResource(Res.string.chatd_btw_command_hint))
    val commands = ComposerLogic.paletteMatches(cs.draft.text, cs.focused, running, store.commands, sideQuestionCommand.takeIf { asksSideQuestions })
    val pickedCommand = if (kind == DraftKind.SideQuestion) null else ComposerLogic.pickedCommand(cs.draft.text, store.commands)
    val placeholder = when (ComposerLogic.placeholder(agentReady, state.isConnected, running, state.steers(agent), agent)) {
        PlaceholderKind.AgentDown -> stringResource(Res.string.chatd_placeholder_agent_down, state.agentLabel(agent))
        PlaceholderKind.Offline -> stringResource(Res.string.chatd_placeholder_offline)
        PlaceholderKind.Steer -> stringResource(Res.string.chatd_placeholder_steer)
        PlaceholderKind.Queue -> stringResource(Res.string.chatd_placeholder_queue)
        PlaceholderKind.AskClaude -> stringResource(Res.string.chatd_placeholder_claude)
        PlaceholderKind.AskCodex -> stringResource(Res.string.chatd_placeholder_codex)
        PlaceholderKind.AskAgent -> stringResource(Res.string.chatd_placeholder_agent)
    }
    val composerError = store.composerError?.let(::problemText)
    fun clearComposerError() { store.composerError = null }

    // files from a drop, Ctrl+V or the file dialog
    fun takeFiles(paths: List<File>) {
        if (paths.isEmpty()) return
        // not the pane's scope: what is still being read when the page is left belongs to the message all the same
        shell.scope.launch {
            val r = DesktopAttachmentLoader.load(paths, ctx, imageInput, AttachmentPolicy.room(cs.images.size, paths.size))
            shell.unsent.attach(sessionId, r.images, r.files)
            val problem = when {
                r.tooLarge.isNotEmpty() -> getString(Res.string.chatd_files_too_large, FileLimits.MAX_UPLOAD_TEXT, r.tooLarge.joinToString(", "))
                r.folders.isNotEmpty() -> getString(Res.string.chatd_folder_upload, r.folders.joinToString(", "))
                r.unreadable.isNotEmpty() -> getString(Res.string.chatd_files_unreadable, r.unreadable.joinToString(", "))
                else -> null
            }
            if (problem != null) store.composerError = Problem(problem)
        }
    }
    fun paste(): Boolean = when (val clip = DesktopAttachmentLoader.clipboardContent()) {
        is DesktopAttachmentLoader.ClipboardContent.Files -> { takeFiles(clip.files); true }
        is DesktopAttachmentLoader.ClipboardContent.Picture -> {
            if (imageInput && cs.images.size < AttachmentPolicy.MAX_PHOTOS) {
                shell.scope.launch { DesktopAttachmentLoader.jpeg(clip.image)?.let { shell.unsent.attach(sessionId, listOf(it), emptyList()) } }
                true
            } else false
        }
        null -> false
    }
    val chooseTitle = stringResource(Res.string.chatd_choose_files_title)
    fun pickFiles() { takeFiles(DesktopAttachmentLoader.pickFiles(chooseTitle)) }

    val savedPlace = remember(sessionId) {
        shell.transcriptPlace(sessionId)?.takeIf { !store.loading && items.isNotEmpty() }
    }
    val pinnedState = remember(sessionId) { mutableStateOf(savedPlace?.pinned ?: true) }
    var pinned by pinnedState
    // what TranscriptPinController says (onPinnedChange), or the saved place until it runs
    val projectThreads = LocalProjectThreads.current
    LaunchedEffect(projectThreads, pinned) {
        projectThreads?.reportTranscriptPinned(pinned)
    }
    var scrollToEndTick by remember(sessionId) { mutableIntStateOf(0) }
    val listState = remember(sessionId) {
        if (savedPlace != null && !savedPlace.pinned) {
            androidx.compose.foundation.lazy.LazyListState(savedPlace.index, savedPlace.offset)
        } else if (!store.loading && items.isNotEmpty()) {
            val header = if (store.hasMoreHistory || store.loadingMoreHistory) 1 else 0
            androidx.compose.foundation.lazy.LazyListState(header + items.lastIndex, Int.MAX_VALUE / 4)
        } else {
            androidx.compose.foundation.lazy.LazyListState()
        }
    }
    DisposableEffect(sessionId, store, listState, pinnedState) {
        onDispose {
            if (!store.loading && listState.layoutInfo.totalItemsCount > 0) {
                shell.saveTranscriptPlace(
                    sessionId,
                    TranscriptPlace(pinnedState.value, listState.firstVisibleItemIndex, listState.firstVisibleItemScrollOffset),
                )
            }
        }
    }

    fun sent() { pinned = true; scrollToEndTick++; cs.launchTick++ }

    fun sendDraft(steer: Boolean) {
        if (!canSend || kind != DraftKind.Message) return
        clearComposerError()
        model.send(
            store, cs.draft.text.trim(), cs.images,
            files = cs.files.mapNotNull { (it as? DeskAttachment.Upload)?.file },
            attachments = cs.files.mapNotNull { a ->
                (a as? DeskAttachment.Linked)?.let { j(AttachmentMapper.resourceLink(it.mapped, it.size, it.mime, ctx.bridgePlatform.orEmpty())) }
            },
            steer = steer && running,
        )
        cs.setText("")
        cs.images = emptyList()
        cs.files = emptyList()
        sent()
    }
    fun send() {
        if (!canSend) return
        when (kind) {
            DraftKind.SideQuestion -> { clearComposerError(); model.askSideQuestion(store, ComposerLogic.sideQuestion(cs.draft.text)); cs.setText(""); cs.launchTick++ }
            DraftKind.Shell -> { clearComposerError(); model.runShell(store, ComposerLogic.shellCommand(cs.draft.text)); cs.setText(""); sent() }
            DraftKind.Message -> sendDraft(false)
        }
    }

    LaunchedEffect(running, store.turnStartedAtMs) { store.forgetRemovedQueued() }
    var wasRunning by remember(sessionId) { mutableStateOf(running) }
    LaunchedEffect(running) {
        val stop = store.lastStopReason
        if (wasRunning && !running && (stop == null || stop == "end_turn")) cs.settleTick++
        wasRunning = running
    }

    // new / fork / undo
    var startingNew by remember { mutableStateOf(false) }
    var undoTarget by remember(sessionId) { mutableStateOf<UndoTarget?>(null) }
    var subagentOpen by remember(sessionId) { mutableStateOf<String?>(null) }
    var telemetryOpen by remember { mutableStateOf(false) }
    var customReview by remember { mutableStateOf(false) }
    val canUndoBase = state.canUndo(agent) && agentReady && attached && !running && !shellRunning && lockedBy == null
    val forkSupported = state.canFork(agent)
    val canFork = forkSupported && agentReady && attached && !running && !shellRunning && lockedBy == null && store.entries.isNotEmpty() && !startingNew
    val startFailed = stringResource(Res.string.chatd_couldnt_start)
    val forkedLabel = stringResource(Res.string.chatd_forked_conversation)
    fun startNewHere() {
        val folder = cwd ?: return
        if (startingNew) return
        startingNew = true
        scope.launch {
            try {
                val workspace = model.state.value.workspaceOf(sessionId)
                val id = model.newSession(workspace?.root ?: folder, agent, workspace = workspace)
                openSession(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                DesktopToasts.show(startFailed + ": " + desktopErrorText(e), LeashIcons.warning)
            } finally {
                startingNew = false
            }
        }
    }
    fun forkConversation(seq: Int? = null, messageId: String? = null) {
        if (!canFork) return
        startingNew = true
        scope.launch {
            try {
                val id = model.forkSession(store, seq, messageId)
                DesktopToasts.show(forkedLabel, LeashIcons.subagent)
                openSession(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                DesktopToasts.show(desktopErrorText(e), LeashIcons.warning)
            } finally {
                startingNew = false
            }
        }
    }
    fun review(peer: String) {
        scope.launch {
            try {
                startSecondOpinion(model, state, store, peer)?.let { nav.openSplitView(it) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                DesktopToasts.show(desktopErrorText(e), LeashIcons.warning)
            }
        }
    }

    toolbar(ChatPaneActions(::startNewHere, { forkConversation() }, canFork, forkSupported, startingNew) {
        val t = if (cs.draft.text.startsWith("!")) cs.draft.text else "!" + cs.draft.text
        cs.setText(t)
        cs.requestFocus()
    })

    val reduced = LocalReduceMotion.current
    val linkMenu = remember(store) { DesktopLinkMenu({ store.sessionId }, { store.agent }) }
    CompositionLocalProvider(
        LocalReturnFocus provides cs::requestFocus,
        LocalChatVersion provides version,
        LocalTranscript provides Transcript(agent, sessionId),
        LocalOpenChanges provides { nav.inspectChanges(it) },
        LocalLinkMenu provides linkMenu,
    ) {
        // Ctrl+. stops the running turn from anywhere in the conversation (ios ChatView's hidden ⌘. button)
        Column(modifier.fillMaxSize().background(Desk.colors.canvas).onPreviewKeyEvent { e ->
            val stop = e.type == KeyEventType.KeyDown && e.isCtrlPressed && e.key == Key.Period && store.running
            if (stop) model.cancel(store)
            stop
        }) {
            DesktopTranscript(
                model = model, state = state, store = store, items = items, listState = listState,
                pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = scrollToEndTick, bottomInset = 12.dp,
                blocked = blocked, agentReady = agentReady, composerEnabled = composerEnabled,
                canUndoBase = canUndoBase, canForkBase = canFork, onUndoTarget = { undoTarget = it },
                onForkAnswer = { seq, messageId -> forkConversation(seq, messageId) },
                onOpenSubagent = { subagentOpen = it },
                onStarter = { prompt -> if (composerEnabled) { model.send(store, prompt); sent() } },
                onOpenProjectTask = { projectId, taskId ->
                    nav.selection = DesktopNavigation.projectTag(projectId)
                    shell.projectDrafts(projectId).openTask(taskId)
                },
                modifier = Modifier.weight(1f),
            )
            // the dock: requests, running agents, side questions, the queue, the palette, then the composer card
            Column(
                Modifier.align(Alignment.CenterHorizontally).widthIn(max = READING_WIDTH + 32.dp).fillMaxWidth()
                    .padding(start = 16.dp, end = 16.dp, bottom = 14.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                AnimatedVisibility(pending.isNotEmpty(), enter = Motion.materializeEnter(reduced), exit = Motion.materializeExit(reduced)) {
                    val first = permissions.firstOrNull()
                    if (first != null) RequestTray(model, first, 1, permissions.size, showsAgent = true, onOpenSubagent = { _, child -> subagentOpen = child })
                    else questions.firstOrNull()?.let { DesktopQuestionTray(model, it, 1, questions.size) }
                }
                AnimatedVisibility(subagents.isNotEmpty(), enter = Motion.materializeEnter(reduced), exit = Motion.materializeExit(reduced)) {
                    if (subagents.isNotEmpty()) SubagentsTray(subagents, collapsed = trayVisible) { subagentOpen = it }
                }
                AnimatedVisibility(sideQuestions.isNotEmpty(), enter = Motion.materializeEnter(reduced), exit = Motion.materializeExit(reduced)) {
                    sideQuestions.firstOrNull()?.let { sq ->
                        SideQuestionTray(sq, 1, sideQuestions.size, collapsed = trayVisible, problemText = ::problemText, close = { model.closeSideQuestion(store, sq.id) })
                    }
                }
                AnimatedVisibility(queued.isNotEmpty() || removedQueued != null, enter = Motion.materializeEnter(reduced), exit = Motion.materializeExit(reduced)) {
                    if (queued.isNotEmpty() || removedQueued != null) QueueTray(
                        items = queued, rows = queueRows(queued, removedQueued), running = running, canSteer = state.steers(agent),
                        collapsed = trayVisible, enabled = composerEnabled,
                        edit = { q -> model.unqueue(store, q); cs.requestFocus() },
                        delete = { q -> model.removeQueued(store, q) },
                        sendNow = { store.composerError = null; model.sendQueued(store); pinned = true },
                        undo = { model.undoRemoveQueued(store) },
                    )
                }
                AnimatedVisibility(commands.isNotEmpty(), enter = Motion.materializeEnter(reduced), exit = Motion.materializeExit(reduced)) {
                    if (commands.isNotEmpty()) CommandPalette(commands, compact = trayVisible || queued.isNotEmpty() || sideQuestions.isNotEmpty()) { cmd ->
                        cs.setText("/" + cmd.name + " ")
                        cs.requestFocus()
                    }
                }
                Box(Modifier.projectThreadCapsuleAnchor(sessionId)) {
                    LiveTelemetryPill(store = store, composerFocused = cs.focused, trayVisible = trayVisible, settleTick = cs.settleTick, onTap = { telemetryOpen = true })
                }
                val promptSuggestion = store.promptSuggestions.firstOrNull()?.takeIf { composerEnabled && !running && !trayVisible && queued.isEmpty() }
                DesktopComposer(
                    store = store, cs = cs, placeholder = placeholder, kind = kind, enabled = canWrite, canSend = canSend,
                    canSteer = state.steers(agent), trayVisible = trayVisible, error = composerError, modeStatus = modeStatus,
                    pickedCommand = pickedCommand, promptSuggestion = promptSuggestion, hostContext = ctx,
                    onSend = ::send, onStop = { model.cancel(store) }, onSendNext = { sendDraft(true) },
                    onDismissError = ::clearComposerError, onDropFiles = { takeFiles(it) }, onPaste = ::paste,
                ) {
                    DesktopComposerBar(
                        model = model, state = state, store = store, cs = cs, kind = kind, enabled = composerEnabled, canWrite = canWrite,
                        onPickPhotos = if (imageInput && cs.images.size < AttachmentPolicy.MAX_PHOTOS) ({ pickFiles() }) else null,
                        onPickFiles = ::pickFiles,
                        onSecondOpinion = ::review,
                        onCustomSecondOpinion = { customReview = true },
                        onOpenQuota = { nav.showQuota = true },
                    )
                }
            }
        }

        if (telemetryOpen) DesktopTelemetrySheet(store) { telemetryOpen = false }
        if (customReview) DesktopSecondOpinionSheet(model, store, onDismiss = { customReview = false }, onCreated = { id -> customReview = false; nav.openSplitView(id) })
        subagentOpen?.let { child -> DesktopSubagentSheet(model, sessionId, child, onDismiss = { subagentOpen = null }, onOpenSubagent = { subagentOpen = it }) }
        undoTarget?.let { target ->
            val toastRewound = stringResource(Res.string.chatd_undo_toast_rewound)
            val toastBranched = stringResource(Res.string.chatd_undo_toast_branched)
            DesktopUndoSheet(model, store, target, onDismiss = { undoTarget = null }) { result ->
                scope.launch {
                    val msg = when {
                        result.filesReverted && result.revertedFileCount > 0 && result.mode == UndoKind.Rewind -> getString(Res.string.chatd_undo_toast_rewound_files, result.revertedFileCount.toString())
                        result.filesReverted && result.revertedFileCount > 0 -> getString(Res.string.chatd_undo_toast_branched_files, result.revertedFileCount.toString())
                        result.mode == UndoKind.Rewind -> toastRewound
                        else -> toastBranched
                    }
                    DesktopToasts.show(msg, LeashIcons.undo)
                }
                val newId = result.newSessionId
                if (newId != null) openSession(newId) else cs.requestFocus()
            }
        }
    }
}
