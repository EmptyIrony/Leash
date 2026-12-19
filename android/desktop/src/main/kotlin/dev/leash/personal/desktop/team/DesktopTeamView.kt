package dev.leash.personal.desktop.team

import androidx.compose.runtime.Composable
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.sidebar_team
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.desktop.ui.StubPane

/** Stub of the Team board (ios MacTeamView); the selected thread and tab live in DesktopNavigation. */
@Composable
fun DesktopTeamView() {
    StubPane(stringResource(Res.string.sidebar_team))
}
