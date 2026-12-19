package dev.leash.personal.desktop.settings

import androidx.compose.runtime.Composable
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.cmd_settings
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.desktop.ui.StubPane

/** Stub of the Settings window's content (ios MacSettingsView). */
@Composable
fun DesktopSettingsView() {
    StubPane(stringResource(Res.string.cmd_settings).removeSuffix("…"))
}
