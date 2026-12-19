package dev.leash.personal.desktop.welcome

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import dev.leash.personal.core.minFraction
import dev.leash.personal.core.mostConstrained
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.folder_general
import dev.leash.personal.desktop.res.welcome_effort
import dev.leash.personal.desktop.res.welcome_orchestrator
import dev.leash.personal.desktop.res.welcome_ws_browse
import dev.leash.personal.desktop.res.welcome_ws_cc_note
import dev.leash.personal.desktop.res.welcome_ws_cc_unmounted
import dev.leash.personal.desktop.res.welcome_ws_search
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.deskShadow
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.Provider
import dev.leash.personal.ui.components.ProviderIcon
import dev.leash.personal.ui.chat.effortName
import dev.leash.personal.ui.chat.shortModel
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSwitch
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.quota.quotaTint
import dev.leash.personal.ui.welcome.CanonicalWorkspace
import dev.leash.personal.ui.welcome.ModelCatalog
import dev.leash.personal.ui.welcome.WorkspaceMapper
import dev.leash.personal.ui.welcome.WorkspaceResolution
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource

/** A popover under its anchor (the Mac's `.popover(arrowEdge: .bottom)`): a raised card; a click outside or Esc closes it. */
@Composable
fun AnchoredPopover(expanded: Boolean, onDismiss: () -> Unit, width: Int = 340, yOffset: Int = 32, content: @Composable () -> Unit) {
    if (!expanded) return
    Popup(alignment = Alignment.TopStart, offset = IntOffset(0, yOffset), onDismissRequest = onDismiss, properties = PopupProperties(focusable = true)) {
        val shape = ContinuousShape(12.dp)
        Box(
            Modifier.padding(4.dp).width(width.dp)
                .deskShadow(shape, Color.Black.copy(alpha = 0.18f), 18.dp)
                .background(Leash.colors.bgBase, shape)
                .border(1.dp, Desk.colors.cardBorder, shape),
        ) { content() }
    }
}

/** The provider mark of a model: Claude Code and Codex are their makers; Antigravity's by the model's name. */
fun providerOf(agentId: String, modelValue: String?): Provider = when (agentId) {
    "claude" -> Provider.Anthropic
    "codex" -> Provider.OpenAI
    else -> Provider.of(modelValue?.ifEmpty { null })
}

/** The workspace's title: "General" for the home. */
@Composable
fun workspaceTitle(ws: CanonicalWorkspace): String = if (ws.isGeneral) stringResource(Res.string.folder_general) else ws.title

/**
 * The aggregated model and effort picker (ios MacAggregatedModelPopover): the picked agent's efforts on top, then every
 * agent's models grouped under it with its state, tightest quota and Orchestrator switch.
 */
