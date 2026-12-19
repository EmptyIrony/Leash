package dev.leash.personal.desktop.welcome

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.Clock
import dev.leash.personal.core.Problem
import dev.leash.personal.core.latestTurnStats
import dev.leash.personal.core.liveTelemetrySnapshot
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.race_adopt
import dev.leash.personal.desktop.res.race_adopt_winner
import dev.leash.personal.desktop.res.race_connecting
import dev.leash.personal.desktop.res.race_failed
import dev.leash.personal.desktop.res.race_launching
import dev.leash.personal.desktop.res.race_many_tools
import dev.leash.personal.desktop.res.race_no_text
import dev.leash.personal.desktop.res.race_not_mounted
import dev.leash.personal.desktop.res.race_offline
import dev.leash.personal.desktop.res.race_one_tool
import dev.leash.personal.desktop.res.race_ready
import dev.leash.personal.desktop.res.race_selected
import dev.leash.personal.desktop.res.race_stopped
import dev.leash.personal.desktop.res.race_streaming
import dev.leash.personal.desktop.res.race_thinking
import dev.leash.personal.desktop.res.race_tokens
import dev.leash.personal.desktop.ui.AgentOrb
import dev.leash.personal.desktop.ui.AuroraBeam
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.LiveEqualizer
import dev.leash.personal.desktop.ui.deskShadow
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.ui.chat.NoticeView
import dev.leash.personal.ui.chat.compactNumber
import dev.leash.personal.ui.chat.formatElapsedTenth
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.welcome.RaceBoard
import dev.leash.personal.ui.welcome.RaceFailure
import dev.leash.personal.ui.welcome.RaceLane
import dev.leash.personal.ui.welcome.RaceTranscript
import kotlinx.coroutines.delay
import org.jetbrains.compose.resources.stringResource
import kotlin.math.max
import kotlin.math.roundToInt

/** One racer to pick in the race setup (ios RaceAgentChip). */
@Composable
internal fun RaceAgentChip(agent: AgentInfo, ready: Boolean, selected: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val c = Leash.colors
    val aura = c.agentTint(agent.id)
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier.pressable(ready, PressScale.Row, onClickLabel = agent.label, onClick = onClick)
            .background(if (selected) aura.copy(alpha = 0.13f) else c.bgSunken, shape)
            .border(if (selected) 1.25.dp else 1.dp, if (selected) aura.copy(alpha = 0.55f) else c.hairline, shape)
            .padding(horizontal = 11.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        AgentIcon(agent.id, 15.dp, Modifier.alpha(if (ready) 1f else 0.45f))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(agent.label, style = DeskType.of(12.5f, if (selected) FontWeight.SemiBold else FontWeight.Medium), color = if (ready) c.textPrimary else c.textTertiary, maxLines = 1)
            Text(
                stringResource(if (!ready) Res.string.race_offline else if (selected) Res.string.race_selected else Res.string.race_ready),
                style = DeskType.of(10.5f), color = if (selected) aura else c.textTertiary, maxLines = 1,
            )
        }
        if (ready) Icon(if (selected) LeashIcons.checkboxOn else LeashIcons.radioOff, null, Modifier.size(14.dp), tint = if (selected) aura else c.textTertiary.copy(alpha = 0.45f))
    }
}

private val Silver = Color(0xFFA3ADBF)
private val Bronze = Color(0xFFEBB333)

