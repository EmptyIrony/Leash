package dev.leash.personal.ui.projects

import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectLane
import dev.leash.personal.core.protocol.ProjectMetric
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectReportHead
import dev.leash.personal.core.protocol.ProjectSpan
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTone
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProjectReportLayoutTest {
    private val minute = 60_000L
    private val hour = 60 * minute
    private val day = 24 * hour

    private fun lane(id: String, vararg spans: Pair<Long, Long?>, status: ProjectTaskStatus = ProjectTaskStatus.Done) =
        ProjectLane(id, "Task $id", "claude", status, spans.map { ProjectSpan(it.first, it.second) })

    @Test fun countsHowManyWorkedAtOnce() {
        val l = ProjectLanesLayout(listOf(lane("a", 0L to 10 * minute, 20 * minute to 30 * minute), lane("b", 5 * minute to 25 * minute)), untilMs = 40 * minute)
        assertEquals(
            listOf(0L to 1, 5L to 2, 10L to 1, 20L to 2, 25L to 1, 30L to 0, 40L to 0),
            l.steps.map { it.at / minute to it.count },
        )
        assertEquals(2, l.peak)
        assertEquals(40 * minute, l.activeMs)
        assertEquals(0L, l.start)
        assertEquals(40 * minute, l.end)
    }

    @Test fun aTurnThatTakesOverFromAnotherDoesNotCountTwice() {
        val l = ProjectLanesLayout(listOf(lane("a", 0L to 10 * minute), lane("b", 10 * minute to 20 * minute)), untilMs = 20 * minute)
        assertEquals(listOf(1, 1, 0), l.steps.map { it.count })
        assertEquals(1, l.peak)
    }

    @Test fun aTurnUnderWayReachesTheReportsTimeAndLaterOnesAreNotItsOwn() {
        val l = ProjectLanesLayout(
            listOf(
                lane("open", 10 * minute to null, status = ProjectTaskStatus.Working),
                lane("long", 0L to 90 * minute),
                lane("later", 70 * minute to 80 * minute),
                lane("never"),
            ),
            untilMs = 60 * minute,
        )
        assertEquals(listOf("open", "long"), l.lanes.map { it.taskId })
        assertEquals(listOf("later", "never"), l.idle.map { it.taskId })
        assertEquals(listOf(60 * minute, 60 * minute), l.ends.map { it.at })
        assertEquals(ProjectTaskStatus.Working, l.ends.first().status)
        assertEquals("the last count holds to the end", 0, l.steps.last().count)
    }

    @Test fun aShortTurnIsWideEnoughToSeeAndStaysOnTheAxis() {
        val l = ProjectLanesLayout(listOf(lane("a", 0L to 1_000L), lane("b", 1000 * minute - 500 to 1000 * minute)), untilMs = 1000 * minute)
        assertEquals(6 * minute, l.bars[0].end - l.bars[0].start)
        assertEquals("never past the end", 1000 * minute, l.bars[1].end)
        assertEquals("its real end keeps the mark", 1_000L, l.ends[0].at)
        assertEquals("nor does it add agent time", 1_500L, l.activeMs)
    }

    @Test fun namesTheRowsAtATime() {
        val l = ProjectLanesLayout(listOf(lane("a", 0L to 10 * minute, 10 * minute to 20 * minute), lane("b", 15 * minute to 30 * minute)), untilMs = 60 * minute)
        assertEquals(listOf(0), l.rows(10 * minute))
        assertEquals(listOf(0, 1), l.rows(16 * minute))
        assertEquals(emptyList<Int>(), l.rows(50 * minute))
    }

    @Test fun nothingRanStillMakesAnAxis() {
        for (l in listOf(ProjectLanesLayout(emptyList(), 5 * hour), ProjectLanesLayout(listOf(lane("a")), 5 * hour))) {
            assertTrue(l.lanes.isEmpty() && l.bars.isEmpty() && l.ends.isEmpty())
            assertEquals(minute, l.end - l.start)
            assertEquals(1, l.peak)
            assertEquals(0L, l.activeMs)
        }
    }

    @Test fun marksRoundTimesOnTheReadersClock() {
        val from = 7 * minute + 20_000
        val l = ProjectLanesLayout(listOf(lane("a", from to 50 * minute)), untilMs = from + hour)
        assertEquals(listOf(15L, 30L, 45L, 60L), l.ticks().map { it / minute })
        // half an hour east, a whole two hours are not whole ones of UTC
        val east = ProjectLanesLayout(listOf(lane("a", 0L to null)), untilMs = 8 * hour)
        assertEquals(listOf(90L, 210L, 330L, 450L), east.ticks { 30 * minute }.map { it / minute })
        assertFalse(l.spansDays)
    }

    @Test fun theMarksStayFewAtAnyLength() {
        for (length in listOf(minute, 3 * minute, 11 * minute, 42 * minute, 3 * hour, 9 * hour, 23 * hour, day, 2 * day, 5 * day, 11 * day, 40 * day, 200 * day, 900 * day)) {
            val l = ProjectLanesLayout(listOf(lane("a", 3_000L to null)), untilMs = 3_000L + length)
            val ticks = l.ticks { 8 * hour }
            assertTrue("${length / minute} min: ${ticks.size}", ticks.size in 2..8)
            assertTrue(ticks.all { it in l.start..l.end })
            assertEquals(length >= day, l.spansDays)
        }
    }

    @Test fun aDayStaysWholeWhenTheClocksChange() {
        // the clocks go forward an hour on the third day
        val change = 2 * day + 3 * hour
        val l = ProjectLanesLayout(listOf(lane("a", 0L to null)), untilMs = 5 * day)
        val offset = { at: Long -> if (at >= change) hour else 0L }
        assertTrue(l.ticks(offsetMs = offset).all { (it + offset(it)) % day == 0L })
    }

    @Test fun oneStatusClosesTheRing() {
        assertEquals(listOf(ProjectRingArc(ProjectTaskStatus.Done, 0.0, 1.0)), projectRingArcs(ProjectCounts(0, 0, 0, 13), 96.0, 10.0))
        assertTrue(projectRingArcs(ProjectCounts(0, 0, 0, 0), 96.0, 10.0).isEmpty())
    }

    @Test fun severalStatusesShareTheRingWithGapsAndASmallOneIsStillSeen() {
        val arcs = projectRingArcs(ProjectCounts(working = 1, waiting = 1, review = 2, done = 196), 96.0, 10.08)
        assertEquals(reportStatusOrder, arcs.map { it.status })
        val cap = (10.08 + 2) / (Math.PI * (96 - 10.08))
        assertTrue(arcs.all { it.to > it.from })
        for ((a, b) in arcs.zipWithNext()) assertTrue("${a.status} and ${b.status} touch", b.from - a.to > cap * 0.94)
        assertTrue("round the top too", 1 - arcs.last().to + arcs.first().from > cap * 0.94)
    }

    @Test fun theMarkdownIsWhatTheCoordinatorWrote() {
        val head = ProjectReportHead("r1", 0L, "Parser is done", "All merged.\nTests pass.")
        val stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0)
        val full = ProjectReport(
            head = head, body = "## Next\n\nShip it.", metrics = listOf(ProjectMetric("Tests", "42", ProjectTone.Good), ProjectMetric("Size", "3 MB", ProjectTone.Neutral)),
            counts = ProjectCounts(0, 0, 0, 1), stats = stats, lanes = emptyList(), outputs = emptyList(),
        )
        assertEquals("# Parser is done\n\n> All merged.\n> Tests pass.\n\n- Tests: **42**\n- Size: **3 MB**\n\n## Next\n\nShip it.\n", projectReportMarkdown(full))
        assertEquals("# Parser is done\n", projectReportMarkdown(full.copy(head = head.copy(headline = ""), body = "", metrics = emptyList())))
    }
}
