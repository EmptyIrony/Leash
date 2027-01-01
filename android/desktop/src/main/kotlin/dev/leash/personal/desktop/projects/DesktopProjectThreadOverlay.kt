package dev.leash.personal.desktop.projects

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashDesignColors
import dev.leash.personal.ui.projects.ProjectThreadFlight
import dev.leash.personal.ui.projects.ProjectThreadSpec
import dev.leash.personal.ui.projects.ProjectThreadStateMachine
import dev.leash.personal.ui.projects.ThreadPoint
import dev.leash.personal.ui.projects.ThreadRect
import dev.leash.personal.ui.projects.ThreadScheduleHandle
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Compose Desktop host for Variant A ("微风") project thread flights, ported from
 * `ios/LeashMac/Projects/MacProjectThreadHostView.swift` and `MacProjectThreadViews.swift`.
 *
 * - Zero redraws and zero `withFrameNanos` loops when no flight is active.
 * - Flights animate strictly in the Canvas draw phase so the transcript and task list never recompose per frame.
 * - Click-through overlay; never intercepts pointer events.
 */
internal class DesktopProjectThreads(
    private val scope: CoroutineScope,
    private val clockSec: () -> Double = { System.nanoTime() / 1_000_000_000.0 },
    scheduleAfter: ((delaySec: Double, action: () -> Unit) -> ThreadScheduleHandle)? = null,
) {
    data class ActiveFlight(
        val id: Long,
        val flight: ProjectThreadFlight,
        val colorSpec: ProjectThreadSpec.ThreadColor,
        val launchedAtSec: Double,
        val delaySec: Double,
    )

    private var nextFlightId = 1L
    private var stageOriginRootPx: Offset = Offset.Zero
    private var densityPx: Float = 1f
    private var transcriptPinned: Boolean = true

    internal fun nowSec(): Double = clockSec()

    /** Observable only when staged rows/cards/departures/capsuleTint change (never on scroll or streaming). */
    var stateVersion by mutableIntStateOf(0)
        private set

    /** Observable list of live flying ribbons (empty at rest -> overlay Canvas is skipped completely). */
    var activeFlights by mutableStateOf<List<ActiveFlight>>(emptyList())
        private set

    val machine: ProjectThreadStateMachine = ProjectThreadStateMachine(
        clockSec = clockSec,
        scheduleAfter = scheduleAfter ?: { delaySec, action ->
            val job = scope.launch {
                val ms = (delaySec * 1000.0).roundToInt().coerceAtLeast(0)
                if (ms > 0) delay(ms.toLong())
                action()
            }
            ThreadScheduleHandle { job.cancel() }
        },
    ).apply {
        onFlightLaunched = { flight, colorSpec, delaySec ->
            val nowSec = clockSec()
            activeFlights = activeFlights + ActiveFlight(nextFlightId++, flight, colorSpec, nowSec, delaySec)
        }
        onInterruptFlights = {
            if (activeFlights.isNotEmpty()) activeFlights = emptyList()
        }
        onStateChanged = {
            stateVersion++
        }
    }

    fun updateStageMetrics(originInRootPx: Offset, widthPx: Float, heightPx: Float, density: Float) {
        stageOriginRootPx = originInRootPx
        densityPx = max(0.5f, density)
        val cur = machine.context
        val wDp = widthPx / densityPx
        val hDp = heightPx / densityPx
        if (cur.stageWidth != wDp || cur.stageHeight != hDp) {
            machine.updateContext(cur.copy(stageWidth = wDp, stageHeight = hDp))
        }
    }

    fun toStageRect(posInRootPx: Offset, widthPx: Float, heightPx: Float): ThreadRect {
        val d = densityPx
        return ThreadRect(
            left = (posInRootPx.x - stageOriginRootPx.x) / d,
            top = (posInRootPx.y - stageOriginRootPx.y) / d,
            width = widthPx / d,
            height = heightPx / d,
        )
    }

    fun updateWorkspaceContext(
        project: Project,
        tab: ProjectSideTab,
        openTaskId: String?,
        reduceMotion: Boolean,
        isWindowVisible: Boolean = true,
        isDraggingDivider: Boolean = false,
    ) {
        machine.currentProject = project
        val cur = machine.context
        machine.updateContext(
            cur.copy(
                projectId = project.id,
                coordinatorSessionId = project.coordinator.sessionId,
                isOpen = true,
                isWindowVisible = isWindowVisible,
                isPortrait = false,
                isSplit = true,
                tabIsTasks = tab == ProjectSideTab.Tasks,
                taskId = openTaskId,
                transcriptPinned = transcriptPinned,
                reduceMotion = reduceMotion,
                isDraggingDivider = isDraggingDivider,
            ),
        )
    }

    fun setDraggingDivider(dragging: Boolean) {
        val cur = machine.context
        if (cur.isDraggingDivider != dragging) {
            machine.updateContext(cur.copy(isDraggingDivider = dragging))
        }
    }

    fun reportTranscriptPinned(pinned: Boolean) {
        transcriptPinned = pinned
        val cur = machine.context
        if (cur.transcriptPinned != pinned) {
            machine.updateContext(cur.copy(transcriptPinned = pinned))
        }
    }

    fun onLiveBoardTasks(projectId: String, taskIds: List<String>, project: Project) {
        machine.handleLiveBoardTasks(projectId, taskIds, project)
    }

    fun onLiveReturn(sessionId: String, messageId: PlatformUuid, events: List<ProjectEvent>) {
        machine.handleLiveReturn(sessionId, messageId, events)
    }

    fun interrupt() {
        machine.interrupt()
    }

    fun pruneFinishedFlights(nowSec: Double) {
        val cur = activeFlights
        if (cur.isEmpty()) return
        val remaining = cur.filter { nowSec - (it.launchedAtSec + it.delaySec) < it.flight.duration }
        if (remaining.size != cur.size) {
            repeat(cur.size - remaining.size) { machine.noteFlightFinished() }
            activeFlights = remaining
        }
    }

    fun isTaskStaged(taskId: String?): Boolean {
        stateVersion
        return machine.isTaskStaged(taskId)
    }

    fun taskEntrance(taskId: String): ProjectThreadStateMachine.TaskEntrance? {
        stateVersion
        return machine.taskEntrance(taskId)
    }

    fun cardEntrance(messageId: PlatformUuid): ProjectThreadStateMachine.CardEntrance? {
        stateVersion
        return machine.cardEntrance(messageId)
    }

    fun taskDeparture(taskId: String): ProjectThreadStateMachine.TaskDeparture? {
        stateVersion
        return machine.taskDeparture(taskId)
    }

    fun currentCapsuleTint(): ProjectThreadStateMachine.CapsuleTintPulse? {
        stateVersion
        return machine.capsuleTint
    }
}

