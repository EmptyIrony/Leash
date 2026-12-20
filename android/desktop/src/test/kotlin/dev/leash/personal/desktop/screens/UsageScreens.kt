package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.desktop.SettingsWindowSize
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.settings.DesktopSettingsView
import dev.leash.personal.desktop.usage.Breakdown
import dev.leash.personal.desktop.usage.DesktopUsageChartCard
import dev.leash.personal.desktop.settings.SettingsTab
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.LocalTextScale
import dev.leash.personal.desktop.ui.LocalToolbarHost
import dev.leash.personal.desktop.ui.ToolbarHost
import dev.leash.personal.ui.components.LocalAppModel
import kotlinx.coroutines.delay

/** The usage workspace, quota and debrief sheets and the Settings window: their data fetched from the demo bridge first. */
internal object UsageScreens {
    /** The Usage workspace on 7 Days (its default), with the report and quota in hand. */
    suspend fun usage(shell: DesktopShell) {
        shell.model.refreshQuota(force = true)
        shell.model.refreshUsage(UsagePeriod.Days7)
        shell.navigation.openUsage()
        delay(200)
    }

    /** The Usage workspace reached from a conversation (so Back shows) beside the widest sidebar. */
    suspend fun narrow(shell: DesktopShell) {
        shell.sidebarWidth = DesktopShell.SIDEBAR_MAX
        shell.model.state.value.sessions.firstOrNull()?.let { shell.navigation.openConversation(it.id) }
        usage(shell)
    }

    /** The Quota sheet over the welcome screen. */
    suspend fun quota(shell: DesktopShell) {
        shell.model.refreshQuota(force = true)
        shell.navigation.showQuota = true
        delay(200)
    }

    /** The Orbit Debrief on Today. */
    suspend fun receipt(shell: DesktopShell) {
        shell.model.refreshUsage(UsagePeriod.Today)
        shell.navigation.showDailyReceipt = true
        delay(200)
    }

    /** Agents and quota for the Settings tabs. */
    suspend fun settings(shell: DesktopShell) {
        shell.model.refreshQuota(force = true)
        delay(200)
    }
}

/** The Settings window's content at its size (Main's SettingsWindowSize), provided as DesktopSettingsRoot provides it. */
@Composable
fun SettingsScreen(shell: DesktopShell, tab: SettingsTab, scrolledToEnd: Boolean = false) {
    val toolbar = remember { ToolbarHost() }
    CompositionLocalProvider(
        LocalDesktopShell provides shell,
        LocalAppModel provides shell.model,
        LocalTextScale provides shell.textScale,
        LocalToolbarHost provides toolbar,
    ) {
        Box(Modifier.size(SettingsWindowSize).background(Desk.colors.canvas)) { DesktopSettingsView(tab, scrolledToEnd) }
    }
}

/** The lower half of the Usage workspace (below the runway card at 860 high): the chart and the breakdowns on 7 Days. */
@Composable
fun UsageDetailScreen(shell: DesktopShell) {
    val state by shell.model.state.collectAsState()
    val report = state.usageReports[UsagePeriod.Days7] ?: return
    CompositionLocalProvider(LocalDesktopShell provides shell, LocalAppModel provides shell.model) {
        Box(Modifier.fillMaxSize().background(Desk.colors.canvas), contentAlignment = Alignment.TopCenter) {
            Column(Modifier.width(924.dp).padding(top = 18.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                DesktopUsageChartCard(report, state.agents.map { it.id }, state.agents.associate { it.id to it.label }, showAgentLegend = true)
                Breakdown(report, showAgents = true, isWide = true)
            }
        }
    }
}
