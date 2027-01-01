package dev.leash.personal.desktop.team

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.protocol.ApprovalReason
import dev.leash.personal.core.protocol.BoardApproval
import dev.leash.personal.core.protocol.BoardEntry
import dev.leash.personal.core.protocol.BoardEntryKind
import dev.leash.personal.core.protocol.BoardFile
import dev.leash.personal.core.protocol.BoardMember
import dev.leash.personal.core.protocol.BoardSnapshot
import dev.leash.personal.core.protocol.BoardThread
import dev.leash.personal.core.protocol.TeamPush
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.chat.PointerScene
import dev.leash.personal.desktop.projects.ProjectFile
import dev.leash.personal.desktop.projects.ProjectFileDemo
import dev.leash.personal.desktop.ui.DesktopTheme
import java.io.File
import java.nio.file.Files
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** File links in a thread's timeline and on the cards that wait for the user, in the drawn window. */
class TeamFilesTest {
    @Test fun aFileInAnAnswerOpensOverTheThreadAsAFileOfWhoNamedIt() = team {
        shell.navigation.openThread("th1")
        until("the thread") { shows("Parser.kt") }
        click(middle("Parser.kt"))
        assertEquals(ProjectFile("src/Parser.kt:12", "claude", CLAUDE), ui.file)
        until("its bytes") { demo.asked.isNotEmpty() }
        assertEquals(listOf("src/Parser.kt", "claude", CLAUDE), demo.asked.single().let { listOf(it.path, it.agent, it.sessionId) })
        noInspector()
        escape()
        assertNull(ui.file)
        assertEquals("th1", shell.navigation.selectedThreadId)

        click(middle("Report.md"))
        assertEquals(ProjectFile("docs\\Report.md", "agy", AGY), ui.file)
        noInspector()
        shell.navigation.select("demo-refactor")
        frames(30)
        assertNull("leaving the thread closes it", ui.file)
        noInspector()
    }

    @Test fun aFileYouSentIsReadWhereItsAnswerWasWritten() = team {
        shell.navigation.openThread("th1")
        until("the thread") { shows("spec.pdf") }
        click(middle("spec.pdf"))
        assertEquals(ProjectFile("/up/spec.pdf", "claude", CLAUDE), ui.file)
        noInspector()
    }

    @Test fun itsMenuIsTheOneOfAConversation() = team {
        shell.navigation.openThread("th1")
        until("the thread") { shows("Parser.kt") }
        rightClick(middle("Parser.kt"))
        until("the menu") { shows("Copy Path") }
        assertNull(ui.file)
        click(middle("Open in Viewer"))
        frames(20)
        assertEquals("src/Parser.kt:12", ui.file?.path)
        escape()
        rightClick(middle("Report.md"))
        until("the menu") { shows("Copy Path") }
        click(middle("Copy Path"))
        frames(20)
        assertEquals("docs\\Report.md", clipboard.text)
        noInspector()
    }

    @Test fun aFileInTheNoteOfAWaitingHandOverOpensInTheThreadAndOnTheBoard() = team {
        for (thread in listOf("th1", null)) {
            if (thread == null) shell.navigation.openTeam() else shell.navigation.openThread(thread)
            frames(40)
            until("the card") { shows("Handoff Note") }
            click(middle("Handoff Note"))
            until("the note") { shows("Notes.md") }
            frames(40)
            click(middle("Notes.md"))
            assertEquals("in " + thread, ProjectFile("docs/Notes.md", "agy", AGY), ui.file)
            noInspector()
            escape()
            assertNull(ui.file)
            rightClick(middle("Notes.md"))
            until("the menu") { shows("Copy Path") }
            escape()
        }
    }

    @OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
    private class Team(val demo: ProjectFileDemo, val shell: DesktopShell) : PointerScene() {
        val ui get() = shell.teamUi
        override val scene = ImageComposeScene(1200, 900, Density(1f), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(dark = false) { CompositionLocalProvider(LocalClipboard provides clipboard) { DesktopRoot(shell) } }
        }

        suspend fun until(what: String, done: () -> Boolean) {
            repeat(500) {
                if (done()) return
                frames(1)
                delay(10)
            }
            throw AssertionError("waited in vain for " + what)
        }

        suspend fun escape() {
            frames(20)
            scene.sendKeyEvent(KeyEvent(Key.Escape, KeyEventType.KeyDown))
            scene.sendKeyEvent(KeyEvent(Key.Escape, KeyEventType.KeyUp))
            delay(50)
            frames(40)
        }

        fun noInspector() {
            assertNull(shell.navigation.inspectorTarget)
            assertFalse(shell.navigation.showInspector)
        }
    }

    private fun team(test: suspend Team.() -> Unit) = runBlocking(Dispatchers.Swing) {
        val was = Locale.getDefault()
        Locale.setDefault(Locale.US)
        val home = Files.createTempDirectory("leash-team-files-").toFile()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val demo = ProjectFileDemo(scope)
        val shell = DesktopShell(demo.model(scope), scope, coldIgnition = false, workspaceConfig = File(home, "workspace.json"))
        shell.model.start()
        withTimeout(15_000) { shell.model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
        demo.onMessage!!(JsonObject(TeamPush(BOARD).toProtocolJson().jsonObject + ("op" to JsonPrimitive("team"))))
        assertTrue(shell.model.state.value.let { it.teamSupported && it.teamBoard != null })
        shell.navigation.openTeam()
        val team = Team(demo, shell)
        try {
            team.frames(40)
            team.test()
        } finally {
            team.scene.close()
            scope.cancel()
            home.deleteRecursively()
            Locale.setDefault(was)
        }
    }

    private companion object {
        const val CLAUDE = ProjectFileDemo.COORDINATOR
        const val AGY = ProjectFileDemo.TASK
        const val AT = 1_790_000_000_000L
        fun entry(id: String, kind: BoardEntryKind, agent: String? = null, text: String, files: List<BoardFile>? = null) =
            BoardEntry(id = id, at = AT, kind = kind, agent = agent, text = text, files = files)
        val THREAD = BoardThread(
            id = "th1", title = "Write the parser", createdAt = AT, updatedAt = AT, holder = "agy", heldSince = AT,
            sessions = hashMapOf("claude" to CLAUDE, "agy" to AGY), participants = listOf("claude", "agy"), retired = emptyList(), step = "",
            entries = listOf(
                entry("e1", BoardEntryKind.You, text = "As the paper says", files = listOf(BoardFile(name = "spec.pdf", uri = "file:///up/spec.pdf", size = 12))),
                entry("e2", BoardEntryKind.Agent, "claude", "It starts in `src/Parser.kt:12` now."),
                entry("e3", BoardEntryKind.Agent, "agy", "I wrote `docs\\Report.md` about it."),
            ),
            auto = 0, running = false, waiting = true,
            approval = BoardApproval(from = "agy", to = "claude", note = "Read `docs/Notes.md` first.", question = "", fresh = false, reason = ApprovalReason.Limit, at = AT),
        )
        val BOARD = BoardSnapshot(
            members = listOf("claude" to "Claude Code", "agy" to "Antigravity").map { (id, name) -> BoardMember(id, name, ready = true, remote = false, home = "/home/me", working = false) },
            threads = listOf(THREAD), done = emptyList(), doneToday = 0, schedules = emptyList(), autoLimit = 6, standing = hashMapOf(), updatedAt = AT,
        )
    }
}
