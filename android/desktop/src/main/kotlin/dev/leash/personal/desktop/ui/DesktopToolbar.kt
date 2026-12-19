package dev.leash.personal.desktop.ui

import androidx.compose.foundation.layout.RowScope
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf

/** What the detail column puts in the window's toolbar row: a title, a quieter subtitle, and its own buttons on the trailing side. */
class ToolbarSpec(val title: String?, val subtitle: String?, val actions: @Composable RowScope.() -> Unit)

/** The toolbar row above the detail column (the Mac's unified toolbar); the detail view on screen fills it with [DesktopToolbarItems]. */
class ToolbarHost {
    var spec by mutableStateOf<ToolbarSpec?>(null)
        internal set
}

val LocalToolbarHost = staticCompositionLocalOf { ToolbarHost() }

/**
 * Puts [title], [subtitle] and [actions] in the window's toolbar while this composable is on screen (ios `.navigationTitle`,
 * `.navigationSubtitle` and `.toolbar { }` of a detail view). Back / Forward and the sidebar button stay the root's.
 */
@Composable
fun DesktopToolbarItems(title: String? = null, subtitle: String? = null, actions: @Composable RowScope.() -> Unit = {}) {
    val host = LocalToolbarHost.current
    val spec = remember(title, subtitle, actions) { ToolbarSpec(title, subtitle, actions) }
    SideEffect { host.spec = spec }
    DisposableEffect(host) { onDispose { if (host.spec === spec) host.spec = null } }
}
