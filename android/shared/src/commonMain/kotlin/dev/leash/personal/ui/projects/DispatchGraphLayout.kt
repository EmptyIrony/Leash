package dev.leash.personal.ui.projects

import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.ui.design.LeashPalette
import dev.leash.personal.ui.design.PaletteColor
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** 2D point in logical dp/pt coordinates (top-left origin, +Y downward). */
data class GraphPoint(val x: Float, val y: Float)

/** 2D size in logical dp/pt coordinates. */
data class GraphSize(val width: Float, val height: Float)

/** Calendar abstraction for round-clock floor alignment without hardcoding JVM TimeZone in commonMain. */
fun interface GraphCalendar {
    /** Floors [ms] (epoch milliseconds) down to a multiple of [stepMinutes] in local wall-clock time. */
    fun floorMs(ms: Double, stepMinutes: Int): Double

    companion object {
        /** UTC fallback when no timezone calendar is supplied. */
        val Utc = GraphCalendar { ms, stepMinutes ->
            val stepMs = stepMinutes * 60_000.0
            kotlin.math.floor(ms / stepMs) * stepMs
        }
    }
}

/**
 * Where everything in a dispatch graph goes: a quiet coordinator trunk along the bottom, up to six open task strands
 * fanning softly upward (newest nearest the trunk, oldest on top), and quiet marks on the trunk for finished tasks.
 * Pure 1:1 port of `ios/Leash/Views/Projects/DispatchGraphLayout.swift`.
 */
