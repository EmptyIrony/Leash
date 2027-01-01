package dev.leash.personal.ui.projects

import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWaitReason
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

// =============================================================================
// Variant A ("微风") Project Thread Motion — Pure Shared Logic & State Machine
// Ported 1:1 from ios/LeashMac/Projects/MacProjectThreadSpec.swift,
// MacProjectThreadFlight.swift, MacProjectThreadCoordinator.swift, and
// MacProjectThreadCoordinator+Flights.swift.
// =============================================================================

/** 2D point in logical dp/pt stage coordinates (top-left origin, +Y downward). */
data class ThreadPoint(val x: Float, val y: Float)

/** Rectangle in logical dp/pt stage coordinates. */
data class ThreadRect(val left: Float, val top: Float, val width: Float, val height: Float) {
    val right: Float get() = left + width
    val bottom: Float get() = top + height
    val midX: Float get() = left + width * 0.5f
    val midY: Float get() = top + height * 0.5f

    fun insetBy(dx: Float, dy: Float): ThreadRect =
        ThreadRect(left + dx, top + dy, width - dx * 2f, height - dy * 2f)

    fun contains(p: ThreadPoint): Boolean =
        p.x >= left && p.x <= right && p.y >= top && p.y <= bottom

    companion object {
        val Zero = ThreadRect(0f, 0f, 0f, 0f)
    }
}

/** Variant A ("微风") timing, ribbon geometry, and entrance constants (verbatim from `MacProjectThreadSpec`). */
object ProjectThreadSpec {
    object Outgoing {
        const val BASE_DURATION = 0.72
        const val MIN_DURATION = 0.55
        const val MAX_DURATION = 0.75
        const val LENGTH_BASE = 0.72
        const val LENGTH_DIVISOR = 2600.0
        const val HEAD_POWER = 1.8
        const val LAG = 0.12
        const val WIDTH = 1.35f
        const val PEAK_ALPHA = 0.46
        const val SWING = 6.0f
        const val TURNS = 0.9
        const val DECAY = 3.2
        const val AFTER = 0.20
        const val PROFILE_POWER = 1.05
        const val GROW_DURATION = 0.09
        const val FADE_IN_DURATION = 0.07
        const val STAGGER = 0.09
    }

    object Returning {
        const val BASE_DURATION = 0.62
        const val MIN_DURATION = 0.55
        const val MAX_DURATION = 0.75
        const val LENGTH_BASE = 0.78
        const val LENGTH_DIVISOR = 2400.0
        const val WIDTH = 1.25f
        const val PEAK_ALPHA = 0.42
        const val SLACK = 0.16f
        const val MAX_SAG = 92.0f
        const val HOLD = 0.29
        const val AFTER = 0.16
        const val GROW_DURATION = 0.09
        const val FADE_IN_DURATION = 0.08
        const val STAGGER = 0.09
        const val TUG_OFFSET = -2.2f
        const val TUG_DURATION = 0.24
    }

    object Entrance {
        const val ROW_SPRING_DURATION = 0.42
        const val ROW_SPRING_BOUNCE = 0.06
        const val ICON_START_SCALE = 0.35f
        const val ICON_FADE_DURATION = 0.10
        const val TEXT_SLIDE_X = -9.0f
        const val TEXT_FADE_DURATION = 0.20
        const val TEXT_BASE_DELAY = 0.04
        const val TEXT_LINE_STAGGER = 0.035
        const val GAP_EARLY = 0.22
        const val GAP_ROOM_DURATION = 0.36
        const val CARD_GAP_EARLY = 0.0
        const val CARD_GAP_DURATION = 0.26
        const val CARD_EDGE_INSET = 14.0f
        const val CARD_CLIP_DURATION = 0.36
        const val CARD_CLIP_BOUNCE = 0.021
        const val CARD_SCALE_FROM = 0.975f
        const val CARD_SCALE_BOUNCE = 0.042
        const val CARD_FADE_DURATION = 0.12
        const val REDUCE_MOTION_FADE = 0.22
        const val HARD_TIMEOUT = 1.0
        const val ANCHOR_WAIT_LIMIT = 0.14
    }

    const val PORTRAIT_WAVE_SCALE = 0.8
    const val PORTRAIT_ALPHA_SCALE = 0.95
    const val RIBBON_SEGMENTS = 44
    const val ARC_SAMPLES = 240
    const val KEYFRAME_FPS = 60.0

    /** Target anchor offset from task icon center (matches scene.js `left(p)`). */
    fun iconEdge(fromCenter: ThreadPoint, portrait: Boolean): ThreadPoint =
        if (portrait) ThreadPoint(fromCenter.x - 10f, fromCenter.y + 4f) else ThreadPoint(fromCenter.x - 10f, fromCenter.y)

    /** Outgoing origin from live telemetry capsule rect (matches scene.js `pill`). */
    fun capsuleOrigin(from: ThreadRect, portrait: Boolean): ThreadPoint =
        if (portrait) ThreadPoint(from.midX, from.top - 1f) else ThreadPoint(from.right + 1f, from.midY)

    /** Semantic colour choice for a returning flight (agent theme unless waiting/failed/agentDown). */
    sealed interface ThreadColor {
        data class Agent(val agent: String) : ThreadColor
        data class Status(val status: ProjectTaskStatus, val reason: ProjectWaitReason?) : ThreadColor
    }

    fun returnColor(event: ProjectEvent, task: ProjectTask?): ThreadColor {
        if (event.status == ProjectTaskStatus.WaitingOnYou ||
            event.reason == ProjectWaitReason.Failed ||
            event.reason == ProjectWaitReason.AgentDown
        ) {
            return ThreadColor.Status(event.status, event.reason)
        }
        return if (task != null) ThreadColor.Agent(task.agent) else ThreadColor.Status(event.status, event.reason)
    }