internal val LocalProjectThreads = staticCompositionLocalOf<DesktopProjectThreads?> { null }

internal val TaskRowIconCenterOffset = ThreadPoint(17f, 18f)

internal fun resolveThreadColor(spec: ProjectThreadSpec.ThreadColor, c: LeashDesignColors): Color = when (spec) {
    is ProjectThreadSpec.ThreadColor.Agent -> c.agentTint(spec.agent)
    is ProjectThreadSpec.ThreadColor.Status -> {
        if (spec.status == ProjectTaskStatus.WaitingOnYou &&
            (spec.reason == ProjectWaitReason.Failed || spec.reason == ProjectWaitReason.AgentDown)
        ) c.danger
        else when (spec.status) {
            ProjectTaskStatus.Working -> c.running
            ProjectTaskStatus.WaitingOnYou -> c.attention
            ProjectTaskStatus.ReadyForReview -> c.success
            ProjectTaskStatus.Done -> c.textTertiary
        }
    }
}

/**
 * Click-through draw-phase overlay for live Variant A thread ribbons.
 * Skips composition and frame callbacks completely when `activeFlights` is empty (zero idle cost).
 */
@Composable
internal fun DesktopProjectThreadCanvas(
    threads: DesktopProjectThreads,
    modifier: Modifier = Modifier,
) {
    val flights = threads.activeFlights
    if (flights.isEmpty()) return

    val c = Leash.colors
    val density = LocalDensity.current.density
    val frameClockSec = remember(threads) { mutableDoubleStateOf(threads.nowSec()) }

    LaunchedEffect(threads, flights.isNotEmpty()) {
        while (threads.activeFlights.isNotEmpty()) {
            withFrameNanos {
                val nowSec = threads.nowSec()
                frameClockSec.doubleValue = nowSec
                threads.pruneFinishedFlights(nowSec)
            }
        }
    }

    Canvas(modifier.fillMaxSize()) {
        val nowSec = frameClockSec.doubleValue
        val current = threads.activeFlights
        val path = Path()
        for (item in current) {
            val t = nowSec - (item.launchedAtSec + item.delaySec)
            if (t <= 0.0 || t >= item.flight.duration) continue
            val sample = item.flight.sample(t)
            if (sample.alpha <= 0.002 || sample.outlinePoints.size < 3) continue
            path.reset()
            val pts = sample.outlinePoints
            path.moveTo(pts[0].x * density, pts[0].y * density)
            for (i in 1 until pts.size) {
                path.lineTo(pts[i].x * density, pts[i].y * density)
            }
            path.close()
            val col = resolveThreadColor(item.colorSpec, c)
            drawPath(path = path, color = col.copy(alpha = sample.alpha.toFloat().coerceIn(0f, 1f)))
        }
    }
}

