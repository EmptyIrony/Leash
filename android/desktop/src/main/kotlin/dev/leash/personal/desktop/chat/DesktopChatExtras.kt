package dev.leash.personal.desktop.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.protocol.FileRevertUnavailable
import dev.leash.personal.core.protocol.UndoKind
import dev.leash.personal.core.protocol.UndoPreview
import dev.leash.personal.core.protocol.UndoResult
import dev.leash.personal.core.protocol.UndoUnavailable
import dev.leash.personal.core.StepRowModel
import dev.leash.personal.desktop.res.chatd_cancel
import dev.leash.personal.desktop.res.chatd_so_ask
import dev.leash.personal.desktop.res.chatd_so_focus
import dev.leash.personal.desktop.res.chatd_so_focus_bugs
import dev.leash.personal.desktop.res.chatd_so_focus_design
import dev.leash.personal.desktop.res.chatd_so_focus_full
import dev.leash.personal.desktop.res.chatd_so_no_peer
import dev.leash.personal.desktop.res.chatd_so_note
import dev.leash.personal.desktop.res.chatd_so_opens_split
import dev.leash.personal.desktop.res.chatd_so_reviewer
import dev.leash.personal.desktop.res.chatd_so_subtitle
import dev.leash.personal.desktop.res.chatd_so_title
import dev.leash.personal.desktop.res.chatd_telemetry_title
import dev.leash.personal.desktop.res.chatd_undo_busy
import dev.leash.personal.desktop.res.chatd_undo_checking
import dev.leash.personal.desktop.res.chatd_undo_files_changed
import dev.leash.personal.desktop.res.chatd_undo_files_more
import dev.leash.personal.desktop.res.chatd_undo_fork_desc
import dev.leash.personal.desktop.res.chatd_undo_fork_title
import dev.leash.personal.desktop.res.chatd_undo_head_changed
import dev.leash.personal.desktop.res.chatd_undo_missing_tree
import dev.leash.personal.desktop.res.chatd_undo_new_desc
import dev.leash.personal.desktop.res.chatd_undo_new_title
import dev.leash.personal.desktop.res.chatd_undo_no_checkpoint
import dev.leash.personal.desktop.res.chatd_undo_no_files
import dev.leash.personal.desktop.res.chatd_undo_not_found
import dev.leash.personal.desktop.res.chatd_undo_not_git
import dev.leash.personal.desktop.res.chatd_undo_only
import dev.leash.personal.desktop.res.chatd_undo_restore_label
import dev.leash.personal.desktop.res.chatd_undo_rewind_desc
import dev.leash.personal.desktop.res.chatd_undo_rewind_title
import dev.leash.personal.desktop.res.chatd_undo_title
import dev.leash.personal.desktop.res.chatd_undo_unsupported
import dev.leash.personal.desktop.res.chatd_undo_with_files
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.SheetErrorBanner
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.sheetRaised
import dev.leash.personal.desktop.ui.SheetSectionLabel
import dev.leash.personal.desktop.ui.sheetSunken
import dev.leash.personal.ui.chat.AnswerView
import dev.leash.personal.ui.chat.ChecklistView
import dev.leash.personal.ui.chat.foldSubagent
import dev.leash.personal.ui.chat.LiveChecklistRow
import dev.leash.personal.ui.chat.liveText
import dev.leash.personal.ui.chat.MessageImage
import dev.leash.personal.ui.chat.NoticeView
import dev.leash.personal.ui.chat.PlanCard
import dev.leash.personal.ui.chat.PromptQuote
import dev.leash.personal.ui.chat.RequestStack
import dev.leash.personal.ui.chat.ReviewFocus
import dev.leash.personal.ui.chat.SecondOpinion
import dev.leash.personal.ui.chat.StepList
import dev.leash.personal.ui.chat.SubagentLiveLine
import dev.leash.personal.ui.chat.TelemetryDetails
import dev.leash.personal.ui.chat.ThoughtRow
import dev.leash.personal.ui.chat.UndoTarget
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.OptionRow
import dev.leash.personal.ui.design.components.TextArea
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.RoseWaitView
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.res.agent_not_loaded
import dev.leash.personal.ui.res.subagent_unnamed
import dev.leash.personal.ui.res.thinking_plain
import dev.leash.personal.ui.res.waiting_approval
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

// MARK: second opinion

/**
 * Starts a review of this conversation's latest answer in [peer] (ios MacSecondOpinion): a new conversation in the matching
 * workspace, the review prompt sent, and the id handed back so the caller opens it in Split View.
 */
