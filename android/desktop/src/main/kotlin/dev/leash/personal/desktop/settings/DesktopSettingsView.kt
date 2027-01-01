package dev.leash.personal.desktop.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.Keyboard
import androidx.compose.material.icons.outlined.Lan
import androidx.compose.material.icons.outlined.Memory
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.titleBarArea
import dev.leash.personal.desktop.app.titleBarControl
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.set_tab_agents
import dev.leash.personal.desktop.res.set_tab_connection
import dev.leash.personal.desktop.res.set_tab_general
import dev.leash.personal.desktop.res.set_tab_local
import dev.leash.personal.desktop.res.set_tab_shortcuts
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource

/** The Settings window's tabs (ios MacSettingsView). */
enum class SettingsTab(val title: StringResource, val icon: ImageVector) {
    General(Res.string.set_tab_general, Icons.Outlined.Settings),
    Agents(Res.string.set_tab_agents, Icons.Outlined.Memory),
    Connection(Res.string.set_tab_connection, Icons.Outlined.Lan),
    Local(Res.string.set_tab_local, Icons.Outlined.Computer),
    Shortcuts(Res.string.set_tab_shortcuts, Icons.Outlined.Keyboard),
}

/** The Settings window's content (Ctrl+,; ios MacSettingsView): General, Agents, Connection, Local and Shortcuts. */
@Composable
fun DesktopSettingsView() = DesktopSettingsView(null)

/**
 * Opens on [initialTab]; with none, on Connection until a bridge is set up, else on General (as the Mac). [scrolledToEnd] starts
 * the tab scrolled to its end (screenshots of what is below the window's fold).
 */
@Composable
internal fun DesktopSettingsView(initialTab: SettingsTab?, scrolledToEnd: Boolean = false) {
    val state by LocalDesktopShell.current.model.state.collectAsState()
    var tab by remember { mutableStateOf(initialTab ?: if (!state.isConfigured) SettingsTab.Connection else SettingsTab.General) }
    val c = Leash.colors
    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().titleBarArea().padding(top = 10.dp, bottom = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
        ) {
            SettingsTab.entries.forEach { t -> TabButton(t, t == tab) { tab = t } }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        key(tab) {
            val scroll = rememberScrollState()
            if (scrolledToEnd) LaunchedEffect(scroll.maxValue) { scroll.scrollTo(scroll.maxValue) }
            Box(Modifier.fillMaxSize().verticalScroll(scroll), contentAlignment = Alignment.TopCenter) {
                Column(
                    Modifier.widthIn(max = 600.dp).fillMaxWidth().padding(horizontal = 20.dp, vertical = 18.dp),
                    verticalArrangement = Arrangement.spacedBy(20.dp),
                ) {
                    when (tab) {
                        SettingsTab.General -> GeneralSettingsTab()
                        SettingsTab.Agents -> AgentsSettingsTab()
                        SettingsTab.Connection -> ConnectionSettingsTab()
                        SettingsTab.Local -> LocalWorkspaceSettingsTab()
                        SettingsTab.Shortcuts -> ShortcutsSettingsTab()
                    }
                }
            }
        }
    }
}

/** A toolbar tab: its glyph over its name, tinted when selected (the Mac's Settings toolbar). */
@Composable
private fun TabButton(tab: SettingsTab, selected: Boolean, onClick: () -> Unit) {
    val c = Leash.colors
    val title = stringResource(tab.title)
    val ink = if (selected) c.accent else c.textSecondary
    Column(
        Modifier.widthIn(min = 72.dp)
            .titleBarControl()
            .pressable(scale = PressScale.Compact, onClickLabel = title, onClick = onClick)
            .deskHover(cornerRadius = 7.dp, active = selected)
            .padding(horizontal = 10.dp, vertical = 5.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Icon(tab.icon, null, Modifier.size(20.dp), tint = ink)
        Text(title, style = DeskType.of(11.5f, if (selected) FontWeight.SemiBold else FontWeight.Medium), color = ink, maxLines = 1)
    }
}
