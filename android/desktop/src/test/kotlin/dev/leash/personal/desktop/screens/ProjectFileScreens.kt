package dev.leash.personal.desktop.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.projects.ProjectFile
import dev.leash.personal.desktop.projects.ProjectFileDemo
import dev.leash.personal.desktop.workspace.DesktopLocalWorkspaceConfig
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.CoroutineScope

/** The project page with a file of the coordinator's or a task's conversation open over it. */
internal object ProjectFileScreens {
    /** Both conversations work in a folder of this PC, in which only the source file is. */
    fun shellHere(scope: CoroutineScope): DesktopShell {
        val home = Files.createTempDirectory("leash-screens-").toRealPath().toFile().apply { deleteOnExit() }
        val root = File(home, "Parser")
        File(root, "src").mkdirs()
        File(root, "src/Parser.kt").writeText("fun parse(s: String) = s\n")
        val config = File(home, "workspace.json")
        DesktopLocalWorkspaceConfig.save(DesktopLocalWorkspaceConfig(enabled = true, peerId = "this-pc").withPickedRoot(root.path), config)
        val demo = ProjectFileDemo(scope, SessionWorkspaceRef("this-pc", "DESKTOP-DEMO", root.path))
        return DesktopShell(demo.model(scope), scope, coldIgnition = false, workspaceConfig = config)
    }

    fun shell(scope: CoroutineScope) = DesktopShell(ProjectFileDemo(scope).model(scope), scope, coldIgnition = false)

    /** Opened in the drawn page, as by a click: closing the page closes the file too. */
    @Composable
    fun Page(shell: DesktopShell, path: String?, task: Boolean = false) {
        LaunchedEffect(Unit) {
            val drafts = shell.projectDrafts("p1")
            if (task) drafts.openTask("t1")
            if (path != null) drafts.file = if (task) ProjectFile(path, "agy", ProjectFileDemo.TASK) else ProjectFile(path, "claude", ProjectFileDemo.COORDINATOR)
        }
        DesktopRoot(shell)
    }
}