/**
 * Deterministic static canvas for rendering Variant A thread flights at exact clock timestamps `t`
 * (used by `:desktop:renderScreens` for start / middle / landing frame verification).
 */
@Composable
internal fun DesktopProjectThreadStaticCanvas(
    flights: List<Triple<ProjectThreadFlight, Color, Double>>,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current.density
    Canvas(modifier.fillMaxSize()) {
        val path = Path()
        for ((flight, color, t) in flights) {
            if (t <= 0.0 || t >= flight.duration) continue
            val sample = flight.sample(t)
            if (sample.alpha <= 0.002 || sample.outlinePoints.size < 3) continue
            path.reset()
            val pts = sample.outlinePoints
            path.moveTo(pts[0].x * density, pts[0].y * density)
            for (i in 1 until pts.size) {
                path.lineTo(pts[i].x * density, pts[i].y * density)
            }
            path.close()
            drawPath(path = path, color = color.copy(alpha = sample.alpha.toFloat().coerceIn(0f, 1f)))
        }
    }
}

/**
 * Wraps one task row in `DesktopProjectTaskList`: measures natural height on Frame 0 while collapsed at height 0,
 * opens its gap `0.22 s` before landing, stays invisible while staged, applies Reduce Motion wash, and reports
 * stage-space geometry to [DesktopProjectThreads]. Zero-cost passthrough outside a project workspace.
 */
