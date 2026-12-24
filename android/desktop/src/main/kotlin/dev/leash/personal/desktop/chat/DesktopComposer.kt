package dev.leash.personal.desktop.chat

import dev.leash.personal.desktop.team.TeamAura
import dev.leash.personal.desktop.ui.deskShadow
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.DragData
import androidx.compose.ui.draganddrop.dragData
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.core.AgentCommand
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.LiveTelemetryPhase
import dev.leash.personal.core.Problem
import dev.leash.personal.core.liveTelemetrySnapshot
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.chatd_drop_files
import dev.leash.personal.desktop.res.chatd_linked_in_place
import dev.leash.personal.desktop.res.chatd_remove_attachment
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.chat.ActionGlyph
import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.chat.ComposerLogic
import dev.leash.personal.ui.chat.DraftKind
import dev.leash.personal.ui.chat.ModeStatus
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LivingHorizonBar
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.SendButton
import dev.leash.personal.ui.design.components.SendGlyph
import dev.leash.personal.ui.markdown.decodeImageBitmap
import dev.leash.personal.ui.res.accept_suggestion
import dev.leash.personal.ui.res.command_status
import dev.leash.personal.ui.res.dismiss
import dev.leash.personal.ui.res.remove_photo
import dev.leash.personal.ui.res.run
import dev.leash.personal.ui.res.send
import dev.leash.personal.ui.res.send_next
import dev.leash.personal.ui.res.stop
import dev.leash.personal.ui.voice.VoiceInPlaceField
import java.io.File
import java.net.URI
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

/** One conversation's composer: the draft, attachments and the ticks its animations follow. Kept per conversation by the chat view. */
class DeskComposerState(initialDraft: String) {
    var draft by mutableStateOf(TextFieldValue(initialDraft, TextRange(initialDraft.length)))
    var images by mutableStateOf<List<ByteArray>>(emptyList())
    var files by mutableStateOf<List<DeskAttachment>>(emptyList())
    var uploading by mutableStateOf(false)
    var uploadError by mutableStateOf<Problem?>(null)
    var focused by mutableStateOf(false)
    var launchTick by mutableIntStateOf(0)
    var settleTick by mutableIntStateOf(0)
    val focus = FocusRequester()

    val hasAttachments: Boolean get() = images.isNotEmpty() || files.isNotEmpty()

    fun setText(t: String) {
        draft = TextFieldValue(t, TextRange(t.length))
    }

    fun requestFocus() {
        runCatching { focus.requestFocus() }
    }
}

/**
 * The Mac's one composer card (ios ChatView+MacComposer): what the composer is in (an error, shell, side question, a
 * command) with the attachments on top, the field, and the control bar along the bottom. Enter sends and Shift+Enter (or
 * Alt+Enter) starts a new line, as on the Mac; an input method's Enter (composing Chinese) only confirms. Ctrl+V takes copied
 * files and images too; files dropped from File Explorer are attached.
 */
