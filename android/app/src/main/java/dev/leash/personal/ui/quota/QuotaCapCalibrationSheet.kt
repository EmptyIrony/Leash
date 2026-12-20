package dev.leash.personal.ui.quota

import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.QuotaBudgetAdjustment
import dev.leash.personal.core.QuotaWindowForecast
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.done
import org.jetbrains.compose.resources.stringResource

/** The phone's sheet around the shared [QuotaCapCalibrationContent] (ios QuotaCapCalibrationView). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuotaCapCalibrationSheet(
    window: QuotaWindowForecast,
    onPreview: (QuotaBudgetAdjustment) -> Unit,
    onCommit: (QuotaBudgetAdjustment) -> Unit,
    onDismiss: () -> Unit,
) {
    LeashSheet(
        onDismiss = onDismiss,
        title = "${window.agentLabel} · ${window.shortWindowLabel()}",
        doneLabel = stringResource(Res.string.done),
        onDone = onDismiss,
    ) {
        QuotaCapCalibrationContent(
            window,
            onPreview,
            onCommit,
            Modifier
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(top = 4.dp, bottom = 24.dp),
        )
    }
}
