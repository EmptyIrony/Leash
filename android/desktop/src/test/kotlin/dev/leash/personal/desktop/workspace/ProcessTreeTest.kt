package dev.leash.personal.desktop.workspace

import java.time.Duration
import java.time.Instant
import java.util.Optional
import java.util.concurrent.CompletableFuture
import java.util.stream.Stream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** [ProcessTree] on a computer of made-up processes, which counts how often all of them are gone through. */
class ProcessTreeTest {
    private val computer = mutableListOf<Fake>()
    private var lists = 0

    private inner class Fake(val number: Long, val startedBy: Long) : ProcessHandle {
        val started: Instant = Instant.ofEpochSecond(computer.size.toLong())
        var alive = true
        init { computer += this }
        fun start(number: Long = 1_000L + computer.size) = Fake(number, this.number)

        override fun pid() = number
        override fun isAlive() = alive
        override fun destroyForcibly(): Boolean { alive = false; return true }
        override fun destroy() = destroyForcibly()
        override fun info() = object : ProcessHandle.Info {
            override fun startInstant() = Optional.of(started)
            override fun command() = Optional.empty<String>()
            override fun commandLine() = Optional.empty<String>()
            override fun arguments() = Optional.empty<Array<String>>()
            override fun totalCpuDuration() = Optional.empty<Duration>()
            override fun user() = Optional.empty<String>()
        }
        override fun descendants(): Stream<ProcessHandle> = throw UnsupportedOperationException()
        override fun children(): Stream<ProcessHandle> = throw UnsupportedOperationException()
        override fun parent(): Optional<ProcessHandle> = throw UnsupportedOperationException()
        override fun onExit(): CompletableFuture<ProcessHandle> = throw UnsupportedOperationException()
        override fun supportsNormalTermination() = false
        override fun compareTo(other: ProcessHandle) = started.compareTo((other as Fake).started)
        override fun equals(other: Any?) = this === other
        override fun hashCode() = started.hashCode()
    }

    private val shell = Fake(1, 0)
    private val tree = ProcessTree(shell, object : ProcessTree.Processes {
        override fun byStarter(): Map<Long, List<Long>> {
            lists++
            return computer.filter { it.alive }.groupBy({ it.startedBy }, { it.number })
        }
        override fun find(pid: Long) = computer.firstOrNull { it.alive && it.number == pid }
    })

    @Test fun aBuildOfManyShortProcessesStaysCheapToLookAt() {
        val build = shell.start()
        repeat(300) {
            val compiler = build.start()
            val helper = compiler.start()
            tree.look()
            assertEquals(4, tree.size)
            compiler.alive = false
            helper.alive = false
            tree.look()
        }
        assertEquals(600, lists)
        assertEquals(2, tree.size)
    }

    @Test fun whatAnEndedProcessLeftBehindIsEndedToo() {
        val script = shell.start()
        tree.look()
        val worker = script.start()
        script.alive = false
        shell.alive = false
        tree.look()
        assertTrue(tree.anyAlive())
        val late = worker.start()
        tree.kill()
        assertFalse(worker.alive || late.alive)
        assertFalse(tree.anyAlive())
    }

    @Test fun aProcessThatGotTheNumberOfAnEndedOneIsLeftAlone() {
        val script = shell.start(77)
        tree.look()
        script.alive = false
        val stranger = Fake(77, 0)
        val its = stranger.start()
        tree.kill()
        assertTrue(stranger.alive && its.alive)
        assertFalse(shell.alive)
    }

    @Test fun whatAnEarlierOwnerOfTheNumberStartedIsLeftAlone() {
        val earlier = Fake(88, 0)
        val its = earlier.start()
        earlier.alive = false
        val script = shell.start(88)
        tree.kill()
        assertFalse(script.alive)
        assertTrue(its.alive)
    }

    @Test fun theProcessesOfThisComputerAreFound() {
        val own = ProcessHandle.current()
        val starter = own.parent().map { it.pid() }.orElse(0)
        assertTrue(own.pid() in ProcessTree.Processes.System.byStarter()[starter].orEmpty())
    }
}
