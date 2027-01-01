package dev.leash.personal.ui.chat

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.Clock
import dev.leash.personal.core.LiveTelemetryPhase
import dev.leash.personal.core.LiveTelemetrySnapshot
import dev.leash.personal.core.TurnStats
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.latestTurnStats
import dev.leash.personal.core.liveTelemetrySnapshot
import dev.leash.personal.core.sessionTelemetry
import dev.leash.personal.ui.components.ObserveChat
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.components.Chip
import dev.leash.personal.ui.design.components.GroupCard
import dev.leash.personal.ui.design.components.GroupRow
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.core.platform.formatFixed
import kotlinx.coroutines.delay
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.model
import dev.leash.personal.ui.res.telemetry_cache_hit
import dev.leash.personal.ui.res.telemetry_cache_pct
import dev.leash.personal.ui.res.telemetry_context
import dev.leash.personal.ui.res.telemetry_duration
import dev.leash.personal.ui.res.telemetry_elapsed
import dev.leash.personal.ui.res.telemetry_est_cost
import dev.leash.personal.ui.res.telemetry_generated
import dev.leash.personal.ui.res.telemetry_generation
import dev.leash.personal.ui.res.telemetry_last_turn
import dev.leash.personal.ui.res.telemetry_live_speed
import dev.leash.personal.ui.res.telemetry_peak_speed
import dev.leash.personal.ui.res.telemetry_running_tools
import dev.leash.personal.ui.res.telemetry_speed
import dev.leash.personal.ui.res.telemetry_streaming
import dev.leash.personal.ui.res.telemetry_this_session
import dev.leash.personal.ui.res.telemetry_this_turn
import dev.leash.personal.ui.res.telemetry_total_tokens
import dev.leash.personal.ui.res.telemetry_ttft
import dev.leash.personal.ui.res.telemetry_turns
import dev.leash.personal.ui.res.thinking_plain
import dev.leash.personal.ui.res.usage_cache_read
import dev.leash.personal.ui.res.usage_cache_write
import dev.leash.personal.ui.res.usage_input
import dev.leash.personal.ui.res.usage_output

/**
 * Floating live/settled telemetry pill docked right above the composer slab (mirrors iOS `IOSLiveTelemetryPill`).
 * - Live: 4Hz sliding-window tok/s + 6-bar waveform + output tokens + cache hit + independent 10Hz stopwatch.
 * - Settled: stays calmly in place after turn ends with a 620ms green settle pulse; tucks into [SettledTelemetryChip] when typing.
 */
