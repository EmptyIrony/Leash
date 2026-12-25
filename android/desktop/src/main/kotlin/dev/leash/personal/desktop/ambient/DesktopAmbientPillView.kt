package dev.leash.personal.desktop.ambient

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Help
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.NorthEast
import androidx.compose.material.icons.rounded.PanTool
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.platform.formatFixed
import dev.leash.personal.desktop.ambient.DesktopAmbientPill.Companion.COMPACT_PILL_HEIGHT
import dev.leash.personal.desktop.ambient.DesktopAmbientPill.Companion.EXPANDED_CARD_WIDTH
import dev.leash.personal.desktop.ambient.DesktopAmbientPill.Companion.TOP_SHADOW_INSET
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.pill_agents_ready
import dev.leash.personal.desktop.res.pill_allow
import dev.leash.personal.desktop.res.pill_answer
import dev.leash.personal.desktop.res.pill_approval_count
import dev.leash.personal.desktop.res.pill_approval_needed
import dev.leash.personal.desktop.res.pill_badge_active
import dev.leash.personal.desktop.res.pill_badge_more
import dev.leash.personal.desktop.res.pill_connected_open
import dev.leash.personal.desktop.res.pill_decline
import dev.leash.personal.desktop.res.pill_deny
import dev.leash.personal.desktop.res.pill_disconnected
import dev.leash.personal.desktop.res.pill_input_needed
import dev.leash.personal.desktop.res.pill_offline
import dev.leash.personal.desktop.res.pill_pin
import dev.leash.personal.desktop.res.pill_ready
import dev.leash.personal.desktop.res.pill_running_tool
import dev.leash.personal.desktop.res.pill_speed_count
import dev.leash.personal.desktop.res.pill_streaming
import dev.leash.personal.desktop.res.pill_streaming_tokens
import dev.leash.personal.desktop.res.pill_subagent
import dev.leash.personal.desktop.res.pill_subagent_plain
import dev.leash.personal.desktop.res.pill_thinking
import dev.leash.personal.desktop.res.pill_title_active
import dev.leash.personal.desktop.res.pill_title_approval
import dev.leash.personal.desktop.res.pill_title_leash
import dev.leash.personal.desktop.res.pill_tps
import dev.leash.personal.desktop.res.pill_unpin
import dev.leash.personal.desktop.res.pill_waiting_bridge
import dev.leash.personal.desktop.res.pill_working
import dev.leash.personal.desktop.res.pill_working_count
import dev.leash.personal.desktop.ui.AuroraBeam
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.LiveEqualizer
import dev.leash.personal.ui.ambient.AmbientActivity
import dev.leash.personal.ui.ambient.AmbientBadge
import dev.leash.personal.ui.ambient.AmbientPillContent
import dev.leash.personal.ui.ambient.AmbientSubtitle
import dev.leash.personal.ui.ambient.AmbientTitle
import dev.leash.personal.ui.chat.compactNumber
import dev.leash.personal.ui.chat.durationText
import dev.leash.personal.ui.chat.liveText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/** The pill's fixed dark surface and ink (ios MacAmbientPillView): it reads the same over any wallpaper, in either theme. */
private val Obsidian = Color(0.039f, 0.047f, 0.078f)
private val InkPrimary = Color(0.955f, 0.965f, 0.988f)
private val InkSecondary = Color(0.66f, 0.70f, 0.80f)
private val InkTertiary = Color(0.48f, 0.53f, 0.63f)
private val AllowInk = Color(0.03f, 0.14f, 0.08f)

/** What the pill's buttons do (the window wires them to the model; screenshots pass nothing). */
class AmbientPillActions(
    val open: (sessionId: String?) -> Unit = {},
    val togglePinned: () -> Unit = {},
    val allow: () -> Unit = {},
    val deny: () -> Unit = {},
    val decline: () -> Unit = {},
)

/**
 * The obsidian pill and its hover card (ios MacAmbientPillView), top-aligned in its window with room around it for the
 * shadow. Compact: the waiting request, the running agents with their speed, or Ready / Offline. Expanded: the conversation
 * it follows, what it is doing, and Allow / Deny (or Answer in Leash) for a waiting request. Always drawn in the dark
 * palette; [live] (the window is on screen) runs the equalizer, the pulse and the beam.
 */
