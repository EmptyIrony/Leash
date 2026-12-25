package dev.leash.personal.ui.components

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.LinkPathFormat
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.protocol.LinkPathPush
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.derp_ams
import dev.leash.personal.ui.res.derp_blr
import dev.leash.personal.ui.res.derp_bom
import dev.leash.personal.ui.res.derp_dbi
import dev.leash.personal.ui.res.derp_den
import dev.leash.personal.ui.res.derp_dfw
import dev.leash.personal.ui.res.derp_fra
import dev.leash.personal.ui.res.derp_hel
import dev.leash.personal.ui.res.derp_hkg
import dev.leash.personal.ui.res.derp_hnl
import dev.leash.personal.ui.res.derp_iad
import dev.leash.personal.ui.res.derp_jnb
import dev.leash.personal.ui.res.derp_lax
import dev.leash.personal.ui.res.derp_lhr
import dev.leash.personal.ui.res.derp_mad
import dev.leash.personal.ui.res.derp_mia
import dev.leash.personal.ui.res.derp_nai
import dev.leash.personal.ui.res.derp_nue
import dev.leash.personal.ui.res.derp_nyc
import dev.leash.personal.ui.res.derp_ord
import dev.leash.personal.ui.res.derp_par
import dev.leash.personal.ui.res.derp_sao
import dev.leash.personal.ui.res.derp_sea
import dev.leash.personal.ui.res.derp_sfo
import dev.leash.personal.ui.res.derp_sin
import dev.leash.personal.ui.res.derp_syd
import dev.leash.personal.ui.res.derp_tok
import dev.leash.personal.ui.res.derp_tor
import dev.leash.personal.ui.res.derp_waw
import dev.leash.personal.ui.res.derp_zrh
import dev.leash.personal.ui.res.link_path_direct
import dev.leash.personal.ui.res.link_path_relayed
import dev.leash.personal.ui.res.provider_claude
import dev.leash.personal.ui.res.provider_gemini
import dev.leash.personal.ui.res.provider_openai
import dev.leash.personal.ui.res.status_agent_only_down
import dev.leash.personal.ui.res.status_agent_only_ready
import dev.leash.personal.ui.res.status_agent_only_starting
import dev.leash.personal.ui.res.status_agents_only_ready
import dev.leash.personal.ui.res.status_agents_only_some_ready
import dev.leash.personal.ui.res.status_bridge
import dev.leash.personal.ui.res.status_connecting
import dev.leash.personal.ui.res.status_demo
import dev.leash.personal.ui.res.status_not_connected
import dev.leash.personal.ui.res.status_offline
import dev.leash.personal.ui.res.status_reconnecting
import org.jetbrains.compose.resources.painterResource
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/** Which family a model belongs to (drives the icon and the picker's grouping). */
enum class Provider {
    Gemini, Anthropic, OpenAI, Other;

    companion object {
        fun of(modelValue: String?): Provider {
            val v = (modelValue ?: "").lowercase()
            if ("claude" in v || listOf("opus", "sonnet", "haiku", "fable").any { it in v }) return Anthropic
            if ("gpt" in v || "oss" in v || "openai" in v) return OpenAI
            if ("gemini" in v || "orchestrator" in v) return Gemini
            return Other
        }
    }
}

/** Official provider marks (vector drawables from the iOS assets). OpenAI's is monochrome and takes the text colour. */
@Composable
fun ProviderIcon(provider: Provider, size: Dp = 16.dp, modifier: Modifier = Modifier) {
    when (provider) {
        Provider.Gemini -> Image(painterResource(Res.drawable.provider_gemini), null, modifier.size(size))
        Provider.Anthropic -> Image(painterResource(Res.drawable.provider_claude), null, modifier.size(size))
        Provider.OpenAI -> Image(painterResource(Res.drawable.provider_openai), null, modifier.size(size), colorFilter = ColorFilter.tint(Leash.colors.textPrimary))
        Provider.Other -> Icon(LeashIcons.cpu, null, modifier.size(size), tint = Leash.colors.textSecondary)
    }
}