data class DispatchGraphLayout(
    val metrics: Metrics,
    val axis: Axis,
    val trunkY: Float,
    val lanes: Int,
    val branches: List<Branch>,
    val doneMarks: List<DoneMark>,
    val ticks: List<Tick>,
    val hidden: Int,
) {
    data class Metrics(
        val maxLanes: Int,
        val leading: Float,
        val trunkWidth: Float,
        val strandWidth: Float,
        val headRadius: Float,
        val lanePitch: Float,
        val trunkGap: Float,
        val topPad: Float,
        val axisHeight: Float,
        val hasTicks: Boolean,
        val hasIcons: Boolean,
    ) {
        fun pitch(lanes: Int): Float = if (hasTicks) lanePitch else min(10f, max(6.5f, 28f / max(1, lanes)))
        fun gap(lanes: Int): Float = if (hasTicks) trunkGap else min(11f, max(7.5f, 28f / max(1, lanes)))

        companion object {
            val Compact = Metrics(
                maxLanes = 4, leading = 3f, trunkWidth = 1.25f, strandWidth = 2.0f, headRadius = 3.0f,
                lanePitch = 7.5f, trunkGap = 8.0f, topPad = 5.0f, axisHeight = 5.0f, hasTicks = false, hasIcons = false,
            )
            val Hero = Metrics(
                maxLanes = 6, leading = 4f, trunkWidth = 1.5f, strandWidth = 2.65f, headRadius = 7.0f,
                lanePitch = 16.0f, trunkGap = 16.0f, topPad = 11.0f, axisHeight = 22.0f, hasTicks = true, hasIcons = true,
            )

            const val COMPACT_HEIGHT: Float = 44f
            fun heroHeight(lanes: Int): Float =
                Hero.topPad + max(0, lanes - 1) * Hero.lanePitch + Hero.trunkGap + Hero.axisHeight
        }
    }

    data class Axis(
        val x0: Float,
        val x1: Float,
        val startMs: Double,
        val endMs: Double,
        val splitMs: Double?,
        val compressedShare: Float,
    ) {
        val splitX: Float?
            get() = if (splitMs == null) null else x0 + (x1 - x0) * compressedShare

        fun x(ms: Double): Float {
            val clamped = min(max(ms, startMs), endMs)
            val sp = splitMs ?: return x0 + ((clamped - startMs) / max(1000.0, endMs - startMs)).toFloat() * (x1 - x0)
            val sx = x0 + (x1 - x0) * compressedShare
            if (clamped <= sp) return x0 + ((clamped - startMs) / max(1000.0, sp - startMs)).toFloat() * (sx - x0)
            return sx + ((clamped - sp) / max(1000.0, endMs - sp)).toFloat() * (x1 - sx)
        }
    }

    data class SpanRange(val x0: Float, val x1: Float, val live: Boolean)

    /** One open task strand: peels softly off the trunk ([fork] -> [land]) with asymmetric cubic Bézier handles, then runs horizontally to [head]. */
    data class Branch(
        val id: String,
        val lane: Int,
        val y: Float,
        val fork: Float,
        val land: Float,
        val trueStartX: Float,
        val head: Float,
        val end: Float,
        val entersAtEdge: Boolean,
        val spans: List<SpanRange>,
    ) {
        fun curvePoint(t: Float, trunkY: Float): GraphPoint {
            val run = max(0f, land - fork)
            val c1x = fork + run * C1_FRAC
            val c2x = land - run * C2_FRAC
            val u = 1f - t
            val u2 = u * u
            val t2 = t * t
            return GraphPoint(
                x = u2 * u * fork + 3f * u2 * t * c1x + 3f * u * t2 * c2x + t2 * t * land,
                y = u2 * u * trunkY + 3f * u2 * t * trunkY + 3f * u * t2 * y + t2 * t * y,
            )
        }

        companion object {
            const val C1_FRAC: Float = 0.36f
            const val C2_FRAC: Float = 0.88f
        }
    }

    data class DoneMark(
        val id: String,
        val x: Float,
        val count: Int,
        val taskIds: List<String>,
    )

    data class Tick(
        val kind: Kind,
        val x: Float,
        val priority: Int,
    ) {
        sealed interface Kind {
            data object Earlier : Kind
            data class Clock(val ms: Double) : Kind
            data object Now : Kind
        }
    }

    data class Plan(
        val open: List<ProjectTask>,
        val done: List<ProjectTask>,
        val hidden: Int,
    ) {
        val lanes: Int get() = open.size

        companion object {
            fun make(tasks: List<ProjectTask>, nowMs: Double, metrics: Metrics): Plan {
                val allOpen = tasks.filter { it.status != ProjectTaskStatus.Done }
                val kept = allOpen.sortedWith(mattersComparator).take(metrics.maxLanes)
                val hidden = max(0, allOpen.size - kept.size)
                val open = kept.sortedWith(Comparator { a, b ->
                    if (a.createdAt == b.createdAt) a.id.compareTo(b.id)
                    else b.createdAt.compareTo(a.createdAt)
                })
                val done = tasks
                    .filter { it.status == ProjectTaskStatus.Done && (nowMs - it.statusAt.toDouble()) <= 24.0 * 3600_000.0 }
                    .sortedWith(Comparator { a, b ->
                        if (a.statusAt == b.statusAt) a.id.compareTo(b.id)
                        else a.statusAt.compareTo(b.statusAt)
                    })
                return Plan(open, done, hidden)
            }

            private fun rank(s: ProjectTaskStatus): Int = when (s) {
                ProjectTaskStatus.WaitingOnYou -> 0
                ProjectTaskStatus.Working -> 1
                ProjectTaskStatus.ReadyForReview -> 2
                ProjectTaskStatus.Done -> 3
            }

            private val mattersComparator = Comparator<ProjectTask> { a, b ->
                val ra = rank(a.status)
                val rb = rank(b.status)
                if (ra != rb) ra.compareTo(rb)
                else if (a.createdAt == b.createdAt) a.id.compareTo(b.id)
                else b.createdAt.compareTo(a.createdAt)
            }
        }
    }

    /** Nearest open strand under a tap or pointer. */
    fun branchAt(p: GraphPoint): Branch? {
        val reach = max(metrics.lanePitch * 0.85f, 14f)
        val slack = metrics.headRadius + 8f
        var bestBranch: Branch? = null
        var bestDist = Float.POSITIVE_INFINITY
        for (b in branches) {
            if (p.x >= b.fork - slack && p.x <= b.end + slack) {
                val d = abs(p.y - b.y)
                if (d <= reach && d < bestDist) {
                    bestBranch = b
                    bestDist = d
                }
            }
        }
        return bestBranch
    }

    companion object {
        fun make(
            tasks: List<ProjectTask>,
            nowMs: Double,
            size: GraphSize,
            metrics: Metrics,
            calendar: GraphCalendar = GraphCalendar.Utc,
        ): DispatchGraphLayout {
            val plan = Plan.make(tasks, nowMs, metrics)
            val x0 = metrics.leading
            val x1 = max(x0 + 1f, size.width - metrics.headRadius - if (metrics.hasTicks) 4f else 2f)
            val topSpan = metrics.topPad + metrics.gap(plan.lanes) + max(0, plan.lanes - 1) * metrics.pitch(plan.lanes)
            val trunkY = max(topSpan, size.height - metrics.axisHeight)
            val (axis, ticks) = makeAxis(plan, nowMs, x0, x1, metrics, size.width, calendar)
            val doneMarks = makeDoneMarks(plan.done, axis, x0, x1, metrics)
            val rightmostDone = doneMarks.maxOfOrNull { it.x + if (it.count > 1) 13f else 6f } ?: x0
            val branches = makeBranches(plan.open, axis, nowMs, trunkY, x0, x1, rightmostDone, size.width, metrics)
            return DispatchGraphLayout(metrics, axis, trunkY, plan.lanes, branches, doneMarks, ticks, plan.hidden)
        }

        fun lanes(tasks: List<ProjectTask>, nowMs: Double, metrics: Metrics): Int =
            Plan.make(tasks, nowMs, metrics).lanes

        private fun makeAxis(
            plan: Plan,
            nowMs: Double,
            x0: Float,
            x1: Float,
            m: Metrics,
            width: Float,
            calendar: GraphCalendar,
        ): Pair<Axis, List<Tick>> {
            val wide = width >= 520f
            val dayMs = 24.0 * 3600_000.0
            val earliestMs = (plan.open + plan.done).minOfOrNull { min(it.createdAt.toDouble(), nowMs) }
            fun linear(winMs: Double, step: Int): Pair<Axis, List<Tick>> {
                val axis = Axis(x0, x1, nowMs - winMs, nowMs, null, 0f)
                return axis to if (m.hasTicks) linearTicks(axis, step, calendar) else emptyList()
            }
            if (earliestMs == null) return linear(3600_000.0, if (wide) 15 else 30)
            val totalSpan = max(0.0, nowMs - earliestMs)
            if (plan.open.isEmpty() || totalSpan <= 85.0 * 60_000.0) {
                val (w, s) = steppedWindow(min(totalSpan, dayMs), wide)
                return linear(w, s)
            }
            val recentStarts = plan.open.flatMap { it.spans }
                .map { min(it.start.toDouble(), nowMs) }
                .filter { it >= nowMs - 2.0 * 3600_000.0 }
            val rMin = recentStarts.minOrNull()
            if (plan.done.isEmpty() && rMin != null && nowMs - rMin <= 95.0 * 60_000.0 && rMin - earliestMs >= 2.5 * 3600_000.0) {
                val (w, s) = steppedWindow(nowMs - rMin, wide)
                return linear(w, s)
            }
            val openFirst = plan.open.minOfOrNull { min(it.createdAt.toDouble(), nowMs) }
            if (openFirst != null && plan.done.isNotEmpty() && nowMs - openFirst <= 3.5 * 3600_000.0) {
                val splitMs = calendar.floorMs(openFirst, 60)
                if (splitMs > earliestMs && plan.done.any { min(it.statusAt.toDouble(), nowMs) <= splitMs }) {
                    val startMs = max(nowMs - dayMs, calendar.floorMs(earliestMs - 30.0 * 60_000.0, 60))
                    val axis = Axis(x0, x1, startMs, nowMs, splitMs, if (wide) 0.20f else 0.21f)
                    return axis to if (m.hasTicks) splitTicks(axis, wide) else emptyList()
                }
            }
            val (w, s) = steppedWindow(min(totalSpan, dayMs), wide)
            return linear(w, s)
        }

        private fun steppedWindow(spanMs: Double, wide: Boolean): Pair<Double, Int> {
            val m = spanMs / 60_000.0
            if (m <= 8.0) return 10.0 * 60_000.0 to 5
            if (m <= 24.0) return 30.0 * 60_000.0 to 10
            if (m <= 52.0) return 60.0 * 60_000.0 to 15
            if (m <= 105.0) return 120.0 * 60_000.0 to 30
            if (m <= 210.0) return 240.0 * 60_000.0 to 60
            if (m <= 420.0) return 480.0 * 60_000.0 to if (wide) 120 else 180
            return 24.0 * 3600_000.0 to if (wide) 240 else 360
        }

        private fun linearTicks(axis: Axis, stepMinutes: Int, calendar: GraphCalendar): List<Tick> {
            val out = mutableListOf(Tick(Tick.Kind.Now, axis.x1, 0))
            val stepMs = stepMinutes * 60_000.0
            var cur = calendar.floorMs(axis.startMs, stepMinutes)
            if (cur < axis.startMs - 1.0) cur += stepMs
            var p = 2
            while (cur < axis.endMs - stepMs * 0.25) {
                out += Tick(Tick.Kind.Clock(cur), axis.x(cur), p)
                cur += stepMs
                p += 1
            }
            return out
        }

        private fun splitTicks(axis: Axis, wide: Boolean): List<Tick> {
            val splitMs = axis.splitMs ?: return emptyList()
            val out = mutableListOf(
                Tick(Tick.Kind.Now, axis.x1, 0),
                Tick(Tick.Kind.Clock(splitMs), axis.x(splitMs), 1),
                Tick(Tick.Kind.Earlier, axis.x0, 2),
            )
            val stepMs = (if (wide) 30 else 60) * 60_000.0
            var cur = splitMs + stepMs
            var p = 3
            while (cur < axis.endMs - stepMs * 0.22) {
                out += Tick(Tick.Kind.Clock(cur), axis.x(cur), p)
                cur += stepMs
                p += 1
            }
            return out
        }

        private fun makeDoneMarks(
            done: List<ProjectTask>,
            axis: Axis,
            x0: Float,
            x1: Float,
            m: Metrics,
        ): List<DoneMark> {
            if (done.isEmpty()) return emptyList()
            val minGap = if (m.hasTicks) 22f else 12f
            val lo = x0 + if (m.hasTicks) 10f else 5f
            val hi = max(lo, (axis.splitX ?: x1) - if (m.hasTicks) 10f else 6f)
            val groups = mutableListOf<MutableList<ProjectTask>>()
            val xs = mutableListOf<Float>()
            for (t in done) {
                val tx = max(lo, min(hi, axis.x(min(t.statusAt.toDouble(), axis.endMs))))
                val last = xs.lastOrNull()
                if (last != null && abs(tx - last) < minGap) {
                    val g = groups.last()
                    g += t
                    val sum = g.fold(0f) { acc, item -> acc + max(lo, min(hi, axis.x(min(item.statusAt.toDouble(), axis.endMs)))) }
                    xs[xs.lastIndex] = sum / g.size
                } else {
                    groups += mutableListOf(t)
                    xs += tx
                }
            }
            return groups.zip(xs).map { (g, x) ->
                DoneMark(id = g.joinToString("-") { it.id }, x = x, count = g.size, taskIds = g.map { it.id })
            }
        }

        private class BranchDraft(
            val lane: Int,
            val task: ProjectTask,
            val y: Float,
            val trueStartX: Float,
            val headX: Float,
            val endX: Float,
            val enters: Boolean,
            var fork: Float,
            var land: Float,
        )

        private fun makeBranches(
            open: List<ProjectTask>,
            axis: Axis,
            nowMs: Double,
            trunkY: Float,
            x0: Float,
            x1: Float,
            rightmostDone: Float,
            width: Float,
            m: Metrics,
        ): List<Branch> {
            if (open.isEmpty()) return emptyList()
            val wide = width >= 520f
            val pitch = m.pitch(open.size)
            val gap = m.gap(open.size)
            val runPerH = if (m.hasTicks) (if (wide) 3.5f else 2.9f) else 1.9f
            val minRun = if (m.hasTicks) (if (wide) 155f else 108f) else 28f
            val waitReserve = if (m.hasTicks) (m.headRadius + 15f) else (m.headRadius + 6f)
            val floorX = if (axis.splitX != null) max(x0, rightmostDone + if (m.hasTicks) 4f else 2f) else x0

            val drafts = open.mapIndexed { i, t ->
                val y = trunkY - gap - i * pitch
                val createdMs = min(t.createdAt.toDouble(), nowMs)
                val enters = createdMs < axis.startMs
                val trueStartX = axis.x(createdMs)
                val headMs = if (t.status == ProjectTaskStatus.Working) nowMs
                else min(((if (t.status == ProjectTaskStatus.WaitingOnYou) t.wait?.at else null) ?: t.statusAt).toDouble(), nowMs)
                val rawHead = axis.x(headMs)
                val headX = if (t.status == ProjectTaskStatus.WaitingOnYou) max(x0 + m.headRadius + 4f, min(rawHead, x1 - waitReserve)) else rawHead
                val endX = if (t.status == ProjectTaskStatus.Working || t.status == ProjectTaskStatus.WaitingOnYou) x1 else headX
                if (enters) {
                    BranchDraft(i, t, y, x0, headX, endX, true, x0, x0)
                } else {
                    val run = max(minRun, (trunkY - y) * runPerH)
                    val maxLand = max(x0 + 8f, headX - m.headRadius - if (m.hasTicks) 3f else 1f)
                    val targetLand = min(maxLand, trueStartX + run * 0.45f)
                    val fork = max(floorX, targetLand - run)
                    val land = min(maxLand, max(targetLand, fork + run * 0.82f))
                    BranchDraft(i, t, y, trueStartX, headX, endX, false, fork, land)
                }
            }

            // Enforce non-crossing invariants: older higher strands satisfy fork_upper < fork_lower and land_upper <= land_lower.
            val minForkGap = if (m.hasTicks) (if (wide) 34f else 24f) else 8f
            val minCurveRun = if (m.hasTicks) 42f else 12f
            if (drafts.size >= 2) {
                for (i in 1 until drafts.size) {
                    if (!drafts[i].enters && !drafts[i - 1].enters && drafts[i].land > drafts[i - 1].land) {
                        val d = drafts[i].land - drafts[i - 1].land
                        drafts[i].land = drafts[i - 1].land
                        drafts[i].fork = max(floorX, drafts[i].fork - d)
                    }
                }
                for (i in drafts.size - 2 downTo 0) {
                    if (!drafts[i].enters && !drafts[i + 1].enters) {
                        val olderFork = drafts[i + 1].fork
                        if (drafts[i].fork < olderFork + minForkGap) {
                            val target = min(max(olderFork + 2f, drafts[i].headX - m.headRadius - minCurveRun), olderFork + minForkGap)
                            if (target > drafts[i].fork) {
                                val d = target - drafts[i].fork
                                drafts[i].fork = target
                                val maxLand = max(target + 6f, drafts[i].headX - m.headRadius - if (m.hasTicks) 3f else 1f)
                                drafts[i].land = min(maxLand, max(target + 6f, drafts[i].land + d * 0.55f))
                            }
                        }
                    }
                }
                for (i in 1 until drafts.size) {
                    if (!drafts[i].enters && !drafts[i - 1].enters) {
                        if (drafts[i].land > drafts[i - 1].land) drafts[i].land = drafts[i - 1].land
                        if (drafts[i].fork >= drafts[i - 1].fork) drafts[i].fork = max(x0, drafts[i - 1].fork - 2f)
                        if (drafts[i].fork > drafts[i].land - 4f) drafts[i].fork = max(x0, drafts[i].land - 4f)
                    }
                }
            }

            return drafts.map { d ->
                val limitX = max(d.fork, d.headX - m.headRadius + 0.5f)
                val spans = d.task.spans.mapNotNull { sp ->
                    val s0 = min(sp.start.toDouble(), nowMs)
                    val s1 = min((sp.end ?: nowMs.toLong()).toDouble(), nowMs)
                    if (s1 <= axis.startMs || s0 >= nowMs) return@mapNotNull null
                    val a = axis.x(s0)
                    val b = min(limitX, axis.x(s1))
                    if (b <= d.fork || a >= limitX) return@mapNotNull null
                    SpanRange(a, max(a, b), sp.end == null && d.task.running && d.task.status == ProjectTaskStatus.Working)
                }
                Branch(
                    id = d.task.id,
                    lane = d.lane,
                    y = d.y,
                    fork = d.fork,
                    land = max(d.fork, d.land),
                    trueStartX = d.trueStartX,
                    head = d.headX,
                    end = d.endX,
                    entersAtEdge = d.enters,
                    spans = spans,
                )
            }
        }
    }
}

