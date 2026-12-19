package dev.leash.personal.desktop.welcome

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.app_name
import dev.leash.personal.desktop.ui.StubPane
import dev.leash.personal.ui.components.connectionStatus
import org.jetbrains.compose.resources.stringResource

/** Stub of the welcome screen (ios MacWelcomeView): nothing selected. Its screen agent replaces the body. */
@Suppress("UNUSED_PARAMETER")
@Composable
fun DesktopWelcomeView(onOpenSwitcher: () -> Unit, onOpenQuota: () -> Unit) {
    val state by LocalDesktopShell.current.model.state.collectAsState()
    StubPane(stringResource(Res.string.app_name), connectionStatus(state).text)
}