@Composable
internal fun ProjectThreadRowSlot(
    taskId: String,
    iconOffset: ThreadPoint = TaskRowIconCenterOffset,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    val threads = LocalProjectThreads.current
    if (threads == null) {
        Box(modifier) { content() }
        return
    }
    val c = Leash.colors
    val entrance = threads.taskEntrance(taskId)
    val departure = threads.taskDeparture(taskId)
    val targetGap = if (entrance == null || entrance.gapOpen) 1f else 0f
    val gapProgress by animateFloatAsState(
        targetValue = targetGap,
        animationSpec = tween((ProjectThreadSpec.Entrance.GAP_ROOM_DURATION * 1000).roundToInt(), easing = FastOutSlowInEasing),
        label = "threadRowGap",
    )
    val isHidden = entrance != null && !entrance.landed
    val slotAlpha by animateFloatAsState(
        targetValue = if (isHidden) 0f else 1f,
        animationSpec = if (entrance?.reduceMotion == true) {
            tween((ProjectThreadSpec.Entrance.REDUCE_MOTION_FADE * 1000).roundToInt())
        } else {
            tween(0)
        },
        label = "threadRowAlpha",
    )

    // Reduce-motion subtle radial wash at the row's leading edge
    val washAlpha = remember { Animatable(0f) }
    var washAgent by remember { mutableStateOf("claude") }
    LaunchedEffect(entrance?.landed, entrance?.reduceMotion) {
        if (entrance != null && entrance.reduceMotion && entrance.landed) {
            washAgent = entrance.agent
            val peak = if (c.dark) 0.11f else 0.075f
            washAlpha.animateTo(peak, tween(140))
            delay(220L)
            washAlpha.animateTo(0f, tween(420))
        }
    }
    LaunchedEffect(departure?.id) {
        if (departure != null && departure.reduceMotion) {
            washAgent = departure.agent
            val peak = if (c.dark) 0.11f else 0.075f
            washAlpha.animateTo(peak, tween(140))
            delay(220L)
            washAlpha.animateTo(0f, tween(420))
        }
    }

    var naturalHeightDp by remember(taskId) { mutableStateOf(0f) }
    val density = LocalDensity.current.density

    DisposableEffect(threads, taskId) {
        onDispose { threads.machine.reportRowGeometry(taskId, null) }
    }

    Layout(
        content = {
            Box(
                Modifier.drawBehind {
                    val wa = washAlpha.value
                    if (wa > 0.001f) {
                        val tint = c.agentTint(washAgent)
                        drawRect(
                            brush = Brush.radialGradient(
                                colors = listOf(tint.copy(alpha = wa), tint.copy(alpha = wa * 0.55f), Color.Transparent),
                                center = Offset(2f * density, size.height * 0.5f),
                                radius = 240f * density,
                            ),
                        )
                    }
                },
            ) {
                content()
            }
        },
        modifier = modifier
            .graphicsLayer {
                alpha = slotAlpha
                clip = gapProgress < 0.999f
            }
            .onGloballyPositioned { coords ->
                val rect = threads.toStageRect(coords.positionInRoot(), coords.size.width.toFloat(), coords.size.height.toFloat())
                val h = if (naturalHeightDp > 1f) naturalHeightDp else rect.height
                threads.machine.reportRowGeometry(
                    taskId,
                    ProjectThreadStateMachine.RowGeometry(rect, h, iconOffset),
                )
            },
    ) { measurables, constraints ->
        val child = measurables.first().measure(constraints.copy(minHeight = 0))
        val hDp = child.height / density
        if (hDp > 1f) naturalHeightDp = hDp
        val shownH = if (gapProgress >= 0.999f) child.height else (child.height * gapProgress.coerceAtLeast(0f)).roundToInt()
        layout(child.width, shownH) {
            child.place(0, 0)
        }
    }
}

/**
 * Landing spring (`scale 0.35 -> 1.0`, `420ms`) and return-departure `-2.2 dp` horizontal tug
 * on a task row's leading `AgentIcon`. Identity passthrough at rest.
 */