    fun outgoingColor(agent: String): ThreadColor = ThreadColor.Agent(agent)
}

/** Pure cubic Bézier parameterized by arc length with unit normals (ios `MacProjectThreadCurve`). */
class ProjectThreadCurve(
    val p0: ThreadPoint,
    val p1: ThreadPoint,
    val p2: ThreadPoint,
    val p3: ThreadPoint,
) {
    private val arcTable: FloatArray
    val length: Float

    init {
        val n = ProjectThreadSpec.ARC_SAMPLES
        val table = FloatArray(n + 1)
        var prev = eval(p0, p1, p2, p3, 0f)
        for (i in 1..n) {
            val cur = eval(p0, p1, p2, p3, i.toFloat() / n.toFloat())
            table[i] = table[i - 1] + hypot((cur.x - prev.x).toDouble(), (cur.y - prev.y).toDouble()).toFloat()
            prev = cur
        }
        arcTable = table
        length = table[n]
    }

    fun point(s: Double): ThreadPoint {
        val clamped = min(1.0, max(0.0, s))
        val n = arcTable.size - 1
        val want = clamped.toFloat() * length
        var lo = 0
        var hi = n
        while (hi - lo > 1) {
            val mid = (lo + hi) ushr 1
            if (arcTable[mid] < want) lo = mid else hi = mid
        }
        val span = max(1e-6f, arcTable[hi] - arcTable[lo])
        val t = (lo + (want - arcTable[lo]) / span) / n.toFloat()
        return eval(p0, p1, p2, p3, t)
    }

    fun normal(s: Double): ThreadPoint {
        val a = point(max(0.0, s - 0.004))
        val b = point(min(1.0, s + 0.004))
        val dx = (b.x - a.x).toDouble()
        val dy = (b.y - a.y).toDouble()
        val l = hypot(dx, dy)
        val denom = if (l > 1e-6) l else 1.0
        return ThreadPoint((-dy / denom).toFloat(), (dx / denom).toFloat())
    }

    companion object {
        private fun eval(p0: ThreadPoint, p1: ThreadPoint, p2: ThreadPoint, p3: ThreadPoint, t: Float): ThreadPoint {
            val u = 1f - t
            val a = u * u * u
            val b = 3f * u * u * t
            val c = 3f * u * t * t
            val d = t * t * t
            return ThreadPoint(
                x = a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                y = a * p0.y + b * p1.y + c * p2.y + d * p3.y,
            )
        }
    }
}

/** One sampled ribbon frame of a thread flight (91 fixed outline vertices when active). */
data class ProjectThreadSample(
    val alpha: Double,
    val head: Double,
    val tail: Double,
    val centerline: List<ThreadPoint>,
    val outlinePoints: List<ThreadPoint>,
)

