package dev.leash.personal.ui.chat

import android.content.ClipData
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.Haptic
import dev.leash.personal.ui.components.errorWords
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.topBarSpace
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.ToastCenter
import dev.leash.personal.ui.design.softTopEdge
import dev.leash.personal.ui.design.components.BackButton
import dev.leash.personal.ui.design.components.Banner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.GlassCircleButton
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LoadingState
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.components.TopBar
import dev.leash.personal.ui.res.back
import dev.leash.personal.ui.res.copied_path
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.retry
import org.jetbrains.compose.resources.stringResource

/**
 * Scrollable conversation transcript with history pagination, pin-to-bottom tracking, and status banners.
 */
@Composable
internal fun ChatTranscriptList(
    model: AppModel,
    state: AppState,
    store: ChatStore,
    sessionId: String,
    agent: String,
    cwd: String?,
    version: Long,
    items: List<DisplayItem>,
    listState: LazyListState,
    pinned: Boolean,
    scrollBottomTick: Int = 0,
    onPinnedChange: (Boolean) -> Unit,
    growTick: Int,
    dockPx: Int,
    dockHeight: Dp,
    hasOtherAttention: Boolean,
    blocked: Boolean,
    agentReady: Boolean,
    composerEnabled: Boolean,
    canUndoBase: Boolean,
    onUndoTarget: (UndoTarget) -> Unit,
    canForkBase: Boolean,
    onForkAnswer: (seq: Int?, messageId: String?) -> Unit,
    onOpenSubagent: (root: String, child: String) -> Unit,
    buzz: (Haptic) -> Unit,
) {
    val scope = rememberCoroutineScope()
    val errors = errorWords()
    val loading = store.loading
    val hasMoreHistory = store.hasMoreHistory
    val loadingMoreHistory = store.loadingMoreHistory
    val showHistoryLoader = !loading && (hasMoreHistory || loadingMoreHistory)
    val loadError = store.loadError?.let(errors::problemText)
    val lockedBy = store.lockedBy
    val running = store.running
    val stopReason = store.lastStopReason
    val empty = store.entries.isEmpty()
    val attached = store.attached

    val currentOnPinnedChange by rememberUpdatedState(onPinnedChange)
    val currentPinned by rememberUpdatedState(pinned)
    val currentItems by rememberUpdatedState(items)

    LaunchedEffect(listState) {
        snapshotFlow { listState.isScrollInProgress }.filter { !it }.collect { currentOnPinnedChange(!listState.canScrollForward) }
    }
    val viewport by remember { derivedStateOf { listState.layoutInfo.viewportSize.height } }
    val expandedCount = store.expandedGroups.size + store.expandedSteps.size
    var seenExpanded by remember { mutableIntStateOf(expandedCount) }
    var pendingHistoryAnchor by remember { mutableStateOf<Pair<Any, Int>?>(null) }
    val headerCount = if (showHistoryLoader) 1 else 0
    val currentHeaderCount by rememberUpdatedState(headerCount)

    fun requestOlderHistory() {
        if (!store.hasMoreHistory || store.loadingMoreHistory) return
        listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key is PlatformUuid }?.let {
            pendingHistoryAnchor = it.key to it.offset
        }
        scope.launch {
            if (!model.loadMoreHistory(store)) pendingHistoryAnchor = null
        }
    }

    LaunchedEffect(listState, hasMoreHistory, loadingMoreHistory, pinned) {
        if (!hasMoreHistory || loadingMoreHistory || pinned) return@LaunchedEffect
        snapshotFlow { listState.firstVisibleItemIndex }.collect { idx ->
            if (!pinned && idx <= 2 && store.hasMoreHistory && !store.loadingMoreHistory) requestOlderHistory()
        }
    }

    LaunchedEffect(version, items.size, pinned, viewport, showHistoryLoader) {
        val anchor = pendingHistoryAnchor
        if (anchor != null) {
            pendingHistoryAnchor = null
            val itemIdx = items.indexOfFirst { it.id == anchor.first }
            if (itemIdx >= 0) {
                val targetIndex = headerCount + itemIdx
                if (anchor.second <= 0) listState.scrollToItem(targetIndex, -anchor.second)
                else {
                    listState.scrollToItem(targetIndex, 0)
                    listState.scrollBy(-anchor.second.toFloat())
                }
            }
            return@LaunchedEffect
        }
        val opened = expandedCount > seenExpanded
        seenExpanded = expandedCount
        if (opened) currentOnPinnedChange(false)
        else if (pinned && items.isNotEmpty()) listState.scrollToItem(headerCount + items.lastIndex, scrollOffset = 1_000_000)
    }

    LaunchedEffect(scrollBottomTick) {
        if (scrollBottomTick > 0 && currentItems.isNotEmpty()) {
            listState.animateScrollToItem(currentHeaderCount + currentItems.lastIndex, scrollOffset = 1_000_000)
        }
    }

    LaunchedEffect(growTick) {
        if (growTick > 0 && currentPinned && currentItems.isNotEmpty()) {
            withFrameNanos { }
            listState.scrollToItem(currentHeaderCount + currentItems.lastIndex, scrollOffset = 1_000_000)
        }
    }

    LaunchedEffect(dockPx) {
        if (currentPinned && currentItems.isNotEmpty()) {
            listState.scrollToItem(currentHeaderCount + currentItems.lastIndex, scrollOffset = 1_000_000)
        }
    }

    val echoId = store.pendingEcho?.id
    var sendingSlow by remember { mutableStateOf(false) }
    LaunchedEffect(echoId) { sendingSlow = false; if (echoId != null) { delay(2_000); sendingSlow = true } }

    val c = Leash.colors
    LazyColumn(
        Modifier.fillMaxSize(),
        state = listState,
        contentPadding = PaddingValues(
            start = 16.dp,
            end = 16.dp,
            top = topBarSpace() + if (hasOtherAttention) 52.dp else 0.dp,
            bottom = dockHeight + 12.dp,
        ),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (showHistoryLoader) item("history-loader") {
            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                if (loadingMoreHistory) {
                    CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = c.textSecondary)
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.loading_earlier_messages), style = Leash.type.caption, color = c.textSecondary)
                } else {
                    LeashButton(stringResource(R.string.load_earlier_messages), ::requestOlderHistory, style = ButtonStyle.Plain, size = ButtonSize.Small)
                }
            }
        }
        if (loading) item("loading") {
            LoadingState(stringResource(R.string.loading_conversation), Modifier.fillMaxWidth().padding(top = 96.dp), delayMs = 0)
        } else if (loadError != null && empty) item("load-error") {
            LoadError(loadError, enabled = agentReady) { scope.launch { model.attach(store) } }
        } else if (attached && empty && !running) item("empty") {
            Column(Modifier.fillMaxWidth().padding(top = 120.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                AgentIcon(agent, 32.dp)
                Text(stringResource(when (agent) { "claude" -> R.string.ask_claude; "codex" -> R.string.ask_codex; else -> R.string.ask_agent }), style = Leash.type.title3, color = c.textPrimary)
                cwd?.let { Text(state.shortPath(it, agent), style = Leash.type.mono, color = c.textSecondary) }
            }
        }
        itemsIndexed(items, key = { _, it -> it.id }) { idx, item ->
            val isLiveTail = running && idx == items.lastIndex
            val undoAction: (() -> Unit)? = if (
                canUndoBase && item is DisplayItem.User && store.pendingEcho?.item !== item.item &&
                !UserSegment.isContinuation(item.item.text) && !item.item.text.trimStart().startsWith("<bash-input>")
            ) {
                { onUndoTarget(UndoTarget.from(item.item, store.userTurnIndex(item.item))) }
            } else null
            val forkAction: (() -> Unit)? = if (canForkBase && !isLiveTail && item is DisplayItem.Answer) {
                { onForkAnswer(item.item.firstSeq, item.item.messageId) }
            } else null
            val isFreshSent = item is DisplayItem.User && store.pendingEcho?.item === item.item
            Box(Modifier.animateItem(placementSpec = Motion.layout())) {
                if (isFreshSent) {
                    val visible = remember(item.id) { androidx.compose.animation.core.MutableTransitionState(false).apply { targetState = true } }
                    val risePx = with(androidx.compose.ui.platform.LocalDensity.current) { 24.dp.roundToPx() }
                    AnimatedVisibility(visible, enter = Motion.sentEnter(LocalReduceMotion.current, risePx)) {
                        DisplayRow(item, idx == 0, store, blocked, liveTail = isLiveTail, onUndoUser = undoAction, onForkAnswer = forkAction) { child -> onOpenSubagent(sessionId, child) }
                    }
                } else {
                    DisplayRow(item, idx == 0, store, blocked, liveTail = isLiveTail, onUndoUser = undoAction, onForkAnswer = forkAction) { child -> onOpenSubagent(sessionId, child) }
                }
            }
        }
        if ((sendingSlow || !state.isConnected) && echoId != null) item("sending") {
            Text(stringResource(R.string.sending), Modifier.fillMaxWidth(), style = Leash.type.caption, color = c.textTertiary, textAlign = TextAlign.End)
        }
        if (stopReason != null && stopReason != "end_turn" && !running) item("stop") {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(if (stopReason == "agent_exited") LeashIcons.agentExited else LeashIcons.stopped, null, Modifier.size(16.dp), tint = c.textTertiary)
                Text(stopText(stopReason), style = Leash.type.footnote, color = c.textSecondary)
                if (canContinueStop(stopReason)) {
                    LeashButton(
                        stringResource(R.string.continue_turn),
                        { store.composerError = null; model.continueTurn(store); onPinnedChange(true); buzz(Haptic.Light) },
                        style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = composerEnabled,
                    )
                }
            }
        }
        if (loadError != null && !empty) item("load-error-inline") { LoadError(loadError, enabled = agentReady) { scope.launch { model.attach(store) } } }
        if (lockedBy != null) item("locked") {
            RaisedCard(Modifier.fillMaxWidth()) {
                Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Icon(LeashIcons.locked, null, Modifier.size(18.dp), tint = c.textSecondary)
                    Text(lockText(lockedBy), style = Leash.type.subheadline, color = c.textPrimary)
                }
                LeashButton(stringResource(Res.string.retry), { scope.launch { model.attach(store) } }, style = ButtonStyle.Plain)
            }
        }
    }
}