/** One pure colour stop along a strand's longitudinal gradient (matches `ProjectGraphPainter.makeStops`). */
data class GraphGradientStop(
    val location: Float,
    val r: Float,
    val g: Float,
    val b: Float,
    val alpha: Float,
)

/** Pure strand colour-stop math ported from `ProjectGraphPainter.swift` so both UI and unit tests share it. */
object ProjectGraphStops {
    private data class Rgb(val r: Double, val g: Double, val b: Double) {
        fun blended(to: Rgb, t: Double) = Rgb(r + (to.r - r) * t, g + (to.g - g) * t, b + (to.b - b) * t)
        fun stop(location: Float, opacity: Double) =
            GraphGradientStop(location, r.toFloat(), g.toFloat(), b.toFloat(), opacity.coerceIn(0.0, 1.0).toFloat())
    }

    fun workStrength(s: ProjectTaskStatus, highContrast: Boolean): Double {
        val boost = if (highContrast) 0.12 else 0.0
        return when (s) {
            ProjectTaskStatus.WaitingOnYou -> 1.0
            ProjectTaskStatus.Working -> min(1.0, 0.82 + boost)
            ProjectTaskStatus.ReadyForReview -> min(1.0, 0.64 + boost)
            ProjectTaskStatus.Done -> min(1.0, 0.40 + boost)
        }
    }