/** One racer's column: the live speed, its answer as it streams, the rank and Adopt (ios RaceLaneColumn). */
@Composable
internal fun RaceLaneColumn(
    lane: RaceLane,
    store: ChatStore?,
    onFinish: (cancelled: Boolean) -> Unit,
    onFail: (Problem) -> Unit,
    onAdopt: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val aura = c.agentTint(lane.agentId)
    val version = store?.version?.collectAsState()?.value
    val live = RaceBoard.isLive(lane, store)
    val failed = lane.failure != null
    val winner = lane.finishRank == 1
    val rankColor = when (lane.finishRank) { 1 -> c.success; 2 -> Bronze; else -> Silver }
    val shape = RoundedCornerShape(16.dp)
    val border = when { failed -> c.danger.copy(alpha = 0.45f); winner -> c.success.copy(alpha = 0.55f); live -> aura.copy(alpha = 0.35f); else -> c.hairline }
    val wash = when { winner -> c.success.copy(alpha = 0.06f); live -> aura.copy(alpha = 0.05f); else -> Color.Transparent }

    // settle once the turn ends: a failure if it errored with nothing said, otherwise finished (or stopped)
    var sawRunning by remember(store) { mutableStateOf(false) }
    var settledStats by remember(store) { mutableStateOf<Any?>(null) }
    LaunchedEffect(store, version, lane.status) {
        val st = store ?: return@LaunchedEffect
        if (st.running) { sawRunning = true; return@LaunchedEffect }
        if (!lane.isRunning) return@LaunchedEffect
        val stats = st.latestTurnStats
        val failure = RaceTranscript.failedWithoutAnswer(st)
        when {
            failure != null -> onFail(failure)
            sawRunning || (stats != null && stats.id != settledStats) -> { settledStats = stats?.id; onFinish(RaceTranscript.wasCancelled(st)) }
        }
    }

    Column(modifier.deskShadow(shape, Color.Black.copy(alpha = if (winner) 0.14f else 0.08f), if (winner) 14.dp else 8.dp).clip(shape).background(c.bgRaised).background(Brush.verticalGradient(0f to wash, 0.5f to Color.Transparent)).border(if (winner) 1.25.dp else 1.dp, border, shape)) {
        when {
            live -> AuroraBeam(aura, aura.copy(alpha = 0.55f), height = 2.5.dp)
            failed -> Box(Modifier.fillMaxWidth().height(2.5.dp).background(c.danger.copy(alpha = 0.65f)))
            winner -> Box(Modifier.fillMaxWidth().height(2.5.dp).background(Brush.horizontalGradient(listOf(c.success, c.success.copy(alpha = 0.55f)))))
            else -> Box(Modifier.fillMaxWidth().height(2.5.dp).background(aura.copy(alpha = 0.38f)))
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
            AgentOrb(lane.agentId, 30.dp, pulsing = live)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(lane.label, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
                TelemetrySubline(lane, store, live, aura)
            }
            lane.finishRank?.let { rank ->
                Row(
                    Modifier.background(rankColor.copy(alpha = 0.15f), CircleShape).padding(horizontal = 7.dp, vertical = 3.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    if (rank == 1) Icon(LeashIcons.trophy, null, Modifier.size(10.dp), tint = rankColor)
                    Text("#$rank", style = DeskType.of(11f, FontWeight.Bold, mono = true), color = rankColor)
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        Box(Modifier.weight(1f).fillMaxWidth()) {
            val failure = lane.failure
            when {
                failure != null -> Column(Modifier.fillMaxSize().padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(LeashIcons.warning, null, Modifier.size(22.dp), tint = c.danger)
                    SelectionContainer {
                        Text(
                            when (failure) {
                                is RaceFailure.Unmounted -> stringResource(Res.string.race_not_mounted, failure.display)
                                is RaceFailure.Failed -> problemText(failure.problem)
                            },
                            style = DeskType.of(12.5f), color = c.textSecondary, textAlign = TextAlign.Center,
                        )
                    }
                }
                store != null -> LaneTranscript(store, version, aura, live)
                else -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
                    LiveEqualizer(aura, 14.dp)
                    Text(stringResource(Res.string.race_launching), style = DeskType.of(12.5f), color = c.textSecondary)
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        LaneFooter(lane, store, live, onAdopt)
    }
}

@Composable
private fun TelemetrySubline(lane: RaceLane, store: ChatStore?, live: Boolean, aura: Color) {
    val c = Leash.colors
    val style = DeskType.of(11f, mono = true)
    when {
        live -> {
            var now by remember { mutableLongStateOf(Clock.now()) }
            LaunchedEffect(Unit) { while (true) { delay(250); now = Clock.now() } }
            val snap = store?.liveTelemetrySnapshot(now)
            val elapsed = max(0L, now - (store?.turnStartedAtMs ?: lane.startedAtMs)) / 1000.0
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                (snap?.instantTps ?: snap?.displayTps)?.let { tps ->
                    Text("${tps.roundToInt()} tok/s", style = style.copy(fontWeight = FontWeight.SemiBold), color = aura, maxLines = 1)
                    Text("·", style = style, color = c.textTertiary)
                }
                Text(formatElapsedTenth(elapsed), style = style, color = c.textSecondary, maxLines = 1)
            }
        }
        lane.failure != null -> Text(stringResource(Res.string.race_failed), style = DeskType.of(11f, FontWeight.Medium), color = c.danger)
        lane.isStopped -> Text(stringResource(Res.string.race_stopped), style = DeskType.of(11f, FontWeight.Medium), color = c.textTertiary)
        else -> {
            val stats = store?.latestTurnStats
            val elapsed = stats?.durationMs?.let { it / 1000.0 } ?: lane.finishedAtMs?.let { max(0L, it - lane.startedAtMs) / 1000.0 }
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                stats?.tokensPerSecond?.let { tps ->
                    Text("${tps.roundToInt()} tok/s", style = style, color = c.textSecondary, maxLines = 1)
                    Text("·", style = style, color = c.textTertiary)
                }
                elapsed?.let { Text(formatElapsedTenth(it), style = style, color = c.textTertiary, maxLines = 1) }
            }
        }
    }
}

@Composable
private fun LaneTranscript(store: ChatStore, version: Long?, aura: Color, live: Boolean) {
    val c = Leash.colors
    val t = remember(store, version) { RaceTranscript(store) }
    val list = rememberLazyListState()
    val rows = t.answers.size + t.errors.size
    LaunchedEffect(version, rows) { if (live) list.scrollToItem((list.layoutInfo.totalItemsCount - 1).coerceAtLeast(0)) }
    LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = androidx.compose.foundation.layout.PaddingValues(13.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (t.toolCount > 0 || (live && t.activeTool != null)) item {
            Row(
                Modifier.fillMaxWidth().background(aura.copy(alpha = 0.08f), RoundedCornerShape(8.dp)).padding(horizontal = 9.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(LeashIcons.tool, null, Modifier.size(10.dp), tint = aura)
                Text(
                    if (t.toolCount == 1) stringResource(Res.string.race_one_tool) else stringResource(Res.string.race_many_tools, t.toolCount),
                    style = DeskType.of(11f, FontWeight.SemiBold), color = c.textSecondary,
                )
                t.activeTool?.let { Text("· $it", style = DeskType.of(11f), color = c.textTertiary, maxLines = 1, modifier = Modifier.weight(1f, fill = false)) }
            }
        }
        if (t.answers.isEmpty()) {
            if (live) item {
                Column(Modifier.padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                        LiveEqualizer(aura, 11.dp)
                        Text(t.activeTool ?: stringResource(Res.string.race_thinking), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary, maxLines = 1)
                    }
                    t.thought?.let { MessageChunk(it.text, dimmed = true) }
                }
            } else if (t.errors.isEmpty()) item {
                Text(stringResource(Res.string.race_no_text), style = DeskType.of(12.5f), color = c.textTertiary)
            }
        } else {
            items(t.answers.size) { i -> MessageChunk(t.answers[i].text, dimmed = false) }
        }
        items(t.errors.size) { i -> NoticeView(t.errors[i]) }
    }
}

@Composable
private fun MessageChunk(text: String, dimmed: Boolean) {
    val c = Leash.colors
    SelectionContainer {
        Text(
            text.trim(),
            style = DeskType.of(if (dimmed) 12f else 13f).copy(lineHeight = DeskType.of(if (dimmed) 12f else 13f).fontSize * (if (dimmed) 1.35f else 1.45f)),
            color = if (dimmed) c.thoughtInk else c.textPrimary,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

@Composable
private fun LaneFooter(lane: RaceLane, store: ChatStore?, live: Boolean, onAdopt: (String) -> Unit) {
    val c = Leash.colors
    val sid = lane.sessionId
    val prominent = lane.isFinished && sid != null
    val winner = lane.finishRank == 1
    val fill = when {
        !prominent -> Brush.horizontalGradient(listOf(c.bgRaised, c.bgRaised))
        winner -> Brush.horizontalGradient(listOf(c.success, c.success.copy(alpha = 0.82f)))
        else -> Brush.horizontalGradient(listOf(c.agentTint(lane.agentId), c.agentTint(lane.agentId).copy(alpha = 0.78f)))
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        val tokens = store?.latestTurnStats?.outputTokens
        when {
            tokens != null -> Text(stringResource(Res.string.race_tokens, compactNumber(tokens)), style = DeskType.of(11f, mono = true), color = c.textTertiary)
            live -> Text(stringResource(if (lane.isLaunching) Res.string.race_connecting else Res.string.race_streaming), style = DeskType.of(11f), color = c.textTertiary)
        }
        Spacer(Modifier.weight(1f))
        val label = stringResource(if (prominent) Res.string.race_adopt_winner else Res.string.race_adopt)
        Row(
            Modifier.pressable(sid != null, PressScale.Compact, onClickLabel = label) { sid?.let(onAdopt) }
                .background(fill, CircleShape, alpha = if (sid != null) 1f else 0.45f)
                .then(if (!prominent) Modifier.border(1.dp, c.hairline, CircleShape) else Modifier)
                .height(28.dp).padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(if (winner) LeashIcons.trophy else LeashIcons.openExternal, null, Modifier.size(11.dp), tint = if (prominent) Color.White else c.textPrimary)
            Text(label, style = DeskType.of(12f, FontWeight.SemiBold), color = if (prominent) Color.White else c.textPrimary)
        }
    }
}