internal suspend fun startSecondOpinion(model: AppModel, state: AppState, store: ChatStore, peer: String, focus: ReviewFocus = ReviewFocus.FullReview, note: String = ""): String? {
    val exchange = SecondOpinion.extractLatestExchange(store) ?: return null
    val place = SecondOpinion.placeFor(store, peer, state)
    val newId = model.newSession(place.cwd, peer, workspace = place.workspace)
    model.send(model.store(newId), SecondOpinion.buildReviewPrompt(state.agentLabel(store.agent), exchange, focus, note))
    return newId
}

/** Custom Review… (ios SecondOpinionSheet on the Mac): the reviewer, what to look at, an optional note. */
@Composable
internal fun DesktopSecondOpinionSheet(model: AppModel, store: ChatStore, onDismiss: () -> Unit, onCreated: (String) -> Unit) {
    val state by model.state.collectAsState()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val peers = remember(state.agents, store.agent) { SecondOpinion.peerAgents(state, store.agent) }
    var peer by remember(peers) { mutableStateOf(peers.firstOrNull()?.id.orEmpty()) }
    var focus by remember { mutableStateOf(ReviewFocus.FullReview) }
    var note by remember { mutableStateOf("") }
    var submitting by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    fun launchReview() {
        if (submitting || peer.isEmpty()) return
        submitting = true
        error = null
        scope.launch {
            try {
                val id = startSecondOpinion(model, state, store, peer, focus, note)
                submitting = false
                if (id != null) onCreated(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = desktopErrorText(e)
                submitting = false
            }
        }
    }
    DesktopWindowSheet(onDismiss, maxWidth = 520.dp) {
        SheetHeader(stringResource(Res.string.chatd_so_title), onDismiss, subtitle = stringResource(Res.string.chatd_so_opens_split))
        Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(stringResource(Res.string.chatd_so_subtitle, state.agentLabel(store.agent)), style = DeskType.of(12.5f), color = c.textSecondary)
            if (peers.isEmpty()) SheetBanner(stringResource(Res.string.chatd_so_no_peer), LeashIcons.info, c.textSecondary)
            else Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                SheetSectionLabel(stringResource(Res.string.chatd_so_reviewer))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    peers.forEach { p ->
                        val on = p.id == peer
                        val shape = ContinuousShape(DeskRadius.row)
                        Row(
                            Modifier.background(if (on) c.accent.copy(alpha = 0.12f) else c.bgSunken, shape)
                                .border(1.dp, if (on) c.accent.copy(alpha = 0.5f) else c.hairline, shape)
                                .pressable { peer = p.id }.padding(horizontal = 12.dp, vertical = 7.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            AgentIcon(p.id, 14.dp)
                            Text(p.label, style = DeskType.of(12.5f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) c.accent else c.textPrimary)
                        }
                    }
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                SheetSectionLabel(stringResource(Res.string.chatd_so_focus))
                ReviewFocus.entries.forEach { f -> OptionRow(focusLabel(f), focus == f, { focus = f }) }
            }
            TextArea(note, { note = it }, stringResource(Res.string.chatd_so_note), maxLines = 5)
            error?.let { SheetErrorBanner(it) }
        }
        SheetFooter {
            Spacer(Modifier.weight(1f))
            LeashButton(stringResource(Res.string.chatd_cancel), onDismiss, style = ButtonStyle.Tinted, size = ButtonSize.Small)
            val label = peers.firstOrNull { it.id == peer }?.label ?: ""
            LeashButton(stringResource(Res.string.chatd_so_ask, label), ::launchReview, style = ButtonStyle.Prominent, size = ButtonSize.Small, enabled = !submitting && peer.isNotEmpty())
        }
    }
}

@Composable
internal fun focusLabel(f: ReviewFocus): String = when (f) {
    ReviewFocus.FullReview -> stringResource(Res.string.chatd_so_focus_full)
    ReviewFocus.BugsAndEdges -> stringResource(Res.string.chatd_so_focus_bugs)
    ReviewFocus.DesignAndSimplicity -> stringResource(Res.string.chatd_so_focus_design)
}

// MARK: undo

