package dev.leash.personal.desktop.usage

import androidx.compose.runtime.Composable
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.cmd_daily_receipt
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.desktop.ui.StubSheet

/** Stub of the daily receipt sheet (ios MacDailyReceiptSheet). */
@Composable
fun DesktopDailyReceiptSheet(visible: Boolean, onDismiss: () -> Unit) {
    StubSheet(visible, stringResource(Res.string.cmd_daily_receipt).removeSuffix("…"), onDismiss)
}
