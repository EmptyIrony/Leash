package dev.leash.personal.desktop.usage

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Receipt
import androidx.compose.material.icons.rounded.BarChart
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.cacheHitRate
import dev.leash.personal.core.generatedAtMs
import dev.leash.personal.core.protocol.UsageCostSource
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.core.protocol.UsageTotals
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.usage_cli_cost
import dev.leash.personal.desktop.res.usage_cost_api
import dev.leash.personal.desktop.res.usage_cost_exact_est
import dev.leash.personal.desktop.res.usage_cost_external
import dev.leash.personal.desktop.res.usage_cost_sdk
import dev.leash.personal.desktop.res.usage_debrief_help
import dev.leash.personal.desktop.res.usage_empty_detail
import dev.leash.personal.desktop.res.usage_kpi_cache
import dev.leash.personal.desktop.res.usage_kpi_cache_rw
import dev.leash.personal.desktop.res.usage_kpi_cost
import dev.leash.personal.desktop.res.usage_kpi_io
import dev.leash.personal.desktop.res.usage_kpi_thought
import dev.leash.personal.desktop.res.usage_kpi_tokens
import dev.leash.personal.desktop.res.usage_kpi_turns_avg
import dev.leash.personal.desktop.res.usage_kpi_uncached
import dev.leash.personal.desktop.res.usage_model_sub
import dev.leash.personal.desktop.res.usage_period
import dev.leash.personal.desktop.res.usage_refresh
import dev.leash.personal.desktop.res.usage_title
import dev.leash.personal.desktop.res.usage_tok
import dev.leash.personal.desktop.res.usage_turns
import dev.leash.personal.desktop.res.usage_unpriced
import dev.leash.personal.desktop.res.usage_updated
import dev.leash.personal.desktop.team.TeamTabsPicker
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToolbarItems
import dev.leash.personal.desktop.ui.FirstFit
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.connectionStatus
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.RingGauge
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.quota.CapacityBar
import dev.leash.personal.ui.quota.UsageCostLine
import dev.leash.personal.ui.quota.UsageDesk
import dev.leash.personal.ui.quota.costLine
import dev.leash.personal.ui.quota.costSourceBadge
import dev.leash.personal.ui.quota.shortLabel
import dev.leash.personal.ui.res.usage_all_agents
import dev.leash.personal.ui.res.usage_by_agent
import dev.leash.personal.ui.res.usage_by_model
import dev.leash.personal.ui.res.usage_empty_title
import dev.leash.personal.ui.res.usage_loading
import kotlin.math.roundToInt
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

/** A report fetched for one period and agent filter. */
private data class Fetched(val period: UsagePeriod, val agent: String?, val report: UsageReport)

/**
 * The full-canvas Token Usage & Cost workspace (ios MacUsageWorkspaceView): the agent filter and freshness, four KPI cards,
 * the quota runway, the chart, the per-agent and per-model breakdown, and the unpriced-models banner. The period picker,
 * the Debrief Card and Refresh sit in the toolbar.
 */
