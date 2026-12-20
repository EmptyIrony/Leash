package dev.leash.personal.core

import dev.leash.personal.core.protocol.QuotaCapSource
import dev.leash.personal.core.protocol.UsageGranularity
import dev.leash.personal.core.protocol.UsagePeriod
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DemoUsageTest {
    private val now = 1_797_300_000_000L

    @Test fun totalsAddUpTheAgentsAndTheBars() {
        val r = DemoUsage.report(UsagePeriod.Days7, null, now, emptyMap())
        assertEquals(UsageGranularity.Day, r.granularity)
        assertEquals(7, r.buckets.size)
        assertEquals(r.byAgent.sumOf { it.costUsd }, r.totals.costUsd, 0.011)
        assertEquals(r.buckets.sumOf { it.costUsd }, r.totals.costUsd, 0.05)
        assertEquals(listOf("gpt-oss-120b"), r.totals.unpricedModels)
        assertTrue(r.totals.externalCostUsd > 0.0)
        assertTrue(r.previous!!.costUsd > 0.0)
    }

    @Test fun todayIsHourly() {
        val r = DemoUsage.report(UsagePeriod.Today, null, now, emptyMap())
        assertEquals(UsageGranularity.Hour, r.granularity)
        assertEquals(24, r.buckets.size)
        assertNull(DemoUsage.report(UsagePeriod.All, null, now, emptyMap()).previous)
    }

    @Test fun oneAgentOnly() {
        val r = DemoUsage.report(UsagePeriod.Days30, "claude", now, emptyMap())
        assertEquals(listOf("claude"), r.byAgent.map { it.agent })
        assertTrue(r.byModel.all { it.agent == "claude" })
        assertTrue(r.quotaWindows.all { it.agent == "claude" })
        assertTrue(r.buckets.all { it.byAgent.keys.all { k -> k == "claude" } })
    }

    @Test fun aBudgetMakesTheWindowCustom() {
        val r = DemoUsage.report(UsagePeriod.Days7, null, now, mapOf("agy:gemini:5h" to 42.0))
        val w = r.quotaWindows.first { it.key == "agy:gemini:5h" }
        assertEquals(QuotaCapSource.Custom, w.capSource)
        assertEquals(42.0, w.customCapUsd!!, 0.0)
        assertTrue(r.quotaWindows.any { !it.hasLiveQuota && it.agent == "codex" })
    }
}
