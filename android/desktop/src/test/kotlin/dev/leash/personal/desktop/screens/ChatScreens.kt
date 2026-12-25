package dev.leash.personal.desktop.screens

import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.InspectorTab
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

/** The chat and inspector screens' preparation: demo conversations attached and loaded before the first frame. */
internal object ChatScreens {
    /** Selects [id] with its history loaded. */
    suspend fun open(shell: DesktopShell, id: String) {
        shell.navigation.openConversation(id)
        load(shell, id)
    }

    suspend fun load(shell: DesktopShell, id: String) {
        val store = shell.model.store(id)
        if (!store.attached) shell.model.attach(store)
        withTimeoutOrNull(8_000) { while (store.entries.isEmpty() || store.loading) delay(50) }
        delay(300)
    }

    /** A conversation where the agent asks several questions (the demo answers a prompt naming "questions" with a form). */
    suspend fun question(shell: DesktopShell) {
        val id = "demo-refactor"
        open(shell, id)
        shell.model.send(shell.model.store(id), "Ask me some questions about the plan")
        withTimeoutOrNull(8_000) { while (shell.model.state.value.pendingFor(id).none { !it.isPermission }) delay(50) }
        delay(300)
    }

    /** The connection goes, then the user writes. */
    suspend fun waiting(shell: DesktopShell) {
        val id = "demo-refactor"
        open(shell, id)
        shell.model.link.disconnect()
        shell.model.send(shell.model.store(id), "Please also cover the empty input")
        delay(300)
    }

    /** A message the demo bridge does not run (its words pick why): "moved on" or "not sure". */
    suspend fun unsent(shell: DesktopShell, text: String) {
        val id = "demo-refactor"
        open(shell, id)
        val store = shell.model.store(id)
        shell.model.send(store, text)
        withTimeoutOrNull(8_000) { while (store.outgoing.none { it.state.isNotSent }) delay(50) }
        delay(300)
    }

    /** demo-changes with the panel on its Changes tab. */
    suspend fun changes(shell: DesktopShell) {
        open(shell, "demo-changes")
        shell.navigation.inspectorTab = InspectorTab.Changes
        shell.navigation.showInspector = true
    }

    /** demo-refactor with demo-changes beside it in Split View. */
    suspend fun split(shell: DesktopShell) {
        open(shell, "demo-refactor")
        load(shell, "demo-changes")
        shell.navigation.openSplitView("demo-changes")
    }
}
