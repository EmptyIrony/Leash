package dev.leash.personal.desktop.chat

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.VerticalScrollbar
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollbarAdapter
import androidx.compose.foundation.v2.ScrollbarAdapter
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.folderShown
import dev.leash.personal.desktop.projects.ProjectThreadCardSlot
import dev.leash.personal.desktop.projects.projectThreadThinkingAnchor
import dev.leash.personal.desktop.projects.projectThreadTranscriptViewport
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.chatd_continue_turn
import dev.leash.personal.desktop.res.chatd_empty_agent
import dev.leash.personal.desktop.res.chatd_empty_claude
import dev.leash.personal.desktop.res.chatd_empty_codex
import dev.leash.personal.desktop.res.chatd_jump_to_latest
import dev.leash.personal.desktop.res.chatd_load_earlier
import dev.leash.personal.desktop.res.chatd_loading_conversation
import dev.leash.personal.desktop.res.chatd_loading_earlier
import dev.leash.personal.desktop.res.chatd_starter_bugs
import dev.leash.personal.desktop.res.chatd_starter_bugs_prompt
import dev.leash.personal.desktop.res.chatd_starter_explain
import dev.leash.personal.desktop.res.chatd_starter_explain_prompt
import dev.leash.personal.desktop.res.chatd_starter_improve
import dev.leash.personal.desktop.res.chatd_starter_improve_prompt
import dev.leash.personal.desktop.res.chatd_starter_review
import dev.leash.personal.desktop.res.chatd_starter_review_prompt
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.ui.chat.DisplayRow
import dev.leash.personal.ui.chat.LoadError
import dev.leash.personal.ui.chat.OutgoingCaption
import dev.leash.personal.ui.chat.ProjectNoteRow
import dev.leash.personal.ui.chat.TranscriptPinController
import dev.leash.personal.ui.chat.TranscriptSnapshot
import dev.leash.personal.ui.chat.UndoTarget
import dev.leash.personal.ui.chat.UserSegment
import dev.leash.personal.ui.chat.canContinueStop
import dev.leash.personal.ui.chat.lockText
import dev.leash.personal.ui.chat.messageBlocks
import dev.leash.personal.ui.chat.projectNoteStatusLabels
import dev.leash.personal.ui.chat.stopText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LoadingState
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.components.ScrollToBottomButton
import dev.leash.personal.ui.markdown.SelectableRow
import dev.leash.personal.ui.markdown.TranscriptRows
import dev.leash.personal.ui.markdown.rememberTranscriptSelection
import dev.leash.personal.ui.res.retry
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

/** The transcript's reading column, centred in a wide pane (ios Theme.readingWidth). */
val READING_WIDTH = 780.dp

/** How close to the end a person's scroll has to stop to follow the newest output again (ios MacTranscriptCoordinator). */
private val REPIN_DISTANCE = 48.dp

/**
 * Where one conversation's list was, so switching back to it lands there (ios MacTranscriptCoordinator.ConversationSnapshot):
 * following the end, or the first visible row and its offset.
 */
class TranscriptPlace(val pinned: Boolean, val index: Int, val offset: Int)

/**
 * The transcript (ios MacTranscriptList): a lazy list keyed by row id. A Compose lazy list measures a row before placing it,
 * so there are no estimated heights to correct while scrolling (the reason the Mac moved to an NSTableView). On top:
 * - following the end while pinned: whenever the end moves (a row streams, a row is added, the composer grows), the list jumps
 *   to the end, unless a person is scrolling;
 * - only a person's own scroll unpins it, and stopping within [REPIN_DISTANCE] of the end pins it again;
 * - the jump-to-latest button glides back to the end and pins;
 * - loading older history keeps the row on screen where it was (the loader row is not an anchor).
 */
