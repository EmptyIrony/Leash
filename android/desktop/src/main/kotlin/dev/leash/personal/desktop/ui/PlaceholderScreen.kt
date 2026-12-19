package dev.leash.personal.desktop.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.LinkState
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.app_name
import dev.leash.personal.desktop.res.status_connected
import dev.leash.personal.desktop.res.status_connecting
import dev.leash.personal.desktop.res.status_demo
import dev.leash.personal.desktop.res.status_not_connected
import dev.leash.personal.desktop.res.status_not_paired
import dev.leash.personal.desktop.res.status_offline
import dev.leash.personal.desktop.res.status_reconnecting
import dev.leash.personal.desktop.res.conversation_untitled
import org.jetbrains.compose.resources.stringResource

/** The window's content until the Mac-layout screens land: the connection status and the bridge's conversations. */
@Composable
fun PlaceholderScreen(model: AppModel) {
    val s by model.state.collectAsState()
    Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(stringResource(Res.string.app_name), style = MaterialTheme.typography.headlineMedium)
        Text(connectionText(s), style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        s.sessions.take(MAX_ROWS).forEach { row ->
            Text(row.title ?: stringResource(Res.string.conversation_untitled, row.id.take(8)), style = MaterialTheme.typography.bodyLarge)
        }
    }
}

@Composable
private fun connectionText(s: AppState): String = when (s.connection) {
    LinkState.Connected -> if (s.useDemo) stringResource(Res.string.status_demo) else stringResource(Res.string.status_connected, s.bridgeName)
    LinkState.Connecting -> stringResource(Res.string.status_connecting)
    is LinkState.Waiting -> stringResource(Res.string.status_reconnecting)
    is LinkState.Failed -> stringResource(Res.string.status_not_connected)
    LinkState.Idle -> if (s.settingsLoaded && !s.isConfigured) stringResource(Res.string.status_not_paired) else stringResource(Res.string.status_offline)
}

private const val MAX_ROWS = 20
