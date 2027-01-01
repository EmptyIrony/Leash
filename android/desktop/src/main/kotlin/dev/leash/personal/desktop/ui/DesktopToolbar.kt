package dev.leash.personal.desktop.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.app.titleBarControl
import dev.leash.personal.ui.design.Leash

/**
 * What the detail column puts in the window's toolbar row: a title, a quieter subtitle, an item centred in the row (ios
 * `ToolbarItem(placement: .principal)`) and its own buttons on the trailing side.
 */
class ToolbarSpec(
    val title: String?,
    val subtitle: String?,
    val center: (@Composable () -> Unit)?,
    val actions: @Composable RowScope.() -> Unit,
)

/** The toolbar row above the detail column (the Mac's unified toolbar); the detail view on screen fills it with [DesktopToolbarItems]. */
class ToolbarHost {
    var spec by mutableStateOf<ToolbarSpec?>(null)
        internal set
}

val LocalToolbarHost = staticCompositionLocalOf { ToolbarHost() }

/**
 * Puts [title], [subtitle], [center] and [actions] in the window's toolbar while this composable is on screen (ios
 * `.navigationTitle`, `.navigationSubtitle` and `.toolbar { }` of a detail view). Back / Forward and the sidebar button stay
 * the root's.
 */
@Composable
fun DesktopToolbarItems(
    title: String? = null,
    subtitle: String? = null,
    center: (@Composable () -> Unit)? = null,
    actions: @Composable RowScope.() -> Unit = {},
) {
    val host = LocalToolbarHost.current
    val spec = remember(title, subtitle, center, actions) { ToolbarSpec(title, subtitle, center, actions) }
    SideEffect { host.spec = spec }
    // also by [spec]: a page whose title has changed would leave the later one behind
    DisposableEffect(host, spec) { onDispose { if (host.spec === spec) host.spec = null } }
}

/**
 * The toolbar row: [leading] (the root's own buttons) then the title on the leading side, the actions on the trailing side,
 * and the centre item in the middle of the row. [leading] always keeps its room, then the actions (a page with wide ones
 * offers narrower variants, [FirstFit]); the centre item moves aside rather than cover the title, and the title gives way
 * (ellipsis) when the row is too narrow for all of them.
 */
@Composable
fun DesktopToolbarRow(spec: ToolbarSpec?, modifier: Modifier = Modifier, leading: @Composable RowScope.() -> Unit) {
    val c = Leash.colors
    Layout(
        contents = listOf(
            { Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) { leading() } },
            {
                if (spec?.title != null) {
                    Column {
                        Text(spec.title, style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (spec.subtitle != null) Text(spec.subtitle, style = DeskType.of(11f), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            },
            { spec?.center?.let { center -> Box(Modifier.clipToBounds().titleBarControl()) { center() } } },
            {
                Row(Modifier.titleBarControl(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    spec?.actions?.invoke(this)
                }
            },
        ),
        modifier = modifier,
    ) { (leads, titles, centers, trails), constraints ->
        val width = constraints.maxWidth
        val height = constraints.maxHeight
        val gap = CENTER_GAP.roundToPx()
        val loose = Constraints(maxWidth = width, maxHeight = height)
        val buttons = leads.first().measure(loose)
        val titleStart = (if (buttons.width > 0) buttons.width + 4.dp.roundToPx() else 0) + 6.dp.roundToPx()
        val title = titles.firstOrNull()
        val trail = trails.firstOrNull()?.measure(loose.copy(maxWidth = (width - if (buttons.width > 0) buttons.width + gap else 0).coerceAtLeast(0)))
        val trailWidth = trail?.width ?: 0
        // the centre item takes what is left once the actions and a readable start of the title have their room
        val leadNatural = if (title != null) titleStart + title.maxIntrinsicWidth(height) else buttons.width
        val leadFloor = minOf(leadNatural, LEAD_FLOOR.roundToPx())
        val center = centers.firstOrNull()?.measure(loose.copy(maxWidth = (width - trailWidth - leadFloor - 2 * gap).coerceAtLeast(0)))
        val centerWidth = center?.width ?: 0
        val leadRoom = width - trailWidth - if (center != null) centerWidth + 2 * gap else gap
        // a title cut down to a letter or two says nothing
        val titleRoom = leadRoom - titleStart
        val titlePlaced = title?.takeIf { leadNatural <= leadRoom || titleRoom >= TITLE_FLOOR.roundToPx() }?.measure(loose.copy(maxWidth = titleRoom.coerceAtLeast(0)))
        val leadWidth = if (titlePlaced != null) titleStart + titlePlaced.width else buttons.width
        layout(width, height) {
            buttons.place(0, (height - buttons.height) / 2)
            titlePlaced?.place(titleStart, (height - titlePlaced.height) / 2)
            trail?.place(width - trailWidth, (height - trail.height) / 2)
            center?.let {
                val min = leadWidth + gap
                val max = (width - trailWidth - gap - centerWidth).coerceAtLeast(min)
                it.place(((width - centerWidth) / 2).coerceIn(min, max), (height - it.height) / 2)
            }
        }
    }
}

private val CENTER_GAP = 8.dp
// Back / Forward and about a dozen characters of the title
private val LEAD_FLOOR = 180.dp
private val TITLE_FLOOR = 48.dp
