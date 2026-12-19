package dev.leash.personal.ui.quota

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.DurationPart
import dev.leash.personal.core.DurationUnit
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.core.fetchedAtMs
import dev.leash.personal.core.fiveHour
import dev.leash.personal.core.fraction
import dev.leash.personal.core.minFraction
import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.resetAtMs
import dev.leash.personal.core.weekly
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.RingGauge
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.quota_ago_days
import dev.leash.personal.ui.res.quota_ago_hours
import dev.leash.personal.ui.res.quota_ago_just_now
import dev.leash.personal.ui.res.quota_ago_minutes
import dev.leash.personal.ui.res.quota_bucket_desc
import dev.leash.personal.ui.res.quota_duration_day
import dev.leash.personal.ui.res.quota_duration_hour
import dev.leash.personal.ui.res.quota_duration_minute
import dev.leash.personal.ui.res.quota_duration_pair
import dev.leash.personal.ui.res.quota_duration_second
import dev.leash.personal.ui.res.quota_left
import dev.leash.personal.ui.res.quota_reading
import dev.leash.personal.ui.res.quota_resets
import dev.leash.personal.ui.res.quota_resetting
import dev.leash.personal.ui.res.quota_rings_desc
import dev.leash.personal.ui.res.quota_unknown
import dev.leash.personal.ui.res.quota_updated
import dev.leash.personal.ui.res.quota_window_5h
import dev.leash.personal.ui.res.quota_window_daily
import dev.leash.personal.ui.res.quota_window_monthly
import dev.leash.personal.ui.res.quota_window_weekly
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/** The ink of a quota number or ring: tinted when it is running low, quiet otherwise (ios quotaTint). */
@Composable
fun quotaTint(fraction: Double?): Color {
    val c = Leash.colors
    return when (QuotaFormat.level(fraction)) {
        QuotaFormat.Level.Unknown -> c.textTertiary
        QuotaFormat.Level.Danger -> c.danger
        QuotaFormat.Level.Attention -> c.attention
        QuotaFormat.Level.Normal -> c.textSecondary
    }
}

/** A ring that is tinted only when tight, else the accent. */
@Composable
fun quotaRingTint(fraction: Double?): Color = if (QuotaFormat.isTight(fraction)) quotaTint(fraction) else Leash.colors.accent

/**
 * Two concentric rings, outer = weekly, inner = 5-hour, for the most constrained pool (the list's top-right circle).
 * Matches iOS `QuotaRings`: quiet textSecondary when healthy, amber/red when tight.
 */
@Composable
fun QuotaRings(pool: QuotaPool?, known: Boolean, modifier: Modifier = Modifier, size: Dp = 22.dp) {
    val tint = quotaTint(pool?.minFraction)
    Box(modifier.size(size), contentAlignment = Alignment.Center) {
        RingGauge((pool?.weekly?.fraction ?: if (known) pool?.minFraction else null)?.toFloat(), size = size, stroke = 2.5.dp, tint = tint)
        RingGauge(pool?.fiveHour?.fraction?.toFloat(), size = size - 9.dp, stroke = 2.5.dp, tint = tint)
    }
}

/** The pool's label and what is left of it, for TalkBack. */
@Composable
fun quotaRingsDescription(pool: QuotaPool?): String =
    pool?.let { stringResource(Res.string.quota_rings_desc, it.label, QuotaFormat.percent(it.minFraction ?: 0.0)) } ?: stringResource(Res.string.quota_unknown)

/** A quota window's name: "5-hour", "Weekly"; an unknown one capitalised as the agent sent it. */
@Composable
fun quotaWindowLabel(window: String): String = when (window) {
    "5h" -> stringResource(Res.string.quota_window_5h)
    "weekly" -> stringResource(Res.string.quota_window_weekly)
    "daily" -> stringResource(Res.string.quota_window_daily)
    "monthly" -> stringResource(Res.string.quota_window_monthly)
    else -> window.replaceFirstChar { it.uppercase() }
}

/** "2h 10m" in English, "2小时10分钟" in Chinese: the units and how they join come from the resources. */
@Composable
fun quotaDurationText(parts: List<DurationPart>): String = parts.map { p ->
    when (p.unit) {
        DurationUnit.Day -> stringResource(Res.string.quota_duration_day, p.value)
        DurationUnit.Hour -> stringResource(Res.string.quota_duration_hour, p.value)
        DurationUnit.Minute -> stringResource(Res.string.quota_duration_minute, p.value)
        DurationUnit.Second -> stringResource(Res.string.quota_duration_second, p.value)
    }
}.reduceOrNull { a, b -> stringResource(Res.string.quota_duration_pair, a, b) }.orEmpty()

