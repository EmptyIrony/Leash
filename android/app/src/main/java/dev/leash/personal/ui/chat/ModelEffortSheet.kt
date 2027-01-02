package dev.leash.personal.ui.chat

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.R
import dev.leash.personal.core.ConfigChoice
import dev.leash.personal.core.ConfigOption
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.core.fraction
import dev.leash.personal.core.limiting
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.string
import dev.leash.personal.text.quotaShortLabel
import dev.leash.personal.ui.components.Provider
import dev.leash.personal.ui.components.ProviderIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.RingGauge
import dev.leash.personal.ui.design.components.GlassCircleButton
import dev.leash.personal.ui.design.components.GroupCard
import dev.leash.personal.ui.design.components.GroupRow
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.LeashSwitch
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.quota.quotaRingTint
import dev.leash.personal.ui.quota.quotaTint
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.back
import dev.leash.personal.ui.res.model
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource

private fun isOrchestratorChoice(ch: ConfigChoice) =
    ch.value.contains("orchestrator", ignoreCase = true) || ch.name.contains("orchestrator", ignoreCase = true)

@Composable
private fun effortBlurb(id: String): String = when (id) {
    "default" -> stringResource(R.string.effort_blurb_default)
    "low" -> stringResource(R.string.effort_blurb_low)
    "medium" -> stringResource(R.string.effort_blurb_medium)
    "high" -> stringResource(R.string.effort_blurb_high)
    "xhigh", "max" -> stringResource(R.string.effort_blurb_max)
    else -> ""
}

@Composable
private fun providerName(p: Provider): String = when (p) {
    Provider.Gemini -> "Gemini"
    Provider.Anthropic -> "Anthropic"
    Provider.OpenAI -> "OpenAI"
    Provider.Other -> stringResource(R.string.provider_other)
}

/**
 * Unified Model & Thinking Effort sheet mirroring iOS `ModelEffortPopover`:
 * Opens to the compact Effort card (with chunky capsule detent slider & tappable model header) when Effort is available,
 * flipping in-place to the provider-grouped Model list (with Orchestrator toggle and quota rings).
 */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
internal fun ModelEffortSheet(
    modelOption: ConfigOption?,
    effortOption: ConfigOption?,
    agent: String,
    quota: QuotaInfo?,
    orchestrator: Boolean?,
    onToggleOrchestrator: (Boolean) -> Unit,
    onSelectModel: (String) -> Unit,
    onSelectEffort: (String) -> Unit,
    dismiss: () -> Unit,
) {
    var pickingModel by remember { mutableStateOf(effortOption == null) }
    val title = if (pickingModel) stringResource(Res.string.model) else stringResource(R.string.thinking)

    LeashSheet(
        onDismiss = dismiss,
        title = title,
        leadingAction = if (pickingModel && effortOption != null) ({
            GlassCircleButton(
                LeashIcons.back,
                stringResource(Res.string.back),
                { pickingModel = false },
                size = 36.dp,
            )
        }) else null,
    ) {
        val reduced = dev.leash.personal.ui.design.LocalReduceMotion.current
        AnimatedContent(
            targetState = pickingModel,
            transitionSpec = {
                val layoutF = dev.leash.personal.ui.design.MotionCurve.Layout.spec<Float>(reduced, 0.001f)
                val layoutI = dev.leash.personal.ui.design.MotionCurve.Layout.spec<androidx.compose.ui.unit.IntOffset>(reduced, androidx.compose.ui.unit.IntOffset(1, 1))
                if (reduced) {
                    fadeIn(layoutF) togetherWith fadeOut(layoutF)
                } else if (targetState) {
                    (slideInHorizontally(layoutI) { it / 4 } + fadeIn(layoutF)) togetherWith
                        (slideOutHorizontally(layoutI) { -it / 6 } + fadeOut(layoutF))
                } else {
                    (slideInHorizontally(layoutI) { -it / 4 } + fadeIn(layoutF)) togetherWith
                        (slideOutHorizontally(layoutI) { it / 6 } + fadeOut(layoutF))
                }
            },
            label = "modelEffortPanel",
        ) { showModels ->
            if (!showModels && effortOption != null) {
                EffortPanel(
                    effortOption = effortOption,
                    modelOption = modelOption,
                    agent = agent,
                    onOpenModelPicker = { pickingModel = true },
                    onSelectEffort = onSelectEffort,
                )
            } else if (modelOption != null) {
                ModelListPanel(
                    option = modelOption,
                    agent = agent,
                    quota = quota,
                    orchestrator = orchestrator,
                    hasEffort = effortOption != null,
                    onToggleOrchestrator = onToggleOrchestrator,
                    onSelect = { v ->
                        val changed = v != modelOption.current.string
                        if (changed) onSelectModel(v)
                        if (effortOption != null && changed) pickingModel = false else dismiss()
                    },
                )
            }
        }
    }
}

