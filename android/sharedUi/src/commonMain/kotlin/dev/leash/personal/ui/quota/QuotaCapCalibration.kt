package dev.leash.personal.ui.quota

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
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
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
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
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.runway_auto_warmup_note
import dev.leash.personal.ui.res.runway_cap_auto
import dev.leash.personal.ui.res.runway_cap_custom
import dev.leash.personal.ui.res.runway_evidence_ledger
import dev.leash.personal.ui.res.runway_implied_cap
import dev.leash.personal.ui.res.runway_no_live_feed
import dev.leash.personal.ui.res.runway_use_auto
import kotlin.math.abs
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource

/**
 * Calibrating a quota window's USD value (ios QuotaCapCalibrationView): Auto or Custom, the figure with − / + steppers, a
 * slider, preset chips, and what the window's ledger says. [onPreview] moves the runway while dragging; [onCommit] saves.
 * The phone shows it in a sheet, the desktop in a popover.
 */
@Composable
fun QuotaCapCalibrationContent(
    window: QuotaWindowForecast,
    onPreview: (QuotaBudgetAdjustment) -> Unit,
    onCommit: (QuotaBudgetAdjustment) -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    var isCustom by remember(window.id) { mutableStateOf(window.capSource == QuotaCapSource.Custom || !window.hasLiveQuota) }
    var value by remember(window.id) { mutableDoubleStateOf(window.capUsd) }
    var text by remember(window.id) { mutableStateOf(QuotaCalibration.inputText(window.capUsd)) }
    val bounds = window.sliderBounds

    fun applyValue(v: Double, commitNow: Boolean = false) {
        val clamped = QuotaCalibration.clamp(v, window)
        value = clamped
        text = QuotaCalibration.inputText(clamped)
        isCustom = true
        val adj = QuotaBudgetAdjustment.Custom(clamped)
        if (commitNow) onCommit(adj) else onPreview(adj)
    }

    Column(modifier, verticalArrangement = Arrangement.spacedBy(14.dp)) {
        if (window.hasLiveQuota) {
            SegmentedControl(
                options = listOf(stringResource(Res.string.runway_cap_auto), stringResource(Res.string.runway_cap_custom)),
                selected = if (isCustom) 1 else 0,
                onSelect = { idx ->
                    isCustom = idx == 1
                    onCommit(if (isCustom) QuotaBudgetAdjustment.Custom(value) else QuotaBudgetAdjustment.Auto)
                },
                modifier = Modifier.fillMaxWidth(),
            )
        }

        // the figure, with steppers
        Row(
            Modifier.fillMaxWidth().clip(LeashShapes.card).background(c.bgRaised).border(1.dp, c.hairline, LeashShapes.card)
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            LeashButton(
                text = "−",
                onClick = { haptics.touch(Haptic.Selection); applyValue(value - QuotaCalibration.step(value), commitNow = true) },
                style = ButtonStyle.Tinted,
                size = ButtonSize.Small,
            )
            Row(Modifier.weight(1f), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                Text("≈ $", style = Leash.type.title2.bold(), color = c.textSecondary)
                BasicTextField(
                    value = text,
                    onValueChange = { raw ->
                        val (clean, amount) = QuotaCalibration.parseInput(raw)
                        text = clean
                        if (amount != null) {
                            value = QuotaCalibration.clamp(amount, window)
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
                onClick = { haptics.touch(Haptic.Selection); applyValue(value + QuotaCalibration.step(value), commitNow = true) },
                style = ButtonStyle.Tinted,
                size = ButtonSize.Small,
            )
        }

        Slider(
            value = value.toFloat().coerceIn(bounds.start, bounds.endInclusive),
            onValueChange = { raw -> applyValue(QuotaCalibration.snap(raw, bounds.endInclusive), commitNow = false) },
            onValueChangeFinished = {
                haptics.touch(Haptic.Selection)
                onCommit(QuotaBudgetAdjustment.Custom(value))
            },
            valueRange = bounds,
            colors = SliderDefaults.colors(thumbColor = c.accentControl, activeTrackColor = c.accentControl, inactiveTrackColor = c.controlFill),
        )

        // presets
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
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

        // what the ledger says
        Column(
            Modifier.fillMaxWidth().clip(LeashShapes.row).background(c.bgSunken).border(1.dp, c.hairline, LeashShapes.row).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                stringResource(
                    Res.string.runway_evidence_ledger,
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
                        stringResource(Res.string.runway_implied_cap, ForecastFormat.capUsd(implied)),
                        style = Leash.type.footnote.medium(),
                        color = c.textPrimary,
                        modifier = Modifier.weight(1f),
                    )
                    LeashButton(
                        stringResource(Res.string.runway_use_auto),
                        { isCustom = false; onCommit(QuotaBudgetAdjustment.Auto) },
                        style = ButtonStyle.Plain,
                        size = ButtonSize.Small,
                    )
                }
            } else if (!window.hasLiveQuota) {
                Text(stringResource(Res.string.runway_no_live_feed), style = Leash.type.caption, color = c.textTertiary)
            } else {
                Text(stringResource(Res.string.runway_auto_warmup_note), style = Leash.type.caption, color = c.textTertiary)
            }
        }
    }
}