    fun agentPalette(agent: String): PaletteColor = when (agent.lowercase()) {
        "claude" -> LeashPalette.agentClaude
        "codex" -> LeashPalette.agentCodex
        "agy" -> LeashPalette.agentAgy
        else -> LeashPalette.accent
    }

    private fun paletteRgb(p: PaletteColor, dark: Boolean): Rgb {
        val h = if (dark) p.dark else p.light
        return Rgb(((h shr 16) and 0xFF) / 255.0, ((h shr 8) and 0xFF) / 255.0, (h and 0xFF) / 255.0)
    }

    private fun smoothstep(t: Double): Double {
        val c = min(1.0, max(0.0, t))
        return c * c * (3.0 - 2.0 * c)
    }

    /** 6 pt fork fade-in -> seamless trunk-grey-to-agent climb reaching full strength at `trueStartX` -> breath pauses & handoff blends. */
    fun makeStops(
        task: ProjectTask,
        branch: DispatchGraphLayout.Branch,
        axis: DispatchGraphLayout.Axis,
        dark: Boolean,
        highContrast: Boolean,
        dimmed: Boolean,
        selected: Boolean,
    ): List<GraphGradientStop> {
        val xStart = if (branch.entersAtEdge) axis.x0 else branch.fork
        val xEnd = max(xStart + 1f, max(branch.land, branch.head - 4f))
        val dimMult = if (dimmed) (if (highContrast) 0.60 else 0.50) else 1.0
        val trunkOp = ((if (dark) 0.34 else 0.42) + if (highContrast) 0.12 else 0.0) * dimMult
        val fullOp = (if (selected) 1.0 else workStrength(task.status, highContrast)) * dimMult
        val pauseFloor = fullOp * if (highContrast) 0.54 else 0.48
        val fadePx = 22f
        val trunkRgb = paletteRgb(LeashPalette.textTertiary, dark)
        val colorAt = makeAgentColorSampler(task, axis, xStart, xEnd, dark)

        data class Gap(val x0: Float, val x1: Float, val w: Float)
        val gaps = if (branch.spans.size < 2) emptyList() else (0 until branch.spans.size - 1).mapNotNull { i ->
            val w = branch.spans[i + 1].x0 - branch.spans[i].x1
            if (w > 0f) Gap(branch.spans[i].x1, branch.spans[i + 1].x0, w) else null
        }

        fun breathOp(x: Float): Double {
            for (g in gaps) {
                val margin = min(fadePx, g.w * 0.5f + 8f)
                if (x < g.x0 - margin || x > g.x1 + margin) continue
                val minOp = fullOp - (fullOp - pauseFloor) * min(1.0, (g.w / (fadePx * 2f)).toDouble())
                val dist = abs(x - (g.x0 + g.x1) * 0.5f) / max(1f, g.w * 0.5f + margin)
                return fullOp - (fullOp - minOp) * (1.0 - smoothstep(dist.toDouble()))
            }
            return fullOp
        }

        return (0..48).map { i ->
            val frac = i / 48f
            val x = xStart + (xEnd - xStart) * frac
            val agentRgb = colorAt(x)
            if (branch.entersAtEdge) {
                val edge = if (x - xStart < 34f) smoothstep(((x - xStart) / 34f).toDouble()) else 1.0
                val firstX = branch.spans.firstOrNull()?.x0 ?: xEnd
                val op = if (x < firstX) {
                    pauseFloor + (fullOp - pauseFloor) * smoothstep(((x - (firstX - fadePx)) / fadePx).toDouble())
                } else {
                    breathOp(x)
                }
                agentRgb.stop(frac, op * edge)
            } else {
                val forkFade = if (x - xStart < 6f) smoothstep(((x - xStart) / 6f).toDouble()) else 1.0
                val climbEnd = max(xStart + 8f, branch.trueStartX)
                if (x <= climbEnd) {
                    val u = smoothstep(((x - xStart) / (climbEnd - xStart)).toDouble())
                    trunkRgb.blended(agentRgb, u).stop(frac, (trunkOp + (fullOp - trunkOp) * u) * forkFade)
                } else {
                    agentRgb.stop(frac, breathOp(x) * forkFade)
                }
            }
        }
    }

