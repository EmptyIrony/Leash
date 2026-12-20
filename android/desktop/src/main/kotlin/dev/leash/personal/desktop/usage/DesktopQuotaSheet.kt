package dev.leash.personal.desktop.usage

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.key
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.fetchedAtMs
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.quota_no_data
import dev.leash.personal.desktop.res.quota_not_running
import dev.leash.personal.desktop.res.quota_offline
import dev.leash.personal.desktop.res.quota_pool
import dev.leash.personal.desktop.res.quota_refresh_agent
import dev.leash.personal.desktop.res.quota_refresh_hint
import dev.leash.personal.desktop.res.quota_refreshing
import dev.leash.personal.desktop.res.quota_retry
import dev.leash.personal.desktop.res.quota_subtitle
import dev.leash.personal.desktop.res.quota_title
import dev.leash.personal.desktop.res.usage_done
import dev.leash.personal.desktop.res.usage_refresh
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.quota.UsageDesk
import dev.leash.personal.ui.quota.quotaWindowLabel
import dev.leash.personal.ui.res.quota_reading
import dev.leash.personal.ui.res.quota_updated
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

/** The table's geometry, shared by the column headers and every row (ios MacQuotaSheet). */
internal object QuotaTable {
    val poolColumn = 128.dp
    val poolGap = 16.dp
    val metricGap = 20.dp
    val inset = 14.dp
}

/**
 * The Quota sheet (ios MacQuotaSheet): one raised card per agent with its header built in, and its pools as rows of one table
 * whose columns (Pool, then the sheet's two main windows, usually 5-hour and Weekly) line up across every card.
 */
@Composable
fun DesktopQuotaSheet(visible: Boolean, onDismiss: () -> Unit) {
    DesktopSheet(visible, onDismiss, maxWidth = 640.dp) {
        Column(Modifier.sheetKeys { e -> if (e.key == Key.Enter || e.key == Key.NumPadEnter) { onDismiss(); true } else false }) { QuotaSheetBody(onDismiss) }
    }
}

@Composable
private fun QuotaSheetBody(onDismiss: () -> Unit) {
    val model = LocalDesktopShell.current.model
    val state by model.state.collectAsState()
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    var refreshingAgents by remember { mutableStateOf(setOf<String>()) }
    val agentIds = UsageDesk.quotaAgents(state.agents.map { it.id })
    val windows = UsageDesk.primaryWindows(agentIds, state.quotas)
    LaunchedEffect(Unit) { model.refreshQuotaIfStale(120_000) }

    fun refreshAll() {
        if (refreshing) return
        refreshing = true
        scope.launch { try { model.refreshQuota(force = true) } finally { refreshing = false } }
    }
    fun refresh(id: String) {
        if (refreshing || id in refreshingAgents || !state.isConnected) return
        refreshingAgents = refreshingAgents + id
        scope.launch { try { model.refreshQuota(id, force = true) } finally { refreshingAgents = refreshingAgents - id } }
    }

    SheetHeader(stringResource(Res.string.quota_title), onDismiss, subtitle = stringResource(Res.string.quota_subtitle))
    Column(
        Modifier.fillMaxWidth().heightIn(max = 600.dp).verticalScroll(rememberScrollState())
            .padding(start = 20.dp, end = 20.dp, top = 2.dp, bottom = 18.dp)
            .animateContentSize(),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        agentIds.forEach { id ->
            AgentCard(
                id = id,
                quota = state.quotas[id],
                windows = windows,
                busy = refreshing || id in refreshingAgents,
                onRefresh = { refresh(id) },
            )
        }
    }
    SheetFooter(leading = {
        val c = Leash.colors
        if (refreshing) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Spinner(size = 13.dp)
                Text(stringResource(Res.string.quota_refreshing), style = DeskType.of(12f), color = c.textSecondary)
            }
        } else {
            Text(stringResource(Res.string.quota_refresh_hint), style = DeskType.of(12f), color = c.textSecondary)
        }
    }) {
        LeashButton(
            stringResource(Res.string.usage_refresh), ::refreshAll, style = ButtonStyle.Tinted, size = ButtonSize.Small,
            icon = LeashIcons.refresh, enabled = !refreshing && state.isConnected,
        )
        LeashButton(stringResource(Res.string.usage_done), onDismiss, style = ButtonStyle.Prominent, size = ButtonSize.Small)
    }
}

/** The agent's header bar, then its pools as table rows (or what stands in for them). */
@Composable
private fun AgentCard(id: String, quota: QuotaInfo?, windows: List<String>, busy: Boolean, onRefresh: () -> Unit) {
    Column(Modifier.fillMaxWidth().usageCard()) {
        AgentHeader(id, quota, busy, onRefresh)
        CardRule()
        CardBody(id, quota, windows, busy, onRefresh)
    }
}

