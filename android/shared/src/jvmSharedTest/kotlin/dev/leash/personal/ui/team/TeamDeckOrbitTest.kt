package dev.leash.personal.ui.team

import dev.leash.personal.core.team.TeamApproval
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamNext
import dev.leash.personal.core.team.TeamPresence
import dev.leash.personal.core.team.TeamThread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TeamDeckOrbitTest {
    private val now = 10L * 3_600_000
    private val members = listOf(TeamMember("claude", "Claude Code"), TeamMember("agy", "Antigravity"), TeamMember("codex", "Codex"))
    private fun t(id: String, holder: String? = "claude", held: Long = now - 60_000, mod: (TeamThread) -> TeamThread = { it }): TeamThread =
        mod(TeamThread(id = id, title = id, holder = holder, heldSinceMs = held, participants = listOfNotNull(holder)))

    @Test fun theDeckPutsUrgentThenRunningThenHandingOffThenNewest() {
        val calm = t("calm", held = now - 1_000)
        val older = t("older", held = now - 5_000)
        val running = t("running", held = now - 9_000, mod = { it.copy(running = true) })
        val handing = t("handing", held = now - 9_500, mod = { it.copy(handoff = TeamHandoff.Writing("agy", "")) })
        val stalled = t("stalled", held = now - 50 * 60_000)
        val looping = t("looping", held = now - 2_000, mod = { it.copy(round = 3) })
        val done = t("done", mod = { it.copy(merged = true) })
        val board = TeamBoard(members = members, threads = listOf(calm, older, running, handing, stalled, looping, done))
        assertEquals(listOf("looping", "stalled", "running", "handing", "calm", "older"), teamDeckThreads(board, null, now).map { it.id })
    }

    @Test fun theDeckFilterKeepsWhatAnAgentHoldsOrWorkedOn() {
        val a = t("a", holder = "claude")
        val b = t("b", holder = "agy", mod = { it.copy(participants = listOf("claude", "agy")) })
        val c = t("c", holder = "codex")
        val board = TeamBoard(members = members, threads = listOf(a, b, c))
        assertEquals(setOf("a", "b"), teamDeckThreads(board, "claude", now).map { it.id }.toSet())
        assertEquals(listOf("c"), teamDeckThreads(board, "codex", now).map { it.id })
    }

    @Test fun theAdaptiveGridFitsMinimumWideColumns() {
        assertEquals(TeamGridColumns(1, 300f), teamAdaptiveColumns(300f, 340f, 14f))
        assertEquals(2, teamAdaptiveColumns(700f, 340f, 14f).count)
        assertEquals(343f, teamAdaptiveColumns(700f, 340f, 14f).width, 0.01f)
        assertEquals(TeamGridColumns(1, 540f), teamAdaptiveColumns(600f, 340f, 14f, 540f))
        assertEquals(3, teamAdaptiveColumns(1100f, 340f, 14f, 540f).count)
    }

    @Test fun theHandOverMenuFollowsTheThreadsState() {
        val borrowed = t("x", holder = "agy", mod = { it.copy(borrowedFrom = "claude", sessions = mapOf("agy" to "s1")) })
        val board = TeamBoard(members = members, threads = listOf(borrowed))
        val menu = teamHandOverMenu(borrowed, board, isSample = false)
        assertFalse(menu.canStop)
        assertEquals("claude", menu.handBackTo)
        assertEquals("agy", menu.continueFresh)
        assertEquals(listOf("claude", "codex"), menu.targets.map { it.id })
        assertTrue(menu.targetsEnabled)
        assertEquals("agy" to "s1", menu.standalone)

        val writing = borrowed.copy(handoff = TeamHandoff.Writing("claude", "q"))
        val busy = teamHandOverMenu(writing, board, isSample = false)
        assertTrue(busy.canStop)
        assertNull(busy.handBackTo)
        assertNull(busy.continueFresh)
        assertFalse(busy.targetsEnabled)

        val noSession = t("y", holder = "codex")
        assertNull(teamHandOverMenu(noSession, board, isSample = false).continueFresh)
        assertEquals("codex", teamHandOverMenu(noSession, board, isSample = true).continueFresh)
    }

    @Test fun handOverOptionsMarkTheUsualAgentAndPresence() {
        val th = t("x", holder = "claude", mod = { it.copy(usual = "agy") })
        val board = TeamBoard(members = members, states = mapOf("agy" to TeamPresence.Working), threads = listOf(th))
        val options = teamHandOverOptions(th, board)
        assertEquals(listOf("agy", "codex"), options.map { it.member.id })
        assertEquals(listOf(true, false), options.map { it.usual })
        assertEquals(listOf(TeamPresence.Working, TeamPresence.Offline), options.map { it.presence })
    }

    @Test fun orbitLinksPrioritiseAndDedupe() {
        val writing = t("w", holder = "agy", mod = { it.copy(from = "claude", handoff = TeamHandoff.Writing("claude", "q")) })
        val approval = t("a", holder = "claude", mod = { it.copy(approval = TeamApproval("claude", "codex", "", "", TeamApproval.Reason.Limit)) })
        val next = t("n", holder = "codex", mod = { it.copy(ref = "#4", next = TeamNext.HandOver("agy"), from = "agy", round = 2) })
        val dupe = t("d", holder = "agy", mod = { it.copy(from = "claude") })
        val board = TeamBoard(members = members, threads = listOf(writing, approval, next, dupe))

        val links = teamOrbitLinks(board, focused = null, preview = OrbitPreview("claude", "codex"))
        assertEquals(
            listOf("preview:claude>codex", "handoff:claude>agy", "relay:claude>agy", "approval:claude>codex", "next:codex>agy", "relay:agy>codex"),
            links.map { it.id },
        )
        assertEquals(OrbitLinkLabel.HandOver, links[0].label)
        assertEquals(OrbitLinkLabel.Ref("#4"), links.first { it.id.startsWith("next") }.label)
        assertTrue(links.first { it.id.startsWith("approval") }.emphasized)
        assertNull(links.first { it.id == "relay:agy>codex" }.label)

        val focused = teamOrbitLinks(board, focused = next, preview = null)
        assertEquals(OrbitLinkLabel.Round(2), focused.first { it.id == "relay:agy>codex" }.label)
        assertTrue(focused.first { it.id == "relay:agy>codex" }.emphasized)
        assertFalse(focused.first { it.id.startsWith("approval") }.emphasized)
    }

    @Test fun aNoteToItselfFallsThroughToTheApproval() {
        val self = t("s", holder = "claude", mod = {
            it.copy(handoff = TeamHandoff.Writing("claude", ""), approval = TeamApproval("claude", "agy", "", "", TeamApproval.Reason.Limit))
        })
        val links = teamOrbitLinks(TeamBoard(members = members, threads = listOf(self)), null, null)
        assertEquals(listOf("approval:claude>agy"), links.map { it.id })
    }

    @Test fun theOrbitAnimatesOnlyForLiveLinks() {
        val relay = OrbitLink("r", "a", "b", OrbitLinkStyle.ActiveRelay, null, emphasized = false)
        val hop = relay.copy(style = OrbitLinkStyle.NextHop)
        assertFalse(teamOrbitAnimates(listOf(relay), previewing = false, reduceMotion = false))
        assertTrue(teamOrbitAnimates(listOf(relay), previewing = true, reduceMotion = false))
        assertTrue(teamOrbitAnimates(listOf(hop), previewing = false, reduceMotion = false))
        assertTrue(teamOrbitAnimates(listOf(relay.copy(emphasized = true)), previewing = false, reduceMotion = false))
        assertFalse(teamOrbitAnimates(listOf(hop), previewing = true, reduceMotion = true))
        assertFalse(teamOrbitAnimates(emptyList(), previewing = true, reduceMotion = false))
    }

    @Test fun dropsSkipTheHolderAndNotesInWriting() {
        val th = t("x", holder = "claude")
        val board = TeamBoard(members = members, threads = listOf(th, t("w", mod = { it.copy(handoff = TeamHandoff.Writing("agy", "")) })))
        assertTrue(teamOrbitDropAllowed(board, "x", "agy"))
        assertFalse(teamOrbitDropAllowed(board, "x", "claude"))
        assertFalse(teamOrbitDropAllowed(board, "w", "codex"))
        assertFalse(teamOrbitDropAllowed(board, "missing", "codex"))
    }

    @Test fun theGlowAndIncomingFollowFilterPreviewAndFocus() {
        val running = t("r", holder = "codex", mod = { it.copy(running = true) })
        val focused = t("f", holder = "agy", mod = { it.copy(next = TeamNext.HandOver("claude")) })
        val board = TeamBoard(members = members, threads = listOf(running, focused))
        assertEquals("claude", teamOrbitGlowAgent(board, "claude", OrbitPreview("a", "codex"), focused))
        assertEquals("codex", teamOrbitGlowAgent(board, null, OrbitPreview("a", "codex"), focused))
        assertEquals("agy", teamOrbitGlowAgent(board, null, null, focused))
        assertEquals("codex", teamOrbitGlowAgent(board, null, null, null))
        assertTrue(teamOrbitIncoming("claude", focused, null))
        assertFalse(teamOrbitIncoming("codex", focused, null))
        assertTrue(teamOrbitIncoming("codex", null, OrbitPreview("agy", "codex")))
    }

    @Test fun nodesShareTheWidthAndArcsLiftByDistance() {
        val centers = TeamOrbitGeometry.anchors(328f, 3)
        assertEquals(listOf(50f, 164f, 278f), centers.map { it.x })
        assertTrue(centers.all { it.y == TeamOrbitGeometry.ANCHOR_Y })
        assertEquals(2, TeamOrbitGeometry.rail(centers).size)
        assertEquals(emptyList<OrbitPoint>(), TeamOrbitGeometry.anchors(300f, 0))

        val near = OrbitLink("n", "claude", "agy", OrbitLinkStyle.NextHop, null, emphasized = true)
        val far = OrbitLink("f", "claude", "codex", OrbitLinkStyle.ActiveRelay, null, emphasized = false)
        val odd = OrbitLink("o", "agy", "codex", OrbitLinkStyle.Approval, null, emphasized = false)
        val stray = OrbitLink("s", "claude", "nobody", OrbitLinkStyle.NextHop, null, emphasized = false)
        val arcs = TeamOrbitGeometry.arcs(members.map { it.id }, listOf(near, odd, far, stray), centers)
        assertEquals(listOf("n", "o", "f"), arcs.map { it.link.id })
        assertEquals(10f, arcs[0].curve.ctrl.y)
        assertEquals(15f, arcs[1].curve.ctrl.y)
        assertEquals(4f, arcs[2].curve.ctrl.y)
        assertEquals(107f, arcs[0].apex.x, 0.001f)
        assertEquals(18f, arcs[0].apex.y, 0.001f)
        assertEquals(0.95f, arcs[0].baseAlpha)
        assertEquals(0.75f, arcs[1].baseAlpha)
        assertEquals(0.45f, arcs[2].baseAlpha)
        assertEquals(2.4f, arcs[0].lineWidth)
        // the arrowhead trails behind its tip, towards the start
        assertTrue(arcs[0].headA.x < arcs[0].headTip.x && arcs[0].headB.x < arcs[0].headTip.x)
        assertTrue(TeamOrbitGeometry.hasParticle(arcs[0]))
        assertTrue(TeamOrbitGeometry.hasParticle(arcs[1]))
        assertFalse(TeamOrbitGeometry.hasParticle(arcs[2]))
    }

    @Test fun quadPointsAndParticlesStayOnTheCurve() {
        val q = OrbitQuad(OrbitPoint(0f, 26f), OrbitPoint(50f, 10f), OrbitPoint(100f, 26f))
        assertEquals(OrbitPoint(0f, 26f), TeamOrbitGeometry.quadPoint(q, 0f))
        assertEquals(OrbitPoint(100f, 26f), TeamOrbitGeometry.quadPoint(q, 1f))
        assertEquals(OrbitPoint(50f, 18f), TeamOrbitGeometry.quadPoint(q, 0.5f))
        assertEquals(0f, TeamOrbitGeometry.quadTangent(q, 0.5f).y, 0.0001f)
        val arc = TeamOrbitGeometry.arcs(listOf("a", "b"), listOf(OrbitLink("x", "a", "b", OrbitLinkStyle.HandingOff, null, true)), listOf(OrbitPoint(0f, 26f), OrbitPoint(100f, 26f))).single()
        assertEquals(0f, TeamOrbitGeometry.particleT(arc, 0.0), 0.0001f)
        assertEquals(0.72f, TeamOrbitGeometry.particleT(arc, 1.0), 0.0001f)
        assertEquals(0.44f, TeamOrbitGeometry.particleT(arc, 2.0), 0.0001f)
        assertEquals(-28f, TeamOrbitGeometry.dashPhase(1.0))
    }
}
