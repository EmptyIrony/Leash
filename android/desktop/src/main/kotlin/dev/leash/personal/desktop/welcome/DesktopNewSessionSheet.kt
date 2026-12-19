package dev.leash.personal.desktop.welcome

import androidx.compose.runtime.Composable
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.cmd_new_conversation
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.desktop.ui.StubSheet

/** Stub of the new-conversation sheet (ios MacNewSessionSheet); [onCreated] gets the new session's id. */
@Suppress("UNUSED_PARAMETER")
@Composable
fun DesktopNewSessionSheet(visible: Boolean, onCreated: (String) -> Unit, onDismiss: () -> Unit) {
    StubSheet(visible, stringResource(Res.string.cmd_new_conversation), onDismiss)
}
