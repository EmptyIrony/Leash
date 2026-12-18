package dev.leash.personal.ui.quota

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import dev.leash.personal.R
import dev.leash.personal.core.ForecastFormat
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.QuotaBudgetAdjustment
import dev.leash.personal.core.QuotaWindowForecast
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.protocol.QuotaCapSource
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.bold
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.tabular
import java.util.Locale
import kotlin.math.abs
import kotlin.math.round
import kotlin.math.roundToInt

/**
 * Interactive USD cap calibration sheet mirroring iOS `QuotaCapCalibrationView`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuotaCapCalibrationSheet(
    window: QuotaWindowForecast,
    onPreview: (QuotaBudgetAdjustment) -> Unit,
    onCommit: (QuotaBudgetAdjustment) -> Unit,
    onDismiss: () -> Unit,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    var isCustom by remember(window.id) { mutableStateOf(window.capSource == QuotaCapSource.Custom || !window.hasLiveQuota) }
    var value by remember(window.id) { mutableDoubleStateOf(window.capUsd) }
    var text by remember(window.id) { mutableStateOf(formatInputUsd(window.capUsd)) }
    val bounds = window.sliderBounds

    fun applyValue(v: Double, commitNow: Boolean = false) {
        val clamped = v.coerceIn(bounds.start.toDouble(), bounds.endInclusive.toDouble())
        value = clamped
        text = formatInputUsd(clamped)
        isCustom = true
        val adj = QuotaBudgetAdjustment.Custom(clamped)
        if (commitNow) onCommit(adj) else onPreview(adj)
    }

    fun stepFor(v: Double): Double = when {
        v < 20.0 -> 1.0
        v < 100.0 -> 5.0
        else -> 10.0
    }

    LeashSheet(
        onDismiss = onDismiss,
        title = "${window.agentLabel} · ${window.shortWindowLabel()}",
        doneLabel = stringResource(R.string.done),
        onDone = onDismiss,
    ) {
        Column(
            Modifier
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(top = 4.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (window.hasLiveQuota) {
                SegmentedControl(
                    options = listOf(stringResource(R.string.runway_cap_auto), stringResource(R.string.runway_cap_custom)),
                    selected = if (isCustom) 1 else 0,
                    onSelect = { idx ->
                        isCustom = idx == 1
                        if (!isCustom) {
                            onCommit(QuotaBudgetAdjustment.Auto)
                        } else {
                            onCommit(QuotaBudgetAdjustment.Custom(value))
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            // Hero USD editor + steppers
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(LeashShapes.card)
                    .background(c.bgRaised)
                    .border(1.dp, c.hairline, LeashShapes.card)
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                LeashButton(
                    text = "−",
                    onClick = { haptics.touch(Haptic.Selection); applyValue(value - stepFor(value), commitNow = true) },
                    style = ButtonStyle.Tinted,
                    size = ButtonSize.Small,
                )
                Row(Modifier.weight(1f), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                    Text("≈ $", style = Leash.type.title2.bold(), color = c.textSecondary)
                    BasicTextField(
                        value = text,
                        onValueChange = { raw ->
                            val clean = raw.filter { it.isDigit() || it == '.' }.take(8)
                            text = clean
                            clean.toDoubleOrNull()?.takeIf { it > 0.0 }?.let { v ->
                                value = v.coerceIn(bounds.start.toDouble(), bounds.endInclusive.toDouble())
                                isCustom = true
                                onPreview(QuotaBudgetAdjustment.Custom(value))
                            }
                        },
                        singleLine = true,
                        textStyle = Leash.type.title1.bold().tabular().copy(color = c.textPrimary),
                        cursorBrush = SolidColor(c.accent),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                        modifier = Modifier.width(96.dp),
                    )
                }
                LeashButton(
                    text = "+",
                    onClick = { haptics.touch(Haptic.Selection); applyValue(value + stepFor(value), commitNow = true) },
                    style = ButtonStyle.Tinted,
                    size = ButtonSize.Small,
                )
            }

            // Live Slider
            Slider(
                value = value.toFloat().coerceIn(bounds.start, bounds.endInclusive),
                onValueChange = { raw ->
                    val snap = if (bounds.endInclusive <= 200f) round(raw.toDouble()) else round(raw / 5.0) * 5.0
                    applyValue(snap, commitNow = false)
                },
                onValueChangeFinished = {
                    haptics.touch(Haptic.Selection)
                    onCommit(QuotaBudgetAdjustment.Custom(value))
                },
                valueRange = bounds,
                colors = SliderDefaults.colors(
                    thumbColor = c.accentControl,
                    activeTrackColor = c.accentControl,
                    inactiveTrackColor = c.controlFill,
                ),
            )

            // Quick preset chips
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                window.calibrationPresets.forEach { preset ->
                    val on = isCustom && abs(value - preset) < 0.5
                    Box(
                        Modifier
                            .pressable(scale = PressScale.Compact) {
                                haptics.touch(Haptic.Selection)
                                applyValue(preset, commitNow = true)
                            }
                            .clip(LeashShapes.capsule)
                            .background(if (on) c.accent.copy(alpha = 0.16f) else c.bgSunken)
                            .border(1.dp, if (on) c.accent.copy(alpha = 0.5f) else c.hairline, LeashShapes.capsule)
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                    ) {
                        Text(ForecastFormat.capUsd(preset), style = Leash.type.footnote.medium().tabular(), color = if (on) c.accent else c.textPrimary)
                    }
                }
            }

            // Evidence box
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(LeashShapes.row)
                    .background(c.bgSunken)
                    .border(1.dp, c.hairline, LeashShapes.row)
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    stringResource(
                        R.string.runway_evidence_ledger,
                        UsageFormat.usd(window.windowSpendUsd),
                        window.windowTurns,
                        (window.usedFraction * 100.0).roundToInt(),
                    ),
                    style = Leash.type.footnote,
                    color = c.textSecondary,
                )
                val implied = window.impliedCapUsd
                if (implied != null && window.hasLiveQuota) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            stringResource(R.string.runway_implied_cap, ForecastFormat.capUsd(implied)),
                            style = Leash.type.footnote.medium(),
                            color = c.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                        LeashButton(
                            stringResource(R.string.runway_use_auto),
                            { isCustom = false; onCommit(QuotaBudgetAdjustment.Auto) },
                            style = ButtonStyle.Plain,
                            size = ButtonSize.Small,
                        )
                    }
                } else if (!window.hasLiveQuota) {
                    Text(stringResource(R.string.runway_no_live_feed), style = Leash.type.caption, color = c.textTertiary)
                } else {
                    Text(stringResource(R.string.runway_auto_warmup_note), style = Leash.type.caption, color = c.textTertiary)
                }
            }
        }
    }
}

private fun formatInputUsd(v: Double): String =
    if (v >= 100.0 || v % 1.0 == 0.0) v.roundToInt().toString() else String.format(Locale.US, "%.1f", v)