internal fun Modifier.projectThreadIconEntrance(taskId: String): Modifier = composed {
    val threads = LocalProjectThreads.current ?: return@composed this
    val entrance = threads.taskEntrance(taskId)
    val departure = threads.taskDeparture(taskId)
    if (entrance == null && departure == null) return@composed this

    val density = LocalDensity.current.density
    val scale = remember(taskId) { Animatable(1f) }
    val alphaAnim = remember(taskId) { Animatable(1f) }
    val tugPx = remember(taskId) { Animatable(0f) }

    LaunchedEffect(entrance?.landed, entrance?.reduceMotion) {
        if (entrance == null) {
            scale.snapTo(1f)
            alphaAnim.snapTo(1f)
        } else if (!entrance.landed) {
            scale.snapTo(if (entrance.reduceMotion) 1f else ProjectThreadSpec.Entrance.ICON_START_SCALE)
            alphaAnim.snapTo(0f)
        } else if (entrance.reduceMotion) {
            alphaAnim.animateTo(1f, tween((ProjectThreadSpec.Entrance.REDUCE_MOTION_FADE * 1000).roundToInt()))
        } else {
            launch { alphaAnim.animateTo(1f, tween((ProjectThreadSpec.Entrance.ICON_FADE_DURATION * 1000).roundToInt())) }
            scale.animateTo(1f, spring(dampingRatio = 0.88f, stiffness = Spring.StiffnessMediumLow))
        }
    }

    LaunchedEffect(departure?.id) {
        if (departure != null && !departure.reduceMotion) {
            tugPx.animateTo(
                ProjectThreadSpec.Returning.TUG_OFFSET * density,
                tween((ProjectThreadSpec.Returning.TUG_DURATION * 450).roundToInt()),
            )
            delay(110L)
            tugPx.animateTo(0f, tween((ProjectThreadSpec.Returning.TUG_DURATION * 550).roundToInt()))
        }
    }

    this.graphicsLayer {
        scaleX = scale.value
        scaleY = scale.value
        alpha = alphaAnim.value
        translationX = tugPx.value
    }
}

/**
 * Staggered `-9 dp -> 0` horizontal slide & fade for a task row's text lines on landing.
 * Identity passthrough at rest.
 */
internal fun Modifier.projectThreadWordsEntrance(taskId: String, lineIndex: Int): Modifier = composed {
    val threads = LocalProjectThreads.current ?: return@composed this
    val entrance = threads.taskEntrance(taskId) ?: return@composed this

    val density = LocalDensity.current.density
    val offsetPx = remember(taskId, lineIndex) { Animatable(0f) }
    val alphaAnim = remember(taskId, lineIndex) { Animatable(1f) }

    LaunchedEffect(entrance.landed, entrance.reduceMotion) {
        if (!entrance.landed) {
            offsetPx.snapTo(if (entrance.reduceMotion) 0f else ProjectThreadSpec.Entrance.TEXT_SLIDE_X * density)
            alphaAnim.snapTo(0f)
        } else if (entrance.reduceMotion) {
            alphaAnim.animateTo(1f, tween((ProjectThreadSpec.Entrance.REDUCE_MOTION_FADE * 1000).roundToInt()))
        } else {
            val delayMs = ((ProjectThreadSpec.Entrance.TEXT_BASE_DELAY + lineIndex * ProjectThreadSpec.Entrance.TEXT_LINE_STAGGER) * 1000).roundToInt()
            delay(delayMs.toLong())
            launch { alphaAnim.animateTo(1f, tween((ProjectThreadSpec.Entrance.TEXT_FADE_DURATION * 1000).roundToInt())) }
            offsetPx.animateTo(0f, spring(dampingRatio = 0.92f, stiffness = Spring.StiffnessMediumLow))
        }
    }

    this.graphicsLayer {
        translationX = offsetPx.value
        alpha = alphaAnim.value
    }
}

private class CardSlotMeasured {
    var cardHeightDp: Float = 0f
    var shownTopGapPx: Int = 0
    var shownTotalHPx: Int = 0
    var cardOffsetY: Int = 0
    var cardHPx: Int = 0
}

private class CardEntranceAnim(
    val gapProgress: Animatable<Float, *>,
    val clipFrac: Animatable<Float, *>,
    val scale: Animatable<Float, *>,
    val alpha: Animatable<Float, *>,
)

