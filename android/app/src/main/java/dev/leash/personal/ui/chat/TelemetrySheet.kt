package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.ChatStore
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.done
import dev.leash.personal.ui.res.telemetry_title
import org.jetbrains.compose.resources.stringResource

/** The chat's telemetry in a sheet over the conversation (iOS shows TelemetryPopoverView as a popover). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TelemetryDetailsSheet(store: ChatStore, onDismiss: () -> Unit) {
    LeashSheet(
        onDismiss = onDismiss,
        title = stringResource(Res.string.telemetry_title),
        doneLabel = stringResource(Res.string.done),
        onDone = onDismiss,
    ) {
        TelemetryDetails(store, Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 24.dp))
    }
}
