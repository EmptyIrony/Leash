package dev.leash.personal.desktop.welcome

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.ign_online
import dev.leash.personal.desktop.res.ign_ready
import dev.leash.personal.desktop.res.ign_sync
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.IgnitionNode
import dev.leash.personal.ui.IgnitionNodes
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.SpringParams
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.sin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/**
 * The cold-boot ignition (ios MacIgnitionOverlay), about 0.95 s: an orbital ring, a 36-tick dial and the emblem bloom (0–0.28 s),
 * the agents' capsules light one by one 85 ms apart with ORBIT ONLINE (0.20–0.62 s), then it grows to 1.04 and fades (0.62–0.95 s).
 * A click or any key ends it at once; with reduced motion it only fades. The nodes are fixed when it starts. [freezeAtPeak] holds
 * the lit frame (screenshots).
 */
@Composable
fun DesktopIgnitionOverlay(agents: List<AgentInfo>, freezeAtPeak: Boolean = false, onFinish: () -> Unit) {
    val reduced = LocalReduceMotion.current
    val dark = Leash.colors.dark
    val nodes = remember { IgnitionNodes.resolve(agents) }
    val ringScale = remember { Animatable(0.86f) }
    val ringTrim = remember { Animatable(0f) }
    val ringOpacity = remember { Animatable(0f) }
    val glowOpacity = remember { Animatable(0f) }
    val emblemScale = remember { Animatable(0.84f) }
    val emblemOpacity = remember { Animatable(0f) }
    val status = remember { Animatable(0f) }
    val stageScale = remember { Animatable(1f) }
    val overlayOpacity = remember { Animatable(1f) }
    var ignited by remember { mutableIntStateOf(0) }
    var dismissing by remember { mutableStateOf(false) }
    var finished by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val focus = remember { FocusRequester() }

    fun complete() {
        if (finished) return
        finished = true
        onFinish()
    }

    fun dismissNow() {
        if (dismissing || finished) return
        dismissing = true
        val ms = if (reduced) 140 else 180
        scope.launch {
            launch { if (!reduced) stageScale.animateTo(1.035f, tween(ms, easing = LinearOutSlowInEasing)) }
            overlayOpacity.animateTo(0f, tween(ms, easing = LinearOutSlowInEasing))
            complete()
        }
    }

    LaunchedEffect(Unit) {
        if (freezeAtPeak) {
            // screenshots: hold the fully lit frame
            ringScale.snapTo(1f); ringTrim.snapTo(1f); ringOpacity.snapTo(1f); glowOpacity.snapTo(1f)
            emblemScale.snapTo(1f); emblemOpacity.snapTo(1f); status.snapTo(1f)
            ignited = nodes.size
            return@LaunchedEffect
        }
        runCatching { focus.requestFocus() }
        if (reduced) {
            ringScale.snapTo(1f); ringTrim.snapTo(1f); ringOpacity.snapTo(1f); glowOpacity.snapTo(0.85f)
            emblemScale.snapTo(1f); emblemOpacity.snapTo(1f); status.snapTo(1f)
            ignited = nodes.size
            delay(60)
            if (dismissing) return@LaunchedEffect
            dismissing = true
            overlayOpacity.animateTo(0f, tween(250, easing = LinearOutSlowInEasing))
            complete()
            return@LaunchedEffect
        }
        // stage 1: the ring blooms; the arc sweeps and the emblem follows
        val bloom = SpringParams.swiftUI(0.46, 0.14)
        launch { ringScale.animateTo(1f, spring(bloom.dampingRatio, bloom.stiffness)) }
        launch { ringOpacity.animateTo(1f, spring(bloom.dampingRatio, bloom.stiffness)) }
        launch { glowOpacity.animateTo(1f, spring(bloom.dampingRatio, bloom.stiffness)) }
        delay(35)
        if (dismissing) return@LaunchedEffect
        launch { ringTrim.animateTo(1f, tween(300, easing = LinearOutSlowInEasing)) }
        delay(25)
        if (dismissing) return@LaunchedEffect
        val pop = SpringParams.swiftUI(0.42, 0.26)
        launch { emblemScale.animateTo(1f, spring(pop.dampingRatio, pop.stiffness)) }
        launch { emblemOpacity.animateTo(1f, spring(pop.dampingRatio, pop.stiffness)) }
        // stage 2: ORBIT ONLINE, then the nodes 85 ms apart
        delay(140)
        if (dismissing) return@LaunchedEffect
        launch { status.animateTo(1f, tween(200, easing = LinearOutSlowInEasing)) }
        var elapsed = 200
        for (i in nodes.indices) {
            ignited = i + 1
            if (i + 1 < nodes.size) {
                delay(NODE_STEP_MS.toLong())
                elapsed += NODE_STEP_MS
                if (dismissing) return@LaunchedEffect
            }
        }
        val hold = max(0, PEAK_MS - elapsed)
        if (hold > 0) delay(hold.toLong())
        if (dismissing) return@LaunchedEffect
        // stage 3: grow a little and dissolve
        dismissing = true
        val exit = tween<Float>(330, easing = CubicBezierEasing(0.40f, 0f, 0.20f, 1f))
        launch { stageScale.animateTo(1.04f, exit) }
        overlayOpacity.animateTo(0f, exit)
        complete()
    }

    Box(
        Modifier.fillMaxSize()
            .alpha(overlayOpacity.value)
            .focusRequester(focus)
            .focusable()
            .onPreviewKeyEvent { if (it.type == KeyEventType.KeyDown) dismissNow(); false }
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { dismissNow() }
            .drawBehind {
                val center = Offset(size.width / 2, size.height / 2)
                if (dark) {
                    drawRect(Color(0xFF07080D))
                    drawRect(Brush.radialGradient(listOf(Color(0xFF111526).copy(alpha = 0.72f), Color(0xFF07080D).copy(alpha = 0.96f)), center, 520.dp.toPx()))
                } else {
                    drawRect(Color.White)
                    drawRect(Brush.radialGradient(listOf(Color(0xFFEEF1FA).copy(alpha = 0.78f), Color.White), center, 520.dp.toPx()))
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.scale(stageScale.value), contentAlignment = Alignment.Center) {
            AmbientBloom(dark, glowOpacity.value)
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(26.dp)) {
                OrbitalDial(dark, ringScale.value, ringTrim.value, ringOpacity.value, emblemScale.value, emblemOpacity.value, status.value)
                Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    nodes.forEachIndexed { i, node -> NodeCapsule(node, ignited = i < ignited, dark = dark) }
                }
            }
        }
    }
}