@Composable
internal fun DesktopTranscript(
    model: AppModel,
    state: AppState,
    store: ChatStore,
    items: List<DisplayItem>,
    listState: LazyListState,
    pinned: Boolean,
    onPinnedChange: (Boolean) -> Unit,
    scrollToEndTick: Int,
    bottomInset: Dp,
    blocked: Boolean,
    agentReady: Boolean,
    composerEnabled: Boolean,
    canUndoBase: Boolean,
    canForkBase: Boolean,
    onUndoTarget: (UndoTarget) -> Unit,
    onForkAnswer: (seq: Int?, messageId: String?) -> Unit,
    onOpenSubagent: (String) -> Unit,
    onStarter: (String) -> Unit,
    onOpenProjectTask: (projectId: String, taskId: String) -> Unit = { _, _ -> },
    modifier: Modifier = Modifier,
) {
    val scope = rememberCoroutineScope()
    val density = androidx.compose.ui.platform.LocalDensity.current
    val loading = store.loading
    val loadingMore = store.loadingMoreHistory
    val showLoader = !loading && (store.hasMoreHistory || loadingMore)
    val headerCount = if (showLoader) 1 else 0
    val running = store.running
    val stopReason = store.lastStopReason
    val empty = store.entries.isEmpty()
    val loadError = store.loadError?.let(::problemText)

    val currentPinned by rememberUpdatedState(pinned)
    val currentItems by rememberUpdatedState(items)
    val currentHeader by rememberUpdatedState(headerCount)
    val currentOnPinned by rememberUpdatedState(onPinnedChange)
    val pinController = remember(listState) { TranscriptPinController(initialPinned = pinned) }
    var userScrollTick by remember(listState) { mutableIntStateOf(0) }
    var hadItems by remember(listState) { mutableStateOf(items.isNotEmpty()) }
    val currentRepinPx by rememberUpdatedState(with(density) { REPIN_DISTANCE.toPx() })

    fun nearEnd(): Boolean {
        if (!listState.canScrollForward) return true
        val info = listState.layoutInfo
        val last = info.visibleItemsInfo.lastOrNull() ?: return true
        if (last.index < info.totalItemsCount - 1) return false
        return last.offset + last.size - (info.viewportEndOffset - info.afterContentPadding) <= currentRepinPx
    }

    suspend fun jumpToEnd(animated: Boolean) {
        val count = listState.layoutInfo.totalItemsCount
        if (count == 0) return
        pinController.beginSelfScroll()
        try {
            if (animated) listState.animateScrollToItem(count - 1, Int.MAX_VALUE / 4) else listState.scrollToItem(count - 1, Int.MAX_VALUE / 4)
        } finally {
            pinController.endSelfScroll()
        }
    }

    // when initial history replaces the loading row while pinned, place LazyColumn at the end before layout to avoid a top flash
    if (!hadItems && items.isNotEmpty()) {
        hadItems = true
        if (pinned) {
            val targetIndex = headerCount + items.lastIndex
            SideEffect {
                if (pinController.pinned) listState.requestScrollToItem(targetIndex, Int.MAX_VALUE / 4)
            }
        }
    }

    val userScrollConnection = remember(listState, pinController) {
        object : NestedScrollConnection {
            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (consumed.y != 0f && !pinController.isSelfScrolling) {
                    val changed = pinController.onUserScrollMoved(nearEnd())
                    userScrollTick++
                    if (changed) currentOnPinned(pinController.pinned)
                }
                return Offset.Zero
            }
        }
    }

    val baseScrollbarAdapter = rememberScrollbarAdapter(listState)
    val scrollbarAdapter = remember(baseScrollbarAdapter, pinController) {
        object : ScrollbarAdapter by baseScrollbarAdapter {
            override suspend fun scrollTo(scrollOffset: Double) {
                pinController.beginScrollbarScroll()
                try {
                    baseScrollbarAdapter.scrollTo(scrollOffset)
                } finally {
                    val changed = pinController.endScrollbarScroll(nearEnd())
                    userScrollTick++
                    if (changed) currentOnPinned(pinController.pinned)
                }
            }
        }
    }

    // a person's scroll decides pinning; otherwise follow the end while pinned (new rows, growing rows, composer/window resize)
    LaunchedEffect(listState, pinController) {
        snapshotFlow {
            val info = listState.layoutInfo
            val last = info.visibleItemsInfo.lastOrNull()
            val tick = userScrollTick
            val sig = listOf(
                info.totalItemsCount,
                last?.index ?: -1,
                last?.key,
                (last?.offset ?: 0) + (last?.size ?: 0),
                info.viewportEndOffset,
                info.afterContentPadding,
            )
            Pair(
                tick,
                TranscriptSnapshot(
                    totalItems = info.totalItemsCount,
                    isScrollInProgress = listState.isScrollInProgress,
                    nearEnd = nearEnd(),
                    atExactEnd = nearEndExactly(listState),
                    layoutSignature = sig,
                ),
            )
        }.collect { (_, snap) ->
            val action = pinController.onSnapshot(snap)
            if (action.pinnedChanged) currentOnPinned(action.pinned)
            if (action.followEnd) jumpToEnd(animated = false)
        }
    }
    LaunchedEffect(pinned) {
        if (pinController.pinned != pinned) {
            pinController.setExternalPinned(pinned)
            if (pinned && !nearEndExactly(listState)) jumpToEnd(animated = false)
        }
    }
    LaunchedEffect(scrollToEndTick) {
        if (scrollToEndTick > 0) {
            pinController.setExternalPinned(true)
            currentOnPinned(true)
            jumpToEnd(animated = true)
        }
    }

    // older history: near the top, unpinned, load the previous page and keep the first real row where it was on screen
    var anchor by remember(listState) { mutableStateOf<Pair<Any, Int>?>(null) }
    fun loadOlder() {
        if (!store.hasMoreHistory || store.loadingMoreHistory) return
        anchor = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key != LOADER_KEY }?.let { it.key to it.offset }
        scope.launch { if (!model.loadMoreHistory(store)) anchor = null }
    }
    LaunchedEffect(listState, store.hasMoreHistory, loadingMore, pinned) {
        if (!store.hasMoreHistory || loadingMore || pinned) return@LaunchedEffect
        snapshotFlow { listState.firstVisibleItemIndex to listState.layoutInfo.visibleItemsInfo.isNotEmpty() }
            .collect { (idx, laidOut) -> if (laidOut && idx <= 2 && !currentPinned) loadOlder() }
    }
    LaunchedEffect(items.size, headerCount) {
        val a = anchor ?: return@LaunchedEffect
        anchor = null
        val idx = currentItems.indexOfFirst { it.id == a.first }
        if (idx >= 0) {
            val targetIndex = currentHeader + idx
            pinController.beginSelfScroll()
            try {
                if (a.second <= 0) listState.scrollToItem(targetIndex, -a.second)
                else {
                    listState.scrollToItem(targetIndex, 0)
                    listState.scrollBy(-a.second.toFloat())
                }
            } finally {
                pinController.endSelfScroll()
            }
        }
    }

    // messages not in the transcript yet are its last rows
    val outgoing = store.outgoing
    val online = agentReady && store.attached

    val statusLabel = projectNoteStatusLabels()
    val rows = remember(items, running, outgoing.size, statusLabel) {
        val tail = if (running) items.lastIndex - outgoing.size else -1
        TranscriptRows(items.size, { items[it].id }) { i, unfolded -> items[i].messageBlocks(store, liveTail = i == tail, unfolded, statusLabel) }
    }
    val selection = rememberTranscriptSelection(store, rows, listState, bottomInset) { delta ->
        // a drag beyond the edge is a person's scroll, like one with the scroll bar
        pinController.beginScrollbarScroll()
        listState.dispatchRawDelta(delta)
        val changed = pinController.endScrollbarScroll(nearEnd())
        userScrollTick++
        if (changed) currentOnPinned(pinController.pinned)
    }

    val c = Leash.colors
    val keepPinnedDuringOpening: () -> Unit = remember(listState, pinController) {
        {
            if (pinController.pinned && !listState.isScrollInProgress) {
                val count = listState.layoutInfo.totalItemsCount
                if (count > 0) listState.requestScrollToItem(count - 1, Int.MAX_VALUE / 4)
            }
        }
    }
    val hasContentBeforeStop = showLoader || loading || (loadError != null && empty) || (store.attached && empty && !running && outgoing.isEmpty()) || items.isNotEmpty()
    val showStop = stopReason != null && stopReason != "end_turn" && !running
    val showInlineError = loadError != null && !empty
    Box(modifier.fillMaxSize()) {
        LazyColumn(
            Modifier
                .fillMaxSize()
                .projectThreadTranscriptViewport(bottomInset + 16.dp)
                .nestedScroll(userScrollConnection)
                .then(selection.modifier),
            state = listState,
            contentPadding = PaddingValues(start = 24.dp, end = 24.dp, top = 16.dp, bottom = bottomInset + 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (showLoader) item(LOADER_KEY) {
                Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                    if (loadingMore) {
                        CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = c.textSecondary)
                        Spacer(Modifier.width(8.dp))
                        Text(stringResource(Res.string.chatd_loading_earlier), style = DeskType.meta, color = c.textSecondary)
                    } else {
                        LeashButton(stringResource(Res.string.chatd_load_earlier), ::loadOlder, style = ButtonStyle.Plain, size = ButtonSize.Small)
                    }
                }
            }
            if (loading) item("loading") {
                LoadingState(stringResource(Res.string.chatd_loading_conversation), Modifier.fillMaxWidth().padding(top = 96.dp), delayMs = 0)
            } else if (loadError != null && empty) item("load-error") {
                Reading(Modifier.padding(top = if (showLoader) 12.dp else 0.dp)) { LoadError(loadError, enabled = agentReady) { scope.launch { model.attach(store) } } }
            } else if (store.attached && empty && !running && outgoing.isEmpty()) item("empty") {
                EmptyStarter(state, store, composerEnabled, onStarter)
            }
            itemsIndexed(items, key = { _, it -> it.id }) { idx, item ->
                val liveTail = running && idx == items.lastIndex - outgoing.size
                val waiting = if (item is DisplayItem.User) outgoing.firstOrNull { it.item === item.item } else null
                val projectNote = (item as? DisplayItem.User)?.item?.project?.takeIf { it.kind != ProjectNoteKind.Reply }
                val undo: (() -> Unit)? = if (
                    canUndoBase && item is DisplayItem.User && projectNote == null && waiting == null &&
                    !UserSegment.isContinuation(item.item.text) && !item.item.text.trimStart().startsWith("<bash-input>")
                ) {
                    { onUndoTarget(UndoTarget.from(item.item, store.userTurnIndex(item.item))) }
                } else null
                val fork: (() -> Unit)? = if (canForkBase && !liveTail && item is DisplayItem.Answer) {
                    { onForkAnswer(item.item.firstSeq, item.item.messageId) }
                } else null
                val thinkingAnchor = if (liveTail && (item is DisplayItem.Activity || item is DisplayItem.Thought)) {
                    Modifier.projectThreadThinkingAnchor()
                } else Modifier
                val itemGap = if (idx == 0 && !showLoader) 0.dp else 12.dp
                SelectableRow(selection, item.id) {
                    Reading(Modifier.animateItem(fadeInSpec = null, fadeOutSpec = null, placementSpec = Motion.layout()).then(thinkingAnchor)) {
                        Column(Modifier.padding(top = if (projectNote != null) 0.dp else itemGap)) {
                            if (projectNote != null && item is DisplayItem.User) {
                                val userItem = item.item
                                val projects = state.projectsBoard?.projects.orEmpty()
                                ProjectThreadCardSlot(
                                    messageId = userItem.id,
                                    topGap = itemGap + if (idx == 0) 0.dp else 12.dp,
                                    onOpeningFrame = keepPinnedDuringOpening,
                                ) {
                                    ProjectNoteRow(
                                        item = userItem,
                                        note = projectNote,
                                        canOpenTask = { tid -> projects.any { p -> p.tasks.any { it.id == tid } } },
                                        onOpenTask = { tid ->
                                            val owner = projects.firstOrNull { p -> p.tasks.any { it.id == tid } }
                                            if (owner != null) onOpenProjectTask(owner.id, tid)
                                        },
                                    )
                                }
                            } else {
                                DisplayRow(item, idx == 0, store, blocked, liveTail = liveTail, onUndoUser = undo, onForkAnswer = fork, onOpenSubagent = onOpenSubagent)
                            }
                            if (waiting != null) OutgoingCaption(model, store, waiting, online, style = DeskType.meta, height = 32.dp)
                        }
                    }
                }
            }
            if (showStop) item("stop") {
                Reading(Modifier.padding(top = if (hasContentBeforeStop) 12.dp else 0.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(if (stopReason == "agent_exited") LeashIcons.agentExited else LeashIcons.stopped, null, Modifier.size(16.dp), tint = c.textTertiary)
                        Text(stopText(stopReason), style = DeskType.trayDetail, color = c.textSecondary)
                        if (canContinueStop(stopReason)) LeashButton(
                            stringResource(Res.string.chatd_continue_turn),
                            { store.composerError = null; model.continueTurn(store); onPinnedChange(true) },
                            style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = composerEnabled,
                        )
                    }
                }
            }
            if (showInlineError) item("load-error-inline") { Reading(Modifier.padding(top = 12.dp)) { LoadError(loadError, enabled = agentReady) { scope.launch { model.attach(store) } } } }
            store.lockedBy?.let { by ->
                item("locked") {
                    Reading(Modifier.padding(top = if (hasContentBeforeStop || showStop || showInlineError) 12.dp else 0.dp)) {
                        RaisedCard(Modifier.fillMaxWidth()) {
                            Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                Icon(LeashIcons.locked, null, Modifier.size(18.dp), tint = c.textSecondary)
                                Text(lockText(by), style = DeskType.trayBody, color = c.textPrimary)
                            }
                            LeashButton(stringResource(SharedRes.string.retry), { scope.launch { model.attach(store) } }, style = ButtonStyle.Plain)
                        }
                    }
                }
            }
        }
        VerticalScrollbar(
            scrollbarAdapter,
            Modifier.align(Alignment.CenterEnd).fillMaxHeight().padding(top = 4.dp, bottom = bottomInset + 4.dp, end = 2.dp),
        )
        val reduced = LocalReduceMotion.current
        AnimatedVisibility(
            !pinned && listState.canScrollForward,
            Modifier.align(Alignment.BottomCenter).padding(bottom = bottomInset + 10.dp),
            enter = Motion.popEnter(reduced), exit = Motion.popExit(reduced),
        ) {
            ScrollToBottomButton(stringResource(Res.string.chatd_jump_to_latest), { scope.launch { pinController.setExternalPinned(true); currentOnPinned(true); jumpToEnd(animated = true) } }, running = running)
        }
    }
}

