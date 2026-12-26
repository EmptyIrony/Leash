package dev.leash.personal.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The running turn's speed must come from text that arrives as it is written (ios UsageReportTests). */
class LiveSpeedTest {
    private val t0 = 1_800_000_000_000L
    private fun store() = ChatStore("s-live-speed").also { it.turnStartedAtMs = t0; it.running = true }

    /** Text of [bytes] in [n] chunks spread over [ms] from [from] after the turn's start; reads the speed at 4 Hz as the HUD does. */
    private fun ChatStore.stream(from: Long, ms: Long, n: Int, bytes: Int): List<Double> {
        val seen = mutableListOf<Double>()
        var read = from
        for (i in 0 until n) {
            val at = from + ms * i / (n - 1)
            while (read < at) { liveTokensPerSecond(t0 + read)?.let { seen += it }; read += 250 }
            recordLiveChunk(jsonObj("type" to "text", "text" to "a".repeat(bytes / n)), t0 + at)
        }
        return seen
    }

    @Test fun aSmoothStreamShowsItsSpeed() {
        val s = store()
        val seen = s.stream(1_000, 10_000, 200, 4_000)
        assertTrue(seen.isNotEmpty())
        assertEquals(100.0, seen.last(), 6.0)
        val snap = s.liveTelemetrySnapshot(t0 + 11_100)
        assertTrue(snap.peakTps!! < 130.0)
        assertEquals(1.0, snap.ttftSeconds!!, 1e-9)
    }

    @Test fun aReplyDeliveredInOneBurstShowsNoSpeedAndNoPeak() {
        for (chunks in listOf(60, 3)) {
            val s = store()
            s.stream(21_000, 560, chunks, 6_000)
            for (ms in listOf(21_600L, 21_900L, 22_500L)) assertNull(s.liveTokensPerSecond(t0 + ms))
            val snap = s.liveTelemetrySnapshot(t0 + 22_500)
            assertNull(snap.displayTps)
            assertNull(snap.peakTps)
            assertNull(snap.ttftSeconds)
            assertEquals(1_500, snap.outputTokens)
        }
    }

    @Test fun textThatStreamsOnAfterAHeldBackLotIsMeasuredAlone() {
        val s = store()
        s.stream(5_000, 10, 20, 4_000)
        val seen = s.stream(5_100, 5_000, 100, 2_000)
        assertNotNull(seen.lastOrNull())
        assertEquals(100.0, seen.last(), 6.0)
        assertTrue(s.liveTelemetrySnapshot(t0 + 10_200).peakTps!! < 200.0)
    }
}