@Composable
private fun rememberCardEntranceAnim(
    messageId: PlatformUuid,
    entrance: ProjectThreadStateMachine.CardEntrance,
    onOpeningFrame: () -> Unit,
): CardEntranceAnim {
    val currentOnOpeningFrame by rememberUpdatedState(onOpeningFrame)
    val initialGap = if (entrance.gapOpen || entrance.reduceMotion) 1f else 0f
    val initialClip = if (entrance.reduceMotion) 1f else 0f
    val initialScale = if (entrance.reduceMotion) 1f else ProjectThreadSpec.Entrance.CARD_SCALE_FROM
    val anim = remember(messageId) {
        CardEntranceAnim(
            gapProgress = Animatable(initialGap),
            clipFrac = Animatable(initialClip),
            scale = Animatable(initialScale),
            alpha = Animatable(0f),
        )
    }

    LaunchedEffect(entrance.gapOpen, entrance.landed, entrance.reduceMotion) {
        if (entrance.reduceMotion) {
            anim.gapProgress.snapTo(1f)
            anim.clipFrac.snapTo(1f)
            anim.scale.snapTo(1f)
            if (!entrance.landed) {
                anim.alpha.snapTo(0f)
            } else {
                anim.alpha.animateTo(1f, tween((ProjectThreadSpec.Entrance.REDUCE_MOTION_FADE * 1000).roundToInt()))
            }
        } else if (!entrance.gapOpen && !entrance.landed) {
            anim.gapProgress.snapTo(0f)
            anim.clipFrac.snapTo(0f)
            anim.scale.snapTo(ProjectThreadSpec.Entrance.CARD_SCALE_FROM)
            anim.alpha.snapTo(0f)
        } else {
            val gapMs = (ProjectThreadSpec.Entrance.CARD_GAP_DURATION * 1000).roundToInt()
            if (entrance.gapOpen) {
                launch {
                    anim.gapProgress.animateTo(1f, tween(gapMs, easing = LinearOutSlowInEasing)) {
                        currentOnOpeningFrame()
                    }
                    currentOnOpeningFrame()
                }
            }
            if (entrance.landed) {
                launch { anim.alpha.animateTo(1f, tween((ProjectThreadSpec.Entrance.CARD_FADE_DURATION * 1000).roundToInt())) }
                launch { anim.scale.animateTo(1f, tween(gapMs, easing = LinearOutSlowInEasing)) }
                launch {
                    anim.clipFrac.animateTo(
                        1f,
                        tween((ProjectThreadSpec.Entrance.CARD_CLIP_DURATION * 1000).roundToInt(), easing = LinearOutSlowInEasing),
                    )
                }
            }
        }
    }
    return anim
}

/**
 * Wraps a 「任务动态」 `ProjectNoteRow` together with its leading vertical spacing [topGap].
 *
 * While a returning thread is in flight (`gapOpen == false`), measures natural height on Frame 0 while laying out
 * at height 0 (including spacing) so nothing in the transcript moves. On arrival, smoothly opens room over
 * [ProjectThreadSpec.Entrance.CARD_GAP_DURATION] (easing out, no overshoot) and reveals the card radially from
 * the arrival edge. Zero animation overhead at rest (`entrance == null`).
 */