/** Agent glyph: Claude Code = the Claude mark, Codex = the OpenAI mark, Antigravity (and anything else) = the Gemini mark. */
@Composable
fun AgentIcon(agent: String, size: Dp = 16.dp, modifier: Modifier = Modifier) =
    ProviderIcon(when (agent) { "claude" -> Provider.Anthropic; "codex" -> Provider.OpenAI; else -> Provider.Gemini }, size, modifier)


/** Every row that shows a mutable transcript item reads this: core items change in place and only the store's version moves. */
val LocalChatVersion = compositionLocalOf { 0L }

/** Inline on purpose: the read must happen in the calling row's own scope, or a change of the version would only re-run this helper and the row (given the same item instance) would be skipped. */
@Composable
inline fun ObserveChat(): Long = LocalChatVersion.current

enum class StatusKind { Ok, Warn, Bad, Idle }

data class LinkPathBadge(val text: String, val isRelayed: Boolean)

data class ConnectionStatus(
    val kind: StatusKind,
    val text: String,
    val bridge: String? = null,
    val pathBadge: LinkPathBadge? = null,
    val agentsText: String? = null,
)

@Composable
fun derpRegionName(code: String?): String? {
    val norm = LinkPathFormat.normalizeRelayCode(code) ?: return null
    val res = when (norm) {
        "nyc" -> Res.string.derp_nyc
        "sfo" -> Res.string.derp_sfo
        "sin" -> Res.string.derp_sin
        "fra" -> Res.string.derp_fra
        "syd" -> Res.string.derp_syd
        "tok" -> Res.string.derp_tok
        "lhr" -> Res.string.derp_lhr
        "dfw" -> Res.string.derp_dfw
        "ord" -> Res.string.derp_ord
        "sea" -> Res.string.derp_sea
        "iad" -> Res.string.derp_iad
        "lax" -> Res.string.derp_lax
        "mia" -> Res.string.derp_mia
        "hkg" -> Res.string.derp_hkg
        "den" -> Res.string.derp_den
        "tor" -> Res.string.derp_tor
        "ams" -> Res.string.derp_ams
        "par" -> Res.string.derp_par
        "mad" -> Res.string.derp_mad
        "waw" -> Res.string.derp_waw
        "nue" -> Res.string.derp_nue
        "hel" -> Res.string.derp_hel
        "sao" -> Res.string.derp_sao
        "bom" -> Res.string.derp_bom
        "blr" -> Res.string.derp_blr
        "dbi" -> Res.string.derp_dbi
        "jnb" -> Res.string.derp_jnb
        "nai" -> Res.string.derp_nai
        "hnl" -> Res.string.derp_hnl
        "zrh" -> Res.string.derp_zrh
        else -> return norm
    }
    return stringResource(res)
}

@Composable
fun linkPathBadge(path: LinkPathPush?, latencyMs: Int?): LinkPathBadge? {
    val text = LinkPathFormat.badgeText(
        path = path,
        latencyMs = latencyMs,
        directLabel = stringResource(Res.string.link_path_direct),
        relayedLabel = stringResource(Res.string.link_path_relayed),
        relayRegionName = derpRegionName(path?.relay),
    ) ?: return null
    return LinkPathBadge(text = text, isRelayed = LinkPathFormat.isRelayed(path))
}