/** Pure Variant A flight model (outgoing or returning) evaluating exact ribbon geometry at any time `t` (seconds). */
class ProjectThreadFlight private constructor(
    val direction: Direction,
    val curve: ProjectThreadCurve,
    val portrait: Boolean,
    val index: Int,
    val count: Int,
    val landingTime: Double,
    val duration: Double,
    private val sagMagnitude: Float,
    private val sagDirection: Float,
) {
    enum class Direction { Outgoing, Returning }

    fun sample(t: Double): ProjectThreadSample = when (direction) {
        Direction.Outgoing -> sampleOutgoing(t)
        Direction.Returning -> sampleReturning(t)
    }

    private fun sampleOutgoing(t: Double): ProjectThreadSample {
        val o = ProjectThreadSpec.Outgoing
        if (t <= 0.0 || t >= duration) {
            val at = if (t <= 0.0) curve.point(0.0) else curve.point(1.0)
            return collapsedSample(at, if (t <= 0.0) 0.0 else 1.0)
        }
        val head = 1.0 - (1.0 - clamp(t / landingTime)).pow(o.HEAD_POWER)
        val over = clamp((t - landingTime) / o.AFTER)
        val laggedHead = 1.0 - (1.0 - clamp((t - o.LAG) / landingTime)).pow(o.HEAD_POWER)
        val tail = mix(laggedHead, 1.0, smooth01(over))

        val k = index.toDouble() - (count - 1).toDouble() / 2.0
        val side = if (index % 2 == 1) -1.0 else 1.0
        val waveMul = if (portrait) ProjectThreadSpec.PORTRAIT_WAVE_SCALE else 1.0
        val alphaMul = if (portrait) ProjectThreadSpec.PORTRAIT_ALPHA_SCALE else 1.0
        val swing = o.SWING.toDouble() * waveMul * side * exp(-o.DECAY * t / landingTime) * (1.0 + 0.12 * k)
        val phase = 2.2 * t / landingTime + k * 0.9
        val grow = smooth01(t / o.GROW_DURATION)
        val alpha = o.PEAK_ALPHA * alphaMul * smooth01(t / o.FADE_IN_DURATION) * (1.0 - smooth01(over * 1.05))

        return buildRibbon(
            curve = curve,
            tail = tail,
            head = head,
            alpha = alpha,
            offset = { s ->
                (swing * sin(PI * s) * sin(2.0 * PI * o.TURNS * s - phase * PI * 0.5 + 0.6) * 2.0).toFloat()
            },
            width = { q ->
                o.WIDTH * (grow * q.pow(o.PROFILE_POWER)).toFloat()
            },
        )
    }

    private fun sampleReturning(t: Double): ProjectThreadSample {
        val r = ProjectThreadSpec.Returning
        if (t <= 0.0 || t >= duration) {
            val at = if (t <= 0.0) curve.point(0.0) else curve.point(1.0)
            return collapsedSample(at, if (t <= 0.0) 0.0 else 1.0)
        }
        val u = t / landingTime
        val head = cubicBezier(u, 0.52, 0.02, 0.22, 1.0)
        val tailSpan = max(1e-6, landingTime + r.AFTER - r.HOLD * landingTime)
        val tail = cubicBezier((t - r.HOLD * landingTime) / tailSpan, 0.50, 0.0, 0.35, 1.0)
        val over = clamp((t - landingTime) / r.AFTER)

        val tight = smooth01((u - 0.18) / 0.62)
        val alphaMul = if (portrait) ProjectThreadSpec.PORTRAIT_ALPHA_SCALE else 1.0
        val grow = smooth01(t / r.GROW_DURATION)
        val alpha = r.PEAK_ALPHA * alphaMul * smooth01(t / r.FADE_IN_DURATION) * (1.0 - smooth01(over))

        return buildRibbon(
            curve = curve,
            tail = tail,
            head = head,
            alpha = alpha,
            offset = { s ->
                sagDirection * sagMagnitude * (1.0 - tight).toFloat() * max(0.0, sin(PI * s)).pow(1.15).toFloat()
            },
            width = { q ->
                val shape = 0.30 + 0.70 * max(0.0, sin(PI * clamp(0.08 + 0.86 * q))).pow(0.8)
                r.WIDTH * (grow * shape).toFloat()
            },
        )
    }

    companion object {
        fun outgoing(
            from: ThreadPoint,
            to: ThreadPoint,
            portrait: Boolean,
            index: Int = 0,
            count: Int = 1,
        ): ProjectThreadFlight {
            val dx = to.x - from.x
            val dy = to.y - from.y
            val k = (index.toDouble() - (count - 1).toDouble() / 2.0).toFloat()
            val c = if (portrait) {
                ProjectThreadCurve(
                    p0 = from,
                    p1 = ThreadPoint(from.x + k * 26f, from.y + dy * 0.46f),
                    p2 = ThreadPoint(to.x - 118f - k * 14f, to.y - dy * 0.13f),
                    p3 = to,
                )
            } else {
                ProjectThreadCurve(
                    p0 = from,
                    p1 = ThreadPoint(from.x + dx * (0.94f - 0.05f * k), from.y),
                    p2 = ThreadPoint(to.x - dx * (0.30f + 0.05f * k), to.y),
                    p3 = to,
                )
            }
            val o = ProjectThreadSpec.Outgoing
            val tLand = clamp(o.BASE_DURATION * (o.LENGTH_BASE + c.length.toDouble() / o.LENGTH_DIVISOR), o.MIN_DURATION, o.MAX_DURATION)
            return ProjectThreadFlight(
                direction = Direction.Outgoing,
                curve = c,
                portrait = portrait,
                index = index,
                count = count,
                landingTime = tLand,
                duration = tLand + o.AFTER,
                sagMagnitude = 0f,
                sagDirection = 1f,
            )
        }

        fun returning(
            from: ThreadPoint,
            to: ThreadPoint,
            portrait: Boolean,
            index: Int = 0,
            count: Int = 1,
        ): ProjectThreadFlight {
            val dx = to.x - from.x
            val dy = to.y - from.y
            val k = (index.toDouble() - (count - 1).toDouble() / 2.0).toFloat()
            val c = if (portrait) {
                ProjectThreadCurve(
                    p0 = from,
                    p1 = ThreadPoint(from.x - 150f - k * 16f, from.y + dy * 0.10f),
                    p2 = ThreadPoint(to.x - 6f + k * 14f, to.y - dy * 0.52f),
                    p3 = to,
                )
            } else {
                ProjectThreadCurve(
                    p0 = from,
                    p1 = ThreadPoint(from.x + dx * (0.45f - 0.04f * k), from.y + dy * 0.06f),
                    p2 = ThreadPoint(to.x - dx * (0.45f + 0.04f * k), to.y - dy * 0.06f),
                    p3 = to,
                )
            }
            val r = ProjectThreadSpec.Returning
            val tLand = clamp(r.BASE_DURATION * (r.LENGTH_BASE + c.length.toDouble() / r.LENGTH_DIVISOR), r.MIN_DURATION, r.MAX_DURATION)
            val chord = hypot(dx.toDouble(), dy.toDouble()).toFloat()
            val sag = min(r.MAX_SAG, chord * r.SLACK) * (1f + 0.08f * k)
            val midNormal = c.normal(0.5)
            val dir = if (portrait) 1f else if (midNormal.y >= 0f) 1f else -1f
            return ProjectThreadFlight(
                direction = Direction.Returning,
                curve = c,
                portrait = portrait,
                index = index,
                count = count,
                landingTime = tLand,
                duration = tLand + r.AFTER,
                sagMagnitude = sag,
                sagDirection = dir,
            )
        }

        private fun buildRibbon(
            curve: ProjectThreadCurve,
            tail: Double,
            head: Double,
            alpha: Double,
            offset: (Double) -> Float,
            width: (Double) -> Float,
        ): ProjectThreadSample {
            val n = ProjectThreadSpec.RIBBON_SEGMENTS
            if (head - tail < 0.0008) {
                return collapsedSample(curve.point(head), head)
            }
            val center = ArrayList<ThreadPoint>(n + 1)
            for (i in 0..n) {
                val s = mix(tail, head, i.toDouble() / n.toDouble())
                val p = curve.point(s)
                val m = curve.normal(s)
                val o = offset(s)
                center.add(ThreadPoint(p.x + m.x * o, p.y + m.y * o))
            }
            val left = ArrayList<ThreadPoint>(n + 1)
            val right = ArrayList<ThreadPoint>(n + 1)
            for (i in 0..n) {
                val a = center[max(0, i - 1)]
                val b = center[min(n, i + 1)]
                val dx = (b.x - a.x).toDouble()
                val dy = (b.y - a.y).toDouble()
                val l = hypot(dx, dy)
                val denom = if (l > 1e-6) l else 1.0
                val halfW = width(i.toDouble() / n.toDouble()) * 0.5
                val nx = (-dy / denom * halfW).toFloat()
                val ny = (dx / denom * halfW).toFloat()
                left.add(ThreadPoint(center[i].x + nx, center[i].y + ny))
                right.add(ThreadPoint(center[i].x - nx, center[i].y - ny))
            }
            val h = center[n]
            val g = center[n - 1]
            val tdx = (h.x - g.x).toDouble()
            val tdy = (h.y - g.y).toDouble()
            val tl = hypot(tdx, tdy)
            val tDenom = if (tl > 1e-6) tl else 1.0
            val r = width(1.0) * 0.5
            val tip = ThreadPoint((h.x + tdx / tDenom * r).toFloat(), (h.y + tdy / tDenom * r).toFloat())

            val outline = ArrayList<ThreadPoint>(2 * (n + 1) + 1)
            for (i in 0..n) outline.add(left[i])
            outline.add(tip)
            for (i in n downTo 0) outline.add(right[i])
            return ProjectThreadSample(alpha = alpha, head = head, tail = tail, centerline = center, outlinePoints = outline)
        }

        private fun collapsedSample(point: ThreadPoint, s: Double): ProjectThreadSample {
            val n = ProjectThreadSpec.RIBBON_SEGMENTS
            val total = 2 * (n + 1) + 1
            val outline = List(total) { point }
            return ProjectThreadSample(alpha = 0.0, head = s, tail = s, centerline = listOf(point), outlinePoints = outline)
        }

        fun clamp(x: Double, a: Double = 0.0, b: Double = 1.0): Double = min(b, max(a, x))

        fun mix(a: Double, b: Double, t: Double): Double = a + (b - a) * t

        fun smooth01(t: Double): Double {
            val c = clamp(t)
            return c * c * (3.0 - 2.0 * c)
        }

        fun cubicBezier(x: Double, x1: Double, y1: Double, x2: Double, y2: Double): Double {
            val cx = clamp(x)
            var lo = 0.0
            var hi = 1.0
            repeat(30) {
                val mid = (lo + hi) * 0.5
                if (bezierComponent(x1, x2, mid) < cx) lo = mid else hi = mid
            }
            return bezierComponent(y1, y2, (lo + hi) * 0.5)
        }

        private fun bezierComponent(a: Double, b: Double, t: Double): Double {
            val u = 1.0 - t
            return 3.0 * a * t * u * u + 3.0 * b * t * t * u + t * t * t
        }
    }
}

