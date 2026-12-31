package dev.leash.personal.desktop.chat

import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.projects.ProjectFileDemo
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
        for (path in listOf("docs/plan.md", "docs/plan.md:12", "docs/../docs/plan.md", plan.path, plan.path.replace('\\', '/'))) {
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
        val outside = File(home, "secret.txt")
        for (path in listOf("../secret.txt", "docs/../../secret.txt", outside.path, outside.path.replace('\\', '/'), "//host.invalid/share/x.txt", "\\\\host.invalid\\share\\x.txt")) {
            assertNull(path, find(path))
        }
        assertNull("a folder agents may not work in", find("secret.txt", SessionWorkspaceRef("this-pc", null, home.path)))
    }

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

    private fun find(path: String, workspace: SessionWorkspaceRef = SessionWorkspaceRef("this-pc", null, root.path)): FileHere? = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        try {
            val shell = DesktopShell(ProjectFileDemo(scope, workspace).model(scope), scope, coldIgnition = false, workspaceConfig = config)
            shell.model.start()
            withTimeout(15_000) { shell.model.state.first { it.agentReady && it.sessions.isNotEmpty() && it.projectsBoard != null } }
            findFileHere(shell, path, "claude", ProjectFileDemo.COORDINATOR)
        } finally {
            scope.cancel()
        }
    }
}