@Composable
private fun AgentHeader(id: String, q: QuotaInfo?, busy: Boolean, onRefresh: () -> Unit) {
    val c = Leash.colors
    val state by LocalDesktopShell.current.model.state.collectAsState()
    val now = rememberTicker(15_000L)
    val label = state.agentLabel(id)
    Row(
        Modifier.fillMaxWidth().background(c.bgSunken.copy(alpha = 0.45f)).padding(horizontal = QuotaTable.inset, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        AgentIcon(id, 15.dp)
        Text(label, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
        q?.planTier?.takeIf { it.isNotEmpty() }?.let { MetaBadge(it, size = 11f, fill = c.bgRaised) }
        if (q == null && !state.isReady(id)) Text(stringResource(Res.string.quota_offline), style = DeskType.of(11.5f), color = c.textTertiary)
        Spacer(Modifier.weight(1f).width(8.dp))
        if (q != null) {
            Text(
                stringResource(SharedRes.string.quota_updated, agoText(q.fetchedAtMs, now)),
                style = DeskType.of(11.5f), color = c.textTertiary, maxLines = 1,
            )
        }
        RefreshGlyph(busy, state.isConnected, stringResource(Res.string.quota_refresh_agent, label), onRefresh)
    }
}

@Composable
private fun CardBody(id: String, q: QuotaInfo?, windows: List<String>, busy: Boolean, onRefresh: () -> Unit) {
    val c = Leash.colors
    val state by LocalDesktopShell.current.model.state.collectAsState()
    val error = state.quotaErrors[id]?.let { problemText(it) }
    if (q != null && q.pools.isNotEmpty()) {
        Column(Modifier.fillMaxWidth()) {
            ColumnHeaders(windows)
            q.pools.forEachIndexed { i, pool ->
                if (i > 0) CardRule(Modifier.padding(horizontal = QuotaTable.inset))
                DesktopQuotaPoolRow(pool, windows, UsageDesk.extraBuckets(pool, windows))
            }
            if (error != null) StaleWarning(error, Modifier.padding(start = QuotaTable.inset, end = QuotaTable.inset, bottom = 12.dp))
        }
    } else {
        Box(Modifier.fillMaxWidth().padding(horizontal = QuotaTable.inset, vertical = 12.dp)) {
            when {
                error != null -> ErrorRow(error, enabled = !busy && state.isConnected, onRetry = onRefresh)
                q != null -> Text(stringResource(Res.string.quota_no_data), style = DeskType.of(12.5f), color = c.textSecondary)
                !state.isReady(id) -> Text(stringResource(Res.string.quota_not_running, state.agentLabel(id)), style = DeskType.of(12.5f), color = c.textSecondary)
                else -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Spinner(size = 13.dp)
                    Text(stringResource(SharedRes.string.quota_reading), style = DeskType.of(12.5f), color = c.textSecondary)
                }
            }
        }
    }
}

/** "Pool · 5-hour · Weekly" over the rows, on the same columns as every other card. */
@Composable
private fun ColumnHeaders(windows: List<String>) {
    val c = Leash.colors
    val style = DeskType.of(11f, FontWeight.Medium)
    Row(Modifier.fillMaxWidth().padding(start = QuotaTable.inset, end = QuotaTable.inset, top = 7.dp, bottom = 3.dp)) {
        Text(stringResource(Res.string.quota_pool), style = style, color = c.textTertiary, maxLines = 1, modifier = Modifier.width(QuotaTable.poolColumn))
        Spacer(Modifier.width(QuotaTable.poolGap))
        Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(QuotaTable.metricGap)) {
            windows.forEach { w -> Text(quotaWindowLabel(w), style = style, color = c.textTertiary, maxLines = 1, modifier = Modifier.weight(1f)) }
        }
    }
}

/** A refresh failed but an earlier answer is still on screen. */
@Composable
private fun StaleWarning(message: String, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val shape = ContinuousShape(8.dp)
    Row(
        modifier.fillMaxWidth().background(c.attention.copy(alpha = 0.09f), shape).border(1.dp, c.attention.copy(alpha = 0.35f), shape)
            .padding(horizontal = 9.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(LeashIcons.warning, null, Modifier.size(12.dp), tint = c.attention)
        Text(message, style = DeskType.of(11.5f), color = c.attention, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

/** Nothing to show yet and the last attempt failed. */
@Composable
private fun ErrorRow(message: String, enabled: Boolean, onRetry: () -> Unit) {
    val c = Leash.colors
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(LeashIcons.warning, null, Modifier.size(12.dp), tint = c.attention)
        Text(message, style = DeskType.of(12f), color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Text(
            stringResource(Res.string.quota_retry),
            style = DeskType.of(12f, FontWeight.Medium),
            color = c.accent,
            modifier = Modifier.alpha(if (enabled) 1f else 0.4f)
                .pressable(enabled, PressScale.Text, onClick = onRetry)
                .deskHover(cornerRadius = 5.dp)
                .padding(horizontal = 6.dp, vertical = 3.dp),
        )
    }
}
