package dev.leash.personal.ui.voice

import android.os.Build
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.ParentDataModifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.voice.AndroidVoiceInput
import dev.leash.personal.core.voice.GeminiTranscribeClient
import dev.leash.personal.core.voice.VoiceStrings
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import kotlinx.coroutines.delay
import kotlin.math.max
import kotlin.math.min

/**
 * In-place streaming voice preview rendered directly inside the composer text area while recording
 * & polishing (matches `IOSVoiceInPlaceField`):
 * - Already-typed prefix and previously locked sentences sit calmly in place (word-chunked).
 * - Live spoken words emerge character-by-character from soft optical blur into translucent ink.
 * - When SMART polish refines wording or punctuation, unchanged provisional glyphs ripple smoothly
 *   into crisp 100% ink in reading order while ONLY revised/inserted glyphs softly bloom with [tint].
 * - Tapping anywhere stops capture and calls [onTapToEdit] so the composer focuses the keyboard.
 */
@Composable
fun VoiceInPlaceField(
    ownerId: String,
    textStyle: TextStyle = Leash.type.body,
    tint: Color = Leash.colors.accent,
    maxHeight: Dp = 180.dp,
    onTapToEdit: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val snap by AndroidVoiceInput.shared.state.collectAsStateWithLifecycle()
    if (!snap.isRecording(ownerId)) return

    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val prefix = snap.activeBasePrefix
    val settled = snap.liveSettledText
    val emerging = snap.liveRevealedText
    val hasAnyText = prefix.isNotEmpty() || settled.isNotEmpty() || emerging.isNotEmpty()

    val tapInteraction = remember { MutableInteractionSource() }
    val tapModifier = modifier
        .fillMaxWidth()
        .clickable(interactionSource = tapInteraction, indication = null) {
            if (snap.isShowingPolishCompletion) {
                AndroidVoiceInput.shared.stop(skipFinalDecode = true)
            } else {
                AndroidVoiceInput.shared.stop(skipFinalDecode = false)
            }
            onTapToEdit()
        }

    if (!hasAnyText) {
        val dotScale by animateFloatAsState(
            targetValue = if (reduced) 1f else 0.85f + snap.audioLevel * 0.45f,
            animationSpec = spring(dampingRatio = 0.72f, stiffness = 700f),
            label = "emptyVoiceDot",
        )
        val placeholder = when {
            snap.isFinalizing -> VoiceStrings.statusPolishing()
            snap.isConnecting -> VoiceStrings.statusConnecting()
            else -> VoiceStrings.statusListening()
        }
        Row(
            modifier = tapModifier.heightIn(min = 22.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier
                    .size(7.dp)
                    .scale(dotScale)
                    .shadow(4.dp, CircleShape, ambientColor = c.danger, spotColor = c.danger)
                    .clip(CircleShape)
                    .background(c.danger),
            )
            Text(
                text = placeholder,
                style = textStyle,
                color = c.textTertiary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        return
    }

    val changedIndices = snap.polishedChangedIndices
    val cascadeStart = snap.polishCascadeStartIndex
    val sweepTick = snap.polishSweepTick

    val firstAnimatedIdx = min(
        settled.length,
        min(cascadeStart, changedIndices.minOrNull() ?: settled.length),
    )
    val lockedSettledStr = if (firstAnimatedIdx > 0) settled.substring(0, firstAnimatedIdx) else ""
    val prefixChunks = remember(prefix) { if (prefix.isEmpty()) emptyList() else splitStaticChunks(prefix) }
    val lockedChunks = remember(lockedSettledStr) { if (lockedSettledStr.isEmpty()) emptyList() else splitStaticChunks(lockedSettledStr) }

    val needsJoinSpace = remember(settled, emerging) {
        if (settled.isEmpty() || emerging.isEmpty()) false
        else {
            val combined = GeminiTranscribeClient.combineTranscript(settled, emerging)
            combined.length == settled.length + emerging.length + 1
        }
    }

    val scrollState = rememberScrollState()
    val scrollToken = "${settled.length}-${emerging.length}-$sweepTick"
    LaunchedEffect(scrollToken, scrollState.maxValue) {
        if (scrollState.maxValue > 0) {
            if (reduced) scrollState.scrollTo(scrollState.maxValue)
            else scrollState.animateScrollTo(scrollState.maxValue, tween(150))
        }
    }

    Box(
        modifier = tapModifier
            .heightIn(min = 22.dp, max = maxHeight)
            .verticalScroll(scrollState),
    ) {
        VoiceWrapLayout(
            lineSpacing = 3.dp,
            modifier = Modifier.fillMaxWidth(),
        ) {
            for (chunk in prefixChunks) {
                key("p-${chunk.id}") {
                    if (chunk.isLineBreak) Box(Modifier.size(0.dp).voiceLineBreak())
                    else Text(text = chunk.text, style = textStyle, color = c.textPrimary)
                }
            }
            for (chunk in lockedChunks) {
                key("l-${chunk.id}") {
                    if (chunk.isLineBreak) Box(Modifier.size(0.dp).voiceLineBreak())
                    else Text(text = chunk.text, style = textStyle, color = c.textPrimary)
                }
            }

            for (idx in firstAnimatedIdx until settled.length) {
                val ch = settled[idx]
                key("s-$idx") {
                    if (ch == '\n') {
                        Box(Modifier.size(0.dp).voiceLineBreak())
                    } else {
                        val isRevised = idx in changedIndices
                        val isNewlySettled = idx >= cascadeStart
                        val relativeStep = max(0, idx - cascadeStart)
                        val role = when {
                            isRevised -> SettledRole.Revised
                            isNewlySettled -> SettledRole.NewlySettled
                            else -> SettledRole.Locked
                        }
                        SettledGlyph(
                            text = ch.toString(),
                            textStyle = textStyle,
                            tint = tint,
                            role = role,
                            sweepTick = sweepTick,
                            staggerStep = if (isRevised) min(idx, relativeStep) else relativeStep,
                        )
                    }
                }
            }

            if (needsJoinSpace) Text(text = " ", style = textStyle, color = c.textPrimary)

            for (idx in emerging.indices) {
                val ch = emerging[idx]
                key("e-$idx-$ch") {
                    if (ch == '\n') Box(Modifier.size(0.dp).voiceLineBreak())
                    else BlurRevealChar(ch.toString(), textStyle, tint, 0.68f, snap.isFinalizing, idx)
                }
            }

            if (!snap.isShowingPolishCompletion) {
                val caretAlpha by animateFloatAsState(
                    targetValue = if (reduced) 0.85f else 0.55f + snap.audioLevel * 0.45f,
                    animationSpec = spring(dampingRatio = 0.72f, stiffness = 700f),
                    label = "voiceCaretAlpha",
                )
                Box(
                    Modifier
                        .padding(start = 2.dp, top = 2.dp)
                        .width(2.dp)
                        .height(18.dp)
                        .alpha(caretAlpha)
                        .clip(LeashShapes.capsule)
                        .background(if (snap.isFinalizing) tint else c.danger),
                )
            }
        }
    }
}

private enum class SettledRole { Locked, NewlySettled, Revised }

/**
 * Pure per-glyph optical settle matching iOS `IOSSettledGlyph`:
 * - [SettledRole.Locked]: already-settled earlier text — completely still, 0 motion.
 * - [SettledRole.NewlySettled]: unchanged provisional glyph crystallizing from mist to crisp ink (~13ms stagger).
 * - [SettledRole.Revised]: newly inserted punctuation or revised glyph softly blooming in-place with [tint].
 */
@Composable
private fun SettledGlyph(
    text: String,
    textStyle: TextStyle,
    tint: Color,
    role: SettledRole,
    sweepTick: Long,
    staggerStep: Int,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val density = LocalDensity.current
    val progress = remember { Animatable(if (role == SettledRole.Locked || reduced) 1f else 0f) }

    LaunchedEffect(sweepTick, role, reduced) {
        if (role == SettledRole.Locked || reduced) {
            progress.snapTo(1f)
            return@LaunchedEffect
        }
        progress.snapTo(0f)
        val staggerMs = min(staggerStep * 13L, 300L)
        if (staggerMs > 0L) delay(staggerMs)
        if (role == SettledRole.Revised) {
            progress.animateTo(1f, spring(dampingRatio = 0.85f, stiffness = 220f))
        } else {
            progress.animateTo(1f, tween(durationMillis = 280, easing = FastOutSlowInEasing))
        }
    }

    val p = progress.value
    val startAlpha = if (role == SettledRole.Revised) 0.14f else 0.66f
    val startScale = if (role == SettledRole.Revised) 0.93f else 0.985f
    val startOffsetDp = if (role == SettledRole.Revised) 2.4f else 0.9f
    val startBlurDp = if (role == SettledRole.Revised) 3.6f else 0.8f

    val alpha = startAlpha + (1f - startAlpha) * p
    val scale = startScale + (1f - startScale) * p
    val offsetPx = with(density) { (startOffsetDp * (1f - p)).dp.toPx() }
    val blurDp = (startBlurDp * (1f - p)).dp
    val color = if (role == SettledRole.Revised && p < 0.99f) lerp(tint, c.textPrimary, p) else c.textPrimary

    val blurMod = if (Build.VERSION.SDK_INT >= 31 && !reduced && blurDp > 0.05.dp) {
        Modifier.blur(blurDp)
    } else {
        Modifier
    }

    Text(
        text = text,
        style = textStyle,
        color = color,
        modifier = blurMod.graphicsLayer {
            this.alpha = alpha
            scaleX = scale
            scaleY = scale
            translationY = offsetPx
        },
    )
}

/** Character-by-character optical reveal entrance + finalizing wave-breath (matches `IOSBlurRevealChar`). */
@Composable
private fun BlurRevealChar(
    text: String,
    textStyle: TextStyle,
    tint: Color,
    settledOpacity: Float = 0.68f,
    isFinalizing: Boolean = false,
    phaseIndex: Int = 0,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val density = LocalDensity.current
    val reveal = remember { Animatable(if (reduced) 1f else 0f) }
    val breath = remember { Animatable(0f) }

    LaunchedEffect(Unit) {
        if (!reduced) {
            reveal.animateTo(1f, spring(dampingRatio = 0.84f, stiffness = 240f))
        }
    }

    LaunchedEffect(isFinalizing, reduced) {
        if (isFinalizing && !reduced) {
            delay((phaseIndex % 16) * 35L)
            breath.animateTo(
                targetValue = 1f,
                animationSpec = infiniteRepeatable(
                    animation = tween(durationMillis = 720, easing = FastOutSlowInEasing),
                    repeatMode = RepeatMode.Reverse,
                ),
            )
        } else {
            breath.animateTo(0f, tween(durationMillis = 180))
        }
    }

    val r = reveal.value
    val baseOpacity = settledOpacity * r
    val effectiveAlpha = if (isFinalizing && r > 0.8f) {
        val low = max(0.46f, settledOpacity - 0.18f)
        val high = min(0.86f, settledOpacity + 0.14f)
        high + (low - high) * breath.value
    } else {
        baseOpacity
    }
    val scale = 0.92f + 0.08f * r
    val offsetPx = with(density) { (3.5f * (1f - r)).dp.toPx() }
    val blurDp = (4.5f * (1f - r)).dp
    val color = if (r < 0.99f) lerp(tint, c.textPrimary, r) else c.textPrimary

    val blurMod = if (Build.VERSION.SDK_INT >= 31 && !reduced && blurDp > 0.05.dp) {
        Modifier.blur(blurDp)
    } else {
        Modifier
    }

    Text(
        text = text,
        style = textStyle,
        color = color,
        modifier = blurMod.graphicsLayer {
            alpha = effectiveAlpha
            scaleX = scale
            scaleY = scale
            translationY = offsetPx
        },
    )
}

private data class StaticChunk(val id: Int, val text: String, val isLineBreak: Boolean)

private val BREAK_AFTER_CHARS = setOf(
    '/', '-', '_', '.', '?', '&', '=', ':', ',', ';', '\\', '|', '+', '#', '@', '(', ')', '[', ']', '{', '}',
)

/** Splits static prefix / locked settled text into compact wrappable chunks so layout stays light at 60 Hz. */
private fun splitStaticChunks(text: String): List<StaticChunk> {
    val out = ArrayList<StaticChunk>()
    val buf = StringBuilder()
    var nextId = 0
    fun flush() {
        if (buf.isNotEmpty()) {
            out.add(StaticChunk(nextId++, buf.toString(), false))
            buf.setLength(0)
        }
    }
    for (ch in text) {
        when {
            ch == '\n' -> {
                flush()
                out.add(StaticChunk(nextId++, "\n", true))
            }
            ch == ' ' || ch == '\t' || ch in BREAK_AFTER_CHARS -> {
                buf.append(ch)
                flush()
            }
            else -> {
                buf.append(ch)
                val isWide = ch.code > 0x2E7F
                if ((isWide && buf.length >= 4) || buf.length >= 12) {
                    flush()
                }
            }
        }
    }
    flush()
    return out
}

private data class VoiceLineBreakData(val isLineBreak: Boolean = true)

private fun Modifier.voiceLineBreak(): Modifier = this.then(
    object : ParentDataModifier {
        override fun Density.modifyParentData(parentData: Any?): Any = VoiceLineBreakData(true)
    },
)

/**
 * Lightweight inline flow layout for per-character reveal animation (zero inter-char gap)
 * with explicit newline break support (matches `IOSVoiceWrapLayout`).
 */
@Composable
private fun VoiceWrapLayout(
    lineSpacing: Dp = 3.dp,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    Layout(content = content, modifier = modifier) { measurables, constraints ->
        val maxW = if (constraints.hasBoundedWidth) constraints.maxWidth else Int.MAX_VALUE
        val spacingPx = lineSpacing.roundToPx()
        val fallbackLineH = 22.dp.roundToPx()
        val loose = Constraints(minWidth = 0, maxWidth = maxW, minHeight = 0, maxHeight = Constraints.Infinity)

        val placements = ArrayList<Triple<androidx.compose.ui.layout.Placeable, Int, Int>>(measurables.size)
        var x = 0
        var y = 0
        var lineH = 0
        var usedW = 0

        for (m in measurables) {
            val isBreak = (m.parentData as? VoiceLineBreakData)?.isLineBreak == true
            if (isBreak) {
                y += max(lineH, fallbackLineH) + spacingPx
                x = 0
                lineH = 0
                continue
            }
            val p = m.measure(loose)
            if (x > 0 && maxW != Int.MAX_VALUE && x + p.width > maxW) {
                y += max(lineH, fallbackLineH) + spacingPx
                x = 0
                lineH = 0
            }
            placements.add(Triple(p, x, y))
            x += p.width
            lineH = max(lineH, p.height)
            usedW = max(usedW, x)
        }

        val totalW = if (constraints.hasBoundedWidth) constraints.maxWidth else usedW.coerceIn(constraints.minWidth, constraints.maxWidth)
        val totalH = max(y + lineH, fallbackLineH).coerceIn(constraints.minHeight, constraints.maxHeight)

        layout(totalW, totalH) {
            for ((placeable, px, py) in placements) {
                placeable.placeRelative(px, py)
            }
        }
    }
}