/**
 * Floating top bar with session overflow actions and cross-session attention banner.
 */
@Composable
internal fun ChatTopBar(
    title: String,
    subtitle: String,
    edgeVisible: Boolean,
    cwd: String?,
    agent: String,
    startingNew: Boolean,
    agentReady: Boolean,
    isConnected: Boolean,
    composerEnabled: Boolean,
    others: List<String>,
    onBack: () -> Unit,
    onStartNewHere: () -> Unit,
    forkSupported: Boolean,
    canFork: Boolean,
    onForkConversation: () -> Unit,
    onBrowseFiles: (agent: String, cwd: String) -> Unit,
    onRunShellCommand: () -> Unit,
    onOpenChat: (String) -> Unit,
    buzz: (Haptic) -> Unit,
    modifier: Modifier = Modifier,
    extraMenuItems: (@Composable (dismiss: () -> Unit) -> Unit)? = null,
    underBar: (@Composable () -> Unit)? = null,
) {
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboard.current
    val reduced = LocalReduceMotion.current
    val c = Leash.colors
    var menu by remember { mutableStateOf(false) }

    Box(modifier.fillMaxWidth()) {
        if (others.isNotEmpty()) Box(Modifier.matchParentSize().softTopEdge())
        Column(Modifier.fillMaxWidth()) {
            TopBar(
                title = title,
                subtitle = subtitle.ifEmpty { null },
                edgeVisible = edgeVisible,
                navigation = { BackButton(stringResource(Res.string.back), onBack) },
                actions = {
                    Box {
                        val copiedPathLabel = stringResource(Res.string.copied_path)
                        GlassCircleButton(LeashIcons.more, stringResource(R.string.more_options), { menu = true }, tint = c.accentControl)
                        LeashMenu(menu, { menu = false }) {
                            LeashMenuItem(stringResource(R.string.new_conversation_here), { menu = false; onStartNewHere() }, icon = LeashIcons.squareAndPencil, enabled = cwd != null && !startingNew && agentReady)
                            if (forkSupported) {
                                LeashMenuItem(stringResource(R.string.fork_conversation), { menu = false; onForkConversation() }, icon = LeashIcons.subagent, enabled = canFork)
                            }
                            LeashMenuDivider()
                            LeashMenuItem(stringResource(R.string.browse_files), { menu = false; cwd?.let { onBrowseFiles(agent, it) } }, icon = LeashIcons.folder, enabled = cwd != null && isConnected)
                            LeashMenuItem(
                                stringResource(R.string.run_shell_command),
                                { menu = false; onRunShellCommand() },
                                icon = LeashIcons.terminal, enabled = composerEnabled,
                            )
                            if (cwd != null) LeashMenuItem(
                                stringResource(R.string.copy_folder_path),
                                {
                                    menu = false
                                    scope.launch {
                                        clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("path", cwd)))
                                        buzz(Haptic.Selection)
                                        ToastCenter.show(copiedPathLabel)
                                    }
                                },
                                icon = LeashIcons.copy,
                            )
                            extraMenuItems?.invoke { menu = false }
                        }
                    }
                },
            )
            underBar?.invoke()
            AnimatedVisibility(others.isNotEmpty(), enter = Motion.bannerEnter(reduced), exit = Motion.bannerExit(reduced)) {
                Banner(
                    if (others.size > 1) pluralStringResource(R.plurals.others_need_you, others.size, others.size) else stringResource(R.string.another_needs_approval),
                    { others.firstOrNull()?.let(onOpenChat) },
                    Modifier.padding(horizontal = 16.dp).offset(y = (-20).dp),
                )
            }
        }
    }
}
