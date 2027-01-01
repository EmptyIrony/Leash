package dev.leash.personal.desktop.chat

import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.InspectorTab
import dev.leash.personal.desktop.app.InspectorTarget
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.projects.ProjectFileDemo
import dev.leash.personal.desktop.res.chatd_path_gone
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.workspace.DesktopLocalProcess
import dev.leash.personal.desktop.workspace.DesktopLocalWorkspaceConfig
import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import org.jetbrains.compose.resources.getString
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test

/** Which files named in a conversation are files of this PC, to be shown in Explorer and opened as they are. */
class DesktopFileHereTest {
    private lateinit var home: File
    private lateinit var root: File
    private lateinit var config: File

    @Before fun setUp() {
        home = Files.createTempDirectory("leash-here-").toRealPath().toFile()
        root = File(home, "project").apply { mkdirs() }
        config = File(home, "workspace.json")
        DesktopLocalWorkspaceConfig.save(DesktopLocalWorkspaceConfig(enabled = true, peerId = "this-pc").withPickedRoot(root.path), config)
        File(root, "docs").mkdirs()
        for (name in listOf("docs/plan.md", "docs/setup.exe", "docs/run.bat", "docs/run.ps1", "docs/app.lnk")) File(root, name).writeText("x")
        File(home, "secret.txt").writeText("not theirs")
    }

    @After fun tearDown() { home.deleteRecursively() }

    @Test fun aFileInAFolderOfThisPcIsTheFileItself() {
        val plan = File(root, "docs/plan.md")
        for (path in listOf("docs/plan.md", "docs/plan.md:12", "docs/../docs/plan.md", "docs\\plan.md", "docs\\plan.md:12", plan.path, plan.path + ":12", plan.path.replace('\\', '/'))) {
            val here = find(path)
            assertEquals(path, plan.canonicalFile, here?.file?.canonicalFile)
            assertTrue(path, here!!.inWorkspace && here.opensFromMenu)
        }
        assertNull("not there", find("docs/other.md"))
        assertNull("only a name: nothing is searched for", find("plan.md"))
    }

    /** By the identity of this app's own workspace host: the other PC may have the same name and the same folders. */
    @Test fun aFolderOfAnotherPcIsNotLookedForHere() {
        assertNull(find("docs/plan.md", SessionWorkspaceRef("another-pc", "THIS-PC", root.path)))
        assertNull(find(File(root, "docs/plan.md").path, SessionWorkspaceRef("another-pc", "THIS-PC", root.path)))
    }

    @Test fun nothingOutsideTheFolderIsFound() {
        for (path in listOf("../secret.txt", "docs/../../secret.txt", "..\\secret.txt", "//host.invalid/share/x.txt", "\\\\host.invalid\\share\\x.txt")) {
            assertNull(path, find(path))
            assertFalse("nothing is known of it", look(path).gone)
        }
        assertNull("a folder agents may not work in", find("secret.txt", SessionWorkspaceRef("this-pc", null, home.path)))
    }

    /** Only its place is shown: it is not opened, and not offered to. */
    @Test fun aWholePathOutsideTheFolderIsKnownByItsPlace() {
        assumeTrue(onWindows)
        val outside = File(home, "secret.txt")
        for (path in listOf(outside.path, outside.path.replace('\\', '/'), outside.path + ":3", "file:///" + outside.path.replace('\\', '/'))) {
            val here = find(path)
            assertEquals(path, outside.canonicalFile, here?.file?.canonicalFile)
            assertTrue(path, here!!.outside && here.onlyInExplorer && !here.inWorkspace && !here.opensFromMenu)
        }
        for (path in listOf(File(home, "gone.txt").path, File(root, "docs\\gone.md").path, home.path + "\\gone\\a.msi")) assertTrue(path, look(path).let { it.gone && it.file == null })
        val another = SessionWorkspaceRef("another-pc", "THIS-PC", root.path)
        assertTrue("another PC's path", look(outside.path, another).let { !it.gone && it.file == null })
    }

