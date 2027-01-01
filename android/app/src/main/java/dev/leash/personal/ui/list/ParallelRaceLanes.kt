package dev.leash.personal.ui.list

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.Clock
import dev.leash.personal.core.LiveTelemetryPhase
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.latestTurnStats
import dev.leash.personal.core.liveTelemetrySnapshot
import dev.leash.personal.ui.chat.LiveSpeedBars
import dev.leash.personal.ui.chat.formatElapsedTenth
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LivingHorizonBar
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.RoseWaitView
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.bold
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.markdown.withScriptAwareItalics
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.markdown.MarkdownView
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.thinking_plain
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource

@Composable
internal fun RaceArenaContent(
    lanes: List<RaceLane>,
    promptSummary: String,
    workspaceLabel: String,
    onLaneFinished: (RaceLane) -> Unit,
    onAdopt: (RaceLane) -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val pager = rememberPagerState(pageCount = { lanes.size })

    Column(modifier.fillMaxWidth().navigationBarsPadding(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        // Summary line
        Text(
            "$workspaceLabel · $promptSummary",
            style = Leash.type.caption,
            color = c.textSecondary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(horizontal = 16.dp),
        )

        // Always-mounted Scoreboard Strip (observes settlement across all lanes)
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            lanes.forEachIndexed { idx, lane ->
                RaceScoreboardPill(
                    lane = lane,
                    selected = pager.currentPage == idx,
                    compact = lanes.size >= 3,
                    onFinished = { onLaneFinished(lane) },
                    onClick = { scope.launch { pager.animateScrollToPage(idx) } },
                    modifier = Modifier.weight(1f),
                )
            }
        }

        // Swipeable Lane Pager
        HorizontalPager(
            state = pager,
            contentPadding = PaddingValues(horizontal = 12.dp),
            pageSpacing = 10.dp,
            modifier = Modifier.weight(1f).fillMaxWidth().padding(bottom = 12.dp),
        ) { page ->
            RaceLaneCard(
                lane = lanes[page],
                onAdopt = { onAdopt(lanes[page]) },
                modifier = Modifier.fillMaxSize(),
            )
        }
    }
}

@Composable
private fun RaceScoreboardPill(
    lane: RaceLane,
    selected: Boolean,
    compact: Boolean,
    onFinished: () -> Unit,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val tint = c.agentTint(lane.agentId)
    val st = lane.store
    val version = st?.version?.collectAsStateWithLifecycle()?.value ?: 0L
    val running = st?.running == true
    val hasOutput = remember(version, st) {
        st?.entries?.any { it is ChatEntry.Message && it.item.role == MessageItem.Role.Agent && it.item.hasVisibleContent } == true
    }

    // Detect completion reliably even while this lane is off-screen in the pager
    LaunchedEffect(st, running, version) {
        if (st != null && !running && (hasOutput || st.latestTurnStats != null)) {
            onFinished()
        }
    }

    val snap by produceState(initialValue = st?.liveTelemetrySnapshot(), st, running) {
        if (st == null) { value = null; return@produceState }
        while (st.running) {
            value = st.liveTelemetrySnapshot(Clock.now())
            delay(250L)
        }
        value = st.liveTelemetrySnapshot(Clock.now())
    }

    val rank = lane.rank
    val rankColor = when (rank) {
        1 -> c.success
        2 -> c.attention
        else -> c.textSecondary
    }
    val callsign = if (compact) when (lane.agentId) {
        "claude" -> "Claude"
        "codex" -> "Codex"
        else -> "Agy"
    } else lane.label

    Column(
        modifier
            .pressable(scale = PressScale.Compact, onClick = onClick)
            .clip(LeashShapes.row)
            .background(if (selected) tint.copy(alpha = 0.14f) else c.bgRaised)
            .border(if (selected) 1.4.dp else 1.dp, if (selected) tint.copy(alpha = 0.6f) else c.hairline, LeashShapes.row)
            .padding(horizontal = 9.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            AgentIcon(lane.agentId, 13.dp)
            Text(callsign, style = Leash.type.caption.semibold(), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            when {
                lane.error != null -> Icon(LeashIcons.failed, null, Modifier.size(12.dp), tint = c.danger)
                rank != null -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    if (rank == 1) Icon(LeashIcons.trophy, null, Modifier.size(11.dp), tint = rankColor)
                    Text("#$rank", style = Leash.type.caption2.bold().tabular(), color = rankColor)
                }
                else -> Spinner(size = 11.dp, color = tint)
            }
        }
        val tps = st?.latestTurnStats?.tokensPerSecond ?: snap?.displayTps
        val elapsedSec = lane.finishedAtMs?.let { (it - lane.startedAtMs) / 1000.0 } ?: snap?.elapsedSeconds ?: 0.0
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                tps?.takeIf { it > 0.1 }?.let { "${it.roundToInt()}/s" } ?: "—",
                style = Leash.type.caption2.tabular(),
                color = c.textSecondary,
                modifier = Modifier.weight(1f),
            )
            Text(formatElapsedTenth(elapsedSec), style = Leash.type.caption2.tabular(), color = c.textTertiary)
        }
        Box(
            Modifier
                .fillMaxWidth()
                .height(2.dp)
                .clip(LeashShapes.capsule)
                .background(if (rank != null) rankColor else tint.copy(alpha = if (running) 0.7f else 0.2f))
        )
    }
}

