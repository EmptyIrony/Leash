package dev.leash.personal.ui.team

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.team.TEAM_NEEDS_FOLDER_CODE
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.text.errorText
import dev.leash.personal.text.res
import dev.leash.personal.ui.chat.AttachmentLoading
import dev.leash.personal.ui.chat.AttachmentPolicy
import dev.leash.personal.ui.chat.ComposerAttachments
import dev.leash.personal.ui.chat.MessageMenu
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.DockFade
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.dockInsets
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement

/** Isolated composer & hand-over state so typing never recomposes the timeline. */
class TeamComposerState {
    var draft by mutableStateOf("")
    var handOverTarget by mutableStateOf<String?>(null)
    var handOverFolder by mutableStateOf("")
    var handOverNeedsFolder by mutableStateOf(false)
    var handOverBusy by mutableStateOf(false)
    var handOverError by mutableStateOf<String?>(null)
    var images by mutableStateOf<List<ByteArray>>(emptyList())
    var files by mutableStateOf<List<PendingFile>>(emptyList())
    var uploading by mutableStateOf(false)
    val uploaded = mutableMapOf<String, JsonElement>()
    var composerError by mutableStateOf<String?>(null)
    var focusTick by mutableIntStateOf(0)

    val hasAttachments: Boolean get() = images.isNotEmpty() || files.isNotEmpty()

    fun beginHandOver(to: String, thread: TeamThread, board: TeamBoard) {
        handOverTarget = to
        handOverNeedsFolder = false
        handOverError = null
        handOverFolder = board.member(to)?.home.orEmpty()
        val ask = thread.ask
        if (draft.isEmpty() && !ask.isNullOrEmpty()) draft = ask
        focusTick += 1
    }

    fun switchTarget(member: TeamMember) {
        handOverTarget = member.id
        handOverNeedsFolder = false
        handOverFolder = member.home.orEmpty()
        handOverError = null
    }

    fun cancelHandOver() {
        handOverTarget = null
        handOverNeedsFolder = false
        handOverError = null
    }
}

/**
 * Floating bottom dock for `TeamThreadScreen`: docked approval/prompt/error trays,
 * inline Hand-Over tray, Done reopen bar, and glass composer slab with photo/file attachments.
 * Mirrors `IOSTeamThreadDock` & `IOSTeamThreadDock+Actions`.
 */