/** "just now", "5 min ago", "3 h ago", "2 d ago". */
@Composable
fun quotaAgoText(ago: QuotaFormat.Ago): String = when (ago) {
    QuotaFormat.Ago.JustNow -> stringResource(Res.string.quota_ago_just_now)
    is QuotaFormat.Ago.Minutes -> pluralStringResource(Res.plurals.quota_ago_minutes, ago.count, ago.count)
    is QuotaFormat.Ago.Hours -> pluralStringResource(Res.plurals.quota_ago_hours, ago.count, ago.count)
    is QuotaFormat.Ago.Days -> pluralStringResource(Res.plurals.quota_ago_days, ago.count, ago.count)
}

/**
 * One agent's quota in the Quota sheet (ios QuotaSheet): its pools, when they were read and the plan, or a spinner until the
 * first reading. [errorText] is the screen's wording of why the last reading failed.
 */
@Composable
fun AgentQuotaSection(id: String, showName: Boolean, label: String, quota: QuotaInfo?, errorText: String?) {
    val c = Leash.colors
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (showName) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            AgentIcon(id, 16.dp)
            Text(label, style = Leash.type.subheadline.semibold(), color = c.textSecondary)
        }
        if (quota != null) {
            quota.pools.forEach { QuotaPoolCard(it) }
            val updated = stringResource(Res.string.quota_updated, quotaAgoText(QuotaFormat.ago(quota.fetchedAtMs, Clock.now())))
            Text(updated + (quota.planTier?.let { " · $it" } ?: ""), style = Leash.type.footnote, color = c.textSecondary, modifier = Modifier.padding(horizontal = 16.dp))
            if (errorText != null) Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Top) {
                Icon(LeashIcons.warning, null, Modifier.size(14.dp), tint = c.attention)
                Text(errorText, style = Leash.type.caption, color = c.attention)
            }
        } else Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (errorText == null) Spinner(size = 18.dp) else Icon(LeashIcons.warning, null, Modifier.size(18.dp), tint = c.attention)
            Text(errorText ?: stringResource(Res.string.quota_reading), style = Leash.type.footnote, color = c.textSecondary)
        }
    }
}

/** A pool's card: its label and a bar per window. */
@Composable
fun QuotaPoolCard(pool: QuotaPool) {
    val c = Leash.colors
    RaisedCard(Modifier.fillMaxWidth()) {
        Text(pool.label, style = Leash.type.headline, color = c.textPrimary)
        pool.buckets.forEach { b -> QuotaBucketRow(b) }
    }
}

/** A window: its name, what is left, the bar, and when it resets. */
@Composable
fun QuotaBucketRow(b: QuotaBucket) {
    val c = Leash.colors
    val f = b.fraction
    val window = quotaWindowLabel(b.window)
    val desc = stringResource(Res.string.quota_bucket_desc, window, f?.let { QuotaFormat.percent(it) } ?: 0)
    Column(Modifier.semantics(mergeDescendants = true) { contentDescription = desc }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(window, Modifier.weight(1f), style = Leash.type.subheadline.medium(), color = c.textPrimary)
            Text(f?.let { stringResource(Res.string.quota_left, QuotaFormat.percent(it)) } ?: "—", style = Leash.type.subheadline.tabular().let { if (QuotaFormat.isTight(f)) it.medium() else it }, color = quotaTint(f))
        }
        CapacityBar(f ?: 0.0, if (QuotaFormat.isTight(f)) quotaTint(f) else c.accent)
        b.resetAtMs?.let { at ->
            val r = QuotaFormat.reset(at, Clock.now(), localeTag = quotaLocaleTag())
            Text(
                if (r == null) stringResource(Res.string.quota_resetting) else stringResource(Res.string.quota_resets, r.day, quotaDurationText(r.left)),
                style = Leash.type.caption, color = c.textSecondary,
            )
        }
    }
}

/** A 6 dp capsule that fills with what is left (at least 4 dp, so an empty one still shows). */
@Composable
fun CapacityBar(fraction: Double, tint: Color, modifier: Modifier = Modifier) {
    val c = Leash.colors
    BoxWithConstraints(modifier.fillMaxWidth().height(6.dp).clip(CircleShape).background(c.hairline)) {
        Box(Modifier.width((maxWidth * fraction.toFloat().coerceIn(0f, 1f)).coerceAtLeast(4.dp)).height(6.dp).clip(CircleShape).background(tint))
    }
}