@OptIn(ExperimentalFoundationApi::class, ExperimentalComposeUiApi::class)
@Composable
internal fun DesktopComposer(
    store: ChatStore,
    cs: DeskComposerState,
    placeholder: String,
    kind: DraftKind,
    enabled: Boolean,
    canSend: Boolean,
    canSteer: Boolean,
    trayVisible: Boolean,
    error: String?,
    modeStatus: ModeStatus?,
    pickedCommand: AgentCommand?,
    promptSuggestion: String? = null,
    hostContext: AttachmentMapper.HostContext,
    onSend: () -> Unit,
    onStop: () -> Unit,
    onSendNext: () -> Unit,
    onDismissError: () -> Unit,
    onDropFiles: (List<File>) -> Unit,
    onPaste: () -> Boolean,
    bar: @Composable RowScope.() -> Unit,
) {
    // voice (ios ChatView+Chrome / +Actions): Ctrl+Shift+M dictates into the selected conversation's composer, a send
    // drops the words still in flight, and leaving or switching the conversation finishes the dictation
    val shell = LocalDesktopShell.current
    val voice = shell.voice
    val voiceOwner = "chat." + store.sessionId
    val voiceSnap by voice.state.collectAsState()
    val voiceActive = voiceSnap.isRecording(voiceOwner)
    val voiceTick = shell.navigation.voiceToggleTick
    val seenTick = remember { intArrayOf(voiceTick) }
    LaunchedEffect(voiceTick) {
        if (voiceTick == seenTick[0]) return@LaunchedEffect
        seenTick[0] = voiceTick
        if (kind != DraftKind.Message || !enabled || shell.navigation.selection != store.sessionId) return@LaunchedEffect
        cs.requestFocus()
        voice.toggle(shell.model, voiceOwner, cs.draft.text, cs::setText)
    }
    DisposableEffect(voiceOwner) { onDispose { voice.stopIfRecording(voiceOwner) } }
    val send = { voice.stopIfRecording(voiceOwner, skipFinalDecode = true); onSend() }
    val sendNext = { voice.stopIfRecording(voiceOwner, skipFinalDecode = true); onSendNext() }
    val c = Leash.colors
    val agentTint = c.agentTint(store.agent)
    val shape = ContinuousShape(DeskRadius.composer)
    var dropTargeted by remember { mutableStateOf(false) }
    val running = store.running
    val isShell = kind == DraftKind.Shell
    val isBtw = kind == DraftKind.SideQuestion
    val tint = when {
        dropTargeted -> c.accent.copy(alpha = 0.10f)
        isShell -> c.shell.copy(alpha = 0.10f)
        isBtw -> c.accent.copy(alpha = 0.08f)
        else -> Color.Transparent
    }
    val dropTarget = remember(enabled, kind) {
        object : DragAndDropTarget {
            override fun onEntered(event: DragAndDropEvent) { dropTargeted = true }
            override fun onExited(event: DragAndDropEvent) { dropTargeted = false }
            override fun onEnded(event: DragAndDropEvent) { dropTargeted = false }
            override fun onDrop(event: DragAndDropEvent): Boolean {
                dropTargeted = false
                val data = event.dragData() as? DragData.FilesList ?: return false
                val files = data.readFiles().mapNotNull { runCatching { File(URI(it)) }.getOrNull() }
                if (files.isEmpty()) return false
                onDropFiles(files)
                return true
            }
        }
    }
    val border by animateColorAsState(
        when {
            dropTargeted -> agentTint
            cs.focused && isShell -> c.shell.copy(alpha = 0.65f)
            cs.focused -> agentTint.copy(alpha = if (running || trayVisible) 0.35f else 0.7f)
            else -> Desk.colors.promptBorder
        },
        Motion.quick(),
    )
    // ios macComposer: the agent's aura as the focus ring (dimmed while a turn runs or a tray asks), the shell's own colour
    val auraRing = cs.focused && !dropTargeted && !isShell
    val ringAlpha = if (running || trayVisible) 0.42f else 1f
    Box(
        Modifier.fillMaxWidth()
            // ios macGlassShadow: a quiet lift at rest, the agent's glow while typing
            .deskShadow(
                shape,
                if (cs.focused) agentTint.copy(alpha = 0.14f) else Color.Black.copy(alpha = 0.06f),
                if (cs.focused) 18.dp else 10.dp,
                y = 4.dp,
            )
            .dragAndDropTarget(shouldStartDragAndDrop = { enabled && kind == DraftKind.Message && it.dragData() is DragData.FilesList }, target = dropTarget)
            .clip(shape)
            .background(Desk.colors.cardBg, shape)
            .background(tint, shape)
            .then(
                if (auraRing) {
                    val aura = listOf(TeamAura.color(store.agent, c), TeamAura.secondary(store.agent, c)).map { it.copy(alpha = ringAlpha) }
                    Modifier.border(1.4.dp, Brush.horizontalGradient(aura), shape)
                } else {
                    Modifier.border(if (dropTargeted || cs.focused) 1.4.dp else 1.dp, border, shape)
                },
            ),
    ) {
        Column(Modifier.fillMaxWidth()) {
            Banners(cs, kind, error, modeStatus, pickedCommand, hostContext, onDismissError)
            Field(cs, placeholder, promptSuggestion, kind, enabled, send, onPaste, voiceActive) {
                VoiceInPlaceField(
                    voiceSnap, voiceOwner, onStop = voice::stop, textStyle = it, tint = agentTint,
                    statusStyle = DeskType.of(12f, FontWeight.Medium), onTapToEdit = cs::requestFocus,
                )
            }
            Row(
                Modifier.fillMaxWidth().heightIn(min = 36.dp).padding(start = 8.dp, end = 8.dp, bottom = 7.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                bar()
                ActionButtons(cs, kind, running, canSend, canSteer, send, onStop, sendNext)
            }
        }
        val snap = if (running) store.liveTelemetrySnapshot() else null
        LivingHorizonBar(
            agentId = store.agent, running = running, phase = snap?.phase ?: LiveTelemetryPhase.Thinking,
            tokensPerSecond = snap?.displayTps ?: 0.0, hasPendingAttention = trayVisible,
            launchTick = cs.launchTick, settleTick = cs.settleTick, height = 2.25.dp,
            modifier = Modifier.align(Alignment.TopCenter).fillMaxWidth(),
        )
        if (dropTargeted) Row(
            Modifier.align(Alignment.Center).background(c.bgBase.copy(alpha = 0.92f), CircleShape).padding(horizontal = 12.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(LeashIcons.plus, null, Modifier.size(13.dp), tint = agentTint)
            Text(stringResource(Res.string.chatd_drop_files), style = DeskType.composerControl, color = c.textPrimary)
        }
    }
}

@Composable
private fun Banners(
    cs: DeskComposerState,
    kind: DraftKind,
    error: String?,
    modeStatus: ModeStatus?,
    pickedCommand: AgentCommand?,
    hostContext: AttachmentMapper.HostContext,
    onDismissError: () -> Unit,
) {
    val c = Leash.colors
    val attachments = cs.hasAttachments && kind == DraftKind.Message
    if (error == null && modeStatus == null && pickedCommand == null && !attachments) return
    Column(Modifier.fillMaxWidth().padding(start = 10.dp, end = 10.dp, top = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (error != null) StatusLine(error, LeashIcons.failed, c.danger, onDismiss = onDismissError)
        if (modeStatus != null) StatusLine(modeStatus.text, modeStatus.icon, modeStatus.color, busy = modeStatus.busy)
        if (pickedCommand != null && modeStatus == null) {
            StatusLine(stringResource(SharedRes.string.command_status, pickedCommand.name, pickedCommand.hint.orEmpty()), LeashIcons.command, c.textSecondary)
        }
        if (attachments) AttachmentFlow(cs, hostContext)
    }
}

@Composable
private fun StatusLine(text: String, icon: ImageVector, tint: Color, busy: Boolean = false, onDismiss: (() -> Unit)? = null) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (busy) Spinner(size = 11.dp) else Icon(icon, null, Modifier.size(13.dp), tint = tint)
        Text(text, Modifier.weight(1f), style = DeskType.trayDetail, color = tint, maxLines = 4, overflow = TextOverflow.Ellipsis)
        if (onDismiss != null) {
            val label = stringResource(SharedRes.string.dismiss)
            Icon(LeashIcons.close, label, Modifier.size(18.dp).pressable(onClickLabel = label, onClick = onDismiss).padding(3.dp), tint = Leash.colors.textTertiary)
        }
    }
}

/** The attachments wrapped onto as many rows as they need, up to three and a half rows, then scrolling (ios MacAttachmentFlow). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AttachmentFlow(cs: DeskComposerState, hostContext: AttachmentMapper.HostContext) {
    val c = Leash.colors
    val rowShape = ContinuousShape(DeskRadius.row)
    Box(Modifier.heightIn(max = (44 * 3.5f + 18).dp).verticalScroll(rememberScrollState())) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            cs.images.forEachIndexed { i, data ->
                val bmp = remember(data) { decodeImageBitmap(data, 160) }
                Box(Modifier.size(48.dp)) {
                    if (bmp != null) Image(bmp, null, Modifier.size(44.dp).clip(rowShape).border(1.dp, Desk.colors.sunkenBorder, rowShape), contentScale = ContentScale.Crop)
                    RemoveBadge(stringResource(SharedRes.string.remove_photo), Modifier.align(Alignment.TopEnd)) { cs.images = cs.images.filterIndexed { j, _ -> j != i } }
                }
            }
            cs.files.forEach { f ->
                val linked = f as? DeskAttachment.Linked
                val tip = linked?.let { stringResource(Res.string.chatd_linked_in_place, AttachmentMapper.compactFolderLabel(it.mapped.agentPath, hostContext.localHome, hostContext.localPlatform)) }
                val chip = @Composable {
                    Row(
                        Modifier.height(44.dp).widthIn(max = 240.dp).background(Desk.colors.sunkenBg, rowShape).border(1.dp, Desk.colors.sunkenBorder, rowShape).padding(start = 10.dp, end = 4.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        if (cs.uploading && f is DeskAttachment.Upload) Spinner(size = 12.dp)
                        else Icon(if (linked?.mapped?.isDirectoryHint == true) LeashIcons.folder else LeashIcons.file, null, Modifier.size(15.dp), tint = c.textSecondary)
                        Column(Modifier.weight(1f, fill = false)) {
                            Text(f.name, style = DeskType.of(12f, androidx.compose.ui.text.font.FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                            val sub = when (f) {
                                is DeskAttachment.Upload -> dev.leash.personal.core.FileLimits.sizeText(f.file.size.toLong())
                                is DeskAttachment.Linked -> AttachmentMapper.compactFolderLabel(f.mapped.agentPath, hostContext.localHome, hostContext.localPlatform)
                            }
                            Text(sub, style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                        }
                        val label = stringResource(Res.string.chatd_remove_attachment)
                        Icon(LeashIcons.close, label, Modifier.size(22.dp).pressable(onClickLabel = label) {
                            cs.files = cs.files.filter { it.id != f.id }
                            cs.uploadError = null
                        }.padding(5.dp), tint = c.textTertiary)
                    }
                }
                if (tip != null) DeskTooltip(tip) { chip() } else chip()
            }
        }
    }
}

@Composable
private fun RemoveBadge(label: String, modifier: Modifier, onClick: () -> Unit) {
    Box(
        modifier.size(18.dp).offset(x = 2.dp, y = (-2).dp).background(Color.Black.copy(alpha = 0.6f), CircleShape).pressable(onClickLabel = label, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) { Icon(LeashIcons.close, label, Modifier.size(11.dp), tint = Color.White) }
}

@Composable
private fun Field(cs: DeskComposerState, placeholder: String, promptSuggestion: String?, kind: DraftKind, enabled: Boolean, onSend: () -> Unit, onPaste: () -> Boolean, voiceActive: Boolean, voiceField: @Composable (TextStyle) -> Unit) {
    val c = Leash.colors
    val mono = kind == DraftKind.Shell
    val style = DeskType.of(14f).copy(color = c.textPrimary, lineHeight = 20.sp, fontFamily = if (mono) FontFamily.Monospace else FontFamily.Default)
    val suggestion = if (cs.draft.text.isEmpty() && !cs.hasAttachments && !voiceActive) promptSuggestion else null
    val acceptLabel = stringResource(SharedRes.string.accept_suggestion)
    Box(Modifier.fillMaxWidth().heightIn(min = 42.dp).padding(start = 14.dp, end = 14.dp, top = 12.dp, bottom = 8.dp)) {
        // while dictating the field stays (it keeps the card's height) but the voice surface is drawn in its place
        Box(Modifier.alpha(if (voiceActive) 0f else 1f)) {
            if (cs.draft.text.isEmpty()) {
                if (suggestion != null) {
                    Text(
                        suggestion,
                        style = style.copy(color = c.textTertiary),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.fillMaxWidth().padding(end = 42.dp),
                    )
                } else {
                    Text(placeholder, style = style.copy(color = c.textTertiary), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            BasicTextField(
                value = cs.draft,
                onValueChange = { cs.draft = it },
                enabled = enabled,
                textStyle = style,
                cursorBrush = SolidColor(c.accent),
                minLines = 1,
                maxLines = 10,
                modifier = Modifier.fillMaxWidth()
                    .focusRequester(cs.focus)
                    .onFocusChanged { cs.focused = it.isFocused }
                    .semantics { contentDescription = placeholder }
                    .onPreviewKeyEvent { e ->
                        if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                        when {
                            // Tab accepts the predicted next prompt when the draft is empty (like native Claude Code)
                            e.key == Key.Tab && cs.draft.text.isEmpty() && !e.isShiftPressed && !e.isCtrlPressed && !e.isAltPressed && !e.isMetaPressed && suggestion != null -> {
                                cs.setText(suggestion)
                                true
                            }
                            // Enter sends; Shift/Alt+Enter is a new line; an input method composing (Chinese) keeps its Enter
                            (e.key == Key.Enter || e.key == Key.NumPadEnter) && cs.draft.composition == null && !e.isShiftPressed && !e.isAltPressed -> {
                                onSend()
                                true
                            }
                            (e.key == Key.Enter || e.key == Key.NumPadEnter) && e.isAltPressed -> {
                                val v = cs.draft
                                val t = v.text.replaceRange(v.selection.min, v.selection.max, "\n")
                                cs.draft = TextFieldValue(t, TextRange(v.selection.min + 1))
                                true
                            }
                            e.key == Key.V && (e.isCtrlPressed || e.isMetaPressed) && !e.isShiftPressed -> onPaste()
                            else -> false
                        }
                    },
            )
            if (suggestion != null) {
                val badgeShape = ContinuousShape(4.dp)
                Box(
                    Modifier
                        .align(Alignment.TopEnd)
                        .background(Desk.colors.sunkenBg, badgeShape)
                        .border(1.dp, Desk.colors.sunkenBorder, badgeShape)
                        .pressable(onClickLabel = acceptLabel) {
                            cs.setText(suggestion)
                            cs.requestFocus()
                        }
                        .padding(horizontal = 5.dp, vertical = 1.dp),
                ) {
                    Text(
                        "Tab",
                        style = DeskType.of(10.5f, FontWeight.Medium).copy(fontFamily = FontFamily.Monospace),
                        color = c.textTertiary,
                    )
                }
            }
        }
        if (voiceActive) voiceField(style)
    }
}

/** Send / Stop in one circle (queues mid-turn; a right-click offers Send Next when the agent steers), and a small Stop beside it while a draft waits. */
@Composable
private fun ActionButtons(cs: DeskComposerState, kind: DraftKind, running: Boolean, canSend: Boolean, canSteer: Boolean, onSend: () -> Unit, onStop: () -> Unit, onSendNext: () -> Unit) {
    val reduced = LocalReduceMotion.current
    val text = cs.draft.text
    val glyph = ComposerLogic.glyph(running, text, canSend, cs.hasAttachments, kind)
    val secondaryStop = ComposerLogic.showsSecondaryStop(running, text, cs.hasAttachments)
    val steerable = ComposerLogic.offersSteer(running, text, cs.hasAttachments, kind, canSteer)
    val stopLabel = stringResource(SharedRes.string.stop)
    AnimatedVisibility(secondaryStop, enter = Motion.trailingPopEnter(reduced), exit = Motion.trailingPopExit(reduced)) {
        DeskTooltip(stopLabel) {
            Box(Modifier.size(28.dp).pressable(onClickLabel = stopLabel, onClick = onStop), contentAlignment = Alignment.Center) {
                Box(Modifier.size(10.dp).background(Leash.colors.textSecondary, ContinuousShape(2.dp)))
            }
        }
    }
    var menu by remember { mutableStateOf(false) }
    val sendNext = stringResource(SharedRes.string.send_next)
    Box {
        SendButton(
            when (glyph) {
                ActionGlyph.Stop -> SendGlyph.Stop; ActionGlyph.Send -> SendGlyph.Send; ActionGlyph.Disabled -> SendGlyph.Disabled
                ActionGlyph.Run -> SendGlyph.ShellRun; ActionGlyph.RunDisabled -> SendGlyph.ShellDisabled
            },
            when (glyph) { ActionGlyph.Stop -> stopLabel; ActionGlyph.Run, ActionGlyph.RunDisabled -> stringResource(SharedRes.string.run); else -> stringResource(SharedRes.string.send) },
            onClick = { if (glyph == ActionGlyph.Stop) onStop() else onSend() },
            onLongClick = if (steerable) ({ menu = true }) else null,
            launchTick = cs.launchTick,
            modifier = Modifier.secondaryClick(enabled = steerable) { menu = true },
        )
        LeashMenu(menu, { menu = false }) {
            LeashMenuItem(sendNext, { menu = false; onSendNext() }, icon = LeashIcons.send)
        }
    }
}

/** A right-click on this element (when [enabled]). */
fun Modifier.secondaryClick(enabled: Boolean = true, onClick: () -> Unit): Modifier = if (!enabled) this else pointerInput(onClick) {
    awaitPointerEventScope {
        while (true) {
            val ev = awaitPointerEvent()
            if (ev.type == PointerEventType.Press && ev.buttons.isSecondaryPressed) {
                ev.changes.forEach { it.consume() }
                onClick()
            }
        }
    }
}