/** "Undo to this point" (ios UndoSheet): rewind in place or branch, and roll the files back if the bridge can. */
@Composable
internal fun DesktopUndoSheet(model: AppModel, store: ChatStore, target: UndoTarget, onDismiss: () -> Unit, onCompleted: (UndoResult) -> Unit) {
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    var preview by remember(target) { mutableStateOf<UndoPreview?>(null) }
    var loading by remember(target) { mutableStateOf(true) }
    var executing by remember(target) { mutableStateOf(false) }
    var error by remember(target) { mutableStateOf<String?>(null) }
    LaunchedEffect(target) {
        loading = true
        error = null
        try {
            preview = model.undoPreview(store, target.seq, target.messageId, target.userIndex)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = desktopErrorText(e)
        } finally {
            loading = false
        }
    }
    fun runUndo(revertFiles: Boolean) {
        if (executing) return
        executing = true
        error = null
        scope.launch {
            try {
                val result = model.performUndo(store, target.seq, target.messageId, target.userIndex, revertFiles)
                onDismiss()
                onCompleted(result)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = desktopErrorText(e)
                executing = false
            }
        }
    }
    val close = { if (!executing) onDismiss() }
    DesktopWindowSheet(close, maxWidth = 520.dp) {
        SheetHeader(stringResource(Res.string.chatd_undo_title), close)
        val p = preview?.plan
        Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            val excerpt = p?.promptText?.takeIf { it.isNotBlank() } ?: target.previewText
            if (excerpt.isNotBlank()) Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                SheetSectionLabel(stringResource(Res.string.chatd_undo_restore_label))
                Text(excerpt, Modifier.fillMaxWidth().sheetSunken().padding(10.dp), style = DeskType.of(12.5f), color = c.textPrimary, maxLines = 3, overflow = TextOverflow.Ellipsis)
            }
            when {
                loading -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Spinner(size = 13.dp)
                    Text(stringResource(Res.string.chatd_undo_checking), style = DeskType.of(12.5f), color = c.textSecondary)
                }
                p != null -> {
                    Row(Modifier.fillMaxWidth().sheetRaised().padding(12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Icon(if (p.mode == UndoKind.Rewind) LeashIcons.undo else LeashIcons.subagent, null, Modifier.size(16.dp), tint = c.accent)
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(
                                stringResource(when (p.mode) { UndoKind.Rewind -> Res.string.chatd_undo_rewind_title; UndoKind.NewSession -> Res.string.chatd_undo_new_title; UndoKind.Fork -> Res.string.chatd_undo_fork_title }),
                                style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary,
                            )
                            Text(
                                when (p.mode) {
                                    UndoKind.Rewind -> stringResource(Res.string.chatd_undo_rewind_desc, maxOf(0L, p.turnsRemoved - 1).toString())
                                    UndoKind.NewSession -> stringResource(Res.string.chatd_undo_new_desc)
                                    UndoKind.Fork -> stringResource(Res.string.chatd_undo_fork_desc)
                                },
                                style = DeskType.of(12f), color = c.textSecondary,
                            )
                        }
                    }
                    if (p.canRevertFiles && p.changedFileCount > 0) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Icon(LeashIcons.diff, null, Modifier.size(14.dp), tint = c.attention)
                                Text(stringResource(Res.string.chatd_undo_files_changed, p.changedFileCount.toString()), style = DeskType.of(12.5f, FontWeight.SemiBold), color = c.textPrimary)
                            }
                            Column(Modifier.fillMaxWidth().sheetSunken().padding(10.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                p.changedFiles.take(8).forEach { Text(it, style = DeskType.of(11.5f, mono = true), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis) }
                                if (p.changedFileCount > 8) Text(stringResource(Res.string.chatd_undo_files_more, (p.changedFileCount - 8).toString()), style = DeskType.meta, color = c.textTertiary)
                            }
                            if (p.headChanged) SheetBanner(stringResource(Res.string.chatd_undo_head_changed), LeashIcons.info, c.attention)
                        }
                    } else if (p.canRevertFiles) {
                        SheetBanner(stringResource(Res.string.chatd_undo_no_files), LeashIcons.done, c.textSecondary, bordered = false)
                    } else {
                        val reason = when (p.fileRevertUnavailable) {
                            FileRevertUnavailable.NotGit -> Res.string.chatd_undo_not_git
                            FileRevertUnavailable.MissingTree -> Res.string.chatd_undo_missing_tree
                            else -> Res.string.chatd_undo_no_checkpoint
                        }
                        SheetBanner(stringResource(reason), LeashIcons.info, c.textTertiary, bordered = false)
                    }
                }
                preview != null -> {
                    val reason = when (preview?.unavailable) {
                        UndoUnavailable.Busy -> Res.string.chatd_undo_busy
                        UndoUnavailable.MessageNotFound -> Res.string.chatd_undo_not_found
                        else -> Res.string.chatd_undo_unsupported
                    }
                    Text(stringResource(reason), style = DeskType.of(12.5f), color = c.textSecondary)
                }
            }
            error?.let { SheetErrorBanner(it) }
        }
        SheetFooter {
            Spacer(Modifier.weight(1f))
            LeashButton(stringResource(Res.string.chatd_cancel), close, style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = !executing)
            if (p != null) {
                if (p.canRevertFiles && p.changedFileCount > 0) {
                    LeashButton(stringResource(Res.string.chatd_undo_only), { runUndo(false) }, style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = !executing)
                    LeashButton(stringResource(Res.string.chatd_undo_with_files, p.changedFileCount.toString()), { runUndo(true) }, style = ButtonStyle.Destructive, size = ButtonSize.Small, enabled = !executing)
                } else {
                    LeashButton(
                        stringResource(if (p.canRevertFiles) Res.string.chatd_undo_title else Res.string.chatd_undo_only), { runUndo(false) },
                        style = ButtonStyle.Prominent, size = ButtonSize.Small, enabled = !executing,
                    )
                }
            }
        }
    }
}

