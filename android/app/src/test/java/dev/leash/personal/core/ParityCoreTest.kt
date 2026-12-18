package dev.leash.personal.core

import dev.leash.personal.ui.list.SessionGrouping
import dev.leash.personal.ui.markdown.MarkdownStreamSanitizer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ParityCoreTest {
    @Test
    fun finishedTimelineKeepsAllAssistantProseInline() {
        val store = ChatStore("s1")
        store.ingest(1, jsonObj("sessionUpdate" to "user_message_chunk", "content" to jsonObj("type" to "text", "text" to "hi")))
        store.ingest(2, jsonObj("sessionUpdate" to "agent_message_chunk", "messageId" to "m1", "content" to jsonObj("type" to "text", "text" to "First prose")))
        store.ingest(3, jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t1", "kind" to "read", "title" to "Read a.kt", "status" to "completed"))
        store.ingest(4, jsonObj("sessionUpdate" to "agent_message_chunk", "messageId" to "m2", "content" to jsonObj("type" to "text", "text" to "Final prose")))
        store.ingest(5, jsonObj("sessionUpdate" to "leash_turn_stats", "durationMs" to 2400, "costUsd" to 0.042, "usage" to jsonObj("inputTokens" to 1000, "cachedReadTokens" to 800, "outputTokens" to 200)))

        val items = store.displayItems()
        val answers = items.filterIsInstance<DisplayItem.Answer>().map { it.item.text }
        assertEquals(listOf("First prose", "Final prose"), answers)
        assertTrue(items.any { it is DisplayItem.Activity })
        assertEquals(0.042, store.latestTurnStats?.costUsd ?: 0.0, 1e-6)
        assertEquals(800.0 / 1800.0, store.latestTurnStats?.cacheHitRate ?: 0.0, 1e-6)
    }

    @Test
    fun liveTimelineLiftsThoughtsAndRefreshesChecklists() {
        val store = ChatStore("s2")
        store.running = true
        store.ingest(1, jsonObj("sessionUpdate" to "agent_thought_chunk", "messageId" to "th1", "content" to jsonObj("type" to "text", "text" to "Thinking carefully")), live = true)
        store.ingest(2, jsonObj("sessionUpdate" to "plan", "entries" to listOf(jsonObj("content" to "Step 1", "status" to "in_progress"), jsonObj("content" to "Step 2", "status" to "pending"))), live = true)
        store.ingest(3, jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t1", "kind" to "execute", "title" to "Run tests", "status" to "completed"), live = true)
        store.ingest(4, jsonObj("sessionUpdate" to "plan", "entries" to listOf(jsonObj("content" to "Step 1", "status" to "completed"), jsonObj("content" to "Step 2", "status" to "in_progress"))), live = true)

        val items = store.displayItems()
        assertTrue(items.any { it is DisplayItem.Thought })
        val checklists = items.filterIsInstance<DisplayItem.Checklist>()
        assertEquals(2, checklists.size)
        assertFalse(checklists[0].checklist.isLatest)
        assertTrue(checklists[1].checklist.isLatest)
        // Unique keys across all display items (bc5f0ec invariant)
        assertEquals(items.size, items.map { it.id }.toSet().size)
    }

    @Test
    fun subagentToolsDoNotCollideWithRootToolIndex() {
        val store = ChatStore("s3")
        store.ingest(1, jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "call-1", "title" to "Root tool", "status" to "completed"))
        store.ingest(2, jsonObj("sessionUpdate" to "subagent_update", "sessionId" to "sub-1", "title" to "Explorer"))
        store.ingest(
            3,
            jsonObj(
                "sessionUpdate" to "tool_call",
                "toolCallId" to "call-1",
                "title" to "Child tool",
                "status" to "completed",
                "_meta" to jsonObj("leash" to jsonObj("subagent" to "sub-1")),
            ),
        )
        val rootTool = store.entries.filterIsInstance<ChatEntry.Tool>().first().item
        val subTool = store.subagent("sub-1")!!.entries.filterIsInstance<ChatEntry.Tool>().first().item
        assertEquals("Root tool", rootTool.title)
        assertEquals("Child tool", subTool.title)
    }

    @Test
    fun workingSessionsPromoteAboveFolders() {
        val sessions = listOf(
            SessionSummary("a", "agy", "/repo", "Needs Approval", 100L, running = true, pendingCount = 1),
            SessionSummary("b", "claude", "/repo", "Active Work", 90L, running = true, pendingCount = 0),
            SessionSummary("c", "codex", "/repo", "Idle Chat", 80L, running = false, pendingCount = 0),
        )
        assertEquals(listOf("a"), SessionGrouping.needsYou(sessions).map { it.id })
        assertEquals(listOf("b"), SessionGrouping.working(sessions).map { it.id })
        assertEquals(listOf("c"), SessionGrouping.groups(sessions).flatMap { it.items }.map { it.id })
    }

    @Test
    fun usageReportAndQuotaForecastBuildRunway() {
        val now = 1_700_000_000_000L
        val reportJson = jsonObj(
            "period" to "7d",
            "granularity" to "day",
            "timezone" to "Asia/Shanghai",
            "generatedAt" to now.toDouble(),
            "totals" to jsonObj("turns" to 12, "costUsd" to 14.5, "inputTokens" to 10000, "cachedReadTokens" to 40000, "outputTokens" to 5000, "totalTokens" to 55000),
            "byAgent" to listOf(jsonObj("agent" to "claude", "label" to "Claude Code", "costUsd" to 14.5, "turns" to 12, "totalTokens" to 55000)),
            "quotaWindows" to listOf(
                jsonObj(
                    "key" to "claude:claude:5h",
                    "agent" to "claude",
                    "agentLabel" to "Claude Code",
                    "poolId" to "claude",
                    "poolLabel" to "Claude",
                    "window" to "5h",
                    "hasLiveQuota" to true,
                    "remainingFraction" to 0.40,
                    "resetMs" to (now + 2 * 3600 * 1000L).toDouble(),
                    "windowSpendUsd" to 12.0,
                    "windowTokens" to 50000,
                    "windowTurns" to 10,
                    "estimatedCapUsd" to 20.0,
                    "baselineCapUsd" to 20.0,
                )
            ),
        )
        val report = UsageReport.parse(reportJson)
        assertNotNull(report)
        assertEquals(0.8, report!!.totals.cacheHitRate!!, 1e-6)

        val (harnesses, summary) = QuotaForecastEngine.build(
            report = report,
            quotas = emptyMap(),
            agents = listOf(AgentInfo("claude", "Claude Code", "ready")),
            drafts = emptyMap(),
            selectedAgent = null,
            nowMs = now,
        )
        assertEquals(1, harnesses.size)
        assertTrue(summary.hasFiveHour)
        assertEquals(8.0, summary.fiveHourRemainingUsd, 0.5)
        val win = harnesses[0].pools[0].fiveHour!!
        assertEquals(QuotaForecastOutcome.Surviving::class, win.outcome::class)
    }

    @Test
    fun liveQuotaUsesBridgeBaselineAndSummaryFlag() {
        val now = 1_800_000_000_000L
        val reset = java.time.Instant.ofEpochMilli(now + 4 * 86_400_000L).toString()
        val quota = QuotaInfo.parse(parseJson("""
          {"pools":[
            {"id":"claude","label":"Claude","countsInSummary":true,"buckets":[
              {"id":"weekly_all","window":"weekly","remainingFraction":0.5,"resetTime":"$reset","baselineCapUsd":150},
              {"id":"x","window":"other","remainingFraction":0.9}]},
            {"id":"claude-fable","label":"Claude · Fable","model":"Fable","countsInSummary":false,"buckets":[
              {"id":"weekly:Fable","window":"weekly","remainingFraction":0.2,"resetTime":"$reset","baselineCapUsd":150}]}
          ]}"""))!!
        assertEquals(150.0, quota.pools[0].buckets[0].baselineCapUsd!!, 1e-9)
        assertFalse(quota.pools[1].countsInSummary)

        // No usage report yet: the bridge-priced baseline on each bucket is the cap.
        val (harnesses, summary) = QuotaForecastEngine.build(
            report = null,
            quotas = mapOf("claude" to quota),
            agents = emptyList(),
            drafts = emptyMap(),
            selectedAgent = null,
            nowMs = now,
        )
        val h = harnesses.single()
        assertEquals("claude", h.label)
        assertEquals(2, h.pools.size)
        assertEquals("the unpriced 'other' bucket is not forecast", 1, h.pools[0].windows.size)
        val wk = h.pools[0].weekly!!
        assertEquals(150.0, wk.capUsd, 1e-6)
        assertEquals(QuotaCapSource.Baseline, wk.capSource)
        assertFalse(h.pools[1].countsInSummary)
        assertEquals(150.0, summary.weeklyCapUsd, 1e-6)
        assertEquals(75.0, summary.weeklyRemainingUsd, 1e-6)
    }

    @Test
    fun streamSanitizerClosesDanglingMarkersAndEmptyFence() {
        assertEquals("hello **world**", MarkdownStreamSanitizer.sanitizeInline("hello **world"))
        assertEquals("run `git status`", MarkdownStreamSanitizer.sanitizeInline("run `git status"))
        assertEquals("intro", MarkdownStreamSanitizer.sanitizeDocument("intro\n```kotlin"))
        assertEquals("intro\n```kotlin\nval x = 1", MarkdownStreamSanitizer.sanitizeDocument("intro\n```kotlin\nval x = 1"))
    }
}
