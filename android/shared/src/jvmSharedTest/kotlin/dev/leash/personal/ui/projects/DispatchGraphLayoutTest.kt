package dev.leash.personal.ui.projects

import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectPastSession
import dev.leash.personal.core.protocol.ProjectSpan
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTaskWait
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.ui.design.LeashPalette
import java.util.Calendar
import java.util.TimeZone
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pure geometry, selection, axis stepping, non-crossing invariants, gradient stops and event transitions for the
 * dispatch graph — ported directly from `ios/LeashMacTests/DispatchGraphLayoutTests.swift`.
 */
class DispatchGraphLayoutTest {
    private val tz = TimeZone.getTimeZone("Asia/Shanghai")

    private val calendar = GraphCalendar { ms, stepMinutes ->
        val cal = Calendar.getInstance(tz)
        cal.timeInMillis = ms.toLong()
        val total = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE)
        val floored = (total / stepMinutes) * stepMinutes
        cal.set(Calendar.HOUR_OF_DAY, floored / 60)
        cal.set(Calendar.MINUTE, floored % 60)
        cal.set(Calendar.SECOND, 0)
        cal.set(Calendar.MILLISECOND, 0)
        cal.timeInMillis.toDouble()
    }

    /** Fixed 2026-12-24 22:30 Asia/Shanghai for deterministic round-clock assertions. */
    private val nowMs: Double = Calendar.getInstance(tz).apply {
        set(2026, Calendar.DECEMBER, 24, 22, 30, 0)
        set(Calendar.MILLISECOND, 0)
    }.timeInMillis.toDouble()

    private val phoneSize = GraphSize(333f, 129f)
    private val macSize = GraphSize(710f, 129f)

    private fun at(minutesAgo: Double): Long = (nowMs - minutesAgo * 60_000.0).toLong()

    private fun task(
        id: String,
        status: ProjectTaskStatus,
        created: Double,
        since: Double,
        spans: List<Pair<Double, Double?>> = emptyList(),
        reason: ProjectWaitReason = ProjectWaitReason.Permission,
        agent: String = "claude",
        earlier: List<Triple<String, Double, Double>> = emptyList(),
    ): ProjectTask {
        val actualSpans = if (spans.isEmpty()) listOf(created to (if (status == ProjectTaskStatus.Working) null else since)) else spans
        val past = earlier.mapIndexed { idx, (ag, s, u) -> ProjectPastSession(ag, "s-$id-p$idx", at(s), at(u)) }
        return ProjectTask(
            id = id,
            title = id,
            agent = agent,
            sessionId = "s-$id",
            earlier = past,
            status = status,
            statusAt = at(since),
            wait = if (status == ProjectTaskStatus.WaitingOnYou) ProjectTaskWait(reason, at(since), null, null) else null,
            running = status == ProjectTaskStatus.Working,
            step = "",
            summary = null,
            isolation = ProjectIsolation.Shared,
            worktree = null,
            handoff = null,
            outputs = emptyList(),
            spans = actualSpans.map { (s, e) -> ProjectSpan(at(s), e?.let(::at)) },
            stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
            createdAt = at(created),
            updatedAt = at(since),
        )
    }

    private fun layout(
        tasks: List<ProjectTask>,
        size: GraphSize? = null,
        metrics: DispatchGraphLayout.Metrics = DispatchGraphLayout.Metrics.Hero,
        atMs: Double = nowMs,
    ): DispatchGraphLayout {
        val openCount = minOf(metrics.maxLanes, tasks.count { it.status != ProjectTaskStatus.Done })
        val sz = size ?: GraphSize(
            phoneSize.width,
            if (metrics.hasTicks) DispatchGraphLayout.Metrics.heroHeight(openCount) else DispatchGraphLayout.Metrics.COMPACT_HEIGHT,
        )
        return DispatchGraphLayout.make(tasks, atMs, sz, metrics, calendar)
    }

    private fun branch(id: String, layout: DispatchGraphLayout): DispatchGraphLayout.Branch =
        layout.branches.first { it.id == id }

    private fun assertNoOpenCrossings(l: DispatchGraphLayout) {
        val rising = l.branches.filter { !it.entersAtEdge }.sortedBy { it.lane }
        if (rising.size < 2) return

        fun xAt(b: DispatchGraphLayout.Branch, targetY: Float): Float {
            if (targetY <= b.y) return b.land
            var lo = 0f
            var hi = 1f
            repeat(24) {
                val mid = (lo + hi) * 0.5f
                if (b.curvePoint(mid, l.trunkY).y > targetY) lo = mid else hi = mid
            }
            return b.curvePoint((lo + hi) * 0.5f, l.trunkY).x
        }

        for (i in 0 until rising.size - 1) {
            val lower = rising[i]
            val upper = rising[i + 1]
            assertTrue("upper ${upper.id} fork must stay left of lower ${lower.id}", upper.fork < lower.fork + 1e-4f)
            for (step in 1..16) {
                val frac = step / 16f
                val sampleY = l.trunkY - (l.trunkY - lower.y) * frac
                val xu = xAt(upper, sampleY)
                val xl = xAt(lower, sampleY)
                assertTrue("strands ${upper.id} and ${lower.id} crossed at y=$sampleY (xu=$xu xl=$xl)", xu < xl + 0.5f)
            }
        }
    }

    @Test
    fun layoutIsPureAndDeterministic() {
        val tasks = listOf(
            task("a", ProjectTaskStatus.Done, created = 400.0, since = 320.0),
            task("b", ProjectTaskStatus.WaitingOnYou, created = 90.0, since = 12.0),
            task("c", ProjectTaskStatus.Working, created = 40.0, since = 5.0),
        )
        assertEquals(layout(tasks), layout(tasks))
    }

    @Test
    fun atMostSixStrandsChosenByPriorityAndOrderedNewestNearestTrunk() {
        val tasks = listOf(
            task("r1", ProjectTaskStatus.ReadyForReview, created = 44.0, since = 10.0),
            task("w1", ProjectTaskStatus.WaitingOnYou, created = 40.0, since = 16.0, reason = ProjectWaitReason.Decision),
            task("runOld", ProjectTaskStatus.Working, created = 36.0, since = 12.0),
            task("run1", ProjectTaskStatus.Working, created = 31.0, since = 10.0),
            task("w2", ProjectTaskStatus.WaitingOnYou, created = 25.0, since = 8.0, reason = ProjectWaitReason.Permission),
            task("run2", ProjectTaskStatus.Working, created = 21.0, since = 21.0),
            task("run3", ProjectTaskStatus.Working, created = 15.0, since = 15.0),
            task("run4", ProjectTaskStatus.Working, created = 8.0, since = 8.0),
        )
        val l = layout(tasks)
        assertEquals(6, l.lanes)
        assertEquals(2, l.hidden)
        assertEquals(listOf("run4", "run3", "run2", "w2", "run1", "w1"), l.branches.map { it.id })
        assertEquals(listOf(0, 1, 2, 3, 4, 5), l.branches.map { it.lane })
        for ((a, b) in l.branches.zipWithNext()) {
            assertTrue(a.y > b.y)
            assertEquals(l.metrics.lanePitch, a.y - b.y, 1e-4f)
        }
        assertNoOpenCrossings(l)
    }

    @Test
    fun casesBCDHaveNoCrossingsAndKeepHeadClearance() {
        // Case B: 1 task from 7h ago resumed 42m ago + 1 task 28m ago -> old task enters from left edge
        val caseB = listOf(
            task("b1", ProjectTaskStatus.WaitingOnYou, created = 420.0, since = 18.0, spans = listOf(420.0 to 395.0, 42.0 to 18.0)),
            task("b2", ProjectTaskStatus.Working, created = 28.0, since = 28.0),
        )
        val lb = layout(caseB)
        assertTrue(branch("b1", lb).entersAtEdge)
        assertFalse(branch("b2", lb).entersAtEdge)
        assertNoOpenCrossings(lb)

        // Case C: 5 earlier done + 5 open (including a 4-minute short wait)
        val caseC = listOf(
            task("c1", ProjectTaskStatus.Done, created = 1120.0, since = 980.0),
            task("c2", ProjectTaskStatus.Done, created = 900.0, since = 820.0),
            task("c3", ProjectTaskStatus.Done, created = 640.0, since = 540.0),
            task("c4", ProjectTaskStatus.Done, created = 430.0, since = 320.0),
            task("c5", ProjectTaskStatus.Done, created = 245.0, since = 155.0),
            task("c6", ProjectTaskStatus.ReadyForReview, created = 138.0, since = 24.0, spans = listOf(138.0 to 95.0, 68.0 to 24.0)),
            task("c7", ProjectTaskStatus.WaitingOnYou, created = 110.0, since = 12.0, spans = listOf(110.0 to 72.0, 45.0 to 12.0), reason = ProjectWaitReason.Decision),
            task("c8", ProjectTaskStatus.WaitingOnYou, created = 78.0, since = 4.0, spans = listOf(78.0 to 48.0, 26.0 to 4.0), reason = ProjectWaitReason.Permission),
            task("c9", ProjectTaskStatus.Working, created = 96.0, since = 9.0, spans = listOf(96.0 to 71.0, 60.0 to 34.0, 9.0 to null)),
            task("c10", ProjectTaskStatus.Working, created = 19.0, since = 19.0),
        )
        val lc = layout(caseC)
        assertNotNull("earlier done marks trigger honest Earlier compression", lc.axis.splitMs)
        assertTrue(lc.ticks.any { it.kind is DispatchGraphLayout.Tick.Kind.Earlier })
        assertEquals(5, lc.doneMarks.sumOf { it.count })
        val c8 = branch("c8", lc)
        assertTrue(c8.head <= lc.axis.x1 - lc.metrics.headRadius - 14f)
        val c6 = branch("c6", lc)
        val c7 = branch("c7", lc)
        val c9 = branch("c9", lc)
        assertTrue(c7.fork - c6.fork >= 16f)
        assertTrue(c9.fork - c7.fork >= 16f)
        assertNoOpenCrossings(lc)

        // Case D on both phone and desktop widths
        val caseD = (0 until 8).map { i ->
            val st = if (i == 1 || i == 4) ProjectTaskStatus.WaitingOnYou else ProjectTaskStatus.Working
            task("d$i", st, created = (44 - i * 5).toDouble(), since = (16 - minOf(14, i * 2)).toDouble())
        }
        for (sz in listOf(phoneSize, macSize)) {
            val ld = layout(caseD, size = sz)
            assertEquals(6, ld.lanes)
            assertTrue("plot with 6 strands stays <= 120 pt", ld.trunkY <= 120f)
            assertNoOpenCrossings(ld)
        }
    }

    @Test
    fun randomOverlappingBoardsNeverCross() {
        var rng = 0x5EED_C0DEL
        fun nextDouble(): Double {
            rng = rng * 6364136223846793005L + 1442695040888963407L
            return ((rng ushr 33) and 0xFFFFL).toDouble() / 0xFFFF.toDouble()
        }
        val statuses = listOf(
            ProjectTaskStatus.Working,
            ProjectTaskStatus.WaitingOnYou,
            ProjectTaskStatus.ReadyForReview,
            ProjectTaskStatus.Done,
        )
        for (seed in 0 until 40) {
            val count = 2 + (seed % 10)
            val tasks = (0 until count).map { i ->
                val st = statuses[(nextDouble() * statuses.size).toInt() % statuses.size]
                val created = nextDouble() * 180.0
                val since = nextDouble() * created
                task("r$seed-$i", st, created = created, since = since)
            }
            for (metrics in listOf(DispatchGraphLayout.Metrics.Hero, DispatchGraphLayout.Metrics.Compact)) {
                assertNoOpenCrossings(layout(tasks, metrics = metrics))
            }
        }
    }

    @Test
    fun stopsFadeInAtForkAndReachFullStrengthAtTrueStart() {
        val t = task("w", ProjectTaskStatus.Working, created = 3.0, since = 3.0, spans = listOf(3.0 to null))
        val l = layout(listOf(t))
        val b = branch("w", l)
        val stops = ProjectGraphStops.makeStops(t, b, l.axis, dark = true, highContrast = false, dimmed = false, selected = false)
        assertTrue(stops.size > 10)
        assertEquals(0f, stops.first().location, 1e-6f)
        assertEquals(0f, stops.first().alpha, 1e-6f)
        assertEquals(1f, stops.last().location, 1e-6f)
        assertTrue("climb begins before true work start", b.trueStartX > b.fork)
    }

    @Test
    fun stopsUseAgentColoursAndBlendAcrossHandoffs() {
        val agents = listOf(
            "claude" to LeashPalette.agentClaude,
            "agy" to LeashPalette.agentAgy,
            "codex" to LeashPalette.agentCodex,
            "custom" to LeashPalette.accent,
        )
        for (dark in listOf(true, false)) {
            for ((agent, pal) in agents) {
                val t = task("a-$agent", ProjectTaskStatus.Working, created = 20.0, since = 20.0, spans = listOf(20.0 to null), agent = agent)
                val l = layout(listOf(t))
                val b = branch(t.id, l)
                val last = ProjectGraphStops.makeStops(t, b, l.axis, dark, highContrast = false, dimmed = false, selected = false).last()
                val hex = if (dark) pal.dark else pal.light
                assertEquals(((hex shr 16) and 0xFF) / 255f, last.r, 0.02f)
                assertEquals(((hex shr 8) and 0xFF) / 255f, last.g, 0.02f)
                assertEquals((hex and 0xFF) / 255f, last.b, 0.02f)
            }
        }

        // Handed-over task: Claude for [50m..25m], Antigravity for [25m..0m].
        val handed = task(
            "ho", ProjectTaskStatus.Working, created = 50.0, since = 50.0,
            spans = listOf(50.0 to 26.0, 24.0 to null), agent = "agy", earlier = listOf(Triple("claude", 50.0, 25.0)),
        )
        val lh = layout(listOf(handed))
        val bh = branch("ho", lh)
        val hStops = ProjectGraphStops.makeStops(handed, bh, lh.axis, dark = true, highContrast = false, dimmed = false, selected = false)
        val midEarly = hStops[hStops.size * 45 / 100]
        val end = hStops.last()
        assertTrue("earlier stretch uses Claude orange", midEarly.r > midEarly.b)
        assertTrue("current stretch uses Antigravity blue", end.b > end.r)

        // Earlier stretch ending before the visible axis start must not leak onto the strand.
        val oldHand = task(
            "oldho", ProjectTaskStatus.Working, created = 420.0, since = 20.0,
            spans = listOf(420.0 to 400.0, 20.0 to null), agent = "agy", earlier = listOf(Triple("claude", 420.0, 400.0)),
        )
        val lo = layout(listOf(oldHand))
        val bo = branch("oldho", lo)
        val oStops = ProjectGraphStops.makeStops(oldHand, bo, lo.axis, dark = true, highContrast = false, dimmed = false, selected = false)
        val firstVisible = oStops[oStops.size / 2]
        assertTrue("off-screen earlier agent does not tint visible strand", firstVisible.b > firstVisible.r)
    }

    @Test
    fun cacheInvalidatesWhenAgentOrEarlierChanges() {
        val cache = ProjectGraphCache()
        val t1 = task("x", ProjectTaskStatus.Working, created = 40.0, since = 40.0, spans = listOf(40.0 to null), agent = "claude")
        val t2 = task("x", ProjectTaskStatus.Working, created = 40.0, since = 40.0, spans = listOf(40.0 to null), agent = "agy")
        val t3 = task("x", ProjectTaskStatus.Working, created = 40.0, since = 40.0, spans = listOf(40.0 to null), agent = "agy", earlier = listOf(Triple("claude", 40.0, 20.0)))
        cache.resolved(listOf(t1), nowMs, phoneSize, DispatchGraphLayout.Metrics.Hero, dark = true, highContrast = false, focused = null, calendar = calendar)
        val s1 = cache.stops["x"]!!
        cache.resolved(listOf(t2), nowMs, phoneSize, DispatchGraphLayout.Metrics.Hero, dark = true, highContrast = false, focused = null, calendar = calendar)
        val s2 = cache.stops["x"]!!
        cache.resolved(listOf(t3), nowMs, phoneSize, DispatchGraphLayout.Metrics.Hero, dark = true, highContrast = false, focused = null, calendar = calendar)
        val s3 = cache.stops["x"]!!
        assertNotEquals(s1.last().r, s2.last().r, 0.1f)
        assertNotEquals(s2[s2.size * 45 / 100].r, s3[s3.size * 45 / 100].r, 0.1f)
    }

    @Test
    fun axisStepsDoNotJumpEveryMinute() {
        val t0 = task("a", ProjectTaskStatus.Working, created = 2.0, since = 2.0)
        val l1 = layout(listOf(t0), atMs = nowMs)
        val l2 = layout(listOf(t0), atMs = nowMs + 60_000.0)
        assertEquals(10.0 * 60_000.0, l1.axis.endMs - l1.axis.startMs, 1.0)
        assertEquals(10.0 * 60_000.0, l2.axis.endMs - l2.axis.startMs, 1.0)
        val l30 = layout(listOf(task("b", ProjectTaskStatus.Working, created = 20.0, since = 5.0)))
        assertEquals(30.0 * 60_000.0, l30.axis.endMs - l30.axis.startMs, 1.0)
        val l60 = layout(listOf(task("c", ProjectTaskStatus.Working, created = 45.0, since = 5.0)))
        assertEquals(60.0 * 60_000.0, l60.axis.endMs - l60.axis.startMs, 1.0)
    }

    @Test
    fun specialRealWorldCases() {
        // 1. Empty board
        val empty = layout(emptyList())
        assertEquals(0, empty.lanes)
        assertTrue(empty.branches.isEmpty())
        assertTrue(empty.ticks.isNotEmpty())

        // 2. Everything finished
        val allDone = layout(listOf(task("d1", ProjectTaskStatus.Done, created = 90.0, since = 60.0), task("d2", ProjectTaskStatus.Done, created = 50.0, since = 20.0)))
        assertEquals(0, allDone.lanes)
        assertEquals(2, allDone.doneMarks.sumOf { it.count })

        // 3. Task older than 24h window enters from left edge
        val ancient = layout(listOf(task("old", ProjectTaskStatus.Working, created = 36.0 * 60.0, since = 10.0, spans = listOf(10.0 to null))))
        assertTrue(branch("old", ancient).entersAtEdge)

        // 4. Many tasks started within one minute: zero crossings
        val burst = (0 until 6).map { i -> task("s$i", ProjectTaskStatus.Working, created = 5.0 - i * 0.1, since = 1.0) }
        assertNoOpenCrossings(layout(burst))

        // 5. Task handed out seconds ago still gets a gentle curve
        val brandNew = layout(listOf(task("sec", ProjectTaskStatus.Working, created = 0.05, since = 0.05)))
        val bNew = branch("sec", brandNew)
        assertTrue(bNew.fork < bNew.land)
        assertTrue(bNew.head <= brandNew.axis.x1 + 1e-4f)

        // 6. Task with dozens of short turns
        val turns = (0 until 32).map { i -> (50 - i).toDouble() to ((50 - i) - 0.5) }
        val manyTurns = layout(listOf(task("busy", ProjectTaskStatus.Working, created = 50.0, since = 1.0, spans = turns)))
        assertTrue(branch("busy", manyTurns).spans.isNotEmpty())

        // 7. Bridge clock ahead of device clamps safely inside [x0, x1]
        val future = layout(listOf(task("ahead", ProjectTaskStatus.Working, created = -5.0, since = -5.0)))
        val bFuture = branch("ahead", future)
        assertTrue(bFuture.head <= future.axis.x1 + 1e-4f)
        assertTrue(bFuture.fork >= future.axis.x0 - 1e-4f)
    }

    @Test
    fun compactFitsHeightAndPickingSelectsNearestStrand() {
        val tasks = (0 until 6).map { i -> task("t$i", ProjectTaskStatus.Working, created = (40 - i * 5).toDouble(), since = 1.0) }
        val compact = layout(tasks, metrics = DispatchGraphLayout.Metrics.Compact)
        assertEquals(4, compact.lanes)
        assertEquals(2, compact.hidden)
        assertTrue(compact.ticks.isEmpty())
        assertTrue(compact.branches.minOf { it.y } >= compact.metrics.headRadius)

        val hero = layout(listOf(task("a", ProjectTaskStatus.Working, created = 40.0, since = 5.0), task("b", ProjectTaskStatus.WaitingOnYou, created = 20.0, since = 10.0)))
        val a = branch("a", hero)
        val b = branch("b", hero)
        assertEquals("a", hero.branchAt(GraphPoint(hero.axis.x1 - 10f, a.y + 3f))?.id)
        assertEquals("b", hero.branchAt(GraphPoint(hero.axis.x1 - 10f, b.y - 3f))?.id)
        assertNull(hero.branchAt(GraphPoint(hero.axis.x0, b.y - 50f)))
    }

    @Test
    fun midGrowthHeightsKeepAllLanesNonNegativeAndRestLayoutUnchanged() {
        fun openTasks(count: Int) = (0 until count).map { i -> task("g$i", ProjectTaskStatus.Working, created = (60 - i * 5).toDouble(), since = 1.0) }
        for (count in listOf(1, 2, 3, 8)) {
            val tasks = openTasks(count)
            val hero = layout(tasks, metrics = DispatchGraphLayout.Metrics.Hero)
            val heroLanes = minOf(DispatchGraphLayout.Metrics.Hero.maxLanes, count)
            val heroRestHeight = DispatchGraphLayout.Metrics.heroHeight(heroLanes)
            assertEquals(heroLanes, hero.lanes)
            assertEquals(heroRestHeight - hero.metrics.axisHeight, hero.trunkY, 1e-4f)
            assertEquals(hero.metrics.topPad, hero.branches.last().y, 1e-4f)
            for (b in hero.branches) {
                val expectedY = hero.trunkY - hero.metrics.trunkGap - b.lane * hero.metrics.lanePitch
                assertEquals(expectedY, b.y, 1e-4f)
            }
            val compact = layout(tasks, metrics = DispatchGraphLayout.Metrics.Compact)
            assertEquals(DispatchGraphLayout.Metrics.COMPACT_HEIGHT - compact.metrics.axisHeight, compact.trunkY, 1e-4f)
            assertTrue(compact.branches.minOf { it.y } >= compact.metrics.topPad)
        }
        for ((oldLanes, newCount) in listOf(0 to 1, 1 to 2, 2 to 3, 1 to 6, 2 to 8)) {
            val tasks = openTasks(newCount)
            val newLanes = minOf(DispatchGraphLayout.Metrics.Hero.maxLanes, newCount)
            val h0 = DispatchGraphLayout.Metrics.heroHeight(oldLanes)
            val h1 = DispatchGraphLayout.Metrics.heroHeight(newLanes)
            for (step in 0..16) {
                val h = h0 + (h1 - h0) * step / 16f
                val mid = layout(tasks, size = GraphSize(phoneSize.width, h), metrics = DispatchGraphLayout.Metrics.Hero)
                assertEquals(newLanes, mid.lanes)
                assertTrue(mid.branches.all { it.y >= mid.metrics.topPad - 1e-4f })
            }
        }
    }

    @Test
    fun graphEventsTrackGrownShiftedFinishedAndPrune() {
        val t1 = task("a", ProjectTaskStatus.Working, created = 20.0, since = 20.0)
        val l1 = layout(listOf(t1))
        val m1 = ProjectGraphEvents.Marks("p1", listOf("a"), emptySet())
        val m2 = ProjectGraphEvents.Marks("p1", listOf("b", "a"), emptySet())
        val e1 = ProjectGraphEvents().transition(m1, m2, l1, nowMs = 10_000L)
        assertTrue("b" in e1.grown)
        assertTrue("a" in e1.shifted)
        assertEquals(branch("a", l1).y, e1.shifted["a"]!!.fromY, 1e-4f)

        val m3 = ProjectGraphEvents.Marks("p1", listOf("b"), setOf("a"))
        val e2 = e1.transition(m2, m3, l1, nowMs = 10_200L)
        assertTrue("a" in e2.finished)
        assertTrue(e2.pruned(11_000L).isEmpty)
        assertTrue(e2.transition(m3, ProjectGraphEvents.Marks("p2", listOf("b"), emptySet()), l1, nowMs = 10_300L).isEmpty)
    }
}
