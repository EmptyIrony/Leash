package dev.leash.personal.ui.quota

import dev.leash.personal.core.protocol.UsageAgentRow
import dev.leash.personal.core.protocol.UsageBucket
import dev.leash.personal.core.protocol.UsageGranularity
import dev.leash.personal.core.protocol.UsageModelRow
import dev.leash.personal.core.protocol.UsageCostSource
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsagePricingStatus
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.core.protocol.UsageTotals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class UsageLayoutTest {
    private fun bucket(byAgent: Map<String, Double> = emptyMap()) = UsageBucket(
        key = "k", label = "l", startMs = 0, endMs = 0, costUsd = byAgent.values.sum(), inputTokens = 0, cachedReadTokens = 0,
        cachedWriteTokens = 0, outputTokens = 0, thoughtTokens = 0, totalTokens = 0, turns = 0, byAgent = HashMap(byAgent),
    )

    private fun totals(turns: Long = 1, reported: Double = 0.0, estimated: Double = 0.0, externalTurns: Long = 0) = UsageTotals(
        turns = turns, costUsd = reported + estimated, reportedCostUsd = reported, estimatedCostUsd = estimated, externalCostUsd = 0.0,
        externalTokens = 0, externalTurns = externalTurns, inputTokens = 0, cachedReadTokens = 0, cachedWriteTokens = 0,
        outputTokens = 0, thoughtTokens = 0, totalTokens = 0, unpricedModels = emptyList(),
    )

    private fun agent(id: String, cost: Double, turns: Long = 1, tokens: Long = 0) = UsageAgentRow(
        agent = id, label = id, costUsd = cost, reportedCostUsd = 0.0, estimatedCostUsd = cost, externalCostUsd = 0.0,
        externalTokens = 0, externalTurns = 0, turns = turns, inputTokens = 0, cachedReadTokens = 0, cachedWriteTokens = 0,
        outputTokens = 0, thoughtTokens = 0, totalTokens = tokens,
    )

    private fun model(name: String, cost: Double) = UsageModelRow(
        model = name, agent = "claude", costUsd = cost, costSource = UsageCostSource.Estimated, turns = 1, externalTurns = 0,
        inputTokens = 0, cachedReadTokens = 0, cachedWriteTokens = 0, outputTokens = 0, thoughtTokens = 0, totalTokens = 0,
    )

    private fun report(agents: List<UsageAgentRow>, models: List<UsageModelRow> = emptyList()) = UsageReport(
        period = UsagePeriod.Days7, fromMs = 0, toMs = 0, timezone = "UTC", granularity = UsageGranularity.Day, generatedAt = 0,
        totals = totals(), buckets = emptyList(), byAgent = agents, byModel = models, quotaWindows = emptyList(),
        pricing = UsagePricingStatus(cachedModels = 0),
    )

    @Test fun ticksLabelEveryShortColumnAndAboutFiveOfALongChart() {
        assertEquals(emptyList<Int>(), usageChartTicks(0))
        assertEquals(listOf(0, 1, 2, 3, 4), usageChartTicks(5))
        assertEquals(listOf(0, 1, 2, 3, 4, 5), usageChartTicks(6))
        assertEquals(listOf(0, 5, 10, 15, 20, 23), usageChartTicks(24))
        assertEquals(listOf(0, 7, 14, 21, 28, 29), usageChartTicks(30))
    }

    @Test fun theColumnUnderAFingerIsClampedToTheChart() {
        assertEquals(-1, usageChartColumn(10f, 100f, 0))
        assertEquals(0, usageChartColumn(-5f, 100f, 7))
        assertEquals(3, usageChartColumn(50f, 100f, 7))
        assertEquals(6, usageChartColumn(140f, 100f, 7))
    }

    @Test fun agentsStackInTheReportsOrderElseAsTheBucketsNameThem() {
        assertEquals(listOf("codex", "claude"), usageChartAgents(listOf("codex", "claude"), listOf(bucket(mapOf("agy" to 1.0)))))
        assertEquals(listOf("claude", "agy"), usageChartAgents(emptyList(), listOf(bucket(mapOf("claude" to 1.0)), bucket(mapOf("agy" to 1.0, "claude" to 2.0)))))
        assertEquals(listOf("agy"), usageChartAgents(emptyList(), listOf(bucket())))
    }

    @Test fun provenanceByWhereTheCostCameFrom() {
        assertEquals(UsageProvenance.ExternalCli, totals(reported = 1.0, estimated = 1.0, externalTurns = 2).provenance)
        assertEquals(UsageProvenance.ExactAndEstimated, totals(reported = 1.0, estimated = 0.5).provenance)
        assertEquals(UsageProvenance.ApiEquivalent, totals(reported = 0.0, estimated = 3.0).provenance)
        assertEquals(UsageProvenance.ApiEquivalent, totals(reported = 2.0, estimated = 0.0005).provenance)
    }

    @Test fun theDebriefOpensOnTodayOrTheWeek() {
        assertEquals(UsagePeriod.Today, UsagePeriod.Today.debriefPeriod)
        assertEquals(UsagePeriod.Days7, UsagePeriod.Days30.debriefPeriod)
        assertEquals(UsagePeriod.Days7, UsagePeriod.All.debriefPeriod)
    }

    @Test fun debriefMvpShareMixAndTopModel() {
        val r = report(
            listOf(agent("agy", 1.0), agent("claude", 3.0), agent("idle", 0.0, turns = 0), agent("codex", 0.0, tokens = 500), agent("a", 0.1), agent("b", 0.2)),
            listOf(model("opus", 2.5), model("sonnet", 0.5)),
        )
        assertEquals("claude", OrbitDebrief.mvp(r)?.agent)
        assertNull(OrbitDebrief.mvp(null))
        assertEquals(75, OrbitDebrief.sharePercent(3.0, 4.0))
        assertEquals(100, OrbitDebrief.sharePercent(3.0, 0.0))
        assertEquals(listOf("agy", "claude", "codex", "a"), OrbitDebrief.mix(r).map { it.agent })
        assertEquals(500.0, OrbitDebrief.mixWeight(agent("codex", 0.0, tokens = 500)), 0.0)
        assertEquals(1.5, OrbitDebrief.mixWeight(agent("x", 1.5, tokens = 500)), 0.0)
        assertEquals("opus", OrbitDebrief.topModel(r))
        assertNull(OrbitDebrief.topModel(report(emptyList())))
    }

    @Test fun debriefMissionCodeAndDateWindow() {
        val today = CivilDate(2026, 12, 19)
        assertEquals("ORB-261219·D1", OrbitDebrief.missionCode(UsagePeriod.Today, today))
        assertEquals("ORB-260105·7D", OrbitDebrief.missionCode(UsagePeriod.Days7, CivilDate(2026, 1, 5)))
        assertEquals("DEC 19, 2026 · 24H", OrbitDebrief.dateWindow(UsagePeriod.Today, today, CivilDate(2026, 12, 13)))
        assertEquals("DEC 13 – DEC 19, 2026 · 7D", OrbitDebrief.dateWindow(UsagePeriod.Days7, today, CivilDate(2026, 12, 13)))
        assertEquals("DEC 29 – JAN 4, 2027 · 7D", OrbitDebrief.dateWindow(UsagePeriod.Days7, CivilDate(2027, 1, 4), CivilDate(2026, 12, 29)))
    }
}
