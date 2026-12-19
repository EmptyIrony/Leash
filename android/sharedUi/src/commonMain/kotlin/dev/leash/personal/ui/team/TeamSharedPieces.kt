package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.isSpecified
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamFlag
import dev.leash.personal.core.team.TeamNext
import dev.leash.personal.core.team.TeamPresence
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashRadius
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular

/** Semantic colors & labels for [TeamPresence]. */
object TeamPresenceStyle {
    @Composable
    fun tint(p: TeamPresence): Color = when (p) {
        TeamPresence.Working -> Leash.colors.running
        TeamPresence.WaitingForYou -> Leash.colors.attention
        TeamPresence.Offline -> Leash.colors.textTertiary
        else -> Leash.colors.textSecondary
    }

    @Composable
    fun ring(p: TeamPresence): Color = when (p) {
        TeamPresence.Working -> Leash.colors.running
        TeamPresence.WaitingForYou -> Leash.colors.attention
        else -> Leash.colors.hairline
    }

    @Composable
    fun label(p: TeamPresence): String = when (p) {
        TeamPresence.Working -> TeamStrings.working
        TeamPresence.Idle -> TeamStrings.idle
        TeamPresence.WaitingForYou -> TeamStrings.waiting
        is TeamPresence.NextRun -> TeamStrings.nextAt(p.atMs)
        TeamPresence.Offline -> TeamStrings.offline
    }
}

/** Raised card surface for Team items (continuous corners, hairline or attention border). */
@Composable
fun Modifier.teamCard(radius: Dp = LeashRadius.card, attention: Boolean = false): Modifier {
    val c = Leash.colors
    val shape = remember(radius) { ContinuousShape(radius) }
    val borderColor = if (attention) c.attention.copy(alpha = 0.45f) else c.hairline
    return this.clip(shape).background(c.bgRaised).border(1.dp, borderColor, shape)
}

/** Docked glass tray surface above the thread composer. */
@Composable
fun Modifier.teamDockedTray(tint: Color = Color.Unspecified, border: Color = Color.Unspecified): Modifier {
    val shape = LeashShapes.tray
    var m = this.glass(shape, tint = tint, blur = true)
    if (border.isSpecified) m = m.border(1.dp, border, shape)
    return m
}

/** Relay chain: past participants -> holder (name + status dot) -> approval/next -> round badge. */
@Composable
fun TeamRelayChain(
    thread: TeamThread,
    board: TeamBoard,
    modifier: Modifier = Modifier,
    compact: Boolean = false,
) {
    val c = Leash.colors
    val trail = remember(thread.participants, thread.holder) { teamRelayTrail(thread.participants, thread.holder) }
    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        trail.forEachIndexed { idx, agent ->
            val isHolder = agent == thread.holder
            if (idx > 0) Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(11.dp), tint = c.textTertiary)
            val tint = c.agentTint(agent)
            Row(
                Modifier
                    .alpha(if (isHolder) 1f else 0.7f)
                    .clip(LeashShapes.capsule)
                    .background(if (isHolder) tint.copy(alpha = 0.14f) else c.bgSunken)
                    .then(if (isHolder) Modifier.border(0.75.dp, tint.copy(alpha = 0.45f), LeashShapes.capsule) else Modifier)
                    .padding(horizontal = if (isHolder && !compact) 8.dp else 5.dp, vertical = 3.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                AgentIcon(agent, size = if (isHolder) 14.dp else 12.dp)
                if (isHolder && !compact) {
                    Text(board.name(agent), style = Leash.type.caption.semibold(), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (thread.running && thread.handoff == null) {
                        Box(Modifier.size(6.dp).clip(CircleShape).background(c.running))
                    } else if (thread.waiting || thread.approval != null) {
                        Box(Modifier.size(6.dp).clip(CircleShape).background(c.attention))
                    }
                }
            }
        }
        val approval = thread.approval
        val next = thread.next
        when {
            approval != null -> {
                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(11.dp), tint = c.attention)
                Row(
                    Modifier.clip(LeashShapes.capsule).background(c.attention.copy(alpha = 0.14f)).padding(horizontal = 5.dp, vertical = 3.dp),
                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    AgentIcon(approval.to, size = 12.dp)
                    Icon(LeashIcons.needsYou, null, Modifier.size(11.dp), tint = c.attention)
                }
            }
            next is TeamNext.HandOver -> {
                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(11.dp), tint = c.accent)
                val accentColor = c.accent.copy(alpha = 0.7f)
                Box(
                    Modifier
                        .drawBehind {
                            drawRoundRect(
                                color = accentColor,
                                cornerRadius = CornerRadius(size.height / 2f, size.height / 2f),
                                style = Stroke(width = 1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 2.dp.toPx()))),
                            )
                        }
                        .padding(horizontal = 5.dp, vertical = 3.dp),
                ) {
                    AgentIcon(next.to, size = 12.dp)
                }
            }
            next is TeamNext.Finish -> {
                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(11.dp), tint = c.textTertiary)
                Icon(LeashIcons.doneFilled, null, Modifier.size(13.dp), tint = c.success)
            }
        }
        if (!compact) {
            Spacer(Modifier.weight(1f))
            if (thread.round > 1) {
                val warn = thread.round >= 3
                val fg = if (warn) c.attention else c.textSecondary
                val bg = if (warn) c.attention.copy(alpha = 0.14f) else c.textTertiary.copy(alpha = 0.14f)
                Text(
                    TeamStrings.roundShort(thread.round),
                    style = Leash.type.caption2.semibold().tabular(),
                    color = fg,
                    modifier = Modifier.clip(LeashShapes.capsule).background(bg).padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

/** Automatic hand-overs used out of the board's limit (●●○○○○ 2/6). */
@Composable
fun TeamAutoDots(used: Int, limit: Int, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val slots = minOf(limit, 8)
    val warn = used >= maxOf(1, limit - 1)
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(2.5.dp), verticalAlignment = Alignment.CenterVertically) {
        repeat(slots) { i ->
            val dotColor = if (i < used) (if (warn) c.attention else c.accent) else c.textTertiary.copy(alpha = 0.3f)
            Box(Modifier.size(5.dp).clip(CircleShape).background(dotColor))
        }
        Text("$used/$limit", style = Leash.type.caption2.tabular(), color = if (warn) c.attention else c.textTertiary)
    }
}

/** Looping / Stalled attention badge. */
@Composable
fun TeamFlagBadge(flag: TeamFlag, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val label = if (flag == TeamFlag.Looping) TeamStrings.looping else TeamStrings.stalled
    Text(
        label,
        style = Leash.type.caption2.semibold(),
        color = c.attention,
        modifier = modifier.clip(LeashShapes.capsule).background(c.attention.copy(alpha = 0.12f)).padding(horizontal = 7.dp, vertical = 2.dp),
    )
}
