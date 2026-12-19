package dev.leash.personal.core

import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.protocol.decodeProtocol
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class QuotaTest {
    private fun pool(id: String, model: String? = null, vararg b: Pair<String, Double>) =
        QuotaPool(id = id, label = id, model = model, countsInSummary = true, buckets = b.map { (w, f) -> QuotaBucket(id = id + w, window = w, remainingFraction = f) })

    private val q = QuotaInfo(planTier = "max", fetchedAt = 1700000000000L, pools = listOf(
        pool("gemini", null, "5h" to 0.8).let { it.copy(buckets = listOf(it.buckets[0].copy(resetMs = 1795410000000L))) },
        pool("3p", null, "5h" to 0.5, "weekly" to 0.2),
        pool("fable", "Fable", "weekly" to 0.1),
    ))

    @Test fun readsPoolsBucketsAndTimes() {
        assertEquals(1700000000000L, q.fetchedAtMs)
        assertEquals(1795410000000L, q.pools[0].buckets[0].resetAtMs)
        assertEquals(0.8, q.pools[0].fiveHour!!.fraction!!, 0.0)
        assertEquals("weekly", q.pools[1].weekly!!.window)
        assertEquals(0.2, q.pools[1].minFraction!!, 0.0)
    }

    @Test fun poolForModelFollowsTheProviders() {
        assertEquals("3p", q.poolForModel("claude-opus")!!.id)
        assertEquals("gemini", q.poolForModel("gemini-4-carbon")!!.id)
    }

    @Test fun limitingPicksTheTightestBucket() {
        val (pool, bucket) = q.limiting("claude-fable-5", "claude")!!
        assertEquals("fable", pool.id)
        assertEquals("fableweekly", bucket.id)
        val (p2, b2) = q.limiting("claude-opus", "claude")!!
        assertEquals("3p", p2.id)
        assertEquals("3pweekly", b2.id)
        assertEquals("gemini", q.limiting("gemini-4", "agy")!!.first.id)
    }

    @Test fun mostConstrainedAndNoReading() {
        assertEquals("fable", q.mostConstrained!!.id)
        assertNull(decodeProtocol<QuotaInfo>(null, "quota"))
        assertNull(decodeProtocol<QuotaInfo>(parseJson("null"), "quota"))
    }
}