private const val NODE_STEP_MS = 85
private const val PEAK_MS = 620

@Composable
private fun AmbientBloom(dark: Boolean, opacity: Float) {
    val c = Leash.colors
    val agy = c.agentTint("agy")
    val codex = c.agentTint("codex")
    val claude = c.agentTint("claude")
    Box(
        Modifier.size(540.dp).alpha(opacity).drawBehind {
            val center = Offset(size.width / 2, size.height / 2)
            drawRect(Brush.radialGradient(listOf(agy.copy(alpha = if (dark) 0.16f else 0.11f), codex.copy(alpha = if (dark) 0.05f else 0.03f), Color.Transparent), center, 270.dp.toPx()))
            drawRect(Brush.radialGradient(listOf(claude.copy(alpha = if (dark) 0.07f else 0.05f), Color.Transparent), Offset(size.width * 0.54f, size.height * 0.46f), 190.dp.toPx()))
        },
    )
}

@Composable
private fun OrbitalDial(dark: Boolean, scale: Float, trim: Float, ringAlpha: Float, emblemScale: Float, emblemAlpha: Float, status: Float) {
    val c = Leash.colors
    val ink = if (dark) Color.White else Color(0xFF0F172A)
    val ring = ink.copy(alpha = if (dark) 0.14f else 0.12f)
    val tick = ink.copy(alpha = if (dark) 0.16f else 0.14f)
    val cardinal = ink.copy(alpha = if (dark) 0.36f else 0.30f)
    val agy = c.agentTint("agy")
    val claude = c.agentTint("claude")
    val codex = c.agentTint("codex")
    Box(Modifier.size(214.dp).scale(scale), contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(214.dp).alpha(ringAlpha)) {
            val r = size.minDimension / 2
            drawCircle(ring, r - 0.375.dp.toPx(), style = Stroke(0.75.dp.toPx()))
            // the 36-tick dial, 184 dp across
            val outer = 92.dp.toPx()
            for (i in 0 until 36) {
                val card = i % 9 == 0
                val len = (if (card) 6.5f else 3.2f).dp.toPx()
                val a = i / 36.0 * 2 * PI - PI / 2
                val ca = cos(a).toFloat()
                val sa = sin(a).toFloat()
                drawLine(
                    if (card) cardinal else tick,
                    Offset(center.x + (outer - len) * ca, center.y + (outer - len) * sa),
                    Offset(center.x + outer * ca, center.y + outer * sa),
                    (if (card) 1.1f else 0.7f).dp.toPx(),
                )
            }
            // the arc sweep from 12 o'clock
            rotate(-90f) {
                drawArc(
                    Brush.sweepGradient(
                        0f to agy.copy(alpha = 0.18f), 0.34f to agy.copy(alpha = 0.85f), 0.66f to claude.copy(alpha = 0.75f),
                        0.96f to codex.copy(alpha = 0.92f), 1f to agy.copy(alpha = 0.18f),
                    ),
                    startAngle = 0f, sweepAngle = 360f * trim, useCenter = false,
                    topLeft = Offset(0.675.dp.toPx(), 0.675.dp.toPx()),
                    size = androidx.compose.ui.geometry.Size(size.width - 1.35.dp.toPx(), size.height - 1.35.dp.toPx()),
                    style = Stroke(1.35.dp.toPx(), cap = StrokeCap.Round),
                )
            }
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Emblem(dark, Modifier.scale(emblemScale).alpha(emblemAlpha))
            Row(
                Modifier.alpha(status).offset(y = (4 * (1 - status)).dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.size(4.5.dp).background(c.success, CircleShape))
                Text(
                    stringResource(Res.string.ign_online),
                    style = DeskType.of(10f, FontWeight.SemiBold, mono = true).copy(letterSpacing = 2.8.sp),
                    color = if (dark) Color.White.copy(alpha = 0.76f) else c.textSecondary,
                )
            }
        }
    }
}