@Composable
fun TeamThreadDock(
    model: AppModel,
    team: TeamController,
    thread: TeamThread,
    board: TeamBoard,
    composer: TeamComposerState,
    actionError: String?,
    onDismissActionError: () -> Unit,
    onOpenSessionMode: (agent: String, sessionId: String) -> Unit,
    onReopen: () -> Unit,
    onSent: () -> Unit,
    onHeightChanged: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val isSample = team.isSample(state)
    val c = Leash.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()
    val reduced = LocalReduceMotion.current
    val focusRequester = remember { FocusRequester() }

    var addMenuOpen by remember { mutableStateOf(false) }
    var targetMenuOpen by remember { mutableStateOf(false) }
    var browsingFolder by remember { mutableStateOf(false) }
    var approvalFolder by remember { mutableStateOf<TeamApprovalFolderRequest?>(null) }

    LaunchedEffect(composer.focusTick) {
        if (composer.focusTick > 0) runCatching { focusRequester.requestFocus() }
    }

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(AttachmentPolicy.MAX_PHOTOS)) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val room = AttachmentPolicy.room(composer.images.size, uris.size)
            val loaded = uris.take(room).mapNotNull { AttachmentLoading.photo(context, it) }
            if (loaded.isNotEmpty()) {
                composer.images = composer.images + loaded
                haptics.touch(Haptic.Selection)
            }
        }
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val loaded = AttachmentLoading.files(context, uris)
            if (loaded.files.isNotEmpty()) {
                composer.files = composer.files + loaded.files
                haptics.touch(Haptic.Selection)
            }
            val issues = loaded.tooLarge + loaded.unreadable
            if (issues.isNotEmpty()) {
                composer.composerError = issues.joinToString(", ")
                haptics.touch(Haptic.Error)
            }
        }
    }

    val target = composer.handOverTarget ?: thread.holder ?: thread.usual ?: board.members.firstOrNull()?.id.orEmpty()
    val isHandOver = composer.handOverTarget != null
    val enabled = !thread.merged && thread.handoff == null
    val takesImages = state.agent(target)?.imageInput ?: state.imageInput
    val prompts = remember(board.prompts, thread.id) { board.prompts.filter { it.thread == thread.id } }

    val usualWord = TeamStrings.usual
    val presenceWord = TeamStrings.presenceWords()
    fun handOverOptionLabel(m: TeamMember): String {
        val tags = buildList {
            if (thread.usual == m.id) add(usualWord)
            add(presenceWord(board.presence(m.id)))
        }
        return "${m.name} · ${tags.joinToString(" · ")}"
    }

    fun submit() {
        if (target.isEmpty() || thread.handoff != null || composer.handOverBusy || composer.uploading) return
        val text = composer.draft.trim()
        val imgs = composer.images
        val picked = composer.files
        val handing = isHandOver || target != thread.holder
        if (!handing && text.isEmpty() && imgs.isEmpty() && picked.isEmpty()) return

        val folderArg = if (handing && composer.handOverNeedsFolder) composer.handOverFolder.trim() else null
        if (handing) { composer.handOverBusy = true; composer.handOverError = null }
        composer.composerError = null

        scope.launch {
            try {
                val sendImgs: List<ByteArray>
                val toUpload = picked.toMutableList()
                if (takesImages) {
                    sendImgs = imgs
                } else {
                    sendImgs = emptyList()
                    imgs.forEachIndexed { idx, bytes ->
                        val png = jpegToPng(bytes)
                        if (png != null) {
                            val fname = if (imgs.size == 1) "image.png" else "image-${idx + 1}.png"
                            toUpload += PendingFile(fname, png)
                        }
                    }
                }
                composer.uploading = toUpload.isNotEmpty()
                val links = mutableListOf<JsonElement>()
                for (f in toUpload) {
                    val key = "$target|${f.id}"
                    val link = composer.uploaded[key] ?: team.uploadForTeam(f, target, thread.sessions[target] ?: thread.id).also {
                        composer.uploaded[key] = it
                    }
                    links += link
                }
                if (handing) {
                    team.handOver(thread.id, to = target, question = text, folder = folderArg, images = sendImgs, attachments = links)
                    composer.cancelHandOver()
                    haptics.touch(Haptic.Success)
                } else {
                    team.send(text, images = sendImgs, attachments = links, threadId = thread.id)
                    haptics.touch(Haptic.Light)
                    onSent()
                }
                if (composer.draft.trim() == text) composer.draft = ""
                composer.images = composer.images.drop(imgs.size)
                val pickedIds = picked.mapTo(HashSet()) { it.id }
                composer.files = composer.files.filterNot { it.id in pickedIds }
                composer.uploaded.clear()
            } catch (e: CancellationException) {
                throw e
            } catch (e: BridgeError) {
                if (handing && e.code == TEAM_NEEDS_FOLDER_CODE) {
                    composer.handOverNeedsFolder = true
                    haptics.touch(Haptic.Warning)
                } else {
                    if (handing) composer.handOverError = words.errorText(e) else composer.composerError = words.errorText(e)
                    haptics.touch(Haptic.Error)
                }
            } catch (e: Exception) {
                val msg = words.errorText(e)
                if (handing) composer.handOverError = msg else composer.composerError = msg
                haptics.touch(Haptic.Error)
            } finally {
                composer.handOverBusy = false
                composer.uploading = false
            }
        }
    }

    Box(modifier.fillMaxWidth().onSizeChanged { onHeightChanged(it.height) }) {
        DockFade()
        Column(
            Modifier.fillMaxWidth().dockInsets().padding(horizontal = 12.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            AnimatedVisibility(thread.approval != null, enter = Motion.materializeEnter(reduced), exit = Motion.materializeExit(reduced)) {
                TeamApprovalCard(
                    thread = thread,
                    board = board,
                    team = team,
                    onRequestRemoteFolder = { approvalFolder = it },
                    textMenu = { text, markdown, content -> MessageMenu(text, markdown = markdown) { content() } },
                    docked = true,
                )
            }
            for (p in prompts) {
                TeamPromptCard(prompt = p, board = board, team = team, onOpen = { p.sessionId?.let { onOpenSessionMode(p.agent, it) } }, docked = true)
            }
            AnimatedVisibility(actionError != null, enter = Motion.materializeEnter(reduced), exit = Motion.materializeExit(reduced)) {
                actionError?.let { ActionErrorTray(it, onDismissActionError) }
            }

            if (thread.merged) {
                MergedBar(onReopen)
            } else {
                val targetMember = composer.handOverTarget?.let { board.member(it) }
                AnimatedVisibility(targetMember != null, enter = Motion.materializeEnter(reduced), exit = Motion.materializeExit(reduced)) {
                    targetMember?.let { tm ->
                        HandOverTray(
                            thread = thread,
                            board = board,
                            target = tm,
                            composer = composer,
                            isConnected = state.isConnected,
                            isSample = isSample,
                            targetMenuOpen = targetMenuOpen,
                            onTargetMenuChange = { targetMenuOpen = it },
                            optionLabel = ::handOverOptionLabel,
                            onBrowseFolder = { browsingFolder = true },
                        )
                    }
                }

                val targetName = board.name(target)
                val busy = composer.handOverBusy || composer.uploading
                val folderMissing = isHandOver && composer.handOverNeedsFolder && composer.handOverFolder.isBlank()
                val canSubmit = target.isNotEmpty() && enabled && !busy && !folderMissing && (isHandOver || composer.draft.isNotBlank() || composer.hasAttachments)
                val slabTint = if (isHandOver) c.accent.copy(alpha = 0.12f) else Color.Unspecified

                Column(
                    Modifier
                        .fillMaxWidth()
                        .alpha(if (enabled) 1f else 0.5f)
                        .glass(LeashShapes.composer, tint = slabTint, blur = true, clear = true)
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    composer.composerError?.let { err ->
                        Row(Modifier.fillMaxWidth().padding(start = 8.dp, top = 2.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(LeashIcons.warning, null, Modifier.size(14.dp), tint = c.danger)
                            Text(err, style = Leash.type.caption.medium(), color = c.textPrimary, modifier = Modifier.weight(1f))
                            Box(Modifier.size(28.dp).pressable { composer.composerError = null }, contentAlignment = Alignment.Center) {
                                Icon(LeashIcons.close, TeamStrings.dismiss, Modifier.size(12.dp), tint = c.textSecondary)
                            }
                        }
                    }

                    if (composer.hasAttachments) {
                        ComposerAttachments(
                            images = composer.images,
                            files = composer.files,
                            uploading = composer.uploading,
                            onRemoveImage = { idx -> composer.images = composer.images.filterIndexed { i, _ -> i != idx } },
                            onRemoveFile = { f -> composer.files = composer.files.filterNot { it.id == f.id }; composer.composerError = null },
                        )
                    }

                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Box {
                            if (isHandOver) {
                                Box(Modifier.size(38.dp).pressable { haptics.touch(Haptic.Selection); composer.cancelHandOver() }, contentAlignment = Alignment.Center) {
                                    Icon(Icons.Rounded.SwapHoriz, TeamStrings.cancelHandOver, Modifier.size(20.dp), tint = c.accent)
                                }
                            } else {
                                Box(Modifier.size(38.dp).pressable(enabled) { addMenuOpen = true }, contentAlignment = Alignment.Center) {
                                    Icon(LeashIcons.plus, TeamStrings.add, Modifier.size(22.dp), tint = c.textSecondary)
                                }
                                LeashMenu(addMenuOpen, { addMenuOpen = false }) {
                                    if (takesImages && composer.images.size < AttachmentPolicy.MAX_PHOTOS) {
                                        LeashMenuItem(TeamStrings.photoLibrary, {
                                            addMenuOpen = false
                                            photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                                        }, icon = LeashIcons.photo)
                                    }
                                    LeashMenuItem(TeamStrings.chooseFiles, { addMenuOpen = false; filePicker.launch(arrayOf("*/*")) }, icon = LeashIcons.folder)
                                    val others = board.members.filter { it.id != thread.holder }
                                    if (others.isNotEmpty() && thread.handoff == null) {
                                        LeashMenuDivider()
                                        others.forEach { m ->
                                            LeashMenuItem(
                                                "${TeamStrings.handOverTo} ${m.name}",
                                                { addMenuOpen = false; haptics.touch(Haptic.Selection); composer.beginHandOver(m.id, thread, board) },
                                                icon = Icons.Rounded.SwapHoriz,
                                                supporting = TeamStrings.presenceWord(board.presence(m.id)),
                                            )
                                        }
                                    }
                                }
                            }
                        }

                        BasicTextField(
                            value = composer.draft,
                            onValueChange = {
                                composer.draft = it
                                if (composer.composerError != null && !composer.uploading) composer.composerError = null
                            },
                            enabled = enabled,
                            maxLines = 8,
                            textStyle = Leash.type.body.copy(color = c.textPrimary),
                            cursorBrush = SolidColor(c.accent),
                            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                            modifier = Modifier.weight(1f).focusRequester(focusRequester).padding(vertical = 8.dp),
                            decorationBox = { inner ->
                                Box(contentAlignment = Alignment.CenterStart) {
                                    if (composer.draft.isEmpty()) {
                                        val ph = if (isHandOver) TeamStrings.instructionPlaceholder(targetName) else TeamStrings.messagePlaceholder(targetName)
                                        Text(ph, style = Leash.type.body, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    }
                                    inner()
                                }
                            },
                        )

                        if (isHandOver) {
                            Row(
                                Modifier
                                    .pressable(canSubmit, onClick = ::submit)
                                    .height(34.dp)
                                    .clip(LeashShapes.capsule)
                                    .background(if (canSubmit || busy) c.accent else c.hairline)
                                    .padding(horizontal = 12.dp),
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                val fg = if (canSubmit || busy) c.onAccent else c.textTertiary
                                if (busy) Spinner(size = 14.dp, color = fg)
                                Text(TeamStrings.handOver, style = Leash.type.subheadline.semibold(), color = fg)
                                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(14.dp), tint = fg)
                            }
                        } else {
                            Box(
                                Modifier.size(34.dp).pressable(canSubmit, onClick = ::submit).clip(CircleShape).background(if (canSubmit || busy) c.accent else c.hairline),
                                contentAlignment = Alignment.Center,
                            ) {
                                val fg = if (canSubmit || busy) c.onAccent else c.textTertiary
                                if (busy) Spinner(size = 14.dp, color = fg)
                                else Icon(LeashIcons.send, TeamStrings.send, Modifier.size(18.dp), tint = fg)
                            }
                        }
                    }
                }
            }
        }
    }

    if (browsingFolder && !composer.handOverTarget.isNullOrEmpty()) {
        TeamFolderBrowserSheet(
            model = model,
            agent = composer.handOverTarget!!,
            onPick = { composer.handOverFolder = it; browsingFolder = false },
            onDismiss = { browsingFolder = false },
        )
    }
    approvalFolder?.let { req ->
        TeamRemoteFolderSheet(model = model, team = team, member = req.member, confirmTitle = TeamStrings.approve, onDismiss = { approvalFolder = null }) { folder ->
            team.approve(req.threadId, to = req.overrideTarget, folder = folder)
        }
    }
}