    private fun makeAgentColorSampler(
        task: ProjectTask,
        axis: DispatchGraphLayout.Axis,
        xStart: Float,
        xEnd: Float,
        dark: Boolean,
    ): (Float) -> Rgb {
        data class Stretch(val agent: String, var endMs: Double?)
        val stretches = mutableListOf<Stretch>()
        for (past in task.earlier.sortedBy { it.until }) {
            if (past.until.toDouble() <= axis.startMs) continue
            if (stretches.lastOrNull()?.agent == past.agent) {
                stretches.last().endMs = past.until.toDouble()
            } else {
                stretches += Stretch(past.agent, past.until.toDouble())
            }
        }
        if (stretches.lastOrNull()?.agent == task.agent) {
            stretches.last().endMs = null
        } else {
            stretches += Stretch(task.agent, null)
        }
        val rgbs = stretches.map { paletteRgb(agentPalette(it.agent), dark) }
        if (rgbs.size <= 1) {
            val single = rgbs[0]
            return { single }
        }
        val cuts = stretches.dropLast(1).mapNotNull { s -> s.endMs?.let { min(axis.x(it), xEnd) } }
        val baseHalf = min(14f, max(4f, (xEnd - xStart) * 0.08f))
        val halfWidths = cuts.indices.map { i ->
            val left = if (i > 0) (cuts[i] - cuts[i - 1]) * 0.5f else Float.POSITIVE_INFINITY
            val right = if (i + 1 < cuts.size) (cuts[i + 1] - cuts[i]) * 0.5f else Float.POSITIVE_INFINITY
            min(baseHalf, min(left, right))
        }
        return { x ->
            var cur = rgbs[0]
            var result: Rgb? = null
            for (i in cuts.indices) {
                val cx = cuts[i]
                val hw = halfWidths[i]
                val next = rgbs[i + 1]
                when {
                    hw <= 0.5f -> if (x >= cx) cur = next else break
                    x >= cx + hw -> cur = next
                    x > cx - hw -> {
                        result = cur.blended(next, smoothstep(((x - (cx - hw)) / (2f * hw)).toDouble()))
                        break
                    }
                    else -> break
                }
            }
            result ?: cur
        }
    }
}

