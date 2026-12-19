package dev.leash.personal.desktop.welcome

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.awt.awtEventOrNull
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.newsession_offline
import dev.leash.personal.desktop.res.newsession_ready
import dev.leash.personal.desktop.res.newsession_remote_help
import dev.leash.personal.desktop.res.newsession_starting_state
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import org.jetbrains.compose.resources.stringResource

enum class PodLiveness { Ready, Starting, Offline }

/** An agent to start with (ios MacNewSessionAgentPod): its emblem, name, live state, a check when picked. */
@Composable
fun NewSessionAgentPod(id: String, name: String, liveness: PodLiveness, remote: Boolean, selected: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(DeskRadius.row)
    val hover = remember { MutableInteractionSource() }
    val hovered by hover.collectIsHoveredAsState()
    val fill by animateColorAsState(
        when {
            selected -> c.accent.copy(alpha = 0.08f).compositeOver(c.bgRaised)
            hovered -> c.bgRaised.copy(alpha = 0.9f)
            else -> c.bgRaised.copy(alpha = 0.6f)
        },
        Motion.quick(),
    )
    Box(
        modifier
            .pressable(scale = PressScale.Row, onClickLabel = name, onClick = onClick)
            .hoverable(hover)
            .background(fill, shape)
            .border(if (selected) 1.5.dp else 1.dp, if (selected) c.accent.copy(alpha = 0.75f) else c.hairline, shape),
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
            Box(
                Modifier.size(32.dp).background(c.bgSunken, CircleShape).border(1.dp, if (selected) c.accent.copy(alpha = 0.55f) else c.hairline, CircleShape),
                contentAlignment = Alignment.Center,
            ) { AgentIcon(id, 17.dp) }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(name, style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    if (remote) {
                        DeskTooltip(stringResource(Res.string.newsession_remote_help, name)) {
                            Icon(LeashIcons.server, null, Modifier.size(11.dp), tint = c.textTertiary)
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    val tint = when (liveness) { PodLiveness.Ready -> c.success; PodLiveness.Starting -> c.running; PodLiveness.Offline -> c.textTertiary }
                    Box(Modifier.size(5.5.dp).background(tint, CircleShape))
                    Text(
                        stringResource(when (liveness) { PodLiveness.Ready -> Res.string.newsession_ready; PodLiveness.Starting -> Res.string.newsession_starting_state; PodLiveness.Offline -> Res.string.newsession_offline }),
                        style = DeskType.of(11.5f),
                        color = if (liveness == PodLiveness.Offline) c.textTertiary else c.textSecondary,
                        maxLines = 1,
                    )
                }
            }
        }
        AnimatedVisibility(selected, Modifier.align(Alignment.TopEnd).padding(6.dp), enter = fadeIn(), exit = fadeOut()) {
            Icon(LeashIcons.doneFilled, null, Modifier.size(11.dp), tint = c.accent)
        }
    }
}

/** A recent folder (ios MacRecentFolderRow): its name over its short path. One click picks it, a double click starts there. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun RecentFolderRow(name: String, path: String, selected: Boolean, busy: Boolean, onSelect: () -> Unit, onConfirm: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(7.dp)
    val hover = remember { MutableInteractionSource() }
    val hovered by hover.collectIsHoveredAsState()
    val fill by animateColorAsState(if (selected) c.accent.copy(alpha = 0.12f) else if (hovered) c.bgRaised.copy(alpha = 0.65f) else Color.Transparent, Motion.quick())
    DeskTooltip(path) {
        Row(
            Modifier.fillMaxWidth()
                .onPointerEvent(PointerEventType.Press) { e -> if ((e.awtEventOrNull?.clickCount ?: 1) >= 2) onConfirm() }
                .pressable(scale = PressScale.Row, onClickLabel = name, onClick = onSelect)
                .hoverable(hover)
                .background(fill, shape)
                .padding(horizontal = 9.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            Icon(if (selected) LeashIcons.doneFilled else LeashIcons.folder, null, Modifier.size(14.dp), tint = if (selected) c.accent else c.textSecondary)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
                Text(name, style = DeskType.of(13f, if (selected) FontWeight.SemiBold else FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(path, style = DeskType.of(11.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.StartEllipsis)
            }
            when {
                busy -> Spinner(size = 13.dp)
                hovered || selected -> Text("↵", style = DeskType.of(12f), color = c.textTertiary, modifier = Modifier.width(14.dp))
            }
        }
    }
}