@Composable
internal fun ProjectThreadCardSlot(
    messageId: PlatformUuid,
    topGap: Dp,
    onOpeningFrame: () -> Unit = {},
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    val threads = LocalProjectThreads.current
    if (threads == null) {
        Box(modifier.padding(top = topGap)) { content() }
        return
    }
    val density = LocalDensity.current.density
    val entrance = threads.cardEntrance(messageId)
    val anim = if (entrance != null) rememberCardEntranceAnim(messageId, entrance, onOpeningFrame) else null
    val measured = remember(messageId) { CardSlotMeasured() }

    DisposableEffect(threads, messageId) {
        onDispose {
            threads.machine.reportCardGeometry(messageId, null)
            threads.machine.reportCardLandingPoint(messageId, null)
        }
    }

    val animModifier = if (entrance != null && anim != null) {
        val arrivalYInCardPx = entrance.arrivalYInCard * density
        Modifier
            .graphicsLayer {
                alpha = anim.alpha.value
                scaleX = anim.scale.value
                scaleY = anim.scale.value
                val totalH = size.height
                val pivotY = if (totalH > 1f) {
                    ((measured.cardOffsetY + arrivalYInCardPx) / totalH).coerceIn(0f, 1f)
                } else 0.5f
                transformOrigin = TransformOrigin(1f, pivotY)
            }
            .drawWithContent {
                val gNow = anim.gapProgress.value
                val fNow = anim.clipFrac.value
                if (gNow <= 0.001f || (!entrance.reduceMotion && fNow <= 0.001f)) return@drawWithContent
                val clipSlot = gNow < 0.999f
                val clipRadial = !entrance.reduceMotion && fNow < 0.999f
                if (!clipSlot && !clipRadial) {
                    drawContent()
                    return@drawWithContent
                }
                val topY = measured.shownTopGapPx.toFloat()
                val botY = measured.shownTotalHPx.toFloat()
                if (botY <= topY) return@drawWithContent
                if (clipRadial) {
                    val maxR = hypot(size.width.toDouble(), measured.cardHPx.toDouble()).toFloat() + 24f * density
                    val r = maxR * fNow
                    val cx = size.width
                    val cy = (measured.cardOffsetY + arrivalYInCardPx).coerceIn(topY, botY)
                    val radial = Path().apply { addOval(Rect(cx - r, cy - r, cx + r, cy + r)) }
                    if (clipSlot) {
                        clipRect(left = 0f, top = topY, right = size.width, bottom = botY) {
                            clipPath(radial) { this@drawWithContent.drawContent() }
                        }
                    } else {
                        clipPath(radial) { this@drawWithContent.drawContent() }
                    }
                } else {
                    clipRect(left = 0f, top = topY, right = size.width, bottom = botY) {
                        this@drawWithContent.drawContent()
                    }
                }
            }
    } else {
        Modifier
    }

    Layout(
        content = content,
        modifier = modifier
            .onGloballyPositioned { coords ->
                val rect = threads.toStageRect(coords.positionInRoot(), coords.size.width.toFloat(), coords.size.height.toFloat())
                val h = if (measured.cardHeightDp > 1f) measured.cardHeightDp else max(0f, rect.height - topGap.value)
                if (rect.width > 1f && h > 1f) {
                    threads.machine.reportCardGeometry(
                        messageId,
                        ProjectThreadStateMachine.CardGeometry(rect, topGap.value, h),
                    )
                }
            }
            .then(animModifier),
    ) { measurables, constraints ->
        val child = measurables.first().measure(constraints.copy(minHeight = 0))
        val cardHPx = child.height
        val cardHDp = cardHPx / density
        if (cardHDp > 1f) measured.cardHeightDp = cardHDp
        val topGapPx = (topGap.value * density).roundToInt()

        if (entrance == null || anim == null) {
            val totalH = topGapPx + cardHPx
            measured.shownTopGapPx = topGapPx
            measured.shownTotalHPx = totalH
            measured.cardOffsetY = topGapPx
            measured.cardHPx = cardHPx
            layout(child.width, totalH) {
                child.place(0, topGapPx)
            }
        } else {
            val g = anim.gapProgress.value.coerceIn(0f, 1f)
            val shownTopGapPx = if (g >= 0.999f) topGapPx else (topGapPx * g).roundToInt()
            val shownCardHPx = if (g >= 0.999f) cardHPx else (cardHPx * g).roundToInt()
            val shownTotalHPx = shownTopGapPx + shownCardHPx
            val cardOffsetY = shownTopGapPx - ((cardHPx - shownCardHPx) * entrance.upwardFraction).roundToInt()
            measured.shownTopGapPx = shownTopGapPx
            measured.shownTotalHPx = shownTotalHPx
            measured.cardOffsetY = cardOffsetY
            measured.cardHPx = cardHPx
            layout(child.width, shownTotalHPx) {
                if (shownCardHPx > 0) {
                    child.place(0, cardOffsetY)
                }
            }
        }
    }
}