@Composable
fun AmbientPillSurface(
    content: AmbientPillContent,
    expanded: Boolean,
    pinned: Boolean,
    live: Boolean,
    agentLabel: (String) -> String,
    actions: AmbientPillActions,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val aura = when (content.mode) {
        AmbientPillContent.Mode.Pending -> c.attention
        AmbientPillContent.Mode.Running -> c.agentTint(content.activeAgent)
        AmbientPillContent.Mode.Idle -> if (content.connected) c.accent else InkTertiary
    }
    val pending = content.pending != null
    val shape = ContinuousShape(if (expanded) 20.dp else 16.dp)
    Column(modifier.padding(top = TOP_SHADOW_INSET.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier
                .shadow(if (expanded) 12.dp else 8.dp, shape, clip = false, ambientColor = Color.Black.copy(alpha = if (expanded) 0.42f else 0.34f), spotColor = Color.Black.copy(alpha = if (expanded) 0.42f else 0.34f))
                .shadow(if (expanded) 10.dp else 6.dp, shape, clip = false, ambientColor = aura.copy(alpha = if (pending) 0.22f else 0.08f), spotColor = aura.copy(alpha = if (pending) 0.22f else 0.08f))
                .clip(shape)
                .background(Obsidian.copy(alpha = 0.93f))
                .background(Brush.radialGradient(listOf(aura.copy(alpha = if (expanded) 0.18f else 0.20f), Color.Transparent), center = Offset(0f, 0f), radius = if (expanded) 400f else 220f))
                .background(Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.09f), Color.White.copy(alpha = 0.02f), Color.Transparent)))
                .border(
                    0.9.dp,
                    Brush.linearGradient(listOf(Color.White.copy(alpha = if (expanded) 0.24f else 0.20f), aura.copy(alpha = if (pending) 0.55f else 0.34f), Color.White.copy(alpha = 0.08f))),
                    shape,
                ),
        ) {
            AnimatedContent(expanded, transitionSpec = { (fadeIn(tween(160)) + scaleIn(initialScale = 0.96f)) togetherWith (fadeOut(tween(120)) + scaleOut(targetScale = 0.98f)) }) { open ->
                if (open) ExpandedCard(content, aura, pinned, live, agentLabel, actions) else CompactPill(content, aura, live, actions)
            }
            if (live && expanded && content.mode == AmbientPillContent.Mode.Running) {
                AuroraBeam(c.agentTint(content.activeAgent), c.agentTint(content.activeAgent).copy(alpha = 0.55f), Modifier.align(Alignment.TopCenter), height = 2.dp)
            }
        }
    }
}

