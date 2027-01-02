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
        assertEquals("3p", q.limiting("gpt-oss-120b", "agy")!!.first.id)
    }

    @Test fun codexWeeklyOnlyReading() {
        val codex = QuotaInfo(fetchedAt = 1700000000000L, pools = listOf(
            pool("codex", null, "weekly" to 0.72),
        ))
        val (p, b) = codex.limiting("gpt-5.4", "codex")!!
        assertEquals("codex", p.id)
        assertEquals("weekly", b.window)
        assertEquals(0.72, b.fraction!!, 0.0)
        assertEquals("codex", codex.limiting(null, "codex")!!.first.id)
    }

    @Test fun codexFiveHourAndWeeklyPicksTightest() {
        val weeklyTighter = QuotaInfo(fetchedAt = 1700000000000L, pools = listOf(
            pool("codex", null, "5h" to 0.85, "weekly" to 0.30),
        ))
        val (p1, b1) = weeklyTighter.limiting("gpt-5.4", "codex")!!
        assertEquals("codex", p1.id)
        assertEquals("weekly", b1.window)
        assertEquals(0.30, b1.fraction!!, 0.0)

        val fiveHourTighter = QuotaInfo(fetchedAt = 1700000000000L, pools = listOf(
            pool("codex", null, "5h" to 0.18, "weekly" to 0.60),
        ))
        val (p2, b2) = fiveHourTighter.limiting("gpt-5.4", "codex")!!
        assertEquals("codex", p2.id)
        assertEquals("5h", b2.window)
        assertEquals(0.18, b2.fraction!!, 0.0)
    }

    @Test fun codexModelScopedPoolCountsOnlyWhenChosen() {
        val codex = QuotaInfo(fetchedAt = 1700000000000L, pools = listOf(
            pool("codex", null, "weekly" to 0.65),
            pool("spark", "gpt-5.3-codex-spark", "weekly" to 0.20),
            pool("other", "gpt-5.3-codex-mini", "weekly" to 0.05),
        ))
        // Chosen model matches the scoped pool and it is tighter than general; other-model pool (0.05) never counts.
        val (chosenPool, chosenBucket) = codex.limiting("gpt-5.3-codex-spark", "codex")!!
        assertEquals("spark", chosenPool.id)
        assertEquals("weekly", chosenBucket.window)
        assertEquals(0.20, chosenBucket.fraction!!, 0.0)

        // Unrelated chosen model ignores all model-scoped pools and uses the general pool.
        val (generalPool, generalBucket) = codex.limiting("gpt-5.4", "codex")!!
        assertEquals("codex", generalPool.id)
        assertEquals(0.65, generalBucket.fraction!!, 0.0)

        // General pool still wins when it is tighter than a matching scoped pool.
        val generalTighter = QuotaInfo(fetchedAt = 1700000000000L, pools = listOf(
            pool("codex", null, "weekly" to 0.12),
            pool("spark", "gpt-5.3-codex-spark", "weekly" to 0.40),
        ))
        assertEquals("codex", generalTighter.limiting("gpt-5.3-codex-spark", "codex")!!.first.id)

        // Only a scoped pool for another model -> nothing applies.
        val scopedOnly = QuotaInfo(fetchedAt = 1700000000000L, pools = listOf(
            pool("spark", "gpt-5.3-codex-spark", "weekly" to 0.20),
        ))
        assertNull(scopedOnly.limiting("gpt-5.4", "codex"))
        assertNull(QuotaInfo(fetchedAt = 1700000000000L, pools = emptyList()).limiting("gpt-5.4", "codex"))
    }

    @Test fun mostConstrainedAndNoReading() {
        assertEquals("fable", q.mostConstrained!!.id)
        assertNull(decodeProtocol<QuotaInfo>(null, "quota"))
        assertNull(decodeProtocol<QuotaInfo>(parseJson("null"), "quota"))
    }
}
