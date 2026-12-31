package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceMcpServerInfo
import dev.leash.personal.core.protocol.WorkspaceRequestKind
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import java.io.File
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlinx.serialization.json.JsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Local MCP servers misbehave in all the ways programs do; none of them may cost more than its own time limit. */
class DesktopLocalMcpManagerTest {
    private val dir = Files.createTempDirectory("leash-mcp-").toFile()
    private val pids = File(dir, "pids")

    @After fun tearDown() {
        // Only what a failed test left running.
        if (pids.isFile) pids.readText().split(' ').forEach { pid -> ProcessHandle.of(pid.toLong()).ifPresent { it.destroyForcibly() } }
        dir.deleteRecursively()
    }

    private fun eventually(seconds: Long = 20, what: String, check: () -> Boolean) {
        val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(seconds)
        while (!check()) {
            assertTrue("not in time: $what", System.nanoTime() < until)
            Thread.sleep(50)
        }
    }

    private fun assertProcessesGone() {
        val started = pids.readText().split(' ').map { it.toLong() }
        assertEquals(2, started.size)
        eventually(what = "processes $started end") { started.none { pid -> ProcessHandle.of(pid).map { it.isAlive }.orElse(false) } }
    }

    private fun List<WorkspaceMcpServerInfo>.byId(id: String) = single { it.id == id }

    @Test fun oneThatNeverAnswersEndsInTimeAndDelaysNobody() {
        val manager = DesktopLocalMcpManager(probeTimeoutMs = 8_000)
        val began = System.nanoTime()
        val found = manager.reload(listOf(FakeMcpServer.config("silent", "silent", pids.path), FakeMcpServer.config("fine", "answer"), FakeMcpServer.config("quitter", "quit")))
        val took = TimeUnit.NANOSECONDS.toSeconds(System.nanoTime() - began)
        assertTrue("took $took s", took < 16)
        assertNull(found.byId("fine").error)
        assertEquals(listOf("echo"), found.byId("fine").tools!!.map { it.name })
        assertTrue("${found.byId("silent").error}", "did not answer" in found.byId("silent").error!!)
        assertTrue("${found.byId("quitter").error}", "no such database" in found.byId("quitter").error!!)
        assertProcessesGone()
    }

    @Test fun oneThatLogsALotStillAnswers() {
        val info = DesktopLocalMcpManager().reload(listOf(FakeMcpServer.config("noisy", "noisy"))).single()
        assertNull(info.error)
        assertEquals(1L, info.toolCount)
    }

    @Test fun whatAServerLeavesBehindIsEndedToo() {
        val info = DesktopLocalMcpManager(probeTimeoutMs = 5_000).reload(listOf(FakeMcpServer.config("orphan", "orphan", pids.path))).single()
        assertTrue(info.error != null)
        assertProcessesGone()
    }

    @Test fun aWebServerThatNeverFinishesItsAnswerEndsInTime() {
        ServerSocket(0).use { listening ->
            thread(isDaemon = true) {
                runCatching {
                    while (true) {
                        val client = listening.accept()
                        client.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\nevent: ping\n\n".toByteArray())
                        client.getOutputStream().flush()
                    }
                }
            }
            val began = System.nanoTime()
            val config = DesktopLocalMcpServerConfig(id = "web", name = "web", transport = "http", url = "http://127.0.0.1:${listening.localPort}/mcp")
            val info = DesktopLocalMcpManager(probeTimeoutMs = 2_000).reload(listOf(config)).single()
            assertTrue(info.error != null)
            assertTrue(TimeUnit.NANOSECONDS.toSeconds(System.nanoTime() - began) < 10)
        }
    }

