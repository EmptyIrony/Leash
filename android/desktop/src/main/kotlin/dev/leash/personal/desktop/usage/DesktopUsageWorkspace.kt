package dev.leash.personal.desktop.usage

import androidx.compose.runtime.Composable
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.sidebar_usage
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.desktop.ui.StubPane

/** Stub of the usage workspace (ios MacUsageWorkspace). */
@Composable
fun DesktopUsageWorkspace() {
    StubPane(stringResource(Res.string.sidebar_usage))
}