@Composable
fun LiveTelemetryPill(
    store: ChatStore,
    composerFocused: Boolean,
    trayVisible: Boolean,
    settleTick: Int,
    onTap: () -> Unit,
    modifier: Modifier = Modifier,
) {
    ObserveChat()
    val running = store.running
    val lastStats = store.latestTurnStats
    val visible = (running || (!composerFocused && lastStats != null)) && !trayVisible
    val reduced = LocalReduceMotion.current

    AnimatedVisibility(
        visible = visible,
        enter = Motion.materializeEnter(reduced),
        exit = Motion.materializeExit(reduced),
        modifier = modifier,
    ) {
        val c = Leash.colors
        val settleScale = remember { Animatable(1f) }
        var settling by remember { mutableStateOf(false) }
        LaunchedEffect(settleTick) {
            if (settleTick > 0 && !reduced) {
                settling = true
                settleScale.snapTo(1.045f)
                settleScale.animateTo(1f, dev.leash.personal.ui.design.MotionCurve.JellyPop.spec(false))
                delay(200L)
                settling = false
            }
        }

        val borderTint by animateColorAsState(
            targetValue = if (settling) c.success.copy(alpha = 0.65f) else Color.Transparent,
            animationSpec = Motion.quick(),
            label = "settleBorder",
        )
        val glassTint = when {
            settling -> c.success.copy(alpha = 0.14f)
            running -> c.agentTint(store.agent).copy(alpha = 0.08f)
            else -> Color.Unspecified
        }

        Row(
            Modifier
                .fillMaxWidth()
                .scale(settleScale.value)
                .pressable(scale = PressScale.Compact, onClick = onTap)
                .heightIn(min = 34.dp)
                .glass(LeashShapes.capsule, tint = glassTint, blur = true, interactive = true)
                .then(if (settling) Modifier.border(1.2.dp, borderTint, LeashShapes.capsule) else Modifier)
                .padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (running) {
                LivePillContent(store)
            } else if (lastStats != null) {
                SettledPillContent(lastStats)
            }
            Icon(LeashIcons.unfoldMore, contentDescription = null, tint = c.textTertiary, modifier = Modifier.size(14.dp))
        }
    }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.LivePillContent(store: ChatStore) {
    val c = Leash.colors
    // 4Hz calm snapshot for tok/s and bars
    val snap by produceState(initialValue = store.liveTelemetrySnapshot(), store, store.running) {
        while (store.running) {
            value = store.liveTelemetrySnapshot(Clock.now())
            delay(250L)
        }
    }
    // 10Hz independent stopwatch anchored to turnStartedAtMs
    val elapsedSec by produceState(initialValue = snap.elapsedSeconds, store.turnStartedAtMs, store.running) {
        while (store.running) {
            val start = store.turnStartedAtMs
            value = if (start != null) ((Clock.now() - start).coerceAtLeast(0L)) / 1000.0 else 0.0
            delay(100L)
        }
    }

    val dotColor = when (snap.phase) {
        LiveTelemetryPhase.Streaming -> c.running
        LiveTelemetryPhase.Tools -> c.agentTint(store.agent)
        LiveTelemetryPhase.Thinking -> c.thoughtInk
    }

    // Breathing concentric phase dot (mirrors iOS IOSLiveTelemetryPill)
    val reduced = LocalReduceMotion.current
    val ringScale = if (!reduced) {
        rememberInfiniteTransition(label = "phasePulse")
            .animateFloat(0.85f, 1.35f, infiniteRepeatable(tween(950), RepeatMode.Reverse), label = "phaseRingScale")
    } else null
    Box(Modifier.size(12.dp), contentAlignment = Alignment.Center) {
        Box(Modifier.size(10.dp).graphicsLayer {
            val s = ringScale?.value ?: 1f
            scaleX = s
            scaleY = s
        }.clip(CircleShape).background(dotColor.copy(alpha = 0.24f)))
        Box(Modifier.size(5.dp).clip(CircleShape).background(dotColor))
    }

    val tps = snap.instantTps ?: snap.displayTps
    if (snap.phase == LiveTelemetryPhase.Streaming && tps != null) {
        Text(
            text = "${tps.roundToInt()} tok/s",
            style = Leash.type.caption.semibold().tabular(),
            color = c.textPrimary,
            maxLines = 1,
        )
        LiveSpeedBars(snap.bars, tint = c.running)
    } else {
        val carried = snap.carried
        Text(
            text = if (carried != null) liveText(carried) else when (snap.phase) {
                LiveTelemetryPhase.Tools -> stringResource(Res.string.telemetry_running_tools)
                LiveTelemetryPhase.Streaming -> stringResource(Res.string.telemetry_streaming)
                LiveTelemetryPhase.Thinking -> stringResource(Res.string.thinking_plain)
            },
            style = Leash.type.caption.medium(),
            color = c.textSecondary,
            maxLines = 1,
            overflow = if (carried != null) TextOverflow.MiddleEllipsis else TextOverflow.Ellipsis,
            modifier = if (carried != null) Modifier.weight(1f) else Modifier,
        )
        if (tps != null && carried == null) {
            Text(
                text = "${tps.roundToInt()}/s",
                style = Leash.type.caption.tabular(),
                color = c.textTertiary,
                maxLines = 1,
            )
        }
    }

    if (snap.outputTokens > 0) {
        val prefix = if (snap.outputIsEstimated) "↓~" else "↓"
        Text(
            text = prefix + UsageFormat.compactTokens(snap.outputTokens),
            style = Leash.type.caption.tabular(),
            color = c.textSecondary,
            maxLines = 1,
        )
    }

    snap.cacheHitRate?.let { hit ->
        val pct = (hit * 100.0).roundToInt()
        Text(
            text = stringResource(Res.string.telemetry_cache_pct, pct),
            style = Leash.type.caption.medium().tabular(),
            color = if (pct >= 50) c.success else c.textTertiary,
            maxLines = 1,
        )
    }

    if (snap.carried == null) Spacer(Modifier.weight(1f))

    Text(
        text = formatElapsedTenth(elapsedSec),
        style = Leash.type.caption.medium().tabular(),
        color = c.textSecondary,
        maxLines = 1,
    )
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.SettledPillContent(stats: TurnStats) {
    val c = Leash.colors
    Icon(LeashIcons.turbo, contentDescription = null, tint = c.accent, modifier = Modifier.size(13.dp))
    stats.tokensPerSecond?.takeIf { it > 0.1 }?.let { tps ->
        Text(
            text = "${tps.roundToInt()} tok/s",
            style = Leash.type.caption.semibold().tabular(),
            color = c.textPrimary,
            maxLines = 1,
        )
    }
    stats.cacheHitRate?.let { hit ->
        val pct = (hit * 100.0).roundToInt()
        Text(
            text = stringResource(Res.string.telemetry_cache_pct, pct),
            style = Leash.type.caption.medium().tabular(),
            color = if (pct >= 50) c.success else c.textTertiary,
            maxLines = 1,
        )
    }
    stats.outputTokens?.takeIf { it > 0 }?.let { out ->
        Text(
            text = "↓${UsageFormat.compactTokens(out)}",
            style = Leash.type.caption.tabular(),
            color = c.textSecondary,
            maxLines = 1,
        )
    }
    Spacer(Modifier.weight(1f))
    stats.costUsd?.takeIf { it > 0.0 }?.let { cost ->
        Text(
            text = UsageFormat.usd(cost),
            style = Leash.type.caption.medium().tabular(),
            color = c.textSecondary,
            maxLines = 1,
        )
    } ?: stats.durationMs?.takeIf { it > 0 }?.let { ms ->
        Text(
            text = formatElapsedTenth(ms / 1000.0),
            style = Leash.type.caption.tabular(),
            color = c.textTertiary,
            maxLines = 1,
        )
    }
}

/** 6 animated vertical capsule bars for real-time speed rhythm (iOS `LiveSpeedBars`). */
@Composable
fun LiveSpeedBars(bars: List<Double>, tint: Color, modifier: Modifier = Modifier) {
    Row(
        modifier.height(12.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.Bottom,
    ) {
        bars.take(6).forEachIndexed { idx, h ->
            val anim by animateFloatAsState(
                targetValue = h.toFloat().coerceIn(0.14f, 1f),
                animationSpec = tween(180),
                label = "bar$idx",
            )
            Box(
                Modifier
                    .width(2.2.dp)
                    .height((12f * anim).dp)
                    .clip(LeashShapes.capsule)
                    .background(tint.copy(alpha = 0.45f + 0.55f * anim))
            )
        }
    }
}

/** Compact settled telemetry chip tucked into the composer chip row while typing (iOS `IOSSettledTelemetryChip`). */
@Composable
fun SettledTelemetryChip(stats: TurnStats, onClick: () -> Unit) {
    val c = Leash.colors
    val parts = buildList {
        stats.tokensPerSecond?.takeIf { it > 0.1 }?.let { add("${it.roundToInt()}/s") }
        stats.cacheHitRate?.let { add("${(it * 100).roundToInt()}%") }
        if (isEmpty()) stats.outputTokens?.takeIf { it > 0 }?.let { add("↓${UsageFormat.compactTokens(it)}") }
    }
    if (parts.isEmpty()) return
    Chip(
        text = parts.joinToString(" · "),
        onClick = onClick,
        icon = LeashIcons.turbo,
        ink = c.textSecondary,
        chevron = false,
    )
}

/** The telemetry breakdown mirroring iOS `TelemetryPopoverView` (This Turn, Last Turn, This Session): the phone shows it in a sheet. */
@Composable
fun TelemetryDetails(store: ChatStore, modifier: Modifier = Modifier) {
    ObserveChat()
    val c = Leash.colors
    val running = store.running
    val liveSnap by produceState<LiveTelemetrySnapshot?>(
        initialValue = if (running) store.liveTelemetrySnapshot() else null,
        store,
        running,
    ) {
        if (!running) { value = null; return@produceState }
        while (store.running) {
            value = store.liveTelemetrySnapshot(Clock.now())
            delay(500L)
        }
    }
    val last = store.latestTurnStats
    val session = store.sessionTelemetry
    val ctx = store.usage

    Column(modifier, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        liveSnap?.let { snap ->
            SectionHeader(stringResource(Res.string.telemetry_this_turn))
            GroupCard {
                val rows = buildList {
                    snap.displayTps?.let { add(stringResource(Res.string.telemetry_live_speed) to "${it.roundToInt()} tok/s") }
                    snap.peakTps?.let { add(stringResource(Res.string.telemetry_peak_speed) to "${it.roundToInt()} tok/s") }
                    snap.ttftSeconds?.let { add(stringResource(Res.string.telemetry_ttft) to formatElapsedTenth(it)) }
                    add(stringResource(Res.string.telemetry_elapsed) to formatElapsedTenth(snap.elapsedSeconds))
                    if (snap.outputTokens > 0) {
                        add(stringResource(Res.string.telemetry_generated) to (if (snap.outputIsEstimated) "~" else "") + UsageFormat.compactTokens(snap.outputTokens))
                    }
                    snap.inputTokens?.let { add(stringResource(Res.string.usage_input) to UsageFormat.compactTokens(it)) }
                    snap.cacheHitRate?.let { add(stringResource(Res.string.telemetry_cache_hit) to "${(it * 100).roundToInt()}%") }
                    snap.cachedReadTokens?.let { add(stringResource(Res.string.usage_cache_read) to UsageFormat.compactTokens(it)) }
                    snap.cachedWriteTokens?.let { add(stringResource(Res.string.usage_cache_write) to UsageFormat.compactTokens(it)) }
                    snap.costUsd?.let { add(stringResource(Res.string.telemetry_est_cost) to UsageFormat.usd(it)) }
                    ctx?.takeIf { it.second > 0 }?.let { (u, s) ->
                        val pct = ((u.toDouble() / s) * 100).roundToInt()
                        add(stringResource(Res.string.telemetry_context) to "${UsageFormat.compactTokens(u)} / ${UsageFormat.compactTokens(s)} ($pct%)")
                    }
                }
                rows.forEachIndexed { i, (k, v) -> MetricRow(k, v, last = i == rows.lastIndex) }
            }
        }

        last?.let { st ->
            SectionHeader(stringResource(Res.string.telemetry_last_turn))
            GroupCard {
                val rows = buildList {
                    st.model?.takeIf { it.isNotEmpty() }?.let { add(stringResource(Res.string.model) to it) }
                    st.tokensPerSecond?.takeIf { it > 0.1 }?.let { add(stringResource(Res.string.telemetry_speed) to "${it.roundToInt()} tok/s") }
                    st.ttftMs?.takeIf { it > 0 }?.let { add(stringResource(Res.string.telemetry_ttft) to formatElapsedTenth(it / 1000.0)) }
                    st.durationMs?.takeIf { it > 0 }?.let { add(stringResource(Res.string.telemetry_duration) to formatElapsedTenth(it / 1000.0)) }
                    st.generationMs?.takeIf { it > 0 }?.let { add(stringResource(Res.string.telemetry_generation) to formatElapsedTenth(it / 1000.0)) }
                    st.cacheHitRate?.let { add(stringResource(Res.string.telemetry_cache_hit) to "${(it * 100).roundToInt()}%") }
                    st.inputTokens?.let { add(stringResource(Res.string.usage_input) to UsageFormat.compactTokens(it)) }
                    st.cachedTokens?.takeIf { it > 0 }?.let { add(stringResource(Res.string.usage_cache_read) to UsageFormat.compactTokens(it)) }
                    st.cachedWriteTokens?.takeIf { it > 0 }?.let { add(stringResource(Res.string.usage_cache_write) to UsageFormat.compactTokens(it)) }
                    st.outputTokens?.let { out ->
                        val th = st.thoughtTokens?.takeIf { it > 0 }
                        val label = if (th != null) "${UsageFormat.compactTokens(out)} (+${UsageFormat.compactTokens(th)})" else UsageFormat.compactTokens(out)
                        add(stringResource(Res.string.usage_output) to label)
                    }
                    st.costUsd?.takeIf { it > 0.0 }?.let { add(stringResource(Res.string.telemetry_est_cost) to UsageFormat.usd(it)) }
                }
                rows.forEachIndexed { i, (k, v) -> MetricRow(k, v, last = i == rows.lastIndex) }
            }
        }

        session?.let { s ->
            SectionHeader(stringResource(Res.string.telemetry_this_session))
            GroupCard {
                val rows = buildList {
                    add(stringResource(Res.string.telemetry_turns) to s.turns.toString())
                    add(stringResource(Res.string.telemetry_total_tokens) to UsageFormat.compactTokens(s.totalTokens))
                    s.cacheHitRate?.let { add(stringResource(Res.string.telemetry_cache_hit) to "${(it * 100).roundToInt()}%") }
                    if (s.costUsd > 0.0) add(stringResource(Res.string.telemetry_est_cost) to UsageFormat.usd(s.costUsd))
                    ctx?.takeIf { it.second > 0 }?.let { (u, sz) ->
                        val pct = ((u.toDouble() / sz) * 100).roundToInt()
                        add(stringResource(Res.string.telemetry_context) to "${UsageFormat.compactTokens(u)} / ${UsageFormat.compactTokens(sz)} ($pct%)")
                    }
                }
                rows.forEachIndexed { i, (k, v) -> MetricRow(k, v, last = i == rows.lastIndex) }
            }
        }
    }
}

@Composable
private fun MetricRow(label: String, value: String, last: Boolean) {
    val c = Leash.colors
    GroupRow(last = last, minHeight = 44.dp, verticalPadding = 8.dp) {
        Text(label, style = Leash.type.subheadline, color = c.textSecondary, modifier = Modifier.weight(1f))
        Text(value, style = Leash.type.subheadline.medium().tabular(), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

fun formatElapsedTenth(seconds: Double): String {
    val s = seconds.coerceAtLeast(0.0)
    if (s >= 60.0) {
        val total = s.toLong()
        val m = total / 60L
        val rem = total % 60L
        return "${m}m ${rem}s"
    }
    return formatFixed(s, 1) + "s"
}