@Composable
private fun CompactPill(content: AmbientPillContent, aura: Color, live: Boolean, actions: AmbientPillActions) {
    val c = Leash.colors
    val label = compactLabel(content)
    Row(
        Modifier.height(COMPACT_PILL_HEIGHT.dp).defaultMinSize(minWidth = 118.dp)
            .pressable(scale = PressScale.Compact, onClickLabel = label) { actions.open(content.targetSessionId) }
            .padding(horizontal = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val pending = content.pending
        when {
            pending != null -> {
                PulsingDot(c.attention, live)
                AgentIcon(pending.agentId, 13.dp)
                Text(label, style = DeskType.of(11.5f, FontWeight.SemiBold), color = InkPrimary, maxLines = 1)
            }
            content.runningCount > 0 -> {
                OrbCluster(content.runningAgents.ifEmpty { listOf(content.activeAgent) })
                Equalizer(aura, 11.dp, live)
                Text(label, style = DeskType.of(11.5f, FontWeight.SemiBold).tabular(), color = InkPrimary, maxLines = 1)
            }
            else -> {
                IdleDot(content.connected)
                Text(label, style = DeskType.of(11.5f, FontWeight.Medium), color = InkSecondary, maxLines = 1)
            }
        }
    }
}

@Composable
private fun compactLabel(content: AmbientPillContent): String {
    val pending = content.pending
    return when {
        pending != null && content.pendingCount > 1 -> stringResource(Res.string.pill_approval_count, content.pendingCount)
        pending != null -> stringResource(if (pending.isPermission) Res.string.pill_approval_needed else Res.string.pill_input_needed)
        content.runningCount > 0 -> {
            val tps = content.tokensPerSecond
            if (tps != null) {
                val speed = tpsText(tps)
                if (content.runningCount > 1) stringResource(Res.string.pill_speed_count, speed, content.runningCount) else speed
            } else {
                stringResource(Res.string.pill_working_count, content.runningCount)
            }
        }
        content.connected -> stringResource(Res.string.pill_ready)
        else -> stringResource(Res.string.pill_offline)
    }
}

@Composable
private fun tpsText(tps: Double): String = stringResource(Res.string.pill_tps, formatFixed(tps, if (tps >= 10) 0 else 1))

@Composable
private fun ExpandedCard(content: AmbientPillContent, aura: Color, pinned: Boolean, live: Boolean, agentLabel: (String) -> String, actions: AmbientPillActions) {
    Column(
        Modifier.width(EXPANDED_CARD_WIDTH.dp).padding(horizontal = 13.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Header(content, aura, pinned, agentLabel, actions)
        StatusStrip(content, aura, live)
        if (content.pending != null) ActionBar(content, actions)
    }
}

@Composable
private fun Header(content: AmbientPillContent, aura: Color, pinned: Boolean, agentLabel: (String) -> String, actions: AmbientPillActions) {
    val c = Leash.colors
    val title = when (val t = content.title) {
        is AmbientTitle.Conversation -> t.title
        AmbientTitle.ApprovalRequested -> stringResource(Res.string.pill_title_approval)
        AmbientTitle.ActiveSession -> stringResource(Res.string.pill_title_active)
        AmbientTitle.Leash -> stringResource(Res.string.pill_title_leash)
    }
    val subtitle = when (val s = content.subtitle) {
        is AmbientSubtitle.Folder -> s.name
        is AmbientSubtitle.Subagent -> s.label
        AmbientSubtitle.Disconnected -> stringResource(Res.string.pill_disconnected)
        null -> null
    }
    val badge = when (val b = content.badge) {
        is AmbientBadge.MorePending -> stringResource(Res.string.pill_badge_more, b.more)
        is AmbientBadge.Active -> stringResource(Res.string.pill_badge_active, b.count)
        null -> null
    }
    Row(horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(
            Modifier.weight(1f).pressable(scale = PressScale.Compact, onClickLabel = title) { actions.open(content.targetSessionId) },
            horizontalArrangement = Arrangement.spacedBy(9.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val tile = ContinuousShape(8.dp)
            Box(
                Modifier.size(28.dp).background(aura.copy(alpha = 0.16f), tile).border(0.8.dp, aura.copy(alpha = 0.35f), tile),
                contentAlignment = Alignment.Center,
            ) { AgentIcon(content.activeAgent, 15.dp) }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = DeskType.of(12.5f, FontWeight.SemiBold), color = InkPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(agentLabel(content.activeAgent), style = DeskType.of(10.5f, FontWeight.Medium), color = aura, maxLines = 1)
                    if (subtitle != null) {
                        Text("·", style = DeskType.of(10.5f), color = InkTertiary)
                        Text(subtitle, style = DeskType.of(10.5f), color = InkSecondary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                    }
                }
            }
            if (badge != null) {
                Text(
                    badge, style = DeskType.of(10f, FontWeight.SemiBold).tabular(), color = InkSecondary, maxLines = 1,
                    modifier = Modifier.background(Color.White.copy(alpha = 0.08f), CircleShape).padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
            Icon(Icons.Rounded.NorthEast, null, Modifier.size(11.dp), tint = InkTertiary)
        }
        val pinHelp = stringResource(if (pinned) Res.string.pill_unpin else Res.string.pill_pin)
        DeskTooltip(pinHelp) {
            Box(
                Modifier.size(22.dp).pressable(onClickLabel = pinHelp, onClick = actions.togglePinned)
                    .background(Color.White.copy(alpha = if (pinned) 0.12f else 0.05f), CircleShape),
                contentAlignment = Alignment.Center,
            ) { Icon(if (pinned) Icons.Rounded.PushPin else Icons.Outlined.PushPin, pinHelp, Modifier.size(11.dp), tint = if (pinned) c.accent else InkTertiary) }
        }
    }
}

@Composable
private fun StatusStrip(content: AmbientPillContent, aura: Color, live: Boolean) {
    val c = Leash.colors
    val strip = ContinuousShape(10.dp)
    Row(
        Modifier.fillMaxWidth().background(Color.White.copy(alpha = 0.055f), strip).border(0.7.dp, Color.White.copy(alpha = 0.07f), strip)
            .padding(horizontal = 10.dp, vertical = 7.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val pending = content.pending
        when {
            pending != null -> {
                val cmd = content.commandPreview
                Icon(if (pending.isPermission) Icons.Rounded.PanTool else Icons.AutoMirrored.Rounded.Help, null, Modifier.size(12.dp), tint = c.attention)
                Text(
                    cmd ?: pending.toolTitle.orEmpty(),
                    Modifier.weight(1f),
                    style = if (cmd != null) DeskType.of(11f, mono = true) else DeskType.of(11.5f),
                    color = InkPrimary.copy(alpha = 0.92f), maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
            }
            content.runningCount > 0 -> {
                Equalizer(aura, 11.dp, live)
                Text(activityText(content.activity), Modifier.weight(1f), style = DeskType.of(11.5f), color = InkPrimary.copy(alpha = 0.90f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                val metric = content.tokensPerSecond?.let { tpsText(it) } ?: content.elapsedSeconds?.let { durationText(it) }
                if (metric != null) Text(metric, style = DeskType.of(10.5f, FontWeight.SemiBold, mono = true).tabular(), color = aura, maxLines = 1)
            }
            else -> {
                IdleDot(content.connected)
                val idle = when {
                    !content.connected -> stringResource(Res.string.pill_waiting_bridge)
                    content.readyAgents > 0 -> pluralStringResource(Res.plurals.pill_agents_ready, content.readyAgents, content.readyAgents)
                    else -> stringResource(Res.string.pill_connected_open)
                }
                Text(idle, Modifier.weight(1f), style = DeskType.of(11.5f), color = InkSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
private fun activityText(a: AmbientActivity): String = when (a) {
    is AmbientActivity.Carried -> liveText(a.action)
    is AmbientActivity.Tool -> a.title
    is AmbientActivity.Subagent -> stringResource(Res.string.pill_subagent, a.title ?: stringResource(Res.string.pill_subagent_plain))
    is AmbientActivity.Streaming -> stringResource(Res.string.pill_streaming_tokens, compactNumber(a.outputTokens))
    AmbientActivity.StreamingResponse -> stringResource(Res.string.pill_streaming)
    AmbientActivity.RunningTool -> stringResource(Res.string.pill_running_tool)
    AmbientActivity.Thinking -> stringResource(Res.string.pill_thinking)
    AmbientActivity.Working -> stringResource(Res.string.pill_working)
}

@Composable
private fun ActionBar(content: AmbientPillContent, actions: AmbientPillActions) {
    val c = Leash.colors
    val pending = content.pending ?: return
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (pending.isPermission) {
            PillButton(stringResource(Res.string.pill_deny), Icons.Rounded.Close, null, c.danger, c.danger.copy(alpha = 0.15f), c.danger.copy(alpha = 0.32f), Modifier.weight(1f), actions.deny)
            PillButton(stringResource(Res.string.pill_allow), Icons.Rounded.Check, null, AllowInk, c.success, null, Modifier.weight(1f), actions.allow)
        } else {
            PillButton(stringResource(Res.string.pill_decline), null, null, InkSecondary, Color.White.copy(alpha = 0.08f), null, Modifier.weight(1f), actions.decline)
            PillButton(stringResource(Res.string.pill_answer), null, Icons.Rounded.NorthEast, InkPrimary, c.accent, null, Modifier.weight(1f)) { actions.open(pending.sessionId) }
        }
    }
}

@Composable
private fun PillButton(title: String, icon: ImageVector?, trailing: ImageVector?, fg: Color, bg: Color, border: Color?, modifier: Modifier, onClick: () -> Unit) {
    val shape = ContinuousShape(8.dp)
    Row(
        modifier.height(28.dp).pressable(onClickLabel = title, onClick = onClick).background(bg, shape)
            .then(if (border != null) Modifier.border(0.8.dp, border, shape) else Modifier),
        horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) Icon(icon, null, Modifier.size(11.dp), tint = fg)
        Text(title, style = DeskType.of(11.5f, FontWeight.SemiBold), color = fg, maxLines = 1)
        if (trailing != null) Icon(trailing, null, Modifier.size(10.dp), tint = fg)
    }
}

/** The live equalizer while the pill is on screen; three still bars otherwise. */
@Composable
private fun Equalizer(tint: Color, height: Dp, live: Boolean) {
    if (live) {
        LiveEqualizer(tint, height)
    } else {
        Row(Modifier.height(height), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.Bottom) {
            for (f in floatArrayOf(0.55f, 0.85f, 0.45f)) Box(Modifier.width(2.2.dp).fillMaxHeight(f).background(tint, CircleShape))
        }
    }
}

/** Up to three running agents' colours, overlapping. */
@Composable
private fun OrbCluster(agents: List<String>) {
    val c = Leash.colors
    Row {
        agents.forEachIndexed { i, a ->
            Box(Modifier.offset(x = (-3 * i).dp).size(7.dp).background(c.agentTint(a), CircleShape).border(1.dp, Obsidian, CircleShape))
        }
    }
}

@Composable
private fun IdleDot(connected: Boolean) {
    val color = if (connected) Leash.colors.accent else InkTertiary
    Box(Modifier.size(12.dp), contentAlignment = Alignment.Center) {
        Box(Modifier.size(12.dp).background(color.copy(alpha = 0.24f), CircleShape))
        Box(Modifier.size(6.dp).background(color, CircleShape))
    }
}

/** A request waits: a dot whose halo breathes (1.15 s) while the pill is on screen. */
@Composable
private fun PulsingDot(color: Color, live: Boolean) {
    val pulsing = live && !LocalReduceMotion.current
    val p = if (pulsing) {
        val v by rememberInfiniteTransition().animateFloat(0f, 1f, infiniteRepeatable(tween(1150, easing = FastOutSlowInEasing), RepeatMode.Reverse))
        v
    } else {
        0f
    }
    Box(Modifier.size(13.dp), contentAlignment = Alignment.Center) {
        Box(Modifier.size(13.dp).scale(0.85f + 0.33f * p).background(color.copy(alpha = 0.16f + 0.26f * p), CircleShape))
        Box(Modifier.size(6.5.dp).background(color, CircleShape))
    }
}
