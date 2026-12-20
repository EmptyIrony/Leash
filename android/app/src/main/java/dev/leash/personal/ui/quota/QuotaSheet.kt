package dev.leash.personal.ui.quota

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.ui.components.errorWords
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.done
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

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
        doneLabel = stringResource(Res.string.done),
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
                ids.forEach { id -> AgentQuotaSection(id, ids.size > 1, state.agentLabel(id), state.quotas[id], state.quotaErrors[id]?.let { errorWords().problemText(it) }) }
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