@Composable
fun ModelPopoverContent(
    catalog: ModelCatalog,
    selectedAgent: String,
    selectedModelValue: String,
    selectedEffort: String?,
    onEffort: (String) -> Unit,
    onPickModel: (agentId: String, choice: ModelCatalog.CachedChoice) -> Unit,
) {
    val model = LocalDesktopShell.current.model
    val state by model.state.collectAsState()
    val profiles by catalog.profiles.collectAsState()
    val c = Leash.colors
    val agentOrder = if (state.agents.isEmpty()) listOf("agy", "claude", "codex") else state.agents.map { it.id }
    profiles.size // re-read the lists when the catalog learns
    Column {
        val efforts = catalog.efforts(selectedAgent)
        if (efforts.isNotEmpty()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(Res.string.welcome_effort), style = DeskType.of(11.5f, FontWeight.SemiBold), color = c.textSecondary)
                Spacer(Modifier.weight(1f))
                Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                    efforts.forEach { e ->
                        val on = (selectedEffort ?: efforts.first().value) == e.value
                        Text(
                            effortName(e.value, e.name),
                            style = DeskType.of(11f, if (on) FontWeight.SemiBold else FontWeight.Medium),
                            color = if (on) Color.White else c.textSecondary,
                            modifier = Modifier.pressable(scale = PressScale.Compact, onClickLabel = e.name) { onEffort(e.value) }
                                .background(if (on) c.agentTint(selectedAgent) else Desk.colors.sunkenBg, CircleShape)
                                .padding(horizontal = 8.dp, vertical = 3.dp),
                        )
                    }
                }
            }
            Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        }
        Column(Modifier.height(370.dp).verticalScroll(rememberScrollState()).padding(12.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            agentOrder.forEach { agentId ->
                val info = state.agent(agentId)
                val ready = state.isReady(agentId)
                val aura = c.agentTint(agentId)
                val tight = state.quotas[agentId]?.mostConstrained?.minFraction
                Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    Row(Modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                        AgentIcon(agentId, 14.dp)
                        Text(state.agentLabel(agentId), style = DeskType.of(12f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
                        Box(Modifier.size(6.dp).background(if (ready) c.success else c.textTertiary.copy(alpha = 0.45f), CircleShape))
                        Spacer(Modifier.weight(1f))
                        if (tight != null) {
                            Text("${(tight * 100).roundToInt()}%", style = DeskType.of(10.5f, FontWeight.Medium, mono = true), color = if (tight < 0.4) quotaTint(tight) else c.textTertiary)
                        }
                        val orch = info?.orchestrator
                        if (orch != null) {
                            Text(stringResource(Res.string.welcome_orchestrator), style = DeskType.of(10.5f), color = c.textSecondary)
                            LeashSwitch(orch, { model.setOrchestrator(it, agentId) })
                        }
                    }
                    catalog.models(agentId, info?.orchestrator).forEach { choice ->
                        val picked = selectedAgent == agentId && selectedModelValue == choice.value
                        Row(
                            Modifier.fillMaxWidth().alpha(if (ready) 1f else 0.55f)
                                .pressable(scale = PressScale.Row, onClickLabel = choice.name) { onPickModel(agentId, choice) }
                                .background(if (picked) aura.copy(alpha = 0.11f) else Color.Transparent, ContinuousShape(7.dp))
                                .deskHover()
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            ProviderIcon(providerOf(agentId, choice.value), 14.dp)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                Text(shortModel(choice.name), style = DeskType.of(12.5f, if (picked) FontWeight.SemiBold else FontWeight.Medium), color = if (ready) c.textPrimary else c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                choice.description?.takeIf { it.isNotEmpty() }?.let { Text(it, style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                            }
                            if (picked) Icon(LeashIcons.check, null, Modifier.size(12.dp), tint = aura)
                        }
                    }
                }
            }
        }
    }
}

/**
 * The unified workspace picker (ios MacWorkspacePopover): recent workspaces of every agent, with the Claude Code container
 * mapping shown, a search field, and Browse Host… (the bridge's computer). No "choose on this PC": the bridge usually runs
 * on another computer, so a Windows folder would mean nothing to it.
 */
@Composable
fun WorkspacePopoverContent(
    mapper: WorkspaceMapper,
    selectedAgent: String,
    selectedCanonical: String,
    browseEnabled: Boolean,
    onPick: (String) -> Unit,
    onBrowseRemote: () -> Unit,
) {
    val c = Leash.colors
    var search by remember { mutableStateOf("") }
    val claude = c.agentTint("claude")
    Column {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(LeashIcons.search, null, Modifier.size(12.dp), tint = c.textTertiary)
            DeskTextField(search, { search = it }, stringResource(Res.string.welcome_ws_search), style = DeskType.of(12.5f))
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        if (mapper.isContainerizedCC(selectedAgent)) {
            Row(Modifier.fillMaxWidth().background(claude.copy(alpha = 0.08f)).padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                AgentIcon("claude", 11.dp)
                Text(stringResource(Res.string.welcome_ws_cc_note), style = DeskType.of(10.5f), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        }
        LazyColumn(Modifier.fillMaxWidth().height(250.dp), contentPadding = androidx.compose.foundation.layout.PaddingValues(8.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            items(mapper.pickerWorkspaces(search), key = { it.canonicalPath }) { ws ->
                val picked = ws.canonicalPath == selectedCanonical
                val resolution = mapper.resolve(ws.canonicalPath, selectedAgent)
                val unmounted = resolution is WorkspaceResolution.UnmountedInCC
                val containerNote = (resolution as? WorkspaceResolution.Mapped)?.containerDisplay
                Row(
                    Modifier.fillMaxWidth()
                        .pressable(scale = PressScale.Row, onClickLabel = ws.canonicalPath) { onPick(ws.canonicalPath) }
                        .background(if (picked) Desk.colors.selectedBg else Color.Transparent, ContinuousShape(7.dp))
                        .deskHover()
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(if (ws.isGeneral) LeashIcons.general else LeashIcons.folder, null, Modifier.size(13.dp), tint = if (unmounted) c.attention else if (picked) c.accent else c.textSecondary)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(workspaceTitle(ws), style = DeskType.of(12.5f, if (picked) FontWeight.SemiBold else FontWeight.Medium), color = if (unmounted) c.textSecondary else c.textPrimary, maxLines = 1)
                        when {
                            containerNote != null -> Text("${ws.canonicalPath} → $containerNote", style = DeskType.of(10f, mono = true), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                            unmounted -> Text(stringResource(Res.string.welcome_ws_cc_unmounted), style = DeskType.of(10f), color = c.attention)
                            else -> Text(ws.canonicalPath, style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                        }
                    }
                    if (picked) Icon(LeashIcons.check, null, Modifier.size(12.dp), tint = c.accent)
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        Row(Modifier.fillMaxWidth().padding(10.dp), horizontalArrangement = Arrangement.End) {
            LeashButton(stringResource(Res.string.welcome_ws_browse), onBrowseRemote, style = ButtonStyle.Tinted, size = ButtonSize.Small, icon = LeashIcons.server, enabled = browseEnabled)
        }
    }
}
