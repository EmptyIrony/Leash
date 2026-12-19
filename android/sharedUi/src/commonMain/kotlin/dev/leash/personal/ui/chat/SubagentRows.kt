package dev.leash.personal.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LiveDots
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.shimmer
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.prompt_label
import dev.leash.personal.ui.res.show_less
import dev.leash.personal.ui.res.show_more

/** The subagent's current action: frameless Orbit telemetry matrix and specular shimmer, or amber while blocked. */
@Composable
fun SubagentLiveLine(text: String, blocked: Boolean) {
    val c = Leash.colors
    val phase = rememberLivePhase(!blocked)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.size(18.dp), contentAlignment = Alignment.Center) {
            if (blocked) Icon(LeashIcons.needsYou, null, Modifier.size(15.dp), tint = c.attention)
            else LiveDots(phase, size = 16.dp)
        }
        Text(
            text,
            style = Leash.type.footnote.medium(),
            color = if (blocked) c.attention else c.textPrimary.copy(alpha = if (c.dark) 0.68f else 0.70f),
            maxLines = 1,
            overflow = TextOverflow.MiddleEllipsis,
            modifier = Modifier.shimmer(!blocked, phase, leadingInset = 26.dp),
        )
    }
}

/** The parent agent's instructions to a subagent: a quote, not a user bubble (the user didn't write it). */
@Composable
fun PromptQuote(text: String) {
    dev.leash.personal.ui.components.ObserveChat()
    val c = Leash.colors
    var expanded by rememberSaveable(text.length) { mutableStateOf(false) }
    val trimmed = text.trim()
    val long = trimmed.length > 240 || trimmed.count { it == '\n' } > 2
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
        Box(Modifier.padding(vertical = 2.dp).width(2.dp).fillMaxHeight().clip(LeashShapes.capsule).background(c.accent.copy(alpha = 0.35f)))
        Column(Modifier.padding(start = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(stringResource(Res.string.prompt_label), style = Leash.type.caption.medium(), color = c.textTertiary)
            Text(trimmed, style = Leash.type.subheadline, color = c.textSecondary, maxLines = if (expanded) Int.MAX_VALUE else 3, overflow = TextOverflow.Ellipsis)
            if (long) Text(
                stringResource(if (expanded) Res.string.show_less else Res.string.show_more), Modifier.pressable(scale = PressScale.Text) { expanded = !expanded }.padding(vertical = 4.dp),
                style = Leash.type.caption.medium(), color = c.accent,
            )
        }
    }
}
