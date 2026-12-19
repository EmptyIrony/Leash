package dev.leash.personal.desktop.welcome

import androidx.compose.runtime.Composable
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.cmd_parallel_race
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.desktop.ui.StubSheet

/** Stub of the parallel race sheet (ios MacParallelRaceSheet); [onAdopt] gets the winning session's id. */
@Suppress("UNUSED_PARAMETER")
@Composable
fun DesktopParallelRaceSheet(visible: Boolean, initialPrompt: String, initialWorkspace: String?, onAdopt: (String) -> Unit, onDismiss: () -> Unit) {
    StubSheet(visible, stringResource(Res.string.cmd_parallel_race).removeSuffix("…"), onDismiss)
}
