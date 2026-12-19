package dev.leash.personal.ui

import dev.leash.personal.core.AgentInfo
import dev.leash.personal.ui.list.RelativeAge
import org.junit.Assert.assertEquals
import org.junit.Test

class IgnitionNodesTest {
    @Test fun knownAgentsFirstAtMostFour() {
        val agents = listOf(AgentInfo("zeta", "  Zeta Coder  ", "down"), AgentInfo("codex", "Codex", "ready"), AgentInfo("alpha", "Alpha", "ready"),
            AgentInfo("agy", "Antigravity", "starting"), AgentInfo("claude", "Claude", "ready"))
        val nodes = IgnitionNodes.resolve(agents)
        assertEquals(listOf("agy", "claude", "codex", "alpha"), nodes.map { it.id })
        assertEquals(listOf("AGY", "CLAUDE", "CODEX", "ALPHA"), nodes.map { it.callsign })
        assertEquals(listOf(false, true, true, true), nodes.map { it.isReady })
        assertEquals("ZETA COD", IgnitionNodes.callsign("zeta", "  Zeta Coder  "))
    }

    @Test fun noAgentsShowsTheThreeLit() {
        assertEquals(listOf("agy", "claude", "codex"), IgnitionNodes.resolve(emptyList()).map { it.id })
        assertEquals(true, IgnitionNodes.resolve(emptyList()).all { it.isReady })
    }

    @Test fun relativeAgeBuckets() {
        val now = 1_000_000_000_000L
        val min = 60_000L
        assertEquals(RelativeAge.Now, RelativeAge.of(now + 5 * min, now))
        assertEquals(RelativeAge.Now, RelativeAge.of(now - 30_000, now))
        assertEquals(RelativeAge.Minutes(5), RelativeAge.of(now - 5 * min, now))
        assertEquals(RelativeAge.Hours(2), RelativeAge.of(now - 125 * min, now))
        assertEquals(RelativeAge.Yesterday, RelativeAge.of(now - 30 * 60 * min, now))
        assertEquals(RelativeAge.Days(3), RelativeAge.of(now - 3 * 24 * 60 * min, now))
        assertEquals(RelativeAge.Weeks(2), RelativeAge.of(now - 15 * 24 * 60 * min, now))
        assertEquals(RelativeAge.Months(2), RelativeAge.of(now - 65 * 24 * 60 * min, now))
        assertEquals(RelativeAge.Years(1), RelativeAge.of(now - 400 * 24 * 60 * min, now))
    }
}
