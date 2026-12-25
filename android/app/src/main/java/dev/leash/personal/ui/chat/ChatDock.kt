package dev.leash.personal.ui.chat

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AgentCommand
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.LiveTelemetryPhase
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.QueuedMessage
import dev.leash.personal.core.RemovedQueued
import dev.leash.personal.core.SideQuestion
import dev.leash.personal.core.SubagentItem
import dev.leash.personal.core.liveTelemetrySnapshot
import dev.leash.personal.core.voice.AndroidVoiceInput
import dev.leash.personal.ui.components.errorWords
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LivingHorizonBar
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.components.DockFade
import dev.leash.personal.ui.design.components.dockInsets
import dev.leash.personal.ui.voice.VoiceButton
import dev.leash.personal.ui.voice.VoiceInPlaceField
import dev.leash.personal.ui.voice.VoiceStatusBar

/**
 * Floating bottom dock hosting the exact iOS tray stack:
 * Approval/Question -> Subagents -> SideQuestion -> Queue -> CommandPalette -> LiveTelemetryPill -> ComposerSlab -> ChipRow.
 */
@Composable
internal fun ChatDock(
    model: AppModel,
    state: AppState,
    store: ChatStore,
    sessionId: String,
    agent: String,
    pending: List<PendingRequest>,
    subagents: List<SubagentItem>,
    sideQuestions: List<SideQuestion>,
    queued: List<QueuedMessage>,
    removedQueued: RemovedQueued?,
    commands: List<AgentCommand>,
    promptSuggestions: List<String>,
    trayVisible: Boolean,
    running: Boolean,
    composerEnabled: Boolean,
    composerFocused: Boolean,
    draft: TextFieldValue,
    onDraftChange: (TextFieldValue) -> Unit,
    placeholder: String,
    canSend: Boolean,
    kind: DraftKind,
    images: List<ByteArray>,
    files: List<PendingFile>,
    uploading: Boolean,
    composerError: String?,
    pickedCommand: AgentCommand?,
    modeStatus: ModeStatus?,
    addActions: ComposerAddActions,
    focusRequester: FocusRequester,
    launchTick: Int,
    settleTick: Int,
    onFocusChanged: (Boolean) -> Unit,
    onRemoveImage: (Int) -> Unit,
    onRemoveFile: (PendingFile) -> Unit,
    onSend: () -> Unit,
    onStop: () -> Unit,
    onSendNext: () -> Unit,
    onSendQueued: () -> Unit,
    onDismissError: () -> Unit,
    onLeaveMode: () -> Unit,
    onOpenSubagent: (root: String, child: String) -> Unit,
    onOpenTelemetry: () -> Unit,
    onVoiceStartCapture: () -> Unit = {},
    onVoiceError: (String) -> Unit = {},
    onVoiceMissingApiKey: () -> Unit = {},
    onHeightChanged: (Int) -> Unit,
    buzz: (Haptic) -> Unit,
    modifier: Modifier = Modifier,
) {
    val reduced = LocalReduceMotion.current
    val context = LocalContext.current
    val errors = errorWords()
    val voiceSnap by AndroidVoiceInput.shared.state.collectAsStateWithLifecycle()
    val voiceOwner = "chat.$sessionId"
    val voiceActive = voiceSnap.isRecording(voiceOwner)
    val voiceCapturing = voiceSnap.isActivelyCapturing(voiceOwner)
    val agentTint = Leash.colors.agentTint(agent)
    val hasAttachments = images.isNotEmpty() || files.isNotEmpty()
    val hasDraft = ComposerLogic.hasDraft(draft.text, hasAttachments)
    val horizonSnap = if (running) store.liveTelemetrySnapshot() else null
    val promptSuggestion = promptSuggestions.firstOrNull()?.takeIf {
        composerEnabled && !running && !trayVisible && !hasDraft && queued.isEmpty() && !voiceActive && commands.isEmpty()
    }
    fun acceptPromptSuggestion(): Boolean {
        val text = promptSuggestion ?: return false
        onDraftChange(TextFieldValue(text, TextRange(text.length)))
        focusRequester.requestFocus()
        buzz(Haptic.Selection)
        return true
    }

    Box(modifier.fillMaxWidth().onSizeChanged { onHeightChanged(it.height) }) {
        DockFade()
        Column(
            Modifier.fillMaxWidth().dockInsets().padding(top = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(Modifier.padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                AnimatedVisibility(
                    visible = pending.isNotEmpty(),
                    enter = Motion.materializeEnter(reduced),
                    exit = Motion.materializeExit(reduced),
                ) {
                    RequestStack(model, pending, showsAgent = { true }, onOpenSubagent = onOpenSubagent)
                }
                AnimatedVisibility(
                    visible = subagents.isNotEmpty(),
                    enter = Motion.materializeEnter(reduced),
                    exit = Motion.materializeExit(reduced),
                ) {
                    if (subagents.isNotEmpty()) {
                        SubagentsTray(subagents, collapsed = trayVisible) { child -> onOpenSubagent(sessionId, child) }
                    }
                }
                AnimatedVisibility(
                    visible = sideQuestions.isNotEmpty(),
                    enter = Motion.materializeEnter(reduced),
                    exit = Motion.materializeExit(reduced),
                ) {
                    sideQuestions.firstOrNull()?.let { sq ->
                        SideQuestionTray(
                            sq, 1, sideQuestions.size, collapsed = trayVisible,
                            problemText = { errors.problemText(it) },
                            close = { model.closeSideQuestion(store, sq.id); buzz(Haptic.Selection) },
                        )
                    }
                }
                AnimatedVisibility(
                    visible = queued.isNotEmpty() || removedQueued != null,
                    enter = Motion.materializeEnter(reduced),
                    exit = Motion.materializeExit(reduced),
                ) {
                    if (queued.isNotEmpty() || removedQueued != null) {
                        QueueTray(
                            items = queued,
                            rows = queueRows(queued, removedQueued),
                            running = running,
                            canSteer = state.steers(agent),
                            collapsed = trayVisible,
                            enabled = composerEnabled,
                            edit = { q -> model.unqueue(store, q); focusRequester.requestFocus(); buzz(Haptic.Selection) },
                            delete = { q -> model.removeQueued(store, q); buzz(Haptic.Selection) },
                            sendNow = onSendQueued,
                            undo = { model.undoRemoveQueued(store); buzz(Haptic.Selection) },
                        )
                    }
                }
                AnimatedVisibility(
                    visible = commands.isNotEmpty(),
                    enter = Motion.materializeEnter(reduced),
                    exit = Motion.materializeExit(reduced),
                ) {
                    if (commands.isNotEmpty()) {
                        CommandPalette(commands, compact = trayVisible || queued.isNotEmpty() || sideQuestions.isNotEmpty()) { cmd ->
                            val t = "/" + cmd.name + " "
                            onDraftChange(TextFieldValue(t, TextRange(t.length)))
                            focusRequester.requestFocus()
                            buzz(Haptic.Selection)
                        }
                    }
                }
                LiveTelemetryPill(
                    store = store,
                    composerFocused = composerFocused,
                    trayVisible = trayVisible,
                    settleTick = settleTick,
                    onTap = onOpenTelemetry,
                )
                AnimatedVisibility(
                    visible = promptSuggestion != null,
                    enter = Motion.materializeEnter(reduced),
                    exit = Motion.materializeExit(reduced),
                ) {
                    promptSuggestion?.let { text ->
                        PromptSuggestionBar(text, agentTint) { acceptPromptSuggestion() }
                    }
                }
                ComposerSlab(
                    value = draft,
                    onValueChange = onDraftChange,
                    placeholder = placeholder,
                    enabled = composerEnabled,
                    running = running,
                    canSend = canSend,
                    canSteer = state.steers(agent),
                    kind = kind,
                    hasAttachments = hasAttachments,
                    error = composerError,
                    commandStatus = pickedCommand,
                    modeStatus = modeStatus,
                    attachments = if (hasAttachments && kind == DraftKind.Message) ({
                        ComposerAttachments(images, files, uploading, onRemoveImage = onRemoveImage, onRemoveFile = onRemoveFile)
                    }) else null,
                    add = addActions,
                    focusRequester = focusRequester,
                    onFocusChanged = onFocusChanged,
                    onSend = onSend,
                    onStop = onStop,
                    onSendNext = onSendNext,
                    onDismissError = onDismissError,
                    onLeaveMode = onLeaveMode,
                    onTab = ::acceptPromptSuggestion,
                    launchTick = launchTick,
                    voiceStatus = if (voiceCapturing) ({
                        VoiceStatusBar(
                            model = model,
                            ownerId = voiceOwner,
                            tint = agentTint,
                            onCycleLocale = {
                                AndroidVoiceInput.shared.cycleLocale(
                                    model = model,
                                    context = context,
                                    currentDraft = draft.text,
                                    onDraftUpdate = { onDraftChange(TextFieldValue(it, TextRange(it.length))) },
                                    onError = onVoiceError,
                                )
                            },
                        )
                    }) else null,
                    voiceFieldOverlay = if (voiceActive) ({ style ->
                        VoiceInPlaceField(
                            snap = voiceSnap,
                            ownerId = voiceOwner,
                            onStop = { AndroidVoiceInput.shared.stop(it) },
                            textStyle = style,
                            tint = agentTint,
                            onTapToEdit = { focusRequester.requestFocus() },
                        )
                    }) else null,
                    voiceAction = if (ComposerLogic.showsVoiceButton(running, draft.text, kind, recording = voiceCapturing)) ({
                        VoiceButton(
                            model = model,
                            ownerId = voiceOwner,
                            currentDraft = draft.text,
                            enabled = composerEnabled,
                            onDraftUpdate = { onDraftChange(TextFieldValue(it, TextRange(it.length))) },
                            onStartCapture = onVoiceStartCapture,
                            onError = onVoiceError,
                            onMissingApiKey = onVoiceMissingApiKey,
                        )
                    }) else null,
                    topBar = {
                        LivingHorizonBar(
                            agentId = agent,
                            running = running,
                            phase = horizonSnap?.phase ?: LiveTelemetryPhase.Thinking,
                            tokensPerSecond = horizonSnap?.displayTps ?: 0.0,
                            hasPendingAttention = pending.isNotEmpty(),
                            launchTick = launchTick,
                            settleTick = settleTick,
                        )
                    },
                )
            }
            AnimatedVisibility(!trayVisible, enter = Motion.layoutEnter(reduced), exit = Motion.layoutExit(reduced)) {
                ChipRow(model, store, composerEnabled, composerFocused = composerFocused, onOpenTelemetry = onOpenTelemetry)
            }
        }
    }
}