private const val LOADER_KEY = "history-loader"

/** True when the list shows its very end (nothing more to scroll to). */
private fun nearEndExactly(state: LazyListState): Boolean = !state.canScrollForward

/** A row in the centred reading column. */
@Composable
private fun Reading(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Box(modifier.widthIn(max = READING_WIDTH).fillMaxWidth()) { content() }
}

/** An empty conversation (ios ChatView.macEmptyStarter): the agent, its folder and four prompts to start with one click. */
@Composable
private fun EmptyStarter(state: AppState, store: ChatStore, enabled: Boolean, onStarter: (String) -> Unit) {
    val c = Leash.colors
    val agent = store.agent
    val starters: List<Triple<androidx.compose.ui.graphics.vector.ImageVector, StringResource, StringResource>> = listOf(
        Triple(LeashIcons.folder, Res.string.chatd_starter_explain, Res.string.chatd_starter_explain_prompt),
        Triple(LeashIcons.refresh, Res.string.chatd_starter_review, Res.string.chatd_starter_review_prompt),
        Triple(LeashIcons.warning, Res.string.chatd_starter_bugs, Res.string.chatd_starter_bugs_prompt),
        Triple(LeashIcons.sparkles, Res.string.chatd_starter_improve, Res.string.chatd_starter_improve_prompt),
    )
    val tint = c.agentTint(agent)
    Column(Modifier.widthIn(max = 560.dp).fillMaxWidth().padding(top = 56.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(24.dp)) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            AgentIcon(agent, 54.dp)
            Text(
                stringResource(when (agent) { "claude" -> Res.string.chatd_empty_claude; "codex" -> Res.string.chatd_empty_codex; else -> Res.string.chatd_empty_agent }),
                style = DeskType.of(22f, FontWeight.Bold), color = c.textPrimary, textAlign = TextAlign.Center,
            )
            state.folderShown(store)?.takeIf { it.isNotEmpty() }?.let { folder ->
                Row(
                    Modifier.background(Desk.colors.sunkenBg, ContinuousShape(100.dp)).border(1.dp, Desk.colors.sunkenBorder, ContinuousShape(100.dp)).padding(horizontal = 11.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(LeashIcons.folder, null, Modifier.size(12.dp), tint = c.accent)
                    Text(folder, style = DeskType.of(12f, mono = true), color = c.textSecondary)
                }
            }
        }
        starters.chunked(2).forEach { pair ->
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                pair.forEach { (icon, title, prompt) ->
                    val text = stringResource(prompt)
                    val shape = ContinuousShape(12.dp)
                    Row(
                        Modifier.weight(1f)
                            .background(Desk.colors.sunkenBg, shape).border(1.dp, Desk.colors.sunkenBorder, shape)
                            .deskHover(12.dp)
                            .pressable(enabled = enabled) { onStarter(text) }
                            .padding(horizontal = 12.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Box(Modifier.size(28.dp).background(tint.copy(alpha = 0.12f), ContinuousShape(8.dp)), contentAlignment = Alignment.Center) {
                            Icon(icon, null, Modifier.size(14.dp), tint = tint)
                        }
                        Text(stringResource(title), Modifier.weight(1f), style = DeskType.of(13f, FontWeight.Medium), color = c.textPrimary, maxLines = 1)
                        Icon(LeashIcons.openExternal, null, Modifier.size(11.dp), tint = c.textTertiary)
                    }
                }
            }
        }
    }
}
