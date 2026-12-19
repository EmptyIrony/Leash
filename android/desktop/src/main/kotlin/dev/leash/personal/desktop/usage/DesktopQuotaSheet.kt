package dev.leash.personal.desktop.usage

import androidx.compose.runtime.Composable
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.cmd_quota
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.desktop.ui.StubSheet

/** Stub of the quota sheet (ios MacQuotaSheet). */
@Composable
fun DesktopQuotaSheet(visible: Boolean, onDismiss: () -> Unit) {
    StubSheet(visible, stringResource(Res.string.cmd_quota).removeSuffix("…"), onDismiss)
}
