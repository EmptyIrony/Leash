package dev.leash.personal.desktop.welcome

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Cloud
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.Extension
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.LaptopMac
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import dev.leash.personal.core.protocol.WorkspacePeerSummary
import dev.leash.personal.desktop.chat.localPlatform
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.ws_caps_configure
import dev.leash.personal.desktop.res.ws_caps_mcp
import dev.leash.personal.desktop.res.ws_caps_mcp_label
import dev.leash.personal.desktop.res.ws_caps_skills
import dev.leash.personal.desktop.res.ws_caps_skills_label
import dev.leash.personal.desktop.res.ws_location_bridge
import dev.leash.personal.desktop.res.ws_location_cloud
import dev.leash.personal.desktop.res.ws_location_label
import dev.leash.personal.desktop.res.ws_location_offline
import dev.leash.personal.desktop.res.ws_location_this_computer
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.SheetSectionLabel
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import org.jetbrains.compose.resources.stringResource

/**
 * Location switcher (This Computer / connected desktop peers vs Cloud Bridge) and per-session
 * MCP/Skills capabilities selector for [DesktopNewSessionSheet] (ios MacNewSessionWorkspacePicker). A chosen computer that
 * goes offline stays in the row, marked, until the user picks another place.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun DesktopNewSessionWorkspacePicker(
    peers: List<WorkspacePeerSummary>,
    localPeerId: String,
    bridgeHostname: String?,
    selectedPeerId: String?,
    onSelectPeer: (String?) -> Unit,
    selectedMcpIds: Set<String>,
    onToggleMcp: (String) -> Unit,
    selectedSkillNames: Set<String>,
    onToggleSkill: (String) -> Unit,
    onOpenSettings: () -> Unit,
    bridgeIsThisComputer: Boolean = false,
) {
    val c = Leash.colors
    var expanded by remember { mutableStateOf(false) }
    val activePeer = selectedPeerId?.let { id -> peers.firstOrNull { it.peerId == id } }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SheetSectionLabel(stringResource(Res.string.ws_location_label))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            peers.forEach { peer ->
                val isThisComputer = peer.peerId == localPeerId
                LocationPill(
                    title = if (isThisComputer) stringResource(Res.string.ws_location_this_computer) else peer.name,
                    subtitle = if (!peer.online) stringResource(Res.string.ws_location_offline) else if (isThisComputer) peer.name else platformLabel(peer.platform),
                    icon = if (peer.platform == WorkspacePeerPlatform.Macos) Icons.Outlined.LaptopMac else Icons.Outlined.Computer,
                    offline = !peer.online,
                    selected = selectedPeerId == peer.peerId,
                    onClick = { onSelectPeer(peer.peerId) },
                    modifier = Modifier.weight(1f),
                )
            }
            LocationPill(
                title = stringResource(if (bridgeIsThisComputer) Res.string.ws_location_this_computer else Res.string.ws_location_cloud),
                subtitle = bridgeHostname ?: stringResource(Res.string.ws_location_bridge),
                icon = if (bridgeIsThisComputer) {
                    if (localPlatform == "darwin") Icons.Outlined.LaptopMac else Icons.Outlined.Computer
                } else {
                    Icons.Outlined.Cloud
                },
                offline = false,
                selected = selectedPeerId == null,
                onClick = { onSelectPeer(null) },
                modifier = Modifier.weight(1f),
            )
        }

        if (activePeer != null) {
            val readyMcps = activePeer.mcpServers.filter { it.error == null }
            val enabledMcpCount = readyMcps.count { it.id in selectedMcpIds }
            val enabledSkillCount = activePeer.skills.count { it.name in selectedSkillNames }
            val hasAny = readyMcps.isNotEmpty() || activePeer.skills.isNotEmpty()
            val stripShape = ContinuousShape(8.dp)

            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    Modifier.weight(1f)
                        .clip(stripShape)
                        .background(c.bgRaised.copy(alpha = 0.7f))
                        .border(1.dp, c.hairline, stripShape)
                        .pressable(scale = PressScale.Compact, enabled = hasAny, onClick = { expanded = !expanded })
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.Outlined.Extension, null, Modifier.size(13.dp), tint = if (enabledMcpCount > 0) c.accent else c.textTertiary)
                    Text(
                        stringResource(Res.string.ws_caps_mcp, enabledMcpCount),
                        style = DeskType.of(11.5f, FontWeight.Medium),
                        color = if (enabledMcpCount > 0) c.textPrimary else c.textTertiary,
                    )
                    Text("·", style = DeskType.of(11.5f), color = c.textTertiary)
                    Icon(Icons.Outlined.AutoAwesome, null, Modifier.size(13.dp), tint = if (enabledSkillCount > 0) c.accent else c.textTertiary)
                    Text(
                        stringResource(Res.string.ws_caps_skills, enabledSkillCount),
                        style = DeskType.of(11.5f, FontWeight.Medium),
                        color = if (enabledSkillCount > 0) c.textPrimary else c.textTertiary,
                    )
                    Spacer(Modifier.weight(1f))
                    if (hasAny) {
                        Icon(
                            if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                            null,
                            Modifier.size(15.dp),
                            tint = c.textTertiary,
                        )
                    }
                }
                if (activePeer.peerId == localPeerId) {
                    Text(
                        stringResource(Res.string.ws_caps_configure),
                        style = DeskType.of(11.5f, FontWeight.Medium),
                        color = c.accent,
                        modifier = Modifier.pressable(scale = PressScale.Compact, onClick = onOpenSettings).padding(horizontal = 4.dp, vertical = 3.dp),
                    )
                }
            }

            AnimatedVisibility(visible = expanded && hasAny) {
                Column(
                    Modifier.fillMaxWidth()
                        .clip(stripShape)
                        .background(c.bgRaised.copy(alpha = 0.55f))
                        .border(1.dp, c.hairline, stripShape)
                        .padding(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (readyMcps.isNotEmpty()) {
                        CapabilityChipRow(
                            label = stringResource(Res.string.ws_caps_mcp_label),
                            items = readyMcps.map { it.id to it.name },
                            selected = selectedMcpIds,
                            onToggle = onToggleMcp,
                        )
                    }
                    if (activePeer.skills.isNotEmpty()) {
                        CapabilityChipRow(
                            label = stringResource(Res.string.ws_caps_skills_label),
                            items = activePeer.skills.map { it.name to it.name },
                            selected = selectedSkillNames,
                            onToggle = onToggleSkill,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun LocationPill(
    title: String,
    subtitle: String,
    icon: ImageVector,
    offline: Boolean,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val shape = ContinuousShape(9.dp)
    Row(
        modifier
            .clip(shape)
            .background(if (selected) c.accent.copy(alpha = 0.11f) else c.bgRaised.copy(alpha = 0.7f))
            .border(if (selected) 1.2.dp else 1.dp, if (selected) c.accent.copy(alpha = 0.6f) else c.hairline, shape)
            .pressable(scale = PressScale.Compact, onClickLabel = title, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(icon, null, Modifier.size(15.dp), tint = if (selected) c.accent else c.textSecondary)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(
                title,
                style = DeskType.of(12.5f, if (selected) FontWeight.SemiBold else FontWeight.Medium),
                color = if (selected) c.textPrimary else c.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                subtitle,
                style = DeskType.of(10.5f),
                color = if (offline) c.attention else c.textTertiary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CapabilityChipRow(
    label: String,
    items: List<Pair<String, String>>,
    selected: Set<String>,
    onToggle: (String) -> Unit,
) {
    val c = Leash.colors
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            label,
            style = DeskType.of(10.5f, FontWeight.SemiBold),
            color = c.textTertiary,
            modifier = Modifier.width(42.dp).padding(top = 4.dp),
        )
        FlowRow(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            items.forEach { (id, text) ->
                val on = id in selected
                Box(
                    Modifier.clip(CircleShape)
                        .background(if (on) c.accent.copy(alpha = 0.14f) else c.bgBase)
                        .border(1.dp, if (on) c.accent.copy(alpha = 0.45f) else c.hairline, CircleShape)
                        .pressable(scale = PressScale.Compact, onClick = { onToggle(id) })
                        .padding(horizontal = 8.dp, vertical = 3.dp),
                ) {
                    Text(text, style = DeskType.of(11f, FontWeight.Medium), color = if (on) c.accent else c.textSecondary)
                }
            }
        }
    }
}

private fun platformLabel(p: WorkspacePeerPlatform): String = when (p) {
    WorkspacePeerPlatform.Macos -> "macOS"
    WorkspacePeerPlatform.Windows -> "Windows"
    WorkspacePeerPlatform.Linux -> "Linux"
}