/**
 * Short-lived graph transitions (ios `ProjectGraphEvents`): a new strand growing out of the trunk,
 * a finished strand settling into its trunk mark, and existing strands gliding smoothly when lanes shift.
 */
data class ProjectGraphEvents(
    val grown: Map<String, Long> = emptyMap(),
    val shifted: Map<String, Shift> = emptyMap(),
    val finished: Map<String, Long> = emptyMap(),
) {
    data class Shift(val fromY: Float, val atMs: Long)
    data class Marks(val projectId: String, val openOrder: List<String>, val doneIds: Set<String>)

    val isEmpty: Boolean get() = grown.isEmpty() && shifted.isEmpty() && finished.isEmpty()

    fun pruned(nowMs: Long): ProjectGraphEvents = ProjectGraphEvents(
        grown = grown.filterValues { nowMs - it < DRAW_TIME_MS },
        shifted = shifted.filterValues { nowMs - it.atMs < SHIFT_TIME_MS },
        finished = finished.filterValues { nowMs - it < DRAW_TIME_MS },
    )

    fun easeProgress(beganMs: Long?, nowMs: Long, durationMs: Long, live: Boolean, reduceMotion: Boolean): Float {
        if (!live || reduceMotion || beganMs == null) return 1f
        val left = 1.0 - min(1.0, max(0.0, (nowMs - beganMs).toDouble() / durationMs.toDouble()))
        return (1.0 - left * left * left).toFloat()
    }

    fun animatedY(branch: DispatchGraphLayout.Branch, nowMs: Long, live: Boolean, reduceMotion: Boolean): Float {
        if (!live || reduceMotion) return branch.y
        val sh = shifted[branch.id] ?: return branch.y
        return sh.fromY + (branch.y - sh.fromY) * easeProgress(sh.atMs, nowMs, SHIFT_TIME_MS, live, reduceMotion)
    }

    fun transition(old: Marks, new: Marks, prevLayout: DispatchGraphLayout?, nowMs: Long): ProjectGraphEvents {
        if (old.projectId != new.projectId) return ProjectGraphEvents()
        val base = pruned(nowMs)
        val grownNext = base.grown.toMutableMap()
        val shiftedNext = base.shifted.toMutableMap()
        val finishedNext = base.finished.toMutableMap()
        val oldOpen = old.openOrder.toSet()
        val newOpen = new.openOrder.toSet()
        for (id in (newOpen - oldOpen - old.doneIds)) grownNext[id] = nowMs
        for (id in new.doneIds.intersect(oldOpen)) finishedNext[id] = nowMs
        if (prevLayout != null) {
            val prevY = prevLayout.branches.associate { it.id to it.y }
            new.openOrder.forEachIndexed { idx, id ->
                if (id in oldOpen) {
                    val oldIdx = old.openOrder.indexOf(id)
                    val y = prevY[id]
                    if (oldIdx >= 0 && oldIdx != idx && y != null) {
                        shiftedNext[id] = Shift(y, nowMs)
                    }
                }
            }
        }
        return ProjectGraphEvents(grownNext, shiftedNext, finishedNext)
    }

    companion object {
        const val DRAW_TIME_MS: Long = 700L
        const val SHIFT_TIME_MS: Long = 340L
    }
}

