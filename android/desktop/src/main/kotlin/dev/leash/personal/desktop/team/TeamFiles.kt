package dev.leash.personal.desktop.team

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import dev.leash.personal.core.team.TeamEntry
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.desktop.projects.FileSheet
import dev.leash.personal.desktop.projects.SheetFileLinks

/** File links in [content] open over the Team view, as files of the conversation [agent] has in the thread [t]. */
@Composable
internal fun TeamFileLinks(ui: TeamDeskUi, t: TeamThread, agent: String?, content: @Composable () -> Unit) {
    if (agent == null) content() else SheetFileLinks({ ui.file = it }, agent, t.sessions[agent], content)
}

/** The file picked in the thread [threadId] or on the board; leaving either closes it. */
@Composable
internal fun TeamFileSheet(ui: TeamDeskUi, threadId: String?) {
    DisposableEffect(ui, threadId) { onDispose { ui.file = null } }
    FileSheet(ui.file) { ui.file = null }
}

/** Whose files [entry] names: its author's, and for what you sent the files of the agent that answered, or is about to. */
internal fun TeamThread.filesOf(entry: TeamEntry): String? =
    entries.asSequence().dropWhile { it.id != entry.id }.firstNotNullOfOrNull { (it.kind as? TeamEntry.Kind.Agent)?.agent } ?: holder
