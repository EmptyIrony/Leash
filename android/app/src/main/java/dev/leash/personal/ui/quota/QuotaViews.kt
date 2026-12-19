package dev.leash.personal.ui.quota

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Clock
import dev.leash.personal.core.Problem
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.core.fetchedAtMs
import dev.leash.personal.core.fiveHour
import dev.leash.personal.core.fraction
import dev.leash.personal.core.minFraction
import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.resetAtMs
import dev.leash.personal.core.weekly
import dev.leash.personal.text.agoText
import dev.leash.personal.text.durationText
import dev.leash.personal.text.locale
import dev.leash.personal.text.problemText
import dev.leash.personal.text.quotaWindowLabel
import dev.leash.personal.text.res
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.RingGauge
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import kotlinx.coroutines.launch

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
    pool?.let { stringResource(R.string.quota_rings_desc, it.label, QuotaFormat.percent(it.minFraction ?: 0.0)) } ?: stringResource(R.string.quota_unknown)

/**
 * Unified Quota & Usage sheet mirroring iOS `QuotaSheet`:
 * Top segmented switcher between Quota (per-agent pools) and Usage (SQLite ledger, Runway forecast, and 3D Debrief card).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuotaSheet(model: AppModel, onDismiss: () -> Unit) {
    val state by model.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    var tabIndex by remember { mutableStateOf(0) } // 0 = Quota, 1 = Usage
    var usagePeriod by remember { mutableStateOf(UsagePeriod.Days7) }
    var debriefPeriod by remember { mutableStateOf<UsagePeriod?>(null) }
    val ids = if (state.agents.isEmpty()) listOf("agy") else state.agents.map { it.id }
    val c = Leash.colors
    val refreshLabel = stringResource(R.string.quota_refresh)
    LeashSheet(
        onDismiss = onDismiss,
        title = stringResource(if (tabIndex == 0) R.string.quota_title else R.string.usage_title),
        doneLabel = stringResource(R.string.done),
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        leadingAction = {
            Box(
                Modifier.size(48.dp).pressable(!refreshing, onClickLabel = refreshLabel) {
                    scope.launch {
                        refreshing = true
                        if (tabIndex == 0) model.refreshQuota(force = true)
                        else model.refreshUsage(usagePeriod)
                        refreshing = false
                    }
                },
                contentAlignment = Alignment.Center,
            ) {
                if (refreshing) Spinner(size = 18.dp) else Icon(LeashIcons.refresh, refreshLabel, Modifier.size(22.dp), tint = c.accentControl)
            }
        },
    ) {
        Column(
            Modifier
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(top = 4.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            SegmentedControl(
                options = listOf(stringResource(R.string.quota_title), stringResource(R.string.usage_title)),
                selected = tabIndex,
                onSelect = { tabIndex = it },
                modifier = Modifier.fillMaxWidth(),
            )
            if (tabIndex == 0) {
                ids.forEach { id -> AgentQuota(id, ids.size > 1, state.agentLabel(id), state.quotas[id], state.quotaErrors[id]) }
            } else {
                UsageContentView(
                    model = model,
                    period = usagePeriod,
                    onPeriodChange = { usagePeriod = it },
                    onOpenDebrief = { p -> debriefPeriod = p },
                )
            }
        }
    }
    debriefPeriod?.let { p ->
        DailyReceiptSheet(model = model, initialPeriod = p, onDismiss = { debriefPeriod = null })
    }
}

@Composable
private fun AgentQuota(id: String, showName: Boolean, label: String, quota: QuotaInfo?, error: Problem?) {
    val c = Leash.colors
    val res = res()
    val errorText = error?.let(res::problemText)
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (showName) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            AgentIcon(id, 16.dp)
            Text(label, style = Leash.type.subheadline.semibold(), color = c.textSecondary)
        }
        if (quota != null) {
            quota.pools.forEach { PoolCard(it) }
            val updated = stringResource(R.string.quota_updated, res.agoText(QuotaFormat.ago(quota.fetchedAtMs, Clock.now())))
            Text(updated + (quota.planTier?.let { " · $it" } ?: ""), style = Leash.type.footnote, color = c.textSecondary, modifier = Modifier.padding(horizontal = 16.dp))
            if (error != null) Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Top) {
                Icon(LeashIcons.warning, null, Modifier.size(14.dp), tint = c.attention)
                Text(errorText.orEmpty(), style = Leash.type.caption, color = c.attention)
            }
        } else Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (error == null) Spinner(size = 18.dp) else Icon(LeashIcons.warning, null, Modifier.size(18.dp), tint = c.attention)
            Text(errorText ?: stringResource(R.string.quota_reading), style = Leash.type.footnote, color = c.textSecondary)
        }
    }
}

@Composable
private fun PoolCard(pool: QuotaPool) {
    val c = Leash.colors
    RaisedCard(Modifier.fillMaxWidth()) {
        Text(pool.label, style = Leash.type.headline, color = c.textPrimary)
        pool.buckets.forEach { b -> BucketRow(b) }
    }
}

@Composable
private fun BucketRow(b: QuotaBucket) {
    val c = Leash.colors
    val f = b.fraction
    val desc = stringResource(R.string.quota_bucket_desc, res().quotaWindowLabel(b.window), f?.let { QuotaFormat.percent(it) } ?: 0)
    Column(Modifier.semantics(mergeDescendants = true) { contentDescription = desc }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(res().quotaWindowLabel(b.window), Modifier.weight(1f), style = Leash.type.subheadline.medium(), color = c.textPrimary)
            Text(f?.let { stringResource(R.string.quota_left, QuotaFormat.percent(it)) } ?: "—", style = Leash.type.subheadline.tabular().let { if (QuotaFormat.isTight(f)) it.medium() else it }, color = quotaTint(f))
        }
        CapacityBar(f ?: 0.0, if (QuotaFormat.isTight(f)) quotaTint(f) else c.accent)
        b.resetAtMs?.let { at ->
            val r = QuotaFormat.reset(at, Clock.now(), localeTag = res().locale.toLanguageTag())
            Text(
                if (r == null) stringResource(R.string.quota_resetting) else stringResource(R.string.quota_resets, r.day, res().durationText(r.left)),
                style = Leash.type.caption, color = c.textSecondary,
            )
        }
    }
}

/** A 6 dp capsule that fills with what is left (at least 4 dp, so an empty one still shows). */
@Composable
fun CapacityBar(fraction: Double, tint: Color, modifier: Modifier = Modifier) {
    val c = Leash.colors
    androidx.compose.foundation.layout.BoxWithConstraints(modifier.fillMaxWidth().height(6.dp).clip(CircleShape).background(c.hairline)) {
        Box(Modifier.width((maxWidth * fraction.toFloat().coerceIn(0f, 1f)).coerceAtLeast(4.dp)).height(6.dp).clip(CircleShape).background(tint))
    }
}