/** Caches pure layout and longitudinal gradient stops in 15-second buckets (ios `ProjectGraphCache`). */
class ProjectGraphCache {
    private data class Key(
        val bucketMs: Double,
        val size: GraphSize,
        val metrics: DispatchGraphLayout.Metrics,
        val tasks: List<ProjectTask>,
        val dark: Boolean,
        val highContrast: Boolean,
        val focused: String?,
    )

    private var key: Key? = null
    var layout: DispatchGraphLayout? = null
        private set
    var tasks: Map<String, ProjectTask> = emptyMap()
        private set
    var stops: Map<String, List<GraphGradientStop>> = emptyMap()
        private set

    fun resolved(
        all: List<ProjectTask>,
        nowMs: Double,
        size: GraphSize,
        metrics: DispatchGraphLayout.Metrics,
        dark: Boolean,
        highContrast: Boolean,
        focused: String?,
        calendar: GraphCalendar = GraphCalendar.Utc,
    ): DispatchGraphLayout {
        val bucketMs = kotlin.math.floor(nowMs / 15_000.0) * 15_000.0
        val nextKey = Key(bucketMs, size, metrics, all, dark, highContrast, focused)
        layout?.let { cached -> if (key == nextKey) return cached }
        val made = DispatchGraphLayout.make(all, bucketMs, size, metrics, calendar)
        val map = all.associateBy { it.id }
        val builtStops = HashMap<String, List<GraphGradientStop>>(made.branches.size)
        for (b in made.branches) {
            val t = map[b.id] ?: continue
            val selected = focused == b.id
            val dimmed = focused != null && !selected
            builtStops[b.id] = ProjectGraphStops.makeStops(t, b, made.axis, dark, highContrast, dimmed, selected)
        }
        key = nextKey
        layout = made
        tasks = map
        stops = builtStops
        return made
    }
}
