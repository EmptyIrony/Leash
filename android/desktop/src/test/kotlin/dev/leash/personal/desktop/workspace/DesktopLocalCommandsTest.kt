package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceCommandState
import dev.leash.personal.core.protocol.WorkspaceReadResult
import dev.leash.personal.core.protocol.WorkspaceRequestKind
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.desktop.workspace.ToolCalls.bashArgs
import dev.leash.personal.desktop.workspace.ToolCalls.commandArgs
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test

class DesktopLocalCommandsTest {
    private val base = Files.createTempDirectory("leash-commands-").toRealPath()
    private val folder = Files.createDirectory(base.resolve("work"))
    private val commands = DesktopLocalCommands(base.resolve("out").toFile())

    @Before fun posixOnly() = assumeTrue("the commands are written for sh", !System.getProperty("os.name").startsWith("Windows"))
    @After fun tearDown() {
        commands.stopAll()
        base.toFile().deleteRecursively()
    }

    private fun start(command: String, conversation: String? = "a", timeoutMs: Long = 60_000) =
        commands.start(DesktopLocalJobs.Job(), conversation, bashArgs(command, timeoutMs, background = true), folder, "auto")
    private fun look(id: String, waitMs: Long = 20_000, conversation: String = "a") = commands.look(DesktopLocalJobs.Job(), conversation, commandArgs(id, waitMs))

    @Test fun aCommandGoesOnAfterTheCallAndCanBeWaitedFor() {
        val s = start("echo one; sleep 0.4; echo two; exit 3")
        assertTrue(s.running)
        val end = look(s.id)
        assertEquals(listOf<Any?>(false, 3, "one\ntwo\n", 2L), listOf(end.running, end.exitCode, end.tail, end.lines))
        assertEquals("one\ntwo\n", commands.fileOf("a", s.outputFile)!!.readText())
        assertEquals("rw-------", java.nio.file.attribute.PosixFilePermissions.toString(Files.getPosixFilePermissions(File(s.outputFile).toPath())))
    }

    @Test fun itBelongsToOneConversation() {
        val s = start("true")
        assertNull(commands.fileOf("b", s.outputFile))
        assertTrue(runCatching { look(s.id, conversation = "b") }.isFailure && runCatching { commands.stop("b", commandArgs(s.id)) }.isFailure)
        assertTrue(runCatching { start("true", conversation = null) }.isFailure)
        look(s.id)
        val file = File(s.outputFile)
        file.delete()
        Files.createSymbolicLink(file.toPath(), File("/etc/passwd").toPath())
        assertNull("a link in its place is not followed", commands.fileOf("a", s.outputFile))
    }

    @Test fun stoppingEndsWhatItStartedToo() {
        val marker = base.resolve("late").toFile()
        val s = start("(sleep 1.5; touch ${marker.path}) & sleep 30")
        Thread.sleep(300)
        val end = commands.stop("a", commandArgs(s.id))
        assertEquals(listOf<Any?>(false, true, false, null), listOf(end.running, end.stopped, end.timedOut, end.exitCode))
        Thread.sleep(1700)
        assertFalse(marker.exists())
    }

    @Test fun itsTimeIsLimited() {
        val end = look(start("sleep 30", timeoutMs = 200).id)
        assertEquals(listOf<Any?>(false, false, true), listOf(end.running, end.stopped, end.timedOut))
    }

    @Test fun waitingCanBeCancelledAndTheCommandGoesOn() {
        val s = start("sleep 30")
        val job = DesktopLocalJobs.Job()
        Thread { Thread.sleep(200); job.cancel() }.start()
        assertTrue(runCatching { commands.look(job, "a", commandArgs(s.id, 20_000)) }.isFailure)
        assertTrue(look(s.id, waitMs = 0).running)
    }

    @Test fun eachConversationHasALimit() {
        repeat(8) { start("sleep 30") }
        assertTrue(runCatching { start("true") }.exceptionOrNull()!!.message!!.contains("KillShell"))
        assertNotNull(start("true", conversation = "b"))
    }

