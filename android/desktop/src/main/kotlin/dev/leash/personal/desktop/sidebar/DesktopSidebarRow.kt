package dev.leash.personal.desktop.sidebar

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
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
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular

/**
 * The sidebar's one grid (ios MacSidebarMetrics): an icon column and a text edge, the same for every row, and one step to the
 * right for what belongs to the row above it.
 */
internal object SidebarMetrics {
    val margin = 10.dp
    val rowInset = 8.dp
    val iconColumn = 18.dp
    val iconGap = 8.dp

    /** How far a child sits below its parent: its icon starts on the parent's text edge. The only indent there is. */
    val indent = iconColumn + iconGap
    val rowHeight = 28.dp

    /** Children are a little closer to each other, and to their parent, than one folder is to the next. */
    val childHeight = 26.dp
    val afterChildren = 6.dp
    val sectionGap = 12.dp
    val labelHeight = 26.dp
    val footerHeight = 40.dp

    /** Below this width the times and folder names go, so that titles keep their room. */
    const val DETAILS_FROM = 244f
}

/**
 * One line of the sidebar (ios MacSidebarRow): icon, title, what trails it. Selection and hover fill the whole width; only what
 * is in it moves right with its [level]. [unread] puts a dot in the gutter before the icon.
 */
@Composable
internal fun SidebarRow(
    title: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    level: Int = 0,
    weight: FontWeight = FontWeight.Normal,
    unread: Boolean = false,
    source: MutableInteractionSource = remember { MutableInteractionSource() },
    icon: @Composable BoxScope.() -> Unit,
    trailing: @Composable RowScope.() -> Unit = {},
) {
    val c = Leash.colors
    val hovered by source.collectIsHoveredAsState()
    val fill by animateColorAsState(if (selected) Desk.colors.selectedBg else if (hovered) Desk.colors.hoverBg else Color.Transparent, Motion.quick())
    val strong = selected || unread
    val shift = if (level > 0) SidebarMetrics.indent else 0.dp
    val reduced = LocalReduceMotion.current
    Box(
        modifier.fillMaxWidth()
            .height(if (level > 0) SidebarMetrics.childHeight else SidebarMetrics.rowHeight)
            .semantics { this.selected = selected }
            .pressable(scale = PressScale.Row, onClick = onClick)
            .hoverable(source)
            .background(fill, ContinuousShape(DeskRadius.row)),
        contentAlignment = Alignment.CenterStart,
    ) {
        AnimatedVisibility(
            unread,
            Modifier.offset(x = shift - (if (level > 0) 2.dp else 0.dp)),
            enter = Motion.popEnter(reduced),
            exit = Motion.popExit(reduced),
        ) {
            Box(Modifier.size(6.dp).background(c.accent, CircleShape))
        }
        Row(
            Modifier.fillMaxWidth().padding(start = SidebarMetrics.rowInset + shift, end = SidebarMetrics.rowInset),
            horizontalArrangement = Arrangement.spacedBy(SidebarMetrics.iconGap),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(SidebarMetrics.iconColumn), contentAlignment = Alignment.Center, content = icon)
            Text(
                title,
                style = DeskType.sidebarTitle.copy(fontWeight = if (strong) FontWeight.SemiBold else weight),
                // a child is one step quieter than its parent, still far over 4.5:1
                color = if (level > 0 && !strong) c.textPrimary.copy(alpha = 0.86f) else c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            trailing()
        }
    }
}

/** A symbol in the icon column. */
@Composable
internal fun SidebarSymbol(icon: ImageVector, tint: Color = Leash.colors.textSecondary) {
    Icon(icon, null, Modifier.size(15.dp), tint = tint)
}

/** The small words over a group of rows that no row stands for ("Working Now 1"). */
@Composable
internal fun SidebarLabel(title: String, count: Int? = null, trailing: @Composable RowScope.() -> Unit = {}) {
    val c = Leash.colors
    Row(
        Modifier.padding(top = SidebarMetrics.sectionGap).fillMaxWidth().height(SidebarMetrics.labelHeight).padding(horizontal = SidebarMetrics.rowInset),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, style = DeskType.sidebarSection, color = c.textSecondary, maxLines = 1, modifier = Modifier.semantics { heading() })
        if (count != null) Text(count.toString(), style = DeskType.of(11f, FontWeight.Medium).tabular(), color = c.textSecondary)
        trailing()
    }
}

/** The chevron of a row that folds, on the rows' common trailing edge. */
@Composable
internal fun SidebarChevron(open: Boolean) {
    val turn by animateFloatAsState(if (open) 90f else 0f, Motion.quick())
    Box(Modifier.width(10.dp), contentAlignment = Alignment.Center) {
        Icon(LeashIcons.chevronRight, null, Modifier.size(12.dp).rotate(turn), tint = Leash.colors.textTertiary)
    }
}
