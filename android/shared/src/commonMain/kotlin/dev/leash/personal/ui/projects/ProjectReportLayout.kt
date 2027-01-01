package dev.leash.personal.ui.projects

import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectLane
import dev.leash.personal.core.protocol.ProjectOutputKind
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectTaskStatus
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

// What a project report's charts draw, ported from ios ProjectReportLanes.swift, ProjectStatusRing.swift and
// ProjectReportMenu.swift.

/** The statuses as a report lists them: clockwise from the top of its ring, and in every legend. */
val reportStatusOrder: List<ProjectTaskStatus> =
    listOf(ProjectTaskStatus.Done, ProjectTaskStatus.ReadyForReview, ProjectTaskStatus.Working, ProjectTaskStatus.WaitingOnYou)

/** In the order they matter: did it pass, what was committed, then the files and papers. */
val reportOutputOrder: List<ProjectOutputKind> = listOf(
    ProjectOutputKind.Check, ProjectOutputKind.Commit, ProjectOutputKind.Branch,
    ProjectOutputKind.File, ProjectOutputKind.Doc, ProjectOutputKind.Link,
)

/** A report's lanes on its time axis, up to [untilMs]: the turns as bars, where each lane ended, and how many ran at once. */
class ProjectLanesLayout(all: List<ProjectLane>, untilMs: Long) {
    data class Bar(val row: Int, val start: Long, val end: Long)
    data class End(val row: Int, val at: Long, val status: ProjectTaskStatus)

    /** [count] agents were at work from [at] until the next step. */
    data class Step(val at: Long, val count: Int)

    /** Those with a turn to draw, in the report's order. */
    val lanes: List<ProjectLane>
    val idle: List<ProjectLane>
    val bars: List<Bar>
    val ends: List<End>
    val start: Long
    val end: Long
    val steps: List<Step>
    val peak: Int

    /** Agent time over all lanes; parallel turns each count. */
    val activeMs: Long

    init {
        val drawn = all.map { lane ->
            lane to lane.spans.filter { it.start < untilMs }.map { s -> s.start to min(untilMs, max(s.start, s.end ?: untilMs)) }
        }
        val kept = drawn.filter { it.second.isNotEmpty() }
        val spans = kept.flatMap { it.second }
        val first = spans.minOfOrNull { it.first } ?: (untilMs - MINUTE)
        val last = max(untilMs, first + MINUTE)
        // a turn of seconds in a day of work is still there to see
        val least = ((last - first) * 0.006).toLong()

        lanes = kept.map { it.first }
        idle = drawn.filter { it.second.isEmpty() }.map { it.first }
        start = first
        end = last
        activeMs = spans.sumOf { it.second - it.first }
        bars = kept.flatMapIndexed { row, (_, list) -> list.map { (from, to) -> Bar(row, from, min(last, max(to, from + least))) } }
        ends = kept.mapIndexed { row, (lane, list) -> End(row, list.maxOf { it.second }, lane.status) }

        val changes = hashMapOf(first to 0)
        for ((from, to) in spans) {
            changes[from] = (changes[from] ?: 0) + 1
            changes[to] = (changes[to] ?: 0) - 1
        }
        var count = 0
        val out = changes.entries.sortedBy { it.key }.mapTo(ArrayList()) { (at, change) ->
            count += change
            Step(at, count)
        }
        // the last count holds to the end of the axis
        if (out.last().at < last) out += Step(last, out.last().count)
        steps = out
        peak = max(1, out.maxOf { it.count })
    }

    /** The rows with a turn under way at [at]. */
    fun rows(at: Long): List<Int> = bars.filter { at in it.start..it.end }.map { it.row }.distinct()

    /** A clock says it all within a day; beyond, the day goes with it. */
    val spansDays: Boolean get() = end - start >= DAY

    /**
     * Round times to mark on the axis, about [about] of them. [offsetMs] is the zone's offset from UTC at a time, so an
     * hour or a day is round on the reader's own clock.
     */
    fun ticks(about: Int = 4, offsetMs: (Long) -> Long = { 0 }): List<Long> {
        val length = end - start
        val step = TICK_STEPS.minBy { abs(length.toDouble() / it - about) }.let { if (length / it > about * 2) length / about / DAY * DAY else it }
        val offset = offsetMs(start)
        val first = (start + offset).let { local -> local + (step - local % step) % step }
        return generateSequence(first) { it + step }.map { it - offsetMs(it - offset) }.takeWhile { it <= end }.filter { it >= start }.toList()
    }

    private companion object {
        const val MINUTE = 60_000L
        const val HOUR = 60 * MINUTE
        const val DAY = 24 * HOUR
        val TICK_STEPS = longArrayOf(
            MINUTE / 4, MINUTE / 2, MINUTE, 2 * MINUTE, 5 * MINUTE, 10 * MINUTE, 15 * MINUTE, 20 * MINUTE, 30 * MINUTE,
            HOUR, 2 * HOUR, 3 * HOUR, 4 * HOUR, 6 * HOUR, 12 * HOUR, DAY, 2 * DAY, 3 * DAY, 7 * DAY, 14 * DAY, 28 * DAY,
        ).toList()
    }
}

/** One status on a report's ring, [from] and [to] as shares of the circle, clockwise from the top. */
data class ProjectRingArc(val status: ProjectTaskStatus, val from: Double, val to: Double)

/**
 * The ring's arcs for a ring [size] across whose stroke is [line] wide. Round caps reach past an arc's ends, so each gives
 * up a cap's width and 2 dp of surface; a small share keeps enough to be seen.
 */
fun projectRingArcs(counts: ProjectCounts, size: Double, line: Double): List<ProjectRingArc> {
    val present = reportStatusOrder.filter { counts.countOf(it) > 0 }
    if (present.size <= 1) return present.map { ProjectRingArc(it, 0.0, 1.0) }
    val gap = (line + 2) / (PI * (size - line))
    val weights = present.map { max(counts.countOf(it).toDouble() / counts.total, gap + 0.006) }
    val sum = weights.sum()
    var at = 0.0
    return present.zip(weights) { status, weight ->
        val share = weight / sum
        ProjectRingArc(status, at + gap / 2, at + max(share - gap / 2, gap / 2 + 0.002)).also { at += share }
    }
}

/** The coordinator's words and numbers, as it wrote them. */
fun projectReportMarkdown(r: ProjectReport): String = buildList {
    add("# " + r.head.title)
    if (r.head.headline.isNotEmpty()) add("> " + r.head.headline.replace("\n", "\n> "))
    if (r.metrics.isNotEmpty()) add(r.metrics.joinToString("\n") { "- ${it.label}: **${it.value}**" })
    if (r.body.isNotEmpty()) add(r.body)
}.joinToString("\n\n") + "\n"