// MARK: subagent

/** A subagent's own transcript (ios SubagentView), over the chat: the parent's prompt, its steps, its reply and its requests. */
@Composable
internal fun DesktopSubagentSheet(model: AppModel, rootId: String, childId: String, onDismiss: () -> Unit, onOpenSubagent: (String) -> Unit) {
    val store = remember(rootId) { model.store(rootId) }
    val state by model.state.collectAsState()
    val version by store.version.collectAsState()
    DisposableEffect(store) {
        model.watch(store)
        onDispose { model.unwatch(store) }
    }
    val item = store.subagent(childId)
    val rows = remember(version, item) { item?.let { foldSubagent(it) } ?: emptyList() }
    val needsAction = item?.needsAction == true
    val liveAction = item?.activity?.liveAction
    val requests = if (item == null) emptyList() else state.pendingFor(rootId).filter { r -> r.subagent?.sessionId in item.lineage }
    val subtitle = item?.let { listOfNotNull(it.agentType.takeIf { t -> t != it.title }, it.model).joinToString(" · ") }?.ifEmpty { null }
    DesktopWindowSheet(onDismiss, maxWidth = 760.dp) {
        SheetHeader(item?.displayTitle ?: stringResource(SharedRes.string.subagent_unnamed), onDismiss, subtitle = subtitle)
        Box(Modifier.weight(1f, fill = false).heightIn(min = 200.dp)) {
            if (item == null) EmptyState(LeashIcons.subagent, stringResource(SharedRes.string.agent_not_loaded), Modifier.fillMaxWidth().padding(40.dp))
            else CompositionLocalProvider(LocalChatVersion provides version) {
                LazyColumn(
                    Modifier.fillMaxWidth(), state = rememberLazyListState(),
                    contentPadding = PaddingValues(start = 20.dp, end = 20.dp, bottom = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    items(rows, key = { it.id }) { d ->
                        when (d) {
                            is DisplayItem.User -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                if (d.item.text.isNotBlank() || d.item.images.isEmpty()) PromptQuote(d.item.text)
                                d.item.images.forEachIndexed { i, image -> MessageImage(image, i + 1, maxWidth = 220.dp, maxHeight = 220.dp) }
                            }
                            is DisplayItem.Activity -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                val g = d.group
                                val steps = StepRowModel.build(g.steps)
                                if (g.live) {
                                    if (!needsAction && steps.isEmpty()) RoseWaitView(label = stringResource(SharedRes.string.thinking_plain))
                                    else SubagentLiveLine(if (needsAction) stringResource(SharedRes.string.waiting_approval) else liveText(liveAction ?: g.liveAction), needsAction)
                                }
                                if (g.checklist.isNotEmpty()) ChecklistView(g.checklist)
                                if (steps.isNotEmpty()) StepList(steps, store, onOpenSubagent, translateThoughts = store.isGeminiSubagent(item))
                            }
                            is DisplayItem.Thought -> ThoughtRow(d.item, live = item.isRunning && d.id == rows.lastOrNull()?.id, translateToTarget = store.isGeminiSubagent(item), translator = store.thoughtTranslator, onUpdated = { store.touch() })
                            is DisplayItem.Answer -> AnswerView(d.item, live = item.isRunning && d.id == rows.lastOrNull()?.id)
                            is DisplayItem.Notice -> NoticeView(d.notice)
                            is DisplayItem.PlanDoc -> PlanCard(d.plan)
                            is DisplayItem.Checklist -> LiveChecklistRow(d.checklist, store)
                            is DisplayItem.Stats, is DisplayItem.Segment, is DisplayItem.Changes -> {}
                        }
                    }
                }
            }
        }
        if (requests.isNotEmpty()) Box(Modifier.padding(horizontal = 16.dp).padding(bottom = 16.dp)) {
            RequestStack(model, requests, showsAgent = { it.subagent?.sessionId != childId }, onOpenSubagent = { _, child -> onOpenSubagent(child) })
        }
    }
}

// MARK: telemetry

/** The turn's numbers (ios TelemetryDetails in a popover on the Mac). */
@Composable
internal fun DesktopTelemetrySheet(store: ChatStore, onDismiss: () -> Unit) {
    DesktopWindowSheet(onDismiss, maxWidth = 460.dp) {
        SheetHeader(stringResource(Res.string.chatd_telemetry_title), onDismiss)
        Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 18.dp)) {
            TelemetryDetails(store)
        }
    }
}
