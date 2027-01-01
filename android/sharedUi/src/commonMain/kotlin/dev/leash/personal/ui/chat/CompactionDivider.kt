package dev.leash.personal.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.intl.Locale
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.platform.PlatformCalendar
import dev.leash.personal.core.protocol.CompactionCause
import dev.leash.personal.core.protocol.ContextCompaction
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.isDesktopPlatform
import dev.leash.personal.ui.design.noFontPadding
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.notice_compacted
import dev.leash.personal.ui.res.notice_compacted_automatic
import dev.leash.personal.ui.res.notice_compacted_idle
import dev.leash.personal.ui.res.notice_compacted_idle_detail
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource

/** The headline resource for a context compaction notice, by [cause] (matches Swift `NoticeItem.init(update:)`). */
fun compactionTitleResource(cause: CompactionCause?): StringResource = when (cause) {
    CompactionCause.Idle -> Res.string.notice_compacted_idle
    CompactionCause.Automatic -> Res.string.notice_compacted_automatic
    CompactionCause.Manual, null -> Res.string.notice_compacted
}

/** The optional explanation under the facts line (idle compactions only, matching Swift). */
fun compactionDetailResource(cause: CompactionCause?): StringResource? = when (cause) {
    CompactionCause.Idle -> Res.string.notice_compacted_idle_detail
    CompactionCause.Automatic, CompactionCause.Manual, null -> null
}

/**
 * Formats the facts line under the compaction title, e.g. `"14:32 · 372k → 19k tok"`.
 * Uses abbreviated date + short time when [compaction] was not today, and omits missing token counts.
 */
fun compactionFacts(
    compaction: ContextCompaction,
    nowMs: Long = Clock.now(),
    localeTag: String? = null,
    timeZoneId: String? = null,
): String {
    val time = if (PlatformCalendar.isSameDay(compaction.at, nowMs, timeZoneId)) {
        PlatformCalendar.shortTime(compaction.at, localeTag, timeZoneId)
    } else {
        PlatformCalendar.abbreviatedDateTime(compaction.at, localeTag, timeZoneId)
    }
    val parts = buildList {
        add(time)
        compaction.beforeTokens?.let { before ->
            val after = compaction.afterTokens?.let { " → ${compactNumber(it)}" } ?: ""
            add("${compactNumber(before)}$after tok")
        }
    }
    return parts.joinToString(" · ")
}

/**
 * A line across the conversation where its context was compacted (matches Swift `CompactionDivider.swift`):
 * above it the agent only knows a summary. The one made while nobody was looking (idle, the prompt cache about
 * to expire) stands out in the attention colour and says why.
 */
@Composable
fun CompactionDivider(
    compaction: ContextCompaction,
    modifier: Modifier = Modifier,
    nowMs: Long = Clock.now(),
) {
    val c = Leash.colors
    val idle = compaction.cause == CompactionCause.Idle
    val tint = if (idle) c.attention else c.textSecondary
    val title = stringResource(compactionTitleResource(compaction.cause))
    val detail = compactionDetailResource(compaction.cause)?.let { stringResource(it) }
    val facts = compactionFacts(compaction, nowMs = nowMs, localeTag = Locale.current.toLanguageTag())

    val titleStyle = if (isDesktopPlatform) {
        TextStyle(fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.SemiBold, platformStyle = noFontPadding)
    } else {
        Leash.type.subheadline.semibold()
    }
    val factsStyle = if (isDesktopPlatform) {
        TextStyle(fontSize = 11.5.sp, lineHeight = 15.sp, platformStyle = noFontPadding).tabular()
    } else {
        Leash.type.caption.tabular()
    }
    val detailStyle = if (isDesktopPlatform) {
        TextStyle(fontSize = 11.5.sp, lineHeight = 15.5.sp, platformStyle = noFontPadding)
    } else {
        Leash.type.caption
    }
    val iconSize = if (isDesktopPlatform) 14.dp else 15.dp

    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(vertical = 10.dp)
            .semantics(mergeDescendants = true) {},
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        DividerRuleRow(spacing = 10.dp, minRuleWidth = 20.dp) {
            CompactionRule(tint = tint, idle = idle, fromLeading = true)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Icon(
                    imageVector = LeashIcons.compact,
                    contentDescription = null,
                    modifier = Modifier.size(iconSize),
                    tint = tint,
                )
                Text(
                    text = title,
                    style = titleStyle,
                    color = tint,
                    textAlign = TextAlign.Center,
                )
            }
            CompactionRule(tint = tint, idle = idle, fromLeading = false)
        }
        Text(
            text = facts,
            style = factsStyle,
            color = c.textSecondary,
            textAlign = TextAlign.Center,
        )
        if (detail != null) {
            Text(
                text = detail,
                style = detailStyle,
                color = c.textTertiary,
                textAlign = TextAlign.Center,
                modifier = Modifier.widthIn(max = 420.dp),
            )
        }
    }
}

