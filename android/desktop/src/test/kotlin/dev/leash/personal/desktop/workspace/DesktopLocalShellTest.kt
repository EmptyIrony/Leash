package dev.leash.personal.desktop.workspace

import dev.leash.personal.desktop.workspace.ToolCalls.bashArgs
import java.nio.charset.Charset
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test

class DesktopLocalShellTest {
    private val folder = Files.createTempDirectory("leash-shell-").toRealPath()

    @Before fun posixOnly() = assumeTrue("the commands are written for sh", !System.getProperty("os.name").startsWith("Windows"))
    @After fun tearDown() { folder.toFile().deleteRecursively() }

    private fun run(command: String, timeoutMs: Long = 20_000, maxBytes: Long = 30_000) =
        DesktopLocalShell.run(DesktopLocalJobs.Job(), bashArgs(command, timeoutMs, maxBytes), folder, "auto")

    @Test fun outputAndErrorsComeInTheOrderTheyWereWritten() {
        val r = run("echo one; echo two >&2; echo three; exit 3")
        assertEquals("one\ntwo\nthree\n", r.output)
        assertEquals(listOf<Any?>(3, false, null, 0L), listOf(r.exitCode, r.timedOut, r.tail, r.leftOut))
    }

    @Test fun aCommandThatReadsItsInputEndsAtOnce() {
        assertEquals(0, run("cat; echo done").exitCode)
    }

    @Test fun ofALongOutputTheStartAndTheEndAreKept() {
        val r = run("seq 1 100000", maxBytes = 1000)
        assertTrue(r.output.startsWith("1\n2\n") && r.output.length == 500)
        assertTrue(r.tail!!.endsWith("99999\n100000\n") && r.tail!!.length == 500)
        assertEquals(588_895L - 1000, r.leftOut)
    }

    @Test fun aSlowCommandIsStoppedWithWhatItStarted() {
        val marker = folder.resolve("late").toFile()
        val r = run("echo first; (sleep 2; touch ${marker.path}) & sleep 30", timeoutMs = 500)
        assertEquals("first\n", r.output)
        assertEquals(listOf<Any?>(true, null), listOf(r.timedOut, r.exitCode))
        Thread.sleep(2500)
        assertTrue("the background part was stopped too", !marker.exists())
    }

    @Test fun charactersAreNeverCutInTwo() {
        val bytes = "中".repeat(100).toByteArray()
        val r = CapturedOutput(20).apply { add(bytes, bytes.size) }.result(exitCode = 0, timedOut = false)
        assertEquals(listOf<Any?>("中中中", "中中中", 300L - 18), listOf(r.output, r.tail, r.leftOut))
        val small = CapturedOutput(1000).apply { add(bytes, bytes.size) }.result(exitCode = 0, timedOut = false)
        assertEquals("中".repeat(100), small.output)
        assertNull(small.tail)
    }

    @Test fun theSystemsOwnCodePageIsReadToo() {
        val gbk = Charset.forName("GBK")
        assertEquals("错误", String("错误".toByteArray(gbk), ShellText.charsetOf("错误".toByteArray(gbk), other = gbk)))
        assertEquals(Charsets.UTF_8, ShellText.charsetOf("错误".toByteArray(), other = gbk))
    }
}
