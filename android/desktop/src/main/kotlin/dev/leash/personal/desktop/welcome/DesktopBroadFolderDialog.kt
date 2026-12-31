package dev.leash.personal.desktop.welcome

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.ws_broad_confirm
import dev.leash.personal.desktop.res.ws_broad_detail
import dev.leash.personal.desktop.res.ws_broad_title
import dev.leash.personal.desktop.team.TeamConfirmDialog
import org.jetbrains.compose.resources.stringResource

/** The user is about to open [folder], their home folder or a whole drive, to agents; [proceed] goes on once they agree. */
internal class BroadFolderAsk(val folder: String, val proceed: () -> Unit)

/** Asks before agents get the home folder or a whole drive of this computer. Goes after the sheet it lies over. */
@Composable
internal fun DesktopBroadFolderDialog(ask: BroadFolderAsk?, onDismiss: () -> Unit) {
    // Stays while the dialog fades out.
    var shown by remember { mutableStateOf(ask) }
    if (ask != null) shown = ask
    TeamConfirmDialog(
        visible = ask != null,
        title = stringResource(Res.string.ws_broad_title),
        message = stringResource(Res.string.ws_broad_detail, shown?.folder.orEmpty()),
        confirm = stringResource(Res.string.ws_broad_confirm),
        destructive = true,
        onConfirm = { shown?.proceed?.invoke() },
        onDismiss = onDismiss,
    )
}