@Composable
private fun Emblem(dark: Boolean, modifier: Modifier) {
    val agy = Leash.colors.agentTint("agy")
    val rim = if (dark) Color.White.copy(alpha = 0.32f) else Color(0xFF0F172A).copy(alpha = 0.24f)
    Canvas(modifier.size(44.dp)) {
        val center = Offset(size.width / 2, size.height / 2)
        val w = (if (dark) 1.1f else 0.85f).dp.toPx()
        drawCircle(Brush.linearGradient(listOf(rim, agy.copy(alpha = 0.55f))), 20.dp.toPx() - w / 2, center, style = Stroke(w))
        drawCircle(
            agy.copy(alpha = if (dark) 0.35f else 0.28f), 13.dp.toPx() - 0.4.dp.toPx(), center,
            style = Stroke(0.8.dp.toPx(), pathEffect = androidx.compose.ui.graphics.PathEffect.dashPathEffect(floatArrayOf(2.5.dp.toPx(), 3.5.dp.toPx()))),
        )
        drawCircle(Brush.radialGradient(listOf(if (dark) Color.White else agy, agy.copy(alpha = 0.6f)), center, 6.dp.toPx()), 3.75.dp.toPx(), center)
        drawCircle(if (dark) Color(0xFFF0F6FF) else agy, 2.dp.toPx(), Offset(center.x + 14.dp.toPx(), center.y - 14.dp.toPx()))
    }
}

@Composable
private fun NodeCapsule(node: IgnitionNode, ignited: Boolean, dark: Boolean) {
    val c = Leash.colors
    val aura = c.agentTint(node.id)
    val dot = if (node.isReady) aura else c.attention
    val border = if (dark) aura.copy(alpha = if (ignited) 0.28f else 0.06f) else Color(0xFF0F172A).copy(alpha = if (ignited) 0.11f else 0.05f)
    val pop = SpringParams.swiftUI(0.30, 0.20)
    val t = remember { Animatable(0f) }
    LaunchedEffect(ignited) { t.animateTo(if (ignited) 1f else 0f, spring(pop.dampingRatio, pop.stiffness)) }
    val p = t.value
    Row(
        Modifier.offset(y = (6 * (1 - p)).dp).scale(0.84f + 0.16f * p).alpha(p.coerceIn(0f, 1f))
            .background(if (dark) Color.White.copy(alpha = 0.035f) else Color.White.copy(alpha = 0.88f), LeashShapes.capsule)
            .border((if (dark) 0.75f else 0.5f).dp, border, LeashShapes.capsule)
            .padding(start = 6.dp, end = 11.dp, top = 6.dp, bottom = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(26.dp)
                .background((if (dark) Color.White.copy(alpha = 0.05f) else Color(0xFF0F172A).copy(alpha = 0.03f)), CircleShape)
                .border(
                    (if (dark) 1f else 0.5f).dp,
                    Brush.linearGradient(listOf(aura.copy(alpha = if (ignited) (if (dark) 0.80f else 0.52f) else 0.16f), aura.copy(alpha = if (ignited) (if (dark) 0.38f else 0.24f) else 0.08f))),
                    CircleShape,
                ),
            contentAlignment = Alignment.Center,
        ) { AgentIcon(node.id, 13.5.dp) }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                node.callsign,
                style = DeskType.of(10f, FontWeight.SemiBold, mono = true).copy(letterSpacing = 1.4.sp),
                color = if (dark) Color.White.copy(alpha = 0.86f) else c.textPrimary,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(4.dp).background(dot, CircleShape))
                Text(
                    stringResource(if (node.isReady) Res.string.ign_ready else Res.string.ign_sync),
                    style = DeskType.of(8.5f, FontWeight.Medium, mono = true).copy(letterSpacing = 1.sp),
                    color = if (dark) Color.White.copy(alpha = 0.44f) else c.textTertiary,
                )
            }
        }
    }
}
