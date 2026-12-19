package dev.leash.personal.desktop

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class NetworkWatcherTest {
    @Test fun reconnectsWhenTheAddressesChangeOrComeBackAfterALoss() = runTest {
        val polls = ArrayDeque(listOf(setOf("wifi=192.168.1.5"), setOf("wifi=192.168.1.5"), setOf("wifi=10.0.0.8"), emptySet(), null, setOf("wifi=10.0.0.8"), setOf("wifi=10.0.0.8")))
        var changes = 0
        val io = StandardTestDispatcher(testScheduler)
        val job = NetworkWatcher(this, onChange = { changes++ }, pollMs = 1_000, io = io, addresses = { polls.removeFirstOrNull() ?: setOf("wifi=10.0.0.8") }).start()
        runCurrent()
        repeat(7) { advanceTimeBy(1_000); runCurrent() }
        job.cancel()
        // another network, then the same one back after it was lost; the first poll, repeats and an unknown poll are nothing new
        assertEquals(2, changes)
    }
}
