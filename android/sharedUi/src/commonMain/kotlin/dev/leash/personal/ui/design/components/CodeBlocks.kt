package dev.leash.personal.ui.design.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.markdown.BlockText
import kotlinx.coroutines.delay

/** A line in a [DiffBlock]. */
sealed interface DiffLineModel {
    data class Same(val text: String) : DiffLineModel
    data class Add(val text: String) : DiffLineModel
    data class Del(val text: String) : DiffLineModel
    data class Gap(val label: String) : DiffLineModel
}

/**
 * A compact diff: sunken inset box with a hairline; header strip (path, head-truncated, and +a −d), lines in monoSmall
 * on add/del tints with a sign column, gap labels, and an optional plain toggle at the bottom.
 */
@Composable
fun DiffBlock(
    path: String,
    adds: Int,
    dels: Int,
    lines: List<DiffLineModel>,
    modifier: Modifier = Modifier,
    toggleLabel: String? = null,
    onToggle: () -> Unit = {},
    onPath: () -> Unit = {},
) {
    val c = Leash.colors
    Column(modifier.fillMaxWidth().clip(LeashShapes.inset).background(c.bgSunken).border(1.dp, c.hairline, LeashShapes.inset)) {
        Row(Modifier.fillMaxWidth().background(c.hairline).padding(horizontal = 8.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(
                path, style = Leash.type.monoSmall.copy(fontSize = Leash.type.caption.fontSize), color = c.textPrimary,
                maxLines = 1, overflow = TextOverflow.StartEllipsis,
                modifier = Modifier.weight(1f).pressable(scale = PressScale.Text, onClick = onPath),
            )
            Text("+$adds", style = Leash.type.monoSmall.copy(fontSize = Leash.type.caption.fontSize), color = c.success)
            Text("−$dels", style = Leash.type.monoSmall.copy(fontSize = Leash.type.caption.fontSize), color = c.danger)
        }
        BoxWithConstraints {
            val boxWidth = maxWidth
            val scroll = rememberScrollState()
            HorizontalScrollBox(scroll) { scrollModifier ->
                Column(scrollModifier.padding(vertical = 4.dp).widthIn(min = boxWidth).width(IntrinsicSize.Max)) {
                    lines.forEach { l ->
                        when (l) {
                            is DiffLineModel.Gap -> Text(l.label, style = Leash.type.caption2, color = c.textTertiary, modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp))
                            else -> {
                                val (sign, text, bg) = when (l) {
                                    is DiffLineModel.Add -> Triple("+", l.text, c.diffAddBg)
                                    is DiffLineModel.Del -> Triple("−", l.text, c.diffDelBg)
                                    is DiffLineModel.Same -> Triple(" ", l.text, Color.Transparent)
                                    else -> Triple("", "", Color.Transparent)
                                }
                                Text(
                                    "$sign $text", style = Leash.type.monoSmall, color = c.textPrimary, softWrap = false,
                                    modifier = Modifier.fillMaxWidth().background(bg).padding(horizontal = 8.dp, vertical = 1.dp),
                                )
                            }
                        }
                    }
                }
            }
        }
        if (toggleLabel != null) {
            Text(toggleLabel, style = Leash.type.caption, color = c.accent, modifier = Modifier.pressable(scale = PressScale.Text, onClick = onToggle).padding(8.dp))
        }
    }
}

/**
 * A fenced code block: sunken inset box, language + copy feedback header, mono 13 with horizontal scroll edge fades. In a message
 * its code is block [index].
 */
@Composable
fun CodeBlock(
    code: String,
    modifier: Modifier = Modifier,
    language: String? = null,
    copyLabel: String = "Copy",
    copiedLabel: String = "Copied",
    index: Long = 0,
    onCopy: () -> Unit = {},
) {
    val c = Leash.colors
    val scroll = rememberScrollState()
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) {
        if (copied) {
            delay(1400L)
            copied = false
        }
    }
    Column(modifier.fillMaxWidth().clip(LeashShapes.inset).background(c.bgSunken).border(1.dp, c.hairline, LeashShapes.inset)) {
        Row(Modifier.fillMaxWidth().padding(start = 10.dp, end = 8.dp, top = 2.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(language ?: "code", style = Leash.type.caption2, color = c.textTertiary, modifier = Modifier.weight(1f))
            Row(
                Modifier
                    .heightIn(min = 36.dp)
                    .pressable(onClickLabel = copyLabel) {
                        copied = true
                        onCopy()
                    }
                    .padding(horizontal = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(
                    if (copied) LeashIcons.check else LeashIcons.copy,
                    copyLabel,
                    Modifier.size(14.dp),
                    tint = if (copied) c.success else c.textTertiary,
                )
                if (copied) Text(copiedLabel, style = Leash.type.caption2, color = c.success)
            }
        }
        HorizontalScrollBox(scroll) { scrollModifier ->
            val canBack = scroll.canScrollBackward
            val canFwd = scroll.goesOn
            Box(
                Modifier
                    .fillMaxWidth()
                    .then(
                        if (canBack || canFwd) Modifier
                            .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                            .drawWithContent {
                                drawContent()
                                val leadW = 18.dp.toPx()
                                val trailW = 24.dp.toPx()
                                if (canBack && size.width > leadW) {
                                    drawRect(
                                        Brush.horizontalGradient(
                                            0f to Color.Transparent,
                                            1f to Color.Black,
                                            startX = 0f,
                                            endX = leadW,
                                        ),
                                        size = Size(leadW, size.height),
                                        blendMode = BlendMode.DstIn,
                                    )
                                }
                                if (canFwd && size.width > trailW) {
                                    drawRect(
                                        Brush.horizontalGradient(
                                            0f to Color.Black,
                                            1f to Color.Transparent,
                                            startX = size.width - trailW,
                                            endX = size.width,
                                        ),
                                        topLeft = Offset(size.width - trailW, 0f),
                                        size = Size(trailW, size.height),
                                        blendMode = BlendMode.DstIn,
                                    )
                                }
                            } else Modifier,
                    ),
            ) {
                BlockText(
                    code, style = Leash.type.mono.copy(lineHeight = Leash.type.mono.lineHeight), color = c.textPrimary, softWrap = false,
                    modifier = scrollModifier.padding(start = 10.dp, end = 10.dp, bottom = 10.dp), index = index,
                )
            }
        }
    }
}