@Composable
fun DesktopUsageWorkspace() {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val nav = shell.navigation
    val state by model.state.collectAsState()
    val scope = rememberCoroutineScope()
    var period by remember { mutableStateOf(UsagePeriod.Days7) }
    var selectedAgent by remember { mutableStateOf<String?>(null) }
    var fetched by remember { mutableStateOf<Fetched?>(null) }
    var refreshing by remember { mutableStateOf(false) }

    val own = fetched?.takeIf { it.period == period && it.agent == selectedAgent }?.report
    val activeReport = if (selectedAgent == null) own ?: state.usageReports[period] else own
    val agentOrder = state.agents.map { it.id }.ifEmpty { listOf("agy", "claude", "codex") }
    val agentLabels = state.agents.associate { it.id to it.label }

    suspend fun load(refreshQuota: Boolean) {
        val p = period
        val a = selectedAgent
        refreshing = true
        try {
            if (refreshQuota) model.refreshQuota(force = true)
            model.refreshUsage(p, a)?.let { fetched = Fetched(p, a, it) }
        } finally {
            refreshing = false
        }
    }

    LaunchedEffect(Unit) { model.refreshQuotaIfStale(120_000L) }
    LaunchedEffect(period, selectedAgent, state.usageVersion, state.quotas) { load(refreshQuota = false) }

    val subtitle = activeReport?.timezone?.takeIf { it.isNotEmpty() } ?: connectionStatus(state).text
    val refreshHelp = stringResource(Res.string.usage_refresh)
    DesktopToolbarItems(stringResource(Res.string.usage_title), subtitle, center = {
        // the segmented picker in the toolbar's centre (ios .principal); a menu where a narrow window has no room for it
        val periods = UsagePeriod.entries
        FirstFit(2) { variant, _ ->
            if (variant == 0) TeamTabsPicker(periods.map { it.shortLabel() }, periods.indexOf(period)) { period = periods[it] }
            else PeriodMenu(period) { period = it }
        }
    }) {
        ToolbarIconButton(Icons.Outlined.Receipt, stringResource(Res.string.usage_debrief_help)) { nav.showDailyReceipt = true }
        if (refreshing) {
            Box(Modifier.size(28.dp), contentAlignment = Alignment.Center) { Spinner(size = 14.dp) }
        } else {
            ToolbarIconButton(LeashIcons.refresh, refreshHelp, enabled = state.isConnected) { scope.launch { load(refreshQuota = true) } }
        }
    }

    BoxWithConstraints(Modifier.fillMaxSize().background(Desk.colors.canvas)) {
        val isWide = maxWidth >= 740.dp
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
            Column(
                Modifier.widthIn(max = 980.dp).fillMaxWidth().padding(start = 28.dp, end = 28.dp, top = 18.dp, bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
            ) {
                TopMetaBar(state, selectedAgent, activeReport) { selectedAgent = it }
                val r = activeReport
                when {
                    r != null -> {
                        KpiGrid(r, isWide)
                        DesktopQuotaRunwayCard(r, selectedAgent, isWide)
                        DesktopUsageChartCard(r, agentOrder, agentLabels, showAgentLegend = selectedAgent == null)
                        Breakdown(r, showAgents = r.byAgent.isNotEmpty() && selectedAgent == null, isWide)
                        if (r.totals.unpricedModels.isNotEmpty()) {
                            SheetBanner(
                                stringResource(Res.string.usage_unpriced, r.totals.unpricedModels.joinToString(", ")),
                                LeashIcons.info,
                                Leash.colors.attention,
                            )
                        }
                    }
                    refreshing -> LoadingState()
                    state.usageError != null -> SheetBanner(problemText(state.usageError!!), LeashIcons.warning, Leash.colors.danger)
                    else -> {
                        DesktopQuotaRunwayCard(null, selectedAgent, isWide)
                        EmptyState()
                    }
                }
            }
        }
    }
}