/** The connection line for toolbars (ios AppModel.statusColor / statusText). */
@Composable
fun connectionStatus(s: AppState): ConnectionStatus {
    val bridge = s.bridgeName.ifEmpty { stringResource(Res.string.status_bridge) }
    return when (s.connection) {
        LinkState.Connected -> {
            val agents = s.agents
            val kind = when {
                agents.isNotEmpty() -> if (agents.all { it.isReady }) StatusKind.Ok else if (agents.any { it.isReady }) StatusKind.Warn else StatusKind.Bad
                s.agentState == "ready" -> StatusKind.Ok
                s.agentState == "starting" -> StatusKind.Warn
                else -> StatusKind.Bad
            }
            if (s.useDemo) {
                return ConnectionStatus(kind, stringResource(Res.string.status_demo))
            }
            val badge = linkPathBadge(s.linkPath, s.linkLatencyMs)
            val agentsText = when {
                agents.size > 1 -> {
                    val ready = agents.count { it.isReady }
                    if (ready == agents.size) pluralStringResource(Res.plurals.status_agents_only_ready, ready, ready)
                    else pluralStringResource(Res.plurals.status_agents_only_some_ready, agents.size, ready, agents.size)
                }
                s.agentState == "ready" -> stringResource(Res.string.status_agent_only_ready)
                s.agentState == "starting" -> stringResource(Res.string.status_agent_only_starting)
                else -> stringResource(Res.string.status_agent_only_down)
            }
            val fullText = LinkPathFormat.statusLine(bridge, badge?.text, agentsText)
            ConnectionStatus(kind, fullText, bridge = bridge, pathBadge = badge, agentsText = agentsText)
        }
        LinkState.Connecting -> ConnectionStatus(StatusKind.Warn, stringResource(Res.string.status_connecting))
        is LinkState.Waiting -> ConnectionStatus(StatusKind.Warn, stringResource(Res.string.status_reconnecting))
        is LinkState.Failed -> ConnectionStatus(StatusKind.Bad, stringResource(Res.string.status_not_connected))
        LinkState.Idle -> ConnectionStatus(StatusKind.Idle, stringResource(Res.string.status_offline))
    }
}

/**
 * Single-line connection status: `<bridge> · <path · ms> · <agents>`.
 * Never wraps; when width is tight, drops `<agents>` first and lets `<bridge>` ellipsize while keeping `<path · ms>`
 * completely intact. Relayed paths render in `Leash.colors.attention`.
 */