/** Fades in from the outer edge and is strongest next to the title. */
@Composable
private fun CompactionRule(tint: Color, idle: Boolean, fromLeading: Boolean) {
    val outer = tint.copy(alpha = 0.12f)
    val inner = tint.copy(alpha = if (idle) 0.75f else 0.4f)
    val colors = if (fromLeading) listOf(outer, inner) else listOf(inner, outer)
    Box(
        Modifier
            .height(if (idle) 1.5.dp else 1.dp)
            .clip(CircleShape)
            .background(Brush.horizontalGradient(colors)),
    )
}

/**
 * Lays out `[leadingRule, label, trailingRule]` like SwiftUI's `HStack(spacing: 10)` with `layoutPriority(1)` on the
 * label and `frame(minWidth: 20, maxWidth: .infinity)` on both rules: the label gets up to the remaining width after
 * reserving both minimum rules and gaps, wraps cleanly when narrow, and the rules split whatever width is left evenly.
 */
@Composable
private fun DividerRuleRow(
    spacing: Dp,
    minRuleWidth: Dp,
    content: @Composable () -> Unit,
) {
    Layout(content = content, modifier = Modifier.fillMaxWidth()) { measurables, constraints ->
        require(measurables.size == 3) { "DividerRuleRow expects leading rule, label, trailing rule" }
        val spacingPx = spacing.roundToPx()
        val minRulePx = minRuleWidth.roundToPx()
        val labelMaxWidth = if (constraints.hasBoundedWidth) {
            (constraints.maxWidth - 2 * minRulePx - 2 * spacingPx).coerceAtLeast(0)
        } else {
            Constraints.Infinity
        }
        val label = measurables[1].measure(constraints.copy(minWidth = 0, maxWidth = labelMaxWidth))
        val totalWidth = if (constraints.hasBoundedWidth) {
            constraints.maxWidth
        } else {
            (label.width + 2 * minRulePx + 2 * spacingPx).coerceAtLeast(constraints.minWidth)
        }
        val remaining = (totalWidth - label.width - 2 * spacingPx).coerceAtLeast(0)
        val leftWidth = remaining / 2
        val rightWidth = remaining - leftWidth
        val leftRule = measurables[0].measure(Constraints(minWidth = leftWidth, maxWidth = leftWidth, minHeight = 0, maxHeight = constraints.maxHeight))
        val rightRule = measurables[2].measure(Constraints(minWidth = rightWidth, maxWidth = rightWidth, minHeight = 0, maxHeight = constraints.maxHeight))
        val height = maxOf(leftRule.height, label.height, rightRule.height).coerceIn(constraints.minHeight, constraints.maxHeight)
        layout(totalWidth, height) {
            leftRule.placeRelative(0, (height - leftRule.height) / 2)
            label.placeRelative(leftRule.width + spacingPx, (height - label.height) / 2)
            rightRule.placeRelative(leftRule.width + spacingPx + label.width + spacingPx, (height - rightRule.height) / 2)
        }
    }
}