/** Handle to cancel a scheduled delayed callback. */
fun interface ThreadScheduleHandle {
    fun cancel()
}

/**
 * Pure platform-independent state machine for Variant A thread flights and row/card staging
 * (ported 1:1 from `MacProjectThreadCoordinator.swift` + `+Flights.swift`).
 */
class ProjectThreadStateMachine(
    private val clockSec: () -> Double,
    private val scheduleAfter: (delaySec: Double, action: () -> Unit) -> ThreadScheduleHandle,
) {
    data class Context(
        val projectId: String = "",
        val coordinatorSessionId: String? = null,
        val isOpen: Boolean = false,
        val isWindowVisible: Boolean = true,
        val isPortrait: Boolean = false,
        val isSplit: Boolean = true,
        val tabIsTasks: Boolean = true,
        val taskId: String? = null,
        val transcriptPinned: Boolean = true,
        val reduceMotion: Boolean = false,
        val stageWidth: Float = 0f,
        val stageHeight: Float = 0f,
        val isDraggingDivider: Boolean = false,
    ) {
        val canPlay: Boolean
            get() = isOpen &&
                isWindowVisible &&
                (!isPortrait || isSplit) &&
                tabIsTasks &&
                taskId == null &&
                transcriptPinned &&
                !isDraggingDivider
    }

    data class RowGeometry(
        val slotFrame: ThreadRect,
        val naturalHeight: Float,
        val iconOffset: ThreadPoint,
    )

    data class TaskEntrance(
        val gapOpen: Boolean,
        val landed: Boolean,
        val reduceMotion: Boolean,
        val agent: String,
    )

    data class CardGeometry(
        val slotFrame: ThreadRect,
        val topGap: Float,
        val cardHeight: Float,
    ) {
        val naturalHeight: Float get() = topGap + cardHeight
    }

    data class CardEntrance(
        val gapOpen: Boolean,
        val landed: Boolean,
        val portrait: Boolean,
        val reduceMotion: Boolean,
        val upwardFraction: Float = 0f,
        val arrivalYInCard: Float = ProjectThreadSpec.Entrance.CARD_EDGE_INSET,
    )

    data class TaskDeparture(
        val id: PlatformUuid,
        val agent: String,
        val reduceMotion: Boolean,
    )

    data class CapsuleTintPulse(
        val id: PlatformUuid,
        val agent: String,
    )

    private data class OutgoingItem(val id: String, val agent: String)
    private data class PendingOutgoing(val items: List<OutgoingItem>, val portrait: Boolean, val createdAtSec: Double)

    private data class ReturnItem(val taskId: String, val event: ProjectEvent, val task: ProjectTask?, val origin: ThreadPoint)
    private data class PendingReturn(val messageId: PlatformUuid, val items: List<ReturnItem>, val portrait: Boolean, val createdAtSec: Double)

    var context: Context = Context()
        private set
    var currentProject: Project? = null

    var stagedTasks: Map<String, TaskEntrance> = emptyMap()
        private set
    var stagedCards: Map<PlatformUuid, CardEntrance> = emptyMap()
        private set
    var departingTasks: Map<String, TaskDeparture> = emptyMap()
        private set
    var capsuleTint: CapsuleTintPulse? = null
        private set

    var hardTimeoutSeconds: Double = ProjectThreadSpec.Entrance.HARD_TIMEOUT
    var anchorWaitSeconds: Double = ProjectThreadSpec.Entrance.ANCHOR_WAIT_LIMIT

    private val rowGeometries = HashMap<String, RowGeometry>()
    private val capsuleFrames = HashMap<String, ThreadRect>()
    private val cardLandingPoints = HashMap<PlatformUuid, ThreadPoint>()
    private val cardGeometries = HashMap<PlatformUuid, CardGeometry>()
    private var thinkingOriginPoint: ThreadPoint? = null
    private var paneViewport: ThreadRect = ThreadRect.Zero
    private var transcriptContentBottom: Float? = null

    private var pendingOutgoing: PendingOutgoing? = null
    private var pendingReturn: PendingReturn? = null
    private val scheduledHandles = mutableListOf<ThreadScheduleHandle>()
    internal val scheduledCount: Int get() = scheduledHandles.size
    var activeFlightCount: Int = 0
        private set

    var onFlightLaunched: ((flight: ProjectThreadFlight, color: ProjectThreadSpec.ThreadColor, delaySec: Double) -> Unit)? = null
    var onInterruptFlights: (() -> Unit)? = null
    var onStateChanged: (() -> Unit)? = null

    val isBusy: Boolean
        get() = stagedTasks.isNotEmpty() || stagedCards.isNotEmpty() || departingTasks.isNotEmpty() ||
            capsuleTint != null || pendingOutgoing != null || pendingReturn != null || activeFlightCount > 0

    fun isTaskStaged(taskId: String?): Boolean = taskId != null && taskId in stagedTasks
    fun taskEntrance(taskId: String): TaskEntrance? = stagedTasks[taskId]
    fun cardEntrance(messageId: PlatformUuid): CardEntrance? = stagedCards[messageId]
    fun taskDeparture(taskId: String): TaskDeparture? = departingTasks[taskId]

    fun noteFlightFinished() {
        if (activeFlightCount > 0) activeFlightCount -= 1
    }

    fun updateContext(next: Context) {
        val prev = context
        context = next
        val switchedProject = prev.projectId != next.projectId
        val switchedSession = prev.coordinatorSessionId != next.coordinatorSessionId
        val switchedLayout = prev.isPortrait != next.isPortrait
        val resized = prev.stageWidth > 0f && prev.stageHeight > 0f &&
            next.stageWidth > 0f && next.stageHeight > 0f &&
            (abs(prev.stageWidth - next.stageWidth) > 2f || abs(prev.stageHeight - next.stageHeight) > 2f)
        if (isBusy && (!next.canPlay || switchedProject || switchedSession || switchedLayout || resized)) {
            interrupt()
        }
    }

    fun reportPaneViewport(rect: ThreadRect) {
        paneViewport = rect
    }

    fun reportTranscriptContentBottom(bottomY: Float?) {
        transcriptContentBottom = bottomY?.takeIf { it > 1f }
    }

    fun reportCapsuleFrame(sessionId: String, rect: ThreadRect?) {
        if (rect != null && rect.width > 1f && rect.height > 1f) {
            capsuleFrames[sessionId] = rect
        } else {
            capsuleFrames.remove(sessionId)
        }
    }

    fun reportThinkingOrigin(point: ThreadPoint?) {
        thinkingOriginPoint = point
    }

    fun reportCardGeometry(messageId: PlatformUuid, geo: CardGeometry?) {
        if (geo != null) {
            cardGeometries[messageId] = geo
            if (pendingReturn?.messageId == messageId) {
                tryLaunchPendingReturn(force = false)
            }
        } else {
            cardGeometries.remove(messageId)
        }
    }

    fun reportCardLandingPoint(messageId: PlatformUuid, point: ThreadPoint?) {
        if (point != null) {
            cardLandingPoints[messageId] = point
            if (pendingReturn?.messageId == messageId) {
                tryLaunchPendingReturn(force = false)
            }
        } else {
            cardLandingPoints.remove(messageId)
        }
    }

    fun reportRowGeometry(taskId: String, geo: RowGeometry?) {
        if (geo != null) {
            rowGeometries[taskId] = geo
            if (pendingOutgoing != null) {
                tryLaunchPendingOutgoing(force = false)
            }
        } else {
            rowGeometries.remove(taskId)
        }
    }

    fun handleLiveBoardTasks(projectId: String, taskIds: List<String>, project: Project) {
        currentProject = project
        if (projectId != context.projectId || !context.canPlay) return

        val idSet = taskIds.toSet()
        val orderedTasks = (
            project.tasksByStatus(ProjectTaskStatus.WaitingOnYou) +
                project.tasksByStatus(ProjectTaskStatus.Working) +
                project.tasksByStatus(ProjectTaskStatus.ReadyForReview)
            ).filter { it.id in idSet && it.id !in stagedTasks }

        if (orderedTasks.isEmpty()) return

        if (context.reduceMotion) {
            runReduceMotionOutgoing(orderedTasks)
            return
        }

        val nextStaged = stagedTasks.toMutableMap()
        for (task in orderedTasks) {
            nextStaged[task.id] = TaskEntrance(gapOpen = false, landed = false, reduceMotion = false, agent = task.agent)
        }
        stagedTasks = nextStaged
        notifyChanged()

        val items = orderedTasks.map { OutgoingItem(it.id, it.agent) }
        val existing = pendingOutgoing
        pendingOutgoing = if (existing != null) {
            val existingIds = existing.items.mapTo(HashSet()) { it.id }
            PendingOutgoing(existing.items + items.filter { it.id !in existingIds }, context.isPortrait, existing.createdAtSec)
        } else {
            PendingOutgoing(items, context.isPortrait, clockSec())
        }

        val batchIds = items.map { it.id }
        schedule(anchorWaitSeconds) { tryLaunchPendingOutgoing(force = true) }
        schedule(hardTimeoutSeconds) { enforceOutgoingTimeout(batchIds) }
        tryLaunchPendingOutgoing(force = false)
    }

    fun handleLiveReturn(sessionId: String, messageId: PlatformUuid, events: List<ProjectEvent>) {
        val expectedSid = context.coordinatorSessionId ?: return
        if (sessionId != expectedSid || !context.canPlay || messageId in stagedCards) return

        val seen = HashSet<String>()
        val visibleItems = mutableListOf<ReturnItem>()
        for (event in events) {
            if (!seen.add(event.taskId)) continue
            val geo = rowGeometries[event.taskId] ?: continue
            val iconCenter = ThreadPoint(geo.slotFrame.left + geo.iconOffset.x, geo.slotFrame.top + geo.iconOffset.y)
            if (!isPointVisibleInPane(iconCenter)) continue
            val origin = ProjectThreadSpec.iconEdge(iconCenter, context.isPortrait)
            val task = currentProject?.tasks?.firstOrNull { it.id == event.taskId }
            visibleItems += ReturnItem(event.taskId, event, task, origin)
        }
        if (visibleItems.isEmpty()) return

        if (context.reduceMotion) {
            runReduceMotionReturn(messageId, visibleItems)
            return
        }

        pendingReturn?.let { prev ->
            if (prev.messageId != messageId) {
                stagedCards = stagedCards - prev.messageId
            }
        }
        stagedCards = stagedCards + (
            messageId to CardEntrance(
                gapOpen = false,
                landed = false,
                portrait = context.isPortrait,
                reduceMotion = false,
            )
        )
        pendingReturn = PendingReturn(messageId, visibleItems, context.isPortrait, clockSec())
        notifyChanged()

        schedule(anchorWaitSeconds) { tryLaunchPendingReturn(force = true) }
        schedule(hardTimeoutSeconds) { enforceReturnTimeout(messageId) }
        tryLaunchPendingReturn(force = false)
    }

    fun interrupt() {
        for (h in scheduledHandles) h.cancel()
        scheduledHandles.clear()
        pendingOutgoing = null
        pendingReturn = null
        activeFlightCount = 0
        onInterruptFlights?.invoke()
        val hadState = stagedTasks.isNotEmpty() || stagedCards.isNotEmpty() || departingTasks.isNotEmpty() || capsuleTint != null
        stagedTasks = emptyMap()
        stagedCards = emptyMap()
        departingTasks = emptyMap()
        capsuleTint = null
        if (hadState) notifyChanged()
    }

    private fun tryLaunchPendingOutgoing(force: Boolean) {
        val batch = pendingOutgoing ?: return
        if (!context.canPlay) {
            revealTasksImmediately(batch.items.map { it.id })
            pendingOutgoing = null
            return
        }
        val allReady = batch.items.all { item ->
            val geo = rowGeometries[item.id]
            geo != null && geo.naturalHeight > 1f
        }
        if (!allReady && !force) return
        pendingOutgoing = null

        val origin = resolveOutgoingOrigin(batch.portrait)
        if (origin == null) {
            revealTasksImmediately(batch.items.map { it.id })
            return
        }

        data class Measured(val order: Int, val id: String, val agent: String, val geo: RowGeometry)
        val measured = mutableListOf<Measured>()
        val missingIds = mutableListOf<String>()
        batch.items.forEachIndexed { idx, item ->
            val geo = rowGeometries[item.id]
            if (geo != null) measured += Measured(idx, item.id, item.agent, geo) else missingIds += item.id
        }
        revealTasksImmediately(missingIds)

        val sorted = measured.sortedWith { a, b ->
            if (abs(a.geo.slotFrame.top - b.geo.slotFrame.top) > 1f) {
                a.geo.slotFrame.top.compareTo(b.geo.slotFrame.top)
            } else {
                a.order.compareTo(b.order)
            }
        }
        var stackedHeight = 0f
        data class Launchable(val id: String, val agent: String, val target: ThreadPoint)
        val launchable = mutableListOf<Launchable>()
        val offscreenIds = mutableListOf<String>()
        for (entry in sorted) {
            val finalMinY = entry.geo.slotFrame.top + stackedHeight
            if (stagedTasks[entry.id]?.gapOpen == false) {
                stackedHeight += entry.geo.naturalHeight
            }
            val iconCenter = ThreadPoint(entry.geo.slotFrame.left + entry.geo.iconOffset.x, finalMinY + entry.geo.iconOffset.y)
            if (isPointVisibleInPane(iconCenter)) {
                launchable += Launchable(entry.id, entry.agent, ProjectThreadSpec.iconEdge(iconCenter, batch.portrait))
            } else {
                offscreenIds += entry.id
            }
        }
        revealTasksImmediately(offscreenIds)
        if (launchable.isEmpty()) return

        val count = launchable.size
        val elapsed = max(0.0, clockSec() - batch.createdAtSec)
        val remainingBudget = max(0.05, hardTimeoutSeconds - elapsed - 0.04)
        val flights = launchable.mapIndexed { i, item ->
            ProjectThreadFlight.outgoing(origin, item.target, batch.portrait, index = i, count = count)
        }
        val maxLand = flights.maxOfOrNull { it.landingTime } ?: ProjectThreadSpec.Outgoing.BASE_DURATION
        val stagger = if (count > 1) {
            min(ProjectThreadSpec.Outgoing.STAGGER, max(0.03, (remainingBudget - maxLand) / (count - 1).toDouble()))
        } else 0.0

        val firstHit = min(remainingBudget, flights[0].landingTime)
        val gapDelay = max(0.0, firstHit - ProjectThreadSpec.Entrance.GAP_EARLY)
        val launchIds = launchable.map { it.id }
        schedule(gapDelay) {
            val updated = stagedTasks.toMutableMap()
            var changed = false
            for (id in launchIds) {
                val cur = updated[id]
                if (cur != null && !cur.gapOpen) {
                    updated[id] = cur.copy(gapOpen = true)
                    changed = true
                }
            }
            if (changed) {
                stagedTasks = updated
                notifyChanged()
            }
        }

        launchable.forEachIndexed { i, item ->
            val flight = flights[i]
            val delay = i.toDouble() * stagger
            val color = ProjectThreadSpec.outgoingColor(item.agent)
            activeFlightCount += 1
            onFlightLaunched?.invoke(flight, color, delay)

            val hit = min(remainingBudget, delay + flight.landingTime)
            schedule(hit) {
                val cur = stagedTasks[item.id] ?: return@schedule
                stagedTasks = stagedTasks + (item.id to cur.copy(gapOpen = true, landed = true))
                notifyChanged()
            }
            schedule(hit + 0.65) {
                if (item.id in stagedTasks) {
                    stagedTasks = stagedTasks - item.id
                    notifyChanged()
                }
            }
        }
    }

    private data class ResolvedCardLanding(
        val point: ThreadPoint,
        val upwardFraction: Float,
        val arrivalYInCard: Float,
    )

    private fun resolveCardLanding(messageId: PlatformUuid): ResolvedCardLanding? {
        val geo = cardGeometries[messageId]
        if (geo != null && geo.slotFrame.width > 1f && geo.cardHeight > 1f) {
            val naturalH = geo.naturalHeight
            val remainingH = max(0f, naturalH - geo.slotFrame.height)
            val bottomLimit = transcriptContentBottom
            val overflow = if (bottomLimit != null && remainingH > 0.5f) {
                max(0f, geo.slotFrame.bottom + remainingH - bottomLimit)
            } else {
                0f
            }
            val finalSlotTop = geo.slotFrame.top - overflow
            val finalCardTop = finalSlotTop + geo.topGap
            val finalCardBottom = finalCardTop + geo.cardHeight
            val inset = min(ProjectThreadSpec.Entrance.CARD_EDGE_INSET, geo.cardHeight * 0.5f)
            val minY = finalCardTop + inset
            val maxY = max(minY, finalCardBottom - inset)
            val landingY = geo.slotFrame.top.coerceIn(minY, maxY)
            val upFrac = if (remainingH > 0.5f) (overflow / remainingH).coerceIn(0f, 1f) else 0f
            return ResolvedCardLanding(
                point = ThreadPoint(geo.slotFrame.right + 1f, landingY),
                upwardFraction = upFrac,
                arrivalYInCard = (landingY - finalCardTop).coerceIn(0f, geo.cardHeight),
            )
        }
        val pt = cardLandingPoints[messageId] ?: return null
        return ResolvedCardLanding(
            point = pt,
            upwardFraction = 0f,
            arrivalYInCard = ProjectThreadSpec.Entrance.CARD_EDGE_INSET,
        )
    }

    private fun tryLaunchPendingReturn(force: Boolean) {
        val pending = pendingReturn ?: return
        if (!context.canPlay) {
            stagedCards = stagedCards - pending.messageId
            pendingReturn = null
            notifyChanged()
            return
        }
        val resolved = resolveCardLanding(pending.messageId)
        if (resolved == null) {
            if (force) {
                stagedCards = stagedCards - pending.messageId
                pendingReturn = null
                notifyChanged()
            }
            return
        }
        pendingReturn = null

        val target = resolved.point
        stagedCards[pending.messageId]?.let { cur ->
            stagedCards = stagedCards + (
                pending.messageId to cur.copy(
                    upwardFraction = resolved.upwardFraction,
                    arrivalYInCard = resolved.arrivalYInCard,
                )
            )
            notifyChanged()
        }

        val count = pending.items.size
        val elapsed = max(0.0, clockSec() - pending.createdAtSec)
        val remainingBudget = max(0.05, hardTimeoutSeconds - elapsed - 0.04)
        val flights = pending.items.mapIndexed { i, item ->
            ProjectThreadFlight.returning(item.origin, target, pending.portrait, index = i, count = count)
        }
        val maxLand = flights.maxOfOrNull { it.landingTime } ?: ProjectThreadSpec.Returning.BASE_DURATION
        val stagger = if (count > 1) {
            min(ProjectThreadSpec.Returning.STAGGER, max(0.03, (remainingBudget - maxLand) / (count - 1).toDouble()))
        } else 0.0

        pending.items.forEachIndexed { i, item ->
            val flight = flights[i]
            val delay = i.toDouble() * stagger
            val color = ProjectThreadSpec.returnColor(item.event, item.task)
            activeFlightCount += 1
            onFlightLaunched?.invoke(flight, color, delay)

            val tugAt = delay + flight.landingTime * ProjectThreadSpec.Returning.HOLD
            val tugId = randomUuid()
            val agent = item.task?.agent ?: "claude"
            schedule(tugAt) {
                departingTasks = departingTasks + (item.taskId to TaskDeparture(tugId, agent, reduceMotion = false))
                notifyChanged()
            }
            schedule(tugAt + ProjectThreadSpec.Returning.TUG_DURATION + 0.06) {
                if (departingTasks[item.taskId]?.id == tugId) {
                    departingTasks = departingTasks - item.taskId
                    notifyChanged()
                }
            }
        }

        val firstArrival = flights.indices.minOf { i -> i.toDouble() * stagger + flights[i].landingTime }
        val openAt = min(remainingBudget, max(0.0, firstArrival - ProjectThreadSpec.Entrance.CARD_GAP_EARLY))
        schedule(openAt) {
            val cur = stagedCards[pending.messageId] ?: return@schedule
            stagedCards = stagedCards + (pending.messageId to cur.copy(gapOpen = true, landed = true))
            notifyChanged()
        }
        schedule(openAt + 0.65) {
            if (pending.messageId in stagedCards) {
                stagedCards = stagedCards - pending.messageId
                notifyChanged()
            }
        }
    }

    private fun resolveOutgoingOrigin(portrait: Boolean): ThreadPoint? {
        val sid = context.coordinatorSessionId
        val rect = sid?.let { capsuleFrames[it] }
        if (rect != null && rect.width > 1f && rect.height > 1f) {
            val pt = ProjectThreadSpec.capsuleOrigin(rect, portrait)
            val stageBounds = ThreadRect(0f, 0f, context.stageWidth, context.stageHeight).insetBy(-8f, -8f)
            if ((context.stageWidth <= 0f || context.stageHeight <= 0f) || stageBounds.contains(pt)) {
                return pt
            }
        }
        val fallback = thinkingOriginPoint ?: return null
        val stageBounds = ThreadRect(0f, 0f, context.stageWidth, context.stageHeight).insetBy(-8f, -8f)
        if ((context.stageWidth <= 0f || context.stageHeight <= 0f) || stageBounds.contains(fallback)) {
            return fallback
        }
        return null
    }

    private fun isPointVisibleInPane(point: ThreadPoint): Boolean {
        if (paneViewport.width <= 1f || paneViewport.height <= 1f) return true
        return paneViewport.insetBy(-8f, -8f).contains(point)
    }

    private fun runReduceMotionOutgoing(tasks: List<ProjectTask>) {
        val first = tasks.firstOrNull() ?: return
        val pulse = CapsuleTintPulse(randomUuid(), first.agent)
        capsuleTint = pulse
        val next = stagedTasks.toMutableMap()
        for (t in tasks) {
            next[t.id] = TaskEntrance(gapOpen = true, landed = false, reduceMotion = true, agent = t.agent)
        }
        stagedTasks = next
        notifyChanged()

        val ids = tasks.map { it.id }
        schedule(0.02) {
            val updated = stagedTasks.toMutableMap()
            var changed = false
            for (id in ids) {
                val cur = updated[id]
                if (cur != null && !cur.landed) {
                    updated[id] = cur.copy(landed = true)
                    changed = true
                }
            }
            if (changed) {
                stagedTasks = updated
                notifyChanged()
            }
        }
        schedule(0.65) {
            if (capsuleTint?.id == pulse.id) capsuleTint = null
            stagedTasks = stagedTasks - ids.toSet()
            notifyChanged()
        }
    }

    private fun runReduceMotionReturn(messageId: PlatformUuid, items: List<ReturnItem>) {
        val pulseId = randomUuid()
        val depNext = departingTasks.toMutableMap()
        for (item in items) {
            depNext[item.taskId] = TaskDeparture(pulseId, item.task?.agent ?: "claude", reduceMotion = true)
        }
        departingTasks = depNext
        stagedCards = stagedCards + (
            messageId to CardEntrance(
                gapOpen = true,
                landed = false,
                portrait = context.isPortrait,
                reduceMotion = true,
            )
        )
        notifyChanged()

        schedule(0.02) {
            val cur = stagedCards[messageId] ?: return@schedule
            stagedCards = stagedCards + (messageId to cur.copy(landed = true))
            notifyChanged()
        }
        schedule(0.65) {
            stagedCards = stagedCards - messageId
            val depClean = departingTasks.toMutableMap()
            for (item in items) {
                if (depClean[item.taskId]?.id == pulseId) depClean.remove(item.taskId)
            }
            departingTasks = depClean
            notifyChanged()
        }
    }

    private fun revealTasksImmediately(ids: List<String>) {
        if (ids.isEmpty()) return
        val remaining = stagedTasks - ids.toSet()
        if (remaining.size != stagedTasks.size) {
            stagedTasks = remaining
            notifyChanged()
        }
    }

    private fun enforceOutgoingTimeout(taskIds: List<String>) {
        val stuck = taskIds.filter { stagedTasks[it]?.landed == false }
        if (stuck.isNotEmpty()) {
            stagedTasks = stagedTasks - stuck.toSet()
            notifyChanged()
        }
    }

    private fun enforceReturnTimeout(messageId: PlatformUuid) {
        val cur = stagedCards[messageId]
        if (cur != null && (!cur.gapOpen || !cur.landed)) {
            if (pendingReturn?.messageId == messageId) pendingReturn = null
            stagedCards = stagedCards - messageId
            notifyChanged()
        }
    }

    /** Keeps the handle for [interrupt] only until [action] runs, so a project that stays open does not collect them. */
    private fun schedule(delaySec: Double, action: () -> Unit) {
        var handle: ThreadScheduleHandle? = null
        var ran = false
        val made = scheduleAfter(max(0.0, delaySec)) {
            ran = true
            handle?.let { scheduledHandles.remove(it) }
            action()
        }
        handle = made
        // a scheduler may run it at once
        if (!ran) scheduledHandles += made
    }

    private fun notifyChanged() {
        onStateChanged?.invoke()
    }
}