    @Test fun theFastServersAreKnownWhileASlowOneIsStillAsked() {
        val manager = DesktopLocalMcpManager(probeTimeoutMs = 60_000)
        val slow = FakeMcpServer.config("slow", "silent", pids.path)
        val fine = FakeMcpServer.config("fine", "answer")
        val known = CompletableFuture<List<WorkspaceMcpServerInfo>>()
        val result = CompletableFuture<List<WorkspaceMcpServerInfo>?>()
        val first = manager.begin(listOf(slow, fine))
        thread(isDaemon = true) { result.complete(first.await(partialAfterMs = 8_000) { known.complete(it) }) }
        assertEquals(listOf("fine"), known.get(30, TimeUnit.SECONDS).map { it.id })
        assertFalse(result.isDone)
        eventually(what = "the slow server starts") { pids.isFile && ' ' in pids.readText() }

        // Removing the slow one takes over at once: its round reports nothing more, and its processes end.
        val second = manager.begin(listOf(fine))
        assertEquals("an unchanged server stays known", listOf("fine"), manager.summaries().map { it.id })
        assertNull(result.get(20, TimeUnit.SECONDS))
        assertEquals(listOf("fine"), second.await()!!.map { it.id })
        assertProcessesGone()
        manager.stop()
        assertTrue(manager.summaries().isEmpty())
    }

    /** With a server that takes its whole minute, the others show up as they answer and not all at the end. */
    @Test fun eachServerIsReportedWhenItAnswers() {
        val manager = DesktopLocalMcpManager(probeTimeoutMs = 60_000)
        val reports = CopyOnWriteArrayList<List<String>>()
        val round = manager.begin(listOf(FakeMcpServer.config("slow", "silent", pids.path), FakeMcpServer.config("fine", "answer"), FakeMcpServer.config("late", "late")))
        thread(isDaemon = true) { round.await(partialAfterMs = 100) { known -> reports += known.map { it.id } } }
        eventually(seconds = 40, what = "both that answer are reported, got $reports") { reports.lastOrNull() == listOf("fine", "late") }
        assertTrue("$reports", listOf("fine") in reports)
        manager.stop()
        assertProcessesGone()
    }

    @Test fun aCancelEndsACallToAServer() {
        val job = DesktopLocalJobs.Job()
        val config = FakeMcpServer.config("s", "silent", pids.path)
        val outcome = CompletableFuture<Result<JsonObject>>()
        thread(isDaemon = true) { outcome.complete(runCatching { DesktopLocalMcpProcess(config, 60_000, job).ask(listOf("{}"), 2, "tools/call") }) }
        eventually(what = "the server starts") { pids.isFile && ' ' in pids.readText() }
        job.cancel()
        assertTrue(outcome.get(20, TimeUnit.SECONDS).isFailure)
        assertProcessesGone()
    }

    @Test fun cancelledRequestsStop() {
        val root = File(dir, "project").apply { mkdirs() }
        val executor = DesktopLocalWorkspaceExecutor(worktreesBase = File(dir, "worktrees"))
        val config = DesktopLocalWorkspaceConfig(enabled = true, pickedRoots = listOf(root.path))
        fun request(id: String, payload: String) = WorkspaceRequestPush(id = id, kind = WorkspaceRequestKind.WorkspaceTool, root = root.path, payload = payload, timeoutMs = 60_000L)

        // Before the work began.
        val early = request("early", """{"tool":"Write","arguments":{"path":"a.txt","content":"x"}}""")
        val job = executor.open(early)
        executor.cancel("early")
        assertFalse(executor.execute(early, config, DesktopLocalMcpManager(), job).ok)
        assertFalse(File(root, "a.txt").exists())

        // In the middle of a command (`sleep` works in every shell this may pick).
        val outcome = CompletableFuture<Boolean>()
        thread(isDaemon = true) { outcome.complete(executor.execute(request("late", """{"tool":"Bash","arguments":{"command":"sleep 60"}}"""), config, DesktopLocalMcpManager()).ok) }
        eventually(what = "the command starts") { executor.running().isNotEmpty() }
        Thread.sleep(1_000)
        executor.running().forEach { it.cancel() }
        assertFalse(outcome.get(20, TimeUnit.SECONDS))
        assertTrue(executor.running().isEmpty())
    }
}
