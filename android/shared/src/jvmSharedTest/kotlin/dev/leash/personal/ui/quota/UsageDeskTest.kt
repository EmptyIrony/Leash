package dev.leash.personal.ui.quota

import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.protocol.UsageBucket
import dev.leash.personal.core.protocol.UsageTotals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UsageDeskTest {
    private fun totals(reported: Double = 0.0, estimated: Double = 0.0, external: Double = 0.0, turns: Long = 4, tokens: Long = 1000) = UsageTotals(
        turns = turns, costUsd = reported + estimated, reportedCostUsd = reported, estimatedCostUsd = estimated, externalCostUsd = external,
        externalTokens = 0, externalTurns = 0, inputTokens = 0, cachedReadTokens = 0, cachedWriteTokens = 0, outputTokens = 0,
        thoughtTokens = 0, totalTokens = tokens, unpricedModels = emptyList(),
    )

    private fun bucket(cost: Double, tokens: Long = 0, byAgent: Map<String, Double> = emptyMap()) = UsageBucket(
        key = "k", label = "l", startMs = 0, endMs = 0, costUsd = cost, inputTokens = 0, cachedReadTokens = 0, cachedWriteTokens = 0,
        outputTokens = 0, thoughtTokens = 0, totalTokens = tokens, turns = 0, byAgent = HashMap(byAgent),
    )

    private fun b(id: String, window: String) = QuotaBucket(id = id, window = window, remainingFraction = 0.5)

    @Test fun costLineFollowsTheMac() {
        assertEquals(UsageCostLine.ExternalCli, totals(reported = 1.0, estimated = 1.0, external = 0.5).costLine)
        assertEquals(UsageCostLine.ExactAndEstimated, totals(reported = 1.0, estimated = 2.0).costLine)
        assertEquals(UsageCostLine.SdkExact, totals(reported = 1.0).costLine)
        assertEquals(UsageCostLine.ApiEquivalent, totals(estimated = 3.0).costLine)
        assertEquals(UsageCostLine.ApiEquivalent, totals().costLine)
    }

    @Test fun averagePerTurnIsZeroWithoutTurns() {
        assertEquals(250L, UsageDesk.averagePerTurn(totals(turns = 4, tokens = 1000)))
        assertEquals(0L, UsageDesk.averagePerTurn(totals(turns = 0, tokens = 1000)))
    }

    @Test fun chartMaxHasAFloorPerMetric() {
        assertEquals(0.001, UsageDesk.chartMax(emptyList(), UsageChartMetric.Cost), 0.0)
        assertEquals(100.0, UsageDesk.chartMax(listOf(bucket(0.0, 20)), UsageChartMetric.Tokens), 0.0)
        assertEquals(4.5, UsageDesk.chartMax(listOf(bucket(1.0), bucket(4.5)), UsageChartMetric.Cost), 0.0)
        assertEquals(900.0, UsageDesk.chartMax(listOf(bucket(1.0, 900), bucket(4.5, 300)), UsageChartMetric.Tokens), 0.0)
    }

    @Test fun axisLabelsEveryStrideAndBothEnds() {
        assertTrue((0 until 7).all { UsageDesk.showsAxisLabel(it, 7) })
        val shown = (0 until 30).filter { UsageDesk.showsAxisLabel(it, 30) }
        assertEquals(listOf(0, 4, 8, 12, 16, 20, 24, 28, 29), shown)
        assertFalse(UsageDesk.showsAxisLabel(5, 24))
        assertTrue(UsageDesk.showsAxisLabel(23, 24))
    }

    @Test fun agentsStackInTheWorkspaceOrderThenAlphabetically() {
        val bar = bucket(3.0, byAgent = mapOf("zed" to 1.0, "claude" to 1.0, "agy" to 1.0, "codex" to 0.0, "amp" to 0.5))
        assertEquals(listOf("claude", "agy", "amp", "zed"), UsageDesk.orderedAgents(bar, listOf("claude", "agy", "codex")))
    }

    @Test fun primaryWindowsAreTheFirstTwoCanonicalOnes() {
        assertEquals(listOf("5h", "weekly"), UsageDesk.primaryWindows(listOf("agy"), emptyMap()))
        val quotas = mapOf(
            "agy" to QuotaInfo(fetchedAt = 0, pools = listOf(QuotaPool(id = "g", label = "G", countsInSummary = true, buckets = listOf(b("1", "weekly"), b("2", "monthly"))))),
            "claude" to QuotaInfo(fetchedAt = 0, pools = listOf(QuotaPool(id = "c", label = "C", countsInSummary = true, buckets = listOf(b("3", "custom"), b("4", "5h"))))),
        )
        assertEquals(listOf("5h", "weekly"), UsageDesk.primaryWindows(listOf("agy", "claude"), quotas))
        assertEquals(listOf("weekly", "monthly"), UsageDesk.primaryWindows(listOf("agy"), quotas))
        assertEquals(listOf("5h", "custom"), UsageDesk.primaryWindows(listOf("claude"), quotas))
    }

    @Test fun extraBucketsAreTheOnesNoColumnShows() {
        val pool = QuotaPool(id = "p", label = "P", countsInSummary = true, buckets = listOf(b("a", "5h"), b("b", "weekly"), b("c", "5h"), b("d", "monthly")))
        assertEquals(listOf("c", "d"), UsageDesk.extraBuckets(pool, listOf("5h", "weekly")).map { it.id })
    }

    @Test fun quotaSheetFallsBackToAntigravity() {
        assertEquals(listOf("agy"), UsageDesk.quotaAgents(emptyList()))
        assertEquals(listOf("claude"), UsageDesk.quotaAgents(listOf("claude")))
    }
}