    /** What a click does: the viewer, or the command that shows the place in Explorer. */
    @Test fun aClickShowsInExplorerWhatTheViewerCannot() {
        assumeTrue(onWindows)
        for (name in listOf("docs/Leash 0.0.21.msi", "docs/all.zip")) File(root, name).writeText("x")
        fun select(file: File) = listOf("/select,", "\"" + file.toPath().toRealPath() + "\"")
        for ((path, file) in listOf(
            "docs\\Leash 0.0.21.msi" to "docs\\Leash 0.0.21.msi", "docs/all.zip" to "docs\\all.zip", "docs\\setup.exe:1" to "docs\\setup.exe", root.path + "\\docs\\setup.exe" to "docs\\setup.exe",
            root.path + "\\docs" to "docs", "docs/app.lnk" to "docs\\app.lnk", home.path + "\\secret.txt" to "..\\secret.txt",
        )) {
            val (commands, previewed) = click(path)
            assertFalse(path, previewed)
            assertTrue(path, commands.single()[0].endsWith("\\explorer.exe"))
            assertEquals(path, select(File(root, file)), commands.single().drop(1))
        }
        // text is shown, also that of a script; of a name in the folder that is not there the viewer says so
        for (path in listOf("docs\\plan.md", "docs\\plan.md:12", root.path + "\\docs\\run.ps1", "docs/run.bat", "docs\\gone.md", "\\\\host.invalid\\share\\a.zip")) {
            assertEquals(path, emptyList<List<String>>() to true, click(path))
        }
        DesktopToasts.current.value?.let { DesktopToasts.dismiss(it.id) }
        assertEquals(emptyList<List<String>>() to false, click(home.path + "\\gone.msi"))
        assertEquals(runBlocking { getString(Res.string.chatd_path_gone) }, DesktopToasts.current.value?.message)
    }

    /** With Changes open a file comes up on Files; what goes to Explorer leaves the panel as it is. */
    @Test fun aClickMovesThePanelOnlyForWhatItShows() {
        assumeTrue(onWindows)
        for ((path, shown) in listOf("docs\\setup.exe" to false, "docs" to false, "docs\\plan.md" to true)) {
            val start = DesktopOpener.start
            DesktopOpener.start = {}
            try {
                shell {
                    val nav = it.navigation
                    nav.inspectorTab = InspectorTab.Changes
                    openNamedFile(it, path, "claude", ProjectFileDemo.COORDINATOR) { nav.inspectFile(path) }
                    assertEquals(path, if (shown) InspectorTab.Files else InspectorTab.Changes, nav.inspectorTab)
                    assertEquals(path, if (shown) InspectorTarget.File(path) else null, nav.inspectorTarget)
                }
            } finally {
                DesktopOpener.start = start
            }
        }
    }

    private fun click(path: String): Pair<List<List<String>>, Boolean> {
        val commands = mutableListOf<List<String>>()
        var previewed = false
        val start = DesktopOpener.start
        DesktopOpener.start = { commands += it.command() }
        try {
            shell { openNamedFile(it, path, "claude", ProjectFileDemo.COORDINATOR) { previewed = true } }
        } finally {
            DesktopOpener.start = start
        }
        return commands to previewed
    }

    private val onWindows = System.getProperty("os.name").startsWith("Windows")

    @Test fun aLinkLeadsNowhereOutside() {
        assumeTrue("Windows lets only some users make links", runCatching { Files.createSymbolicLink(File(root, "away").toPath(), Path.of(home.path)) }.isSuccess)
        assertNull(find("away/secret.txt"))
    }

    @Test fun aProgramIsShownNotStarted() {
        for (name in listOf("setup.exe", "run.bat", "run.ps1", "app.lnk")) {
            val here = find("docs/" + name)!!
            assertTrue(name, here.inWorkspace)
            assertFalse(name, here.opensFromMenu)
        }
        assertFalse("a folder", find("docs")!!.opensFromMenu)
        for (name in listOf("A.EXE", "a.bat.", "a.txt.cmd", "a.lnk ", "a.js")) assertTrue(name, DesktopOpener.startsProgram(name))
        for (name in listOf("a.png", "a.pdf", "exe", "a.exe.txt", "README", "a.kt")) assertFalse(name, DesktopOpener.startsProgram(name))
    }

    @Test fun explorerGetsThePathInQuotes() {
        assumeTrue(System.getProperty("os.name").startsWith("Windows"))
        val command = DesktopLocalProcess.explorerAt(File("C:\\a, b\\c.txt")).command()
        assertTrue(command[0].endsWith("\\explorer.exe"))
        assertEquals(listOf("/select,", "\"C:\\a, b\\c.txt\""), command.drop(1))
    }

    private fun find(path: String, workspace: SessionWorkspaceRef = SessionWorkspaceRef("this-pc", null, root.path)): FileHere? = look(path, workspace).file

    private fun look(path: String, workspace: SessionWorkspaceRef = SessionWorkspaceRef("this-pc", null, root.path)): LookHere =
        shell(workspace) { lookHere(it, path, "claude", ProjectFileDemo.COORDINATOR) }

    private fun <T> shell(workspace: SessionWorkspaceRef = SessionWorkspaceRef("this-pc", null, root.path), block: suspend (DesktopShell) -> T): T = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        try {
            val shell = DesktopShell(ProjectFileDemo(scope, workspace).model(scope), scope, coldIgnition = false, workspaceConfig = config)
            shell.model.start()
            withTimeout(15_000) { shell.model.state.first { it.agentReady && it.sessions.isNotEmpty() && it.projectsBoard != null } }
            block(shell)
        } finally {
            scope.cancel()
        }
    }
}