/** The period as a menu showing the chosen one, for a toolbar too narrow for the segments. */
@Composable
private fun PeriodMenu(period: UsagePeriod, onSelect: (UsagePeriod) -> Unit) {
    val c = Leash.colors
    var open by remember { mutableStateOf(false) }
    val help = stringResource(Res.string.usage_period)
    Box {
        DeskTooltip(help) {
            Row(
                Modifier.height(26.dp).background(c.segmentTrack, ContinuousShape(7.dp)).deskHover(7.dp)
                    .pressable(scale = PressScale.Text, onClickLabel = help) { open = true }.padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Text(period.shortLabel(), style = DeskType.of(12f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
                Icon(LeashIcons.chevronDown, null, Modifier.size(12.dp), tint = c.textTertiary)
            }
        }
        LeashMenu(open, { open = false }) {
            UsagePeriod.entries.forEach { p -> LeashMenuItem(p.shortLabel(), { open = false; onSelect(p) }, checkable = true, checked = p == period) }
        }
    }
}

/** The agent filter (with more than one agent) and when the report was made. */
@Composable
private fun TopMetaBar(state: AppState, selected: String?, report: UsageReport?, onSelect: (String?) -> Unit) {
    val c = Leash.colors
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        if (state.agents.size > 1) {
            Row(Modifier.glass(LeashShapes.capsule, blur = false).padding(3.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                AgentPill(stringResource(SharedRes.string.usage_all_agents), null, selected == null) { onSelect(null) }
                state.agents.forEach { a -> AgentPill(a.label, a.id, selected == a.id) { onSelect(a.id) } }
            }
        }
        Spacer(Modifier.weight(1f))
        if (report != null) {
            val now = rememberTicker(30_000L)
            Text(stringResource(Res.string.usage_updated, agoText(report.generatedAtMs, now)), style = DeskType.of(11.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun AgentPill(title: String, agent: String?, active: Boolean, onClick: () -> Unit) {
    val c = Leash.colors
    Row(
        Modifier.height(26.dp)
            .then(if (active) Modifier.shadow(3.dp, LeashShapes.capsule, clip = false).background(c.bgRaised.copy(alpha = 0.95f), LeashShapes.capsule) else Modifier)
            .clip(LeashShapes.capsule)
            .pressable(scale = PressScale.Text, onClickLabel = title, onClick = onClick)
            .padding(horizontal = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (agent != null) AgentIcon(agent, 12.5.dp)
        Text(
            title,
            style = DeskType.of(12f, if (active) FontWeight.SemiBold else FontWeight.Medium),
            color = if (active) c.textPrimary else c.textSecondary,
            maxLines = 1,
        )
    }
}

// MARK: - KPI cards

@Composable
private fun KpiGrid(r: UsageReport, isWide: Boolean) {
    val c = Leash.colors
    val t = r.totals
    val big = DeskType.of(28f, FontWeight.Bold).tabular()
    val foot = DeskType.of(11f).tabular()
    val cards: List<@Composable () -> Unit> = listOf(
        {
            KpiCard(stringResource(Res.string.usage_kpi_cost), main = {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(UsageFormat.usd(t.costUsd), style = big, color = c.textPrimary, maxLines = 1)
                    UsageFormat.delta(t.costUsd, r.previous?.costUsd)?.let { (text, increased) ->
                        val tint = if (increased) c.attention else c.success
                        Text(
                            text,
                            style = DeskType.of(11f, FontWeight.SemiBold).tabular(),
                            color = tint,
                            modifier = Modifier.padding(bottom = 6.dp).clip(LeashShapes.capsule).background(tint.copy(alpha = 0.12f)).padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }
            }) { Text(costSubline(t), style = foot, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        },
        {
            KpiCard(stringResource(Res.string.usage_kpi_tokens), main = {
                Text(UsageFormat.compactTokens(t.totalTokens), style = big, color = c.textPrimary, maxLines = 1)
            }) {
                Text(
                    stringResource(Res.string.usage_kpi_turns_avg, t.turns, UsageFormat.compactTokens(UsageDesk.averagePerTurn(t))),
                    style = foot, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
        },
        {
            KpiCard(stringResource(Res.string.usage_kpi_cache), main = {
                val hit = t.cacheHitRate
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    if (hit != null) {
                        val good = hit >= 0.5
                        Text("${(hit * 100).roundToInt()}%", style = big, color = if (good) c.success else c.textPrimary, maxLines = 1, modifier = Modifier.weight(1f))
                        RingGauge(hit.toFloat(), size = 24.dp, stroke = 3.dp, tint = if (good) c.success else c.accent)
                    } else {
                        Text("—", style = DeskType.of(28f, FontWeight.Bold), color = c.textTertiary)
                    }
                }
            }) {
                Text(
                    stringResource(Res.string.usage_kpi_cache_rw, UsageFormat.compactTokens(t.cachedReadTokens), UsageFormat.compactTokens(t.cachedWriteTokens)),
                    style = foot, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
        },
        {
            KpiCard(stringResource(Res.string.usage_kpi_io), main = {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val mid = DeskType.of(20f, FontWeight.Bold).tabular()
                    Text("↑" + UsageFormat.compactTokens(t.inputTokens), style = mid, color = c.textPrimary, maxLines = 1)
                    Text("↓" + UsageFormat.compactTokens(t.outputTokens), style = mid, color = c.accent, maxLines = 1)
                }
            }) {
                val line = if (t.thoughtTokens > 0) stringResource(Res.string.usage_kpi_thought, UsageFormat.compactTokens(t.thoughtTokens))
                else stringResource(Res.string.usage_kpi_uncached)
                Text(line, style = foot, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        },
    )
    val perRow = if (isWide) 4 else 2
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        cards.chunked(perRow).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                row.forEach { card -> Box(Modifier.weight(1f)) { card() } }
            }
        }
    }
}

@Composable
private fun KpiCard(title: String, main: @Composable () -> Unit, footer: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().usageCard().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, style = DeskType.of(11.5f, FontWeight.Medium), color = Leash.colors.textSecondary, maxLines = 1)
        Box(Modifier.heightIn(min = 34.dp), contentAlignment = Alignment.CenterStart) { main() }
        footer()
    }
}

/** The line under the cost (ios costSubline). */
@Composable
private fun costSubline(t: UsageTotals): String = when (t.costLine) {
    UsageCostLine.ExternalCli -> stringResource(Res.string.usage_cost_external, UsageFormat.usd(t.externalCostUsd))
    UsageCostLine.ExactAndEstimated -> stringResource(Res.string.usage_cost_exact_est, UsageFormat.usd(t.reportedCostUsd), UsageFormat.usd(t.estimatedCostUsd))
    UsageCostLine.SdkExact -> stringResource(Res.string.usage_cost_sdk)
    UsageCostLine.ApiEquivalent -> stringResource(Res.string.usage_cost_api)
}

// MARK: - Breakdown

@Composable
internal fun Breakdown(r: UsageReport, showAgents: Boolean, isWide: Boolean) {
    val showModels = r.byModel.isNotEmpty()
    if (showAgents && showModels && isWide) {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Box(Modifier.weight(1f)) { AgentsCard(r) }
            Box(Modifier.weight(1f)) { ModelsCard(r) }
        }
    } else {
        if (showAgents) AgentsCard(r)
        if (showModels) ModelsCard(r)
    }
}

@Composable
private fun BreakdownCard(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().usageCard()) {
        CardHeaderBar(title)
        CardRule()
        content()
    }
}

@Composable
private fun AgentsCard(r: UsageReport) {
    val c = Leash.colors
    val total = maxOf(r.totals.costUsd, 0.0001)
    BreakdownCard(stringResource(SharedRes.string.usage_by_agent)) {
        r.byAgent.forEachIndexed { idx, a ->
            if (idx > 0) CardRule(Modifier.padding(horizontal = 16.dp))
            Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    AgentIcon(a.agent, 15.dp)
                    Text(a.label, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
                    Text(stringResource(Res.string.usage_turns, a.turns), style = DeskType.of(11.5f).tabular(), color = c.textTertiary, maxLines = 1)
                    if (a.externalTurns > 0) MetaBadge(stringResource(Res.string.usage_cli_cost, UsageFormat.usd(a.externalCostUsd)), size = 10f, horizontal = 6.dp)
                    Spacer(Modifier.weight(1f))
                    Text(stringResource(Res.string.usage_tok, UsageFormat.compactTokens(a.totalTokens)), style = DeskType.of(12f).tabular(), color = c.textSecondary, maxLines = 1)
                    Text(
                        UsageFormat.usd(a.costUsd),
                        style = DeskType.of(13f, FontWeight.SemiBold).tabular(),
                        color = c.textPrimary,
                        textAlign = TextAlign.End,
                        modifier = Modifier.widthIn(min = 58.dp),
                    )
                }
                CapacityBar(a.costUsd / total, c.agentTint(a.agent))
            }
        }
    }
}

@Composable
private fun ModelsCard(r: UsageReport) {
    val c = Leash.colors
    BreakdownCard(stringResource(SharedRes.string.usage_by_model)) {
        r.byModel.forEachIndexed { idx, m ->
            if (idx > 0) CardRule(Modifier.padding(horizontal = 16.dp))
            Row(Modifier.padding(horizontal = 16.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                AgentIcon(m.agent, 14.dp)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(m.model, style = DeskType.of(13f, FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                        MetaBadge(
                            costSourceBadge(m.costSource),
                            size = 10f,
                            horizontal = 6.dp,
                            ink = if (m.costSource == UsageCostSource.Unpriced) c.attention else c.textSecondary,
                        )
                    }
                    Text(
                        stringResource(
                            Res.string.usage_model_sub,
                            UsageFormat.compactTokens(m.inputTokens),
                            UsageFormat.compactTokens(m.cachedReadTokens),
                            UsageFormat.compactTokens(m.cachedWriteTokens),
                            UsageFormat.compactTokens(m.outputTokens),
                            m.turns,
                        ),
                        style = DeskType.of(11f).tabular(),
                        color = c.textTertiary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Text(
                    UsageFormat.usd(m.costUsd),
                    style = DeskType.of(13f, FontWeight.SemiBold).tabular(),
                    color = c.textPrimary,
                    textAlign = TextAlign.End,
                    modifier = Modifier.widthIn(min = 58.dp),
                )
            }
        }
    }
}

// MARK: - Loading & empty

@Composable
private fun LoadingState() {
    Column(Modifier.fillMaxWidth().padding(vertical = 80.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Spinner(size = 20.dp)
        Text(stringResource(SharedRes.string.usage_loading), style = DeskType.of(13f), color = Leash.colors.textSecondary)
    }
}

@Composable
private fun EmptyState() {
    val c = Leash.colors
    Column(Modifier.fillMaxWidth().padding(vertical = 60.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(Icons.Rounded.BarChart, null, Modifier.size(40.dp), tint = c.textTertiary)
        Text(stringResource(SharedRes.string.usage_empty_title), style = DeskType.of(17f, FontWeight.SemiBold), color = c.textPrimary)
        Text(
            stringResource(Res.string.usage_empty_detail),
            style = DeskType.of(13f),
            color = c.textSecondary,
            textAlign = TextAlign.Center,
            modifier = Modifier.widthIn(max = 420.dp),
        )
    }
}