/** Reports the transcript's bottom content limit (stage dp) so collapsed return slots know whether they grow upward or downward. */
internal fun Modifier.projectThreadTranscriptViewport(bottomPadding: Dp): Modifier = composed {
    val threads = LocalProjectThreads.current ?: return@composed this
    val bottomPaddingDp by rememberUpdatedState(bottomPadding.value)
    val lastViewportBottom = remember(threads) { floatArrayOf(Float.NaN) }
    DisposableEffect(threads) {
        onDispose { threads.machine.reportTranscriptContentBottom(null) }
    }
    LaunchedEffect(threads, bottomPaddingDp) {
        val vb = lastViewportBottom[0]
        if (!vb.isNaN()) {
            threads.machine.reportTranscriptContentBottom(vb - bottomPaddingDp)
        }
    }
    this.onGloballyPositioned { coords ->
        val rect = threads.toStageRect(coords.positionInRoot(), coords.size.width.toFloat(), coords.size.height.toFloat())
        lastViewportBottom[0] = rect.bottom
        threads.machine.reportTranscriptContentBottom(rect.bottom - bottomPaddingDp)
    }
}

/** Reports the live telemetry capsule frame and draws a subtle tint pulse under Reduce Motion. */
internal fun Modifier.projectThreadCapsuleAnchor(sessionId: String): Modifier = composed {
    val threads = LocalProjectThreads.current ?: return@composed this
    val c = Leash.colors
    val pulse = threads.currentCapsuleTint()
    val pulseAlpha = remember { Animatable(0f) }

    LaunchedEffect(pulse?.id) {
        if (pulse != null) {
            pulseAlpha.animateTo(0.18f, tween(140))
            delay(220L)
            pulseAlpha.animateTo(0f, tween(420))
        } else {
            pulseAlpha.snapTo(0f)
        }
    }

    DisposableEffect(threads, sessionId) {
        onDispose { threads.machine.reportCapsuleFrame(sessionId, null) }
    }

    this
        .onGloballyPositioned { coords ->
            val rect = threads.toStageRect(coords.positionInRoot(), coords.size.width.toFloat(), coords.size.height.toFloat())
            threads.machine.reportCapsuleFrame(sessionId, rect)
        }
        .drawBehind {
            val a = pulseAlpha.value
            if (a > 0.001f && pulse != null) {
                drawRoundRect(
                    color = c.agentTint(pulse.agent).copy(alpha = a),
                    cornerRadius = androidx.compose.ui.geometry.CornerRadius(size.height / 2f, size.height / 2f),
                )
            }
        }
}

/** Fallback outgoing origin anchor on the live thinking/activity row when the telemetry capsule is absent. */
internal fun Modifier.projectThreadThinkingAnchor(): Modifier = composed {
    val threads = LocalProjectThreads.current ?: return@composed this
    DisposableEffect(threads) {
        onDispose { threads.machine.reportThinkingOrigin(null) }
    }
    this.onGloballyPositioned { coords ->
        val rect = threads.toStageRect(coords.positionInRoot(), coords.size.width.toFloat(), coords.size.height.toFloat())
        if (rect.width > 1f && rect.height > 1f) {
            threads.machine.reportThinkingOrigin(ThreadPoint(rect.left + 92f, rect.midY))
        }
    }
}

/** Reports the task pane's visible viewport rect in stage coordinates. */
internal fun Modifier.projectThreadPaneViewport(): Modifier = composed {
    val threads = LocalProjectThreads.current ?: return@composed this
    this.onGloballyPositioned { coords ->
        val rect = threads.toStageRect(coords.positionInRoot(), coords.size.width.toFloat(), coords.size.height.toFloat())
        threads.machine.reportPaneViewport(rect)
    }
}
