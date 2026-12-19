package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.chat.ActivityRow
import dev.leash.personal.ui.chat.AnswerView
import dev.leash.personal.ui.chat.ChangesRow
import dev.leash.personal.ui.chat.LiveChecklistRow
import dev.leash.personal.ui.chat.NoticeView
import dev.leash.personal.ui.chat.PlanCard
import dev.leash.personal.ui.chat.RequestStack
import dev.leash.personal.ui.chat.SegmentRow
import dev.leash.personal.ui.chat.StatsLine
import dev.leash.personal.ui.chat.SubagentsTray
import dev.leash.personal.ui.chat.ThoughtRow
import dev.leash.personal.ui.chat.UserBubble
import dev.leash.personal.ui.chat.hasUserContent
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.shimmer
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.DockFade
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LoadingState
import dev.leash.personal.ui.design.components.dockInsets

/** Horizontal participant baton strip below the thread's top bar. */
@Composable
internal fun BatonStrip(
    thread: TeamThread,
    board: TeamBoard,
    mode: TeamThreadContentMode,
    isSample: Boolean,
    onSelectSession: (agent: String, sessionId: String) -> Unit,
    onOpenSession: (String) -> Unit,
    onBeginHandOver: (String) -> Unit,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    val trail = remember(thread.participants, thread.holder) {
        buildList {
            for (p in thread.participants) if (p != thread.holder) add(p)
            thread.holder?.let { add(it) }
        }
    }
    Row(
        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        trail.forEachIndexed { idx, agentId ->
            if (idx > 0) Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(11.dp), tint = c.textTertiary)
            val holding = agentId == thread.holder
            val writing = (thread.handoff as? TeamHandoff.Writing)?.from == agentId
            val sid = thread.sessions[agentId]
            val viewing = (mode as? TeamThreadContentMode.Session)?.agent == agentId
            val tint = c.agentTint(agentId)
            val phase = rememberLivePhase(writing)
            var menuOpen by remember(agentId) { mutableStateOf(false) }

            Box {
                Row(
                    Modifier
                        .alpha(if (holding || writing || viewing) 1f else 0.75f)
                        .pressable(
                            onLongClick = { menuOpen = true },
                            onClick = {
                                if (sid != null && !isSample) {
                                    haptics.touch(Haptic.Selection)
                                    onSelectSession(agentId, sid)
                                }
                            },
                        )
                        .heightIn(min = 32.dp)
                        .clip(LeashShapes.capsule)
                        .background(when { viewing -> tint.copy(alpha = 0.22f); holding -> tint.copy(alpha = 0.14f); else -> c.bgSunken })
                        .border(if (holding || viewing) 1.25.dp else 1.dp, when { viewing -> tint; holding -> tint.copy(alpha = 0.55f); else -> c.hairline }, LeashShapes.capsule)
                        .padding(horizontal = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    AgentIcon(agentId, size = 14.dp)
                    Text(board.name(agentId), style = if (holding) Leash.type.footnote.semibold() else Leash.type.footnote.medium(), color = c.textPrimary, maxLines = 1)
                    when {
                        writing -> Text(TeamStrings.writingNoteChip, style = Leash.type.caption, color = tint, modifier = Modifier.shimmer(true, phase))
                        holding -> Box(Modifier.size(6.dp).clip(CircleShape).background(if (thread.running) c.running else tint))
                        else -> Text(TeamStrings.paused, style = Leash.type.caption, color = c.textTertiary)
                    }
                }
                LeashMenu(menuOpen, { menuOpen = false }) {
                    if (sid != null && !isSample) {
                        LeashMenuItem(TeamStrings.viewLiveHere, { menuOpen = false; onSelectSession(agentId, sid) }, icon = LeashIcons.terminal)
                        LeashMenuItem(TeamStrings.openStandaloneChat, { menuOpen = false; onOpenSession(sid) }, icon = LeashIcons.openExternal)
                    }
                    if (!holding && !thread.merged && thread.handoff == null) {
                        LeashMenuItem("${TeamStrings.handOverTo} ${board.name(agentId)}", { menuOpen = false; onBeginHandOver(agentId) }, icon = Icons.Rounded.SwapHoriz)
                    }
                    val earlier = thread.earlier[agentId].orEmpty()
                    if (earlier.isNotEmpty()) {
                        LeashMenuDivider()
                        earlier.indices.reversed().forEach { i ->
                            LeashMenuItem(TeamStrings.openEarlierConv(i + 1), { menuOpen = false; onOpenSession(earlier[i]) }, icon = Icons.Rounded.History)
                        }
                    }
                }
            }
        }

        val home = thread.borrowedFrom
        if (home != null && thread.handoff == null && !thread.merged) {
            Row(
                Modifier
                    .pressable { haptics.touch(Haptic.Selection); onBeginHandOver(home) }
                    .heightIn(min = 32.dp)
                    .clip(LeashShapes.capsule)
                    .background(c.accent.copy(alpha = 0.12f))
                    .padding(horizontal = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.AutoMirrored.Rounded.Undo, null, Modifier.size(13.dp), tint = c.accent)
                Text(TeamStrings.returnTo(board.name(home)), style = Leash.type.footnote.medium(), color = c.accent)
            }
        }
    }
}

