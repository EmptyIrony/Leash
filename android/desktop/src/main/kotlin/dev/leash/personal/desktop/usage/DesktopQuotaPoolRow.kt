package dev.leash.personal.desktop.usage

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.core.fraction
import dev.leash.personal.core.minFraction
import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.resetAtMs
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.quota_full
import dev.leash.personal.desktop.res.quota_resets
import dev.leash.personal.desktop.res.quota_resetting_now
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.quota.quotaDurationText
import dev.leash.personal.ui.quota.quotaWindowLabel
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource

/**
 * One pool as a table row (ios MacQuotaPoolRow): its name (with a dot when it runs low), then one metric per column; buckets
 * outside the columns follow underneath, each with its window's name.
 */
@Composable
internal fun DesktopQuotaPoolRow(pool: QuotaPool, windows: List<String>, extras: List<QuotaBucket>) {
    val c = Leash.colors
    Column(Modifier.fillMaxWidth().padding(horizontal = QuotaTable.inset, vertical = 9.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.Top) {
            Row(Modifier.width(QuotaTable.poolColumn).padding(top = 1.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                when (QuotaFormat.level(pool.minFraction)) {
                    QuotaFormat.Level.Danger -> Box(Modifier.size(5.5.dp).clip(CircleShape).background(c.danger))
                    QuotaFormat.Level.Attention -> Box(Modifier.size(5.5.dp).clip(CircleShape).background(c.attention))
                    else -> Unit
                }
                Text(pool.label, style = DeskType.of(13f, FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.width(QuotaTable.poolGap))
            Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(QuotaTable.metricGap), verticalAlignment = Alignment.Top) {
                windows.forEach { w ->
                    val b = pool.buckets.firstOrNull { it.window == w }
                    Box(Modifier.weight(1f)) {
                        if (b != null) QuotaMetricCell(b)
                        else Text("—", style = DeskType.of(12f), color = c.textTertiary.copy(alpha = 0.45f), modifier = Modifier.padding(top = 1.dp))
                    }
                }
            }
        }
        extras.forEach { b ->
            Row(Modifier.padding(start = QuotaTable.poolColumn + QuotaTable.poolGap), verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    quotaWindowLabel(b.window),
                    style = DeskType.of(11f, FontWeight.Medium),
                    color = c.textTertiary,
                    maxLines = 1,
                    modifier = Modifier.width(64.dp).padding(top = 2.dp),
                )
                Box(Modifier.weight(1f)) { QuotaMetricCell(b) }
            }
        }
    }
}

/** One window of a pool, borderless: a calm bar with the percentage right-aligned beside it, the reset under them. */
@Composable
private fun QuotaMetricCell(bucket: QuotaBucket) {
    val c = Leash.colors
    val f = bucket.fraction
    val now = rememberTicker(30_000L)
    val level = QuotaFormat.level(f)
    val ink = when (level) {
        QuotaFormat.Level.Unknown -> c.textTertiary
        QuotaFormat.Level.Danger -> c.danger
        QuotaFormat.Level.Attention -> c.attention
        QuotaFormat.Level.Normal -> c.textPrimary
    }
    val fill = when (level) {
        QuotaFormat.Level.Danger -> c.danger
        QuotaFormat.Level.Attention -> c.attention
        QuotaFormat.Level.Unknown, QuotaFormat.Level.Normal -> c.accent.copy(alpha = 0.85f)
    }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            QuotaBar(f ?: 0.0, fill, Modifier.weight(1f))
            Text(
                if (f != null) "${(f * 100).roundToInt()}%" else "—",
                style = DeskType.of(13f, FontWeight.SemiBold).tabular(),
                color = ink,
                maxLines = 1,
                textAlign = TextAlign.End,
                modifier = Modifier.width(38.dp),
            )
        }
        Text(resetLine(bucket, now), style = DeskType.of(11f).tabular(), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Every cell has this line, so the cells of a row stand level. */
@Composable
private fun resetLine(bucket: QuotaBucket, now: Long): String {
    val at = bucket.resetAtMs
    if (at != null) {
        val r = QuotaFormat.reset(at, now) ?: return stringResource(Res.string.quota_resetting_now)
        return stringResource(Res.string.quota_resets, r.day, quotaDurationText(r.left))
    }
    if ((bucket.fraction ?: 0.0) >= 0.995) return stringResource(Res.string.quota_full)
    return " "
}

/** A 4.5 dp capacity track; 0% draws no fill at all. */
@Composable
private fun QuotaBar(fraction: Double, tint: Color, modifier: Modifier = Modifier) {
    val c = Leash.colors
    BoxWithConstraints(modifier.height(4.5.dp).clip(LeashShapes.capsule).background(c.textTertiary.copy(alpha = 0.15f))) {
        if (fraction > 0) {
            val w = maxOf(4.5.dp, maxWidth * fraction.coerceAtMost(1.0).toFloat())
            Box(Modifier.width(w).height(4.5.dp).clip(LeashShapes.capsule).background(tint))
        }
    }
}