    @Test fun aFolderThatIsTakenBackEndsItsCommands() {
        val s = start("sleep 30")
        commands.stopWhere { it != folder }
        assertTrue(look(s.id, waitMs = 0).running)
        commands.stopWhere { it == folder }
        assertTrue(look(s.id).stopped)
    }

    @Test fun whatACommandLeavesRunningCountsForItsFolder() {
        for (left in listOf("sleep 30 &", "sleep 30 > /dev/null 2>&1 & sleep 0.3")) {
            val s = start(left)
            assertFalse(left, look(s.id).running)
            assertEquals(left, left, commands.runningIn(base))
            assertNull(commands.runningIn(base.resolve("out")))
            assertFalse("it can still be stopped", commands.stop("a", commandArgs(s.id)).stopped)
            val until = System.nanoTime() + 5_000_000_000L
            while (commands.runningIn(folder) != null && System.nanoTime() < until) Thread.sleep(20)
            assertNull(left, commands.runningIn(folder))
        }
    }

    @Test fun aCallThatWasCancelledLeavesNoCommandBehind() {
        val job = DesktopLocalJobs.Job().apply { cancel() }
        assertTrue(runCatching { commands.start(job, "a", bashArgs("sleep 30", 60_000, background = true), folder, "auto") }.isFailure)
        val until = System.nanoTime() + 5_000_000_000L
        while (commands.runningIn(folder) != null && System.nanoTime() < until) Thread.sleep(20)
        assertNull(commands.runningIn(folder))
    }

    @Test fun aVeryLongOutputKeepsItsStartAndItsEnd() {
        val out = ByteArrayOutputStream()
        val o = DesktopLocalCommands.OutputFile(out, limit = 100_000)
        val line = "中".repeat(33) + "\r\n"
        repeat(3000) { line.toByteArray().let { b -> o.add(b, b.size) } }
        "the end".toByteArray().let { o.add(it, it.size) }
        assertEquals("a line that is not complete is shown too", "the end", o.end(9))
        o.finish()
        val text = out.toString(Charsets.UTF_8)
        assertTrue(text.startsWith("中".repeat(33) + "\n中") && text.endsWith("\nthe end") && "[${o.leftOut} bytes left out]" in text)
        assertTrue(text.toByteArray().size < 100_000 + 64 * 1024 + 100)
        assertEquals(text.count { it == '\n' }.toLong(), o.lines)
    }

    /** As the bridge asks for it: the confined Read opens the output file of this conversation, and nothing beside it. */
    @Test fun theOutputIsReadThroughTheConfinedRead() {
        val executor = DesktopLocalWorkspaceExecutor(base.resolve("trees").toFile(), commands)
        val cfg = DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(folder.toString()))
        fun call(payload: String) = executor.execute(
            WorkspaceRequestPush(id = "c-${System.nanoTime()}", kind = WorkspaceRequestKind.WorkspaceTool, root = folder.toString(), payload = payload, timeoutMs = 30_000L),
            cfg, DesktopLocalMcpManager(),
        )
        val started: WorkspaceCommandState = decodeResult(Json.parseToJsonElement(call(ToolCalls.background("a", "echo built")).payload!!).jsonObject, "state")
        assertTrue("a request that is over is not what keeps it", executor.running().isEmpty())
        val ended: WorkspaceCommandState = decodeResult(Json.parseToJsonElement(call(ToolCalls.output("a", started.id, 20_000)).payload!!).jsonObject, "state")
        assertEquals(0, ended.exitCode)
        val read: WorkspaceReadResult = decodeResult(Json.parseToJsonElement(call(ToolCalls.readIn("a", started.outputFile)).payload!!).jsonObject, "read")
        assertEquals("built", read.text)
        assertFalse(call(ToolCalls.readIn("b", started.outputFile)).ok)
        val beside = File(File(started.outputFile).parentFile, "other.txt").apply { writeText("x") }
        assertFalse(call(ToolCalls.readIn("a", beside.path)).ok)
        assertFalse(call(ToolCalls.read(started.outputFile)).ok)
    }
}