/** Embedded live transcript view when tapping a participant chip on the baton strip. */
@Composable
internal fun TeamEmbeddedSessionView(
    model: AppModel,
    sessionId: String,
    agent: String,
    topPadding: Dp,
    onBackToTimeline: () -> Unit,
    onOpenStandalone: () -> Unit,
) {
    val store = remember(sessionId) { model.store(sessionId) }
    val state by model.state.collectAsStateWithLifecycle()
    val version by store.version.collectAsStateWithLifecycle()
    val listState = rememberLazyListState()
    val items = remember(version) { store.displayItems() }
    val pending = state.pendingFor(sessionId)
    val subagents = store.runningSubagents
    val blocked = pending.any { it.isPermission }

    LaunchedEffect(store) {
        if (!store.attached) {
            if (store.entries.isEmpty() && state.sessions.none { it.id == sessionId }) store.agent = agent
            model.attach(store)
        }
    }
    DisposableEffect(store) {
        model.watch(store)
        onDispose { model.unwatch(store) }
    }
    LaunchedEffect(items.size, version) {
        if (items.isNotEmpty() && !listState.isScrollInProgress) {
            listState.animateScrollToItem(items.lastIndex)
        }
    }

    CompositionLocalProvider(LocalChatVersion provides version) {
        Box(Modifier.fillMaxSize()) {
            LazyColumn(
                Modifier.fillMaxSize(),
                state = listState,
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = topPadding, bottom = 120.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                if (store.loading && items.isEmpty()) {
                    item("loading") { LoadingState(TeamStrings.connecting) }
                }
                items(items, key = { it.id }) { item ->
                    when (item) {
                        is DisplayItem.User -> if (hasUserContent(item.item)) UserBubble(item.item)
                        is DisplayItem.Activity -> ActivityRow(item.group, store, blocked) { onOpenStandalone() }
                        is DisplayItem.Segment -> SegmentRow(item.segment, store, blocked) { onOpenStandalone() }
                        is DisplayItem.Checklist -> LiveChecklistRow(item.checklist, store)
                        is DisplayItem.Thought -> ThoughtRow(item.item, live = store.running && item == items.lastOrNull(), translateToTarget = state.translateThoughts, translator = store.thoughtTranslator)
                        is DisplayItem.Answer -> AnswerView(item.item, live = store.running && item == items.lastOrNull())
                        is DisplayItem.Stats -> StatsLine(item.stats)
                        is DisplayItem.Notice -> NoticeView(item.notice)
                        is DisplayItem.PlanDoc -> PlanCard(item.plan)
                        is DisplayItem.Changes -> ChangesRow(item.changes)
                    }
                }
            }

            Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
                DockFade()
                Column(
                    Modifier.fillMaxWidth().dockInsets().padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (pending.isNotEmpty()) {
                        RequestStack(model, pending, showsAgent = { false }, onOpenSubagent = { _, _ -> onOpenStandalone() })
                    }
                    if (subagents.isNotEmpty()) {
                        SubagentsTray(subagents, collapsed = false) { onOpenStandalone() }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        LeashButton(TeamStrings.timeline, onBackToTimeline, Modifier.weight(1f), style = ButtonStyle.Tinted, size = ButtonSize.Regular, icon = LeashIcons.note)
                        if (store.running) {
                            LeashButton(TeamStrings.stop, { model.cancel(store) }, style = ButtonStyle.Destructive, size = ButtonSize.Regular, icon = LeashIcons.stop)
                        }
                        LeashButton(TeamStrings.openStandaloneChat, onOpenStandalone, Modifier.weight(1f), size = ButtonSize.Regular, icon = LeashIcons.openExternal)
                    }
                }
            }
        }
    }
}