@Composable
private fun RaceLaneCard(
    lane: RaceLane,
    onAdopt: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val tint = c.agentTint(lane.agentId)
    val st = lane.store
    val version = st?.version?.collectAsStateWithLifecycle()?.value ?: 0L
    val running = st?.running == true
    val snap by produceState(initialValue = st?.liveTelemetrySnapshot(), st, running) {
        if (st == null) { value = null; return@produceState }
        while (st.running) {
            value = st.liveTelemetrySnapshot(Clock.now())
            delay(250L)
        }
        value = st.liveTelemetrySnapshot(Clock.now())
    }

    val toolCount = remember(version, st) { st?.entries?.count { it is ChatEntry.Tool && !it.item.isStepsTool } ?: 0 }
    val latestThought = remember(version, st) {
        st?.entries?.lastOrNull { it is ChatEntry.Message && it.item.role == MessageItem.Role.Thought && it.item.hasVisibleContent }
            ?.let { (it as ChatEntry.Message).item.text.trim() }
    }
    val answerText = remember(version, st) {
        st?.entries?.filterIsInstance<ChatEntry.Message>()
            ?.filter { it.item.role == MessageItem.Role.Agent && it.item.hasVisibleContent }
            ?.joinToString("\n\n") { it.item.text.trim() }
            .orEmpty()
    }
    val rank = lane.rank
    val rankColor = when (rank) {
        1 -> c.success
        2 -> c.attention
        else -> c.textSecondary
    }
    val scroll = rememberScrollState()

    Column(
        modifier
            .clip(LeashShapes.card)
            .background(c.bgRaised)
            .border(1.dp, c.hairline, LeashShapes.card),
    ) {
        // 1. Top Living Horizon Bar
        LivingHorizonBar(
            agentId = lane.agentId,
            running = running,
            phase = snap?.phase ?: LiveTelemetryPhase.Thinking,
            tokensPerSecond = snap?.displayTps ?: 0.0,
            settleTick = if (rank != null) 1 else 0,
            height = 2.5.dp,
        )

        // 2. Lane header
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(
                Modifier.size(34.dp).clip(CircleShape).background(tint.copy(alpha = 0.14f)).border(1.dp, tint.copy(alpha = 0.35f), CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                AgentIcon(lane.agentId, 18.dp)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(lane.label, style = Leash.type.subheadline.semibold(), color = c.textPrimary)
                    if (rank != null) {
                        Row(
                            Modifier.clip(LeashShapes.capsule).background(rankColor.copy(alpha = 0.16f)).padding(horizontal = 7.dp, vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            if (rank == 1) Icon(LeashIcons.trophy, null, Modifier.size(11.dp), tint = rankColor)
                            Text("#$rank", style = Leash.type.caption2.bold().tabular(), color = rankColor)
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (running && snap != null) {
                        LiveSpeedBars(snap!!.bars, tint)
                    }
                    val tps = st?.latestTurnStats?.tokensPerSecond ?: snap?.displayTps
                    tps?.takeIf { it > 0.1 }?.let {
                        Text("${it.roundToInt()} tok/s", style = Leash.type.caption2.medium().tabular(), color = c.textSecondary)
                    }
                    val outTok = st?.latestTurnStats?.outputTokens ?: snap?.outputTokens ?: 0
                    if (outTok > 0) {
                        Text("↓${UsageFormat.compactTokens(outTok)}", style = Leash.type.caption2.tabular(), color = c.textTertiary)
                    }
                    val el = lane.finishedAtMs?.let { (it - lane.startedAtMs) / 1000.0 } ?: snap?.elapsedSeconds ?: 0.0
                    Text(formatElapsedTenth(el), style = Leash.type.caption2.tabular(), color = c.textTertiary)
                }
            }
        }

        // 3. Scrollable Transcript Preview
        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(scroll)
                .padding(horizontal = 14.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (lane.error != null) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(LeashIcons.failed, null, Modifier.size(18.dp), tint = c.danger)
                    Text(lane.error.orEmpty(), style = Leash.type.footnote, color = c.danger)
                }
            } else {
                if (toolCount > 0) {
                    Box(
                        Modifier
                            .clip(LeashShapes.capsule)
                            .background(tint.copy(alpha = 0.09f))
                            .padding(horizontal = 10.dp, vertical = 4.dp),
                    ) {
                        Text(stringResource(R.string.race_tools_count, toolCount), style = Leash.type.caption.medium(), color = tint)
                    }
                }
                if (!latestThought.isNullOrEmpty() && answerText.isEmpty()) {
                    Text(
                        remember(latestThought) { latestThought.withScriptAwareItalics() },
                        style = Leash.type.footnote,
                        color = c.thoughtInk,
                        maxLines = 6,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                if (answerText.isNotEmpty()) {
                    MarkdownView(answerText, onOpenFile = {}, live = running)
                } else if (latestThought.isNullOrEmpty()) {
                    RoseWaitView(label = stringResource(Res.string.thinking_plain))
                }
            }
        }

        // 4. Adopt Footer Button
        val adoptBg = when {
            rank == 1 -> c.success
            rank != null -> tint
            else -> c.bgSunken
        }
        val adoptInk = if (rank != null) Color.White else c.textPrimary
        val adoptLabel = when {
            rank == 1 -> stringResource(R.string.race_adopt_winner)
            lane.sessionId != null -> stringResource(R.string.race_adopt_agent, lane.label)
            else -> stringResource(R.string.starting)
        }
        Box(
            Modifier
                .fillMaxWidth()
                .padding(12.dp)
                .pressable(enabled = lane.sessionId != null, scale = PressScale.Compact, onClick = onAdopt)
                .heightIn(min = 44.dp)
                .clip(LeashShapes.capsule)
                .background(adoptBg)
                .padding(horizontal = 16.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(adoptLabel, style = Leash.type.subheadline.semibold(), color = adoptInk)
        }
    }
}