@Composable
fun LinkStatusLine(
    status: ConnectionStatus,
    style: TextStyle,
    modifier: Modifier = Modifier,
    baseColor: Color = Leash.colors.textSecondary,
) {
    val bridge = status.bridge
    val agents = status.agentsText
    val badge = status.pathBadge
    if (bridge == null || agents == null) {
        Text(status.text, style = style, color = baseColor, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = modifier)
        return
    }
    if (badge == null) {
        SingleLinePriorityRow(
            leading = { Text(bridge, style = style, color = baseColor, maxLines = 1, overflow = TextOverflow.Ellipsis) },
            sep = { Text(" · ", style = style, color = baseColor, maxLines = 1, softWrap = false) },
            pinned = { Text(agents, style = style, color = baseColor, maxLines = 1, softWrap = false) },
            optionalSep = null,
            optionalTail = null,
            modifier = modifier,
        )
        return
    }
    val badgeColor = if (badge.isRelayed) Leash.colors.attention else baseColor
    SingleLinePriorityRow(
        leading = { Text(bridge, style = style, color = baseColor, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        sep = { Text(" · ", style = style, color = baseColor, maxLines = 1, softWrap = false) },
        pinned = { Text(badge.text, style = style.tabular(), color = badgeColor, maxLines = 1, softWrap = false) },
        optionalSep = { Text(" · ", style = style, color = baseColor, maxLines = 1, softWrap = false) },
        optionalTail = { Text(agents, style = style, color = baseColor, maxLines = 1, softWrap = false) },
        modifier = modifier,
    )
}

/**
 * Compact `<path · ms> · <tail>` line (for narrow desktop sidebar footers): shows `<tail>` only when both fit on one
 * line; otherwise keeps `<path · ms>` intact and drops `<tail>`.
 */
@Composable
fun LinkBadgeWithOptionalTail(
    badge: LinkPathBadge,
    tail: String,
    style: TextStyle,
    modifier: Modifier = Modifier,
    baseColor: Color = Leash.colors.textSecondary,
) {
    val badgeColor = if (badge.isRelayed) Leash.colors.attention else baseColor
    Layout(
        contents = listOf(
            { Text(badge.text, style = style.tabular(), color = badgeColor, maxLines = 1, softWrap = false) },
            { Text(" · ", style = style, color = baseColor, maxLines = 1, softWrap = false) },
            { Text(tail, style = style, color = baseColor, maxLines = 1, softWrap = false) },
        ),
        modifier = modifier,
    ) { (badges, seps, tails), constraints ->
        val loose = Constraints(maxWidth = Constraints.Infinity, maxHeight = constraints.maxHeight)
        val b = badges.first().measure(loose)
        val s = seps.first().measure(loose)
        val t = tails.first().measure(loose)
        val showTail = b.width + s.width + t.width <= constraints.maxWidth
        val totalW = (if (showTail) b.width + s.width + t.width else b.width).coerceAtMost(constraints.maxWidth)
        val h = if (showTail) maxOf(b.height, s.height, t.height) else b.height
        layout(totalW, h) {
            b.placeRelative(0, (h - b.height) / 2)
            if (showTail) {
                s.placeRelative(b.width, (h - s.height) / 2)
                t.placeRelative(b.width + s.width, (h - t.height) / 2)
            }
        }
    }
}

@Composable
private fun SingleLinePriorityRow(
    leading: @Composable () -> Unit,
    sep: @Composable () -> Unit,
    pinned: @Composable () -> Unit,
    optionalSep: (@Composable () -> Unit)?,
    optionalTail: (@Composable () -> Unit)?,
    modifier: Modifier = Modifier,
) {
    Layout(
        contents = listOf(
            leading,
            sep,
            pinned,
            optionalSep ?: {},
            optionalTail ?: {},
        ),
        modifier = modifier,
    ) { (leads, seps, pins, optSeps, optTails), constraints ->
        val maxW = constraints.maxWidth
        val loose = Constraints(maxWidth = Constraints.Infinity, maxHeight = constraints.maxHeight)
        val sepP = seps.first().measure(loose)
        val pinP = pins.first().measure(loose)
        val optSepP = optSeps.firstOrNull()?.measure(loose)
        val optTailP = optTails.firstOrNull()?.measure(loose)

        // Try full line first: only include optionalTail if leading fits untruncated alongside everything else.
        val leadIntrinsic = leads.first().maxIntrinsicWidth(constraints.maxHeight)
        val hasOptional = optSepP != null && optTailP != null &&
            leadIntrinsic + sepP.width + pinP.width + optSepP.width + optTailP.width <= maxW

        val fixedW = sepP.width + pinP.width + if (hasOptional) optSepP!!.width + optTailP!!.width else 0
        val leadBudget = (maxW - fixedW).coerceAtLeast(0)
        val leadP = leads.first().measure(Constraints(minWidth = 0, maxWidth = leadBudget, minHeight = 0, maxHeight = constraints.maxHeight))

        val totalW = (leadP.width + fixedW).coerceAtMost(maxW)
        val h = maxOf(
            leadP.height,
            sepP.height,
            pinP.height,
            if (hasOptional) maxOf(optSepP!!.height, optTailP!!.height) else 0,
        )
        layout(totalW, h) {
            var x = 0
            leadP.placeRelative(x, (h - leadP.height) / 2); x += leadP.width
            sepP.placeRelative(x, (h - sepP.height) / 2); x += sepP.width
            pinP.placeRelative(x, (h - pinP.height) / 2); x += pinP.width
            if (hasOptional) {
                optSepP!!.placeRelative(x, (h - optSepP.height) / 2); x += optSepP.width
                optTailP!!.placeRelative(x, (h - optTailP.height) / 2)
            }
        }
    }
}

@Composable
fun StatusKind.color(): Color {
    val c = Leash.colors
    return when (this) {
        StatusKind.Ok -> c.success
        StatusKind.Warn -> c.attention
        StatusKind.Bad -> c.danger
        StatusKind.Idle -> c.textTertiary
    }
}
