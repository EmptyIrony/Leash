package dev.leash.personal.ui.quota

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.QuotaWindowForecast
import dev.leash.personal.core.id
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.text.problemText
import dev.leash.personal.text.res
import dev.leash.personal.ui.design.components.SegmentedControl
import kotlinx.coroutines.launch

/**
 * Full SQLite usage ledger dashboard mirroring iOS `IOSUsageContentView` (`UsageViews.swift`): fetches the period's report (per
 * agent when filtered) and lays out the shared usage cards; a runway chip opens the cap calibration sheet.
 */
@Composable
fun UsageContentView(
    model: AppModel,
    period: UsagePeriod,
    onPeriodChange: (UsagePeriod) -> Unit,
    onOpenDebrief: (UsagePeriod) -> Unit,
) {
    val state by model.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var selectedAgent by remember { mutableStateOf<String?>(null) }
    var report by remember { mutableStateOf<UsageReport?>(state.usageReports[period]) }
    var reportAgent by remember { mutableStateOf<String?>(null) }
    var calibrating by remember { mutableStateOf<QuotaWindowForecast?>(null) }

    // Fetch report whenever period, agent filter, usageVersion, or quotas change (race-guarded)
    LaunchedEffect(period, selectedAgent, state.usageVersion, state.quotas.size) {
        val targetPeriod = period
        val targetAgent = selectedAgent
        if (targetAgent == null) {
            state.usageReports[targetPeriod]?.let {
                report = it
                reportAgent = null
            }
        }
        val fetched = model.refreshUsage(targetPeriod, targetAgent)
        if (fetched != null && period == targetPeriod && selectedAgent == targetAgent) {
            report = fetched
            reportAgent = targetAgent
        }
    }

    val activeReport = if (reportAgent == selectedAgent && report?.period == period) report else null

    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        // 1. Period segmented control
        val periods = UsagePeriod.entries
        SegmentedControl(
            options = periods.map { it.shortLabel() },
            selected = periods.indexOf(period).coerceAtLeast(0),
            onSelect = { onPeriodChange(periods[it]) },
            modifier = Modifier.fillMaxWidth(),
        )

        // 2. Agent filter chips when multiple agents exist
        if (state.agents.size > 1) {
            UsageAgentFilter(state.agents, selectedAgent) { selectedAgent = it }
        }

        // 3. Loading / Error / Data
        val err = state.usageError
        if (activeReport == null && state.usageLoading) {
            UsageLoadingRow()
        } else if (activeReport == null && err != null) {
            UsageErrorCard(res().problemText(err))
        } else if (activeReport != null && activeReport.totals.turns > 0) {
            // 3a. Summary Card + Debrief button
            UsageSummaryCard(activeReport, period, onOpenDebrief)

            // 3b. Quota Value & Runway Card
            QuotaRunwayCard(
                report = activeReport,
                quotas = state.quotas,
                agents = state.agents,
                drafts = state.quotaBudgetDrafts,
                selectedAgent = selectedAgent,
                onCalibrate = { calibrating = it },
            )

            // 3c. Interactive Stacked Bar Chart
            if (activeReport.buckets.isNotEmpty()) {
                UsageBarChartCard(
                    buckets = activeReport.buckets,
                    agentOrder = activeReport.byAgent.map { it.id },
                    agentLabels = activeReport.byAgent.associate { it.id to it.label },
                    showLegend = activeReport.byAgent.size > 1 && selectedAgent == null,
                )
            }

            // 3d. By Agent Breakdown
            if (activeReport.byAgent.isNotEmpty() && selectedAgent == null) UsageByAgentCard(activeReport)

            // 3e. By Model Breakdown
            if (activeReport.byModel.isNotEmpty()) UsageByModelCard(activeReport)

            // 3f. Unpriced models notice
            if (activeReport.totals.unpricedModels.isNotEmpty()) UsageUnpricedNotice(activeReport.totals.unpricedModels)
        } else {
            // Empty usage state (still show Quota Runway Card if live quota exists)
            UsageEmptyCard()
            QuotaRunwayCard(
                report = null,
                quotas = state.quotas,
                agents = state.agents,
                drafts = state.quotaBudgetDrafts,
                selectedAgent = selectedAgent,
                onCalibrate = { calibrating = it },
            )
        }
    }

    calibrating?.let { win ->
        QuotaCapCalibrationSheet(
            window = win,
            onPreview = { adj -> model.previewQuotaBudget(win.id, adj) },
            onCommit = { adj -> scope.launch { model.commitQuotaBudget(win.id, adj) } },
            onDismiss = { calibrating = null },
        )
    }
}