@Composable
private fun EffortPanel(
    effortOption: ConfigOption,
    modelOption: ConfigOption?,
    agent: String,
    onOpenModelPicker: () -> Unit,
    onSelectEffort: (String) -> Unit,
) {
    val c = Leash.colors
    val levels = effortOption.choices
    var selectedIdx by remember(effortOption.current) {
        mutableIntStateOf(levels.indexOfFirst { it.value == effortOption.current.string }.coerceAtLeast(0))
    }
    val level = levels.getOrNull(selectedIdx)

    Column(
        Modifier
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(top = 4.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        modelOption?.let { opt ->
            GroupCard {
                GroupRow(last = true, onClick = onOpenModelPicker) {
                    ProviderIcon(if (agent == "claude") Provider.Anthropic else Provider.of(opt.current.string), 20.dp)
                    Column(Modifier.weight(1f).padding(start = 2.dp)) {
                        Text(stringResource(Res.string.model), style = Leash.type.caption, color = c.textSecondary)
                        Text(opt.currentName, style = Leash.type.body.medium(), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Icon(LeashIcons.chevronRight, null, Modifier.size(18.dp), tint = c.textTertiary)
                }
            }
        }
        GroupCard {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(LeashIcons.effort, null, Modifier.size(20.dp), tint = c.accent)
                    Text(
                        level?.let { effortName(it.value, it.name) } ?: "",
                        style = Leash.type.title3,
                        color = c.textPrimary,
                        modifier = Modifier.weight(1f).padding(start = 8.dp),
                    )
                }
                if (levels.size > 1) {
                    DetentSlider(
                        count = levels.size,
                        selectedIndex = selectedIdx,
                        onSelect = { idx ->
                            selectedIdx = idx
                            levels.getOrNull(idx)?.let { onSelectEffort(it.value) }
                        },
                    )
                }
                Row {
                    Text(levels.firstOrNull()?.let { effortName(it.value, it.name) } ?: "", style = Leash.type.caption, color = c.textSecondary, modifier = Modifier.weight(1f))
                    Text(levels.lastOrNull()?.let { effortName(it.value, it.name) } ?: "", style = Leash.type.caption, color = c.textSecondary)
                }
            }
        }
        val blurb = effortBlurb(level?.value ?: "")
        if (blurb.isNotEmpty()) {
            Text(blurb, style = Leash.type.subheadline, color = c.textSecondary, modifier = Modifier.padding(horizontal = 32.dp))
        }
    }
}

/** Chunky 32dp capsule detent slider with 26dp floating white knob & per-detent haptic (mirrors iOS `DetentSlider`). */
@Composable
private fun DetentSlider(count: Int, selectedIndex: Int, onSelect: (Int) -> Unit) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    val maxIdx = (count - 1).coerceAtLeast(1)
    val currentIndex by rememberUpdatedState(selectedIndex)
    val currentOnSelect by rememberUpdatedState(onSelect)
    var dragging by remember { mutableStateOf(false) }

    BoxWithConstraints(
        Modifier
            .fillMaxWidth()
            .height(34.dp)
            .clip(LeashShapes.capsule)
            .background(c.segmentTrack)
            .border(1.dp, c.hairline, LeashShapes.capsule)
            .pointerInput(count) {
                detectTapGestures { offset ->
                    val frac = (offset.x / size.width.toFloat()).coerceIn(0f, 1f)
                    val next = (frac * maxIdx).roundToInt().coerceIn(0, maxIdx)
                    if (next != currentIndex) {
                        haptics.touch(Haptic.Selection)
                        currentOnSelect(next)
                    }
                }
            }
            .pointerInput(count) {
                detectHorizontalDragGestures(
                    onDragStart = { dragging = true },
                    onDragEnd = {
                        dragging = false
                        haptics.touch(Haptic.Light)
                    },
                    onDragCancel = { dragging = false },
                    onHorizontalDrag = { change, _ ->
                        change.consume()
                        val frac = (change.position.x / size.width.toFloat()).coerceIn(0f, 1f)
                        val next = (frac * maxIdx).roundToInt().coerceIn(0, maxIdx)
                        if (next != currentIndex) {
                            haptics.touch(Haptic.Selection)
                            currentOnSelect(next)
                        }
                    },
                )
            }
            .padding(4.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        val knobSize = 26.dp
        val travel = (maxWidth - knobSize).coerceAtLeast(0.dp)
        val frac = selectedIndex.toFloat() / maxIdx.toFloat()
        val thumbX by androidx.compose.animation.core.animateDpAsState(travel * frac, Motion.disclose(), label = "detentThumb")
        val knobScale by animateFloatAsState(if (dragging) 1.08f else 1f, Motion.press(), label = "detentKnobScale")

        Box(
            Modifier
                .fillMaxWidth(((thumbX + knobSize) / maxWidth).coerceIn(0.08f, 1f))
                .height(26.dp)
                .clip(LeashShapes.capsule)
                .background(Brush.horizontalGradient(listOf(c.accentControl.copy(alpha = 0.65f), c.accentControl))),
        )

        Row(
            Modifier.fillMaxWidth().padding(horizontal = 10.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            for (i in 0 until count) {
                Box(
                    Modifier
                        .size(5.dp)
                        .clip(CircleShape)
                        .background(
                            when {
                                i == selectedIndex -> Color.Transparent
                                i < selectedIndex -> Color.White.copy(alpha = 0.45f)
                                else -> c.textTertiary.copy(alpha = 0.55f)
                            },
                        ),
                )
            }
        }

        Box(
            Modifier
                .offset(x = thumbX)
                .size(knobSize)
                .scale(knobScale)
                .dropShadow(CircleShape, androidx.compose.ui.graphics.shadow.Shadow(4.dp, Color.Black, offset = androidx.compose.ui.unit.DpOffset(0.dp, 1.dp), alpha = 0.22f))
                .clip(CircleShape)
                .background(Color.White),
        )
    }
}

@Composable
private fun ModelListPanel(
    option: ConfigOption,
    agent: String,
    quota: QuotaInfo?,
    orchestrator: Boolean?,
    hasEffort: Boolean,
    onToggleOrchestrator: (Boolean) -> Unit,
    onSelect: (String) -> Unit,
) {
    val c = Leash.colors
    fun providerOf(ch: ConfigChoice) = if (agent == "claude") Provider.Anthropic else Provider.of(ch.value)
    val visibleChoices = if (orchestrator == false) option.choices.filterNot(::isOrchestratorChoice).ifEmpty { option.choices } else option.choices
    val groups = listOf(Provider.Gemini, Provider.Anthropic, Provider.OpenAI, Provider.Other).mapNotNull { p ->
        visibleChoices.filter { providerOf(it) == p }.takeIf { it.isNotEmpty() }?.let { p to it }
    }
    Column(Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
        if (orchestrator != null) {
            val cur = option.current.string
            val currentIsOrch = (cur?.contains("orchestrator", ignoreCase = true) == true) ||
                (option.choices.firstOrNull { it.value == cur }?.let(::isOrchestratorChoice) == true)
            val fixedEffort = orchestrator && !hasEffort && currentIsOrch
            GroupCard {
                GroupRow(last = true, verticalPadding = 6.dp, onClick = { onToggleOrchestrator(!orchestrator) }) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(stringResource(R.string.orchestrator), style = Leash.type.body, color = c.textPrimary)
                        Text(
                            stringResource(
                                when {
                                    fixedEffort -> R.string.orchestrator_fixed_effort
                                    orchestrator -> R.string.orchestrator_on_desc
                                    else -> R.string.orchestrator_off_desc
                                },
                            ),
                            style = Leash.type.footnote, color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis,
                        )
                    }
                    LeashSwitch(orchestrator, onToggleOrchestrator)
                }
            }
            Box(Modifier.padding(top = 8.dp))
        }
        groups.forEach { (p, choices) ->
            val limit = quota?.limiting(if (agent == "claude" || agent == "codex") option.current.string else QuotaFormat.poolHint(p.name.lowercase()), agent)
            SectionHeader(
                providerName(p), leading = { ProviderIcon(p, 16.dp) },
                trailing = limit?.second?.let { b ->
                    val f = b.fraction
                    if (f == null) null else ({
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                            RingGauge(f.toFloat(), size = 11.dp, stroke = 1.6.dp, tint = quotaRingTint(f))
                            Text(quotaShortLabel(b.window) + " " + QuotaFormat.percent(f) + "%", style = Leash.type.caption2.tabular(), color = if (QuotaFormat.isTight(f)) quotaTint(f) else c.textTertiary)
                        }
                    })
                },
            )
            GroupCard {
                choices.forEachIndexed { i, ch ->
                    val selected = ch.value == option.current.string
                    GroupRow(last = i == choices.lastIndex, separatorInset = 48.dp, onClick = { onSelect(ch.value) }) {
                        ProviderIcon(p, 20.dp)
                        Column(Modifier.weight(1f).padding(start = 2.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(ch.name, style = Leash.type.body, color = c.textPrimary)
                            val desc = ch.description
                            if (!desc.isNullOrEmpty()) Text(desc, style = Leash.type.footnote, color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                        if (selected) Icon(LeashIcons.check, null, Modifier.size(20.dp), tint = c.accent)
                    }
                }
            }
            Box(Modifier.padding(top = 8.dp))
        }
    }
}
