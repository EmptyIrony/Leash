package dev.leash.personal.desktop.settings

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
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.RemoveCircleOutline
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.newsession_cancel
import dev.leash.personal.desktop.res.ws_add_folder
import dev.leash.personal.desktop.res.ws_allowed_folders
import dev.leash.personal.desktop.res.ws_allowed_folders_picked
import dev.leash.personal.desktop.res.ws_allowed_folders_scoped
import dev.leash.personal.desktop.res.ws_choose_folder
import dev.leash.personal.desktop.res.ws_computer_name
import dev.leash.personal.desktop.res.ws_computer_name_placeholder
import dev.leash.personal.desktop.res.ws_enable_detail
import dev.leash.personal.desktop.res.ws_enable_title
import dev.leash.personal.desktop.res.ws_mcp_add
import dev.leash.personal.desktop.res.ws_mcp_args
import dev.leash.personal.desktop.res.ws_mcp_command
import dev.leash.personal.desktop.res.ws_mcp_edit
import dev.leash.personal.desktop.res.ws_mcp_editor_add_title
import dev.leash.personal.desktop.res.ws_mcp_editor_edit_title
import dev.leash.personal.desktop.res.ws_mcp_empty
import dev.leash.personal.desktop.res.ws_mcp_empty_hint
import dev.leash.personal.desktop.res.ws_mcp_env
import dev.leash.personal.desktop.res.ws_mcp_footer
import dev.leash.personal.desktop.res.ws_mcp_headers
import dev.leash.personal.desktop.res.ws_mcp_http
import dev.leash.personal.desktop.res.ws_mcp_import
import dev.leash.personal.desktop.res.ws_mcp_import_none
import dev.leash.personal.desktop.res.ws_mcp_imported
import dev.leash.personal.desktop.res.ws_mcp_name
import dev.leash.personal.desktop.res.ws_mcp_save
import dev.leash.personal.desktop.res.ws_mcp_stdio
import dev.leash.personal.desktop.res.ws_mcp_title
import dev.leash.personal.desktop.res.ws_mcp_tools_count
import dev.leash.personal.desktop.res.ws_mcp_transport
import dev.leash.personal.desktop.res.ws_mcp_url
import dev.leash.personal.desktop.res.ws_reload
import dev.leash.personal.desktop.res.ws_remove
import dev.leash.personal.desktop.res.ws_section_footer
import dev.leash.personal.desktop.res.ws_section_title
import dev.leash.personal.desktop.res.ws_shell
import dev.leash.personal.desktop.res.ws_shell_auto
import dev.leash.personal.desktop.res.ws_shell_cmd
import dev.leash.personal.desktop.res.ws_shell_git_bash
import dev.leash.personal.desktop.res.ws_shell_powershell
import dev.leash.personal.desktop.res.ws_skills_dirs
import dev.leash.personal.desktop.res.ws_skills_empty
import dev.leash.personal.desktop.res.ws_skills_footer
import dev.leash.personal.desktop.res.ws_skills_rescan
import dev.leash.personal.desktop.res.ws_skills_title
import dev.leash.personal.desktop.res.ws_status_announcing
import dev.leash.personal.desktop.res.ws_status_off
import dev.leash.personal.desktop.res.ws_status_online
import dev.leash.personal.desktop.res.ws_status_waiting
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.workspace.DesktopLocalMcpServerConfig
import dev.leash.personal.desktop.workspace.DesktopLocalWorkspaceConfig
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSwitch
import dev.leash.personal.ui.design.pressable
import java.io.File
import javax.swing.JFileChooser
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/** Opens the OS folder picker dialog synchronously on Swing EDT and returns the chosen path, or null. */
internal fun pickLocalDirectory(title: String, initialPath: String? = null): String? {
    val chooser = JFileChooser()
    chooser.dialogTitle = title
    chooser.fileSelectionMode = JFileChooser.DIRECTORIES_ONLY
    chooser.isAcceptAllFileFilterUsed = false
    if (!initialPath.isNullOrBlank()) {
        val f = File(DesktopLocalWorkspaceConfig.expandHome(initialPath))
        if (f.isDirectory) chooser.currentDirectory = f
    }
    return if (chooser.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) chooser.selectedFile?.absolutePath else null
}

/**
 * Settings › Local (ios MacLocalWorkspaceSettingsTab): configures this PC as a local workspace peer,
 * manages local MCP servers (stdio / HTTP, with Claude config import), and manages local SKILL.md discovery.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun LocalWorkspaceSettingsTab() {
    val shell = LocalDesktopShell.current
    val appState by shell.model.state.collectAsState()
    val wsState by shell.localWorkspace.state.collectAsState()
    val cfg = wsState.config
    val c = Leash.colors

    var computerName by remember(cfg.name) { mutableStateOf(cfg.name) }
    var importResultCount by remember { mutableStateOf<Int?>(null) }
    var editingServer by remember { mutableStateOf<DesktopLocalMcpServerConfig?>(null) }
    var addingServer by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) { shell.localWorkspace.rescanSkills() }

    val onlineOnBridge = cfg.enabled && appState.isConnected && appState.workspacePeers.any { it.peerId == cfg.peerId }
    val chooseFolderTitle = stringResource(Res.string.ws_choose_folder)

    // 1. Local Workspace
    FormSection(
        title = stringResource(Res.string.ws_section_title),
        footer = stringResource(Res.string.ws_section_footer),
    ) {
        FormRow(
            label = stringResource(Res.string.ws_enable_title),
            detail = stringResource(Res.string.ws_enable_detail),
        ) {
            LeashSwitch(checked = cfg.enabled, onCheckedChange = { shell.localWorkspace.setEnabled(it) })
        }
        FormDivider()
        FormBlock {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val dotColor = when {
                    !cfg.enabled -> c.textTertiary
                    onlineOnBridge -> c.success
                    else -> c.attention
                }
                val statusLabel = when {
                    !cfg.enabled -> stringResource(Res.string.ws_status_off)
                    onlineOnBridge -> stringResource(Res.string.ws_status_online)
                    appState.isConnected -> stringResource(Res.string.ws_status_announcing)
                    else -> stringResource(Res.string.ws_status_waiting)
                }
                FormDot(dotColor, size = 8.dp)
                Text(statusLabel, style = DeskType.of(12.5f, FontWeight.Medium), color = c.textPrimary)
                Spacer(Modifier.weight(1f))
                if (wsState.reloading) {
                    Spinner(size = 13.dp)
                } else if (cfg.enabled) {
                    LeashButton(stringResource(Res.string.ws_reload), { shell.localWorkspace.refreshAll() }, style = ButtonStyle.Plain, size = ButtonSize.Small)
                }
            }
        }
        FormDivider()
        FormRow(label = stringResource(Res.string.ws_computer_name)) {
            FormField(
                value = computerName,
                onValueChange = { next ->
                    computerName = next
                    shell.localWorkspace.updateConfig({ it.copy(name = next) })
                },
                placeholder = stringResource(Res.string.ws_computer_name_placeholder),
                modifier = Modifier.width(220.dp),
            )
        }
        FormDivider()
        FormRow(label = stringResource(Res.string.ws_shell)) {
            val options = listOf(
                "auto" to stringResource(Res.string.ws_shell_auto),
                "git-bash" to stringResource(Res.string.ws_shell_git_bash),
                "powershell" to stringResource(Res.string.ws_shell_powershell),
                "cmd" to stringResource(Res.string.ws_shell_cmd),
            )
            FlowRow(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                options.forEach { (id, label) ->
                    val selected = cfg.shellPreference == id
                    val shape = ContinuousShape(6.dp)
                    Box(
                        Modifier.clip(shape)
                            .background(if (selected) c.accent.copy(alpha = 0.14f) else c.bgSunken)
                            .border(1.dp, if (selected) c.accent.copy(alpha = 0.5f) else c.hairline, shape)
                            .pressable(scale = PressScale.Compact, onClick = {
                                shell.localWorkspace.updateConfig({ it.copy(shellPreference = id) })
                            })
                            .padding(horizontal = 8.dp, vertical = 4.dp),
                    ) {
                        Text(label, style = DeskType.of(11.5f, if (selected) FontWeight.SemiBold else FontWeight.Medium), color = if (selected) c.accent else c.textSecondary)
                    }
                }
            }
        }
        FormDivider()
        FormBlock {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text(stringResource(Res.string.ws_allowed_folders), style = DeskType.of(13f), color = c.textPrimary)
                    Text(
                        stringResource(if (cfg.allowedRoots.isEmpty()) Res.string.ws_allowed_folders_picked else Res.string.ws_allowed_folders_scoped),
                        style = DeskType.of(11.5f),
                        color = c.textSecondary,
                    )
                }
                LeashButton(
                    stringResource(Res.string.ws_add_folder),
                    {
                        val picked = pickLocalDirectory(chooseFolderTitle)
                        if (picked != null && picked !in cfg.allowedRoots) {
                            shell.localWorkspace.updateConfig({ it.copy(allowedRoots = it.allowedRoots + picked) })
                        }
                    },
                    style = ButtonStyle.Plain,
                    size = ButtonSize.Small,
                )
            }
            // Without a list, the folders picked for conversations and projects are the ones agents may work in.
            val listed = cfg.allowedRoots.isNotEmpty()
            cfg.permittedRoots.forEach { root ->
                Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Outlined.Folder, null, Modifier.size(14.dp), tint = if (listed) c.accent else c.textTertiary)
                    Text(root, style = DeskType.of(12f, mono = true), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    IconButtonSmall(Icons.Outlined.RemoveCircleOutline, stringResource(Res.string.ws_remove)) {
                        shell.localWorkspace.updateConfig({
                            if (listed) it.copy(allowedRoots = it.allowedRoots.filterNot { r -> r == root })
                            else it.copy(pickedRoots = it.pickedRoots.filterNot { r -> r == root })
                        })
                    }
                }
            }
        }
    }

    // 2. Local MCP Servers
    FormSection(
        title = stringResource(Res.string.ws_mcp_title),
        footer = stringResource(Res.string.ws_mcp_footer),
    ) {
        if (cfg.mcpServers.isEmpty()) {
            FormBlock {
                Text(stringResource(Res.string.ws_mcp_empty), style = DeskType.of(13f), color = c.textSecondary)
                Text(stringResource(Res.string.ws_mcp_empty_hint), style = DeskType.of(11.5f), color = c.textTertiary)
            }
        } else {
            cfg.mcpServers.forEachIndexed { idx, srv ->
                if (idx > 0) FormDivider()
                val live = wsState.mcpSummaries.firstOrNull { it.id == srv.id }
                val dotColor = when {
                    !srv.enabled || !cfg.enabled -> c.textTertiary
                    live?.error != null -> c.danger
                    live != null -> c.success
                    else -> c.attention
                }
                FormBlock {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FormDot(dotColor)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(srv.name, style = DeskType.of(13f, FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                PillBadge(srv.transport.uppercase())
                            }
                            val cmdLine = if (srv.transport == "http") srv.url else (listOf(srv.command) + srv.args).joinToString(" ")
                            Text(cmdLine, style = DeskType.of(11f, mono = true), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        if (live != null && live.error == null && srv.enabled) {
                            Text(pluralStringResource(Res.plurals.ws_mcp_tools_count, live.toolCount.toInt(), live.toolCount.toInt()), style = DeskType.of(11.5f), color = c.textSecondary)
                        }
                        LeashButton(stringResource(Res.string.ws_mcp_edit), { editingServer = srv }, style = ButtonStyle.Plain, size = ButtonSize.Small)
                        IconButtonSmall(Icons.Outlined.Delete, stringResource(Res.string.ws_remove)) {
                            shell.localWorkspace.updateConfig({ it.copy(mcpServers = it.mcpServers.filterNot { s -> s.id == srv.id }) }, reloadRuntime = true)
                        }
                        LeashSwitch(
                            checked = srv.enabled,
                            onCheckedChange = { on ->
                                shell.localWorkspace.updateConfig(
                                    { cfg0 -> cfg0.copy(mcpServers = cfg0.mcpServers.map { if (it.id == srv.id) it.copy(enabled = on) else it }) },
                                    reloadRuntime = true,
                                )
                            },
                        )
                    }
                    val errText = live?.error
                    if (errText != null && srv.enabled) {
                        Text(errText, style = DeskType.of(11f), color = c.danger, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        FormDivider()
        FormBlock {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LeashButton(stringResource(Res.string.ws_mcp_add), { addingServer = true }, style = ButtonStyle.Tinted, size = ButtonSize.Small)
                LeashButton(
                    stringResource(Res.string.ws_mcp_import),
                    { importResultCount = shell.localWorkspace.importFromClaude() },
                    style = ButtonStyle.Plain,
                    size = ButtonSize.Small,
                )
                Spacer(Modifier.weight(1f))
                importResultCount?.let { n ->
                    Text(
                        if (n > 0) pluralStringResource(Res.plurals.ws_mcp_imported, n, n) else stringResource(Res.string.ws_mcp_import_none),
                        style = DeskType.of(11.5f),
                        color = c.textSecondary,
                    )
                }
            }
        }
    }

    // 3. Local Skills
    FormSection(
        title = stringResource(Res.string.ws_skills_title),
        footer = stringResource(Res.string.ws_skills_footer),
    ) {
        FormBlock {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(Res.string.ws_skills_dirs), style = DeskType.of(13f, FontWeight.Medium), color = c.textPrimary)
                Spacer(Modifier.weight(1f))
                LeashButton(
                    stringResource(Res.string.ws_add_folder),
                    {
                        val picked = pickLocalDirectory(chooseFolderTitle)
                        if (picked != null && picked !in cfg.skillPaths) {
                            shell.localWorkspace.updateConfig({ it.copy(skillPaths = it.skillPaths + picked) })
                        }
                    },
                    style = ButtonStyle.Plain,
                    size = ButtonSize.Small,
                )
                LeashButton(
                    stringResource(Res.string.ws_skills_rescan),
                    {
                        shell.localWorkspace.rescanSkills()
                        shell.localWorkspace.announceCurrentState()
                    },
                    style = ButtonStyle.Plain,
                    size = ButtonSize.Small,
                )
            }
            cfg.skillPaths.forEach { path ->
                Row(Modifier.fillMaxWidth().padding(top = 3.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Outlined.AutoAwesome, null, Modifier.size(14.dp), tint = c.accent)
                    Text(path, style = DeskType.of(12f, mono = true), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    IconButtonSmall(Icons.Outlined.RemoveCircleOutline, stringResource(Res.string.ws_remove)) {
                        shell.localWorkspace.updateConfig({ it.copy(skillPaths = it.skillPaths.filterNot { p -> p == path }) })
                    }
                }
            }
        }
        FormDivider()
        if (wsState.discoveredSkills.isEmpty()) {
            FormBlock {
                Text(stringResource(Res.string.ws_skills_empty), style = DeskType.of(12f), color = c.textTertiary)
            }
        } else {
            val disabled = cfg.disabledSkills.toSet()
            wsState.discoveredSkills.forEachIndexed { idx, skill ->
                if (idx > 0) FormDivider()
                val enabled = skill.name !in disabled
                FormBlock {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(skill.name, style = DeskType.of(13f, FontWeight.Medium), color = c.textPrimary)
                                PillBadge(skill.source)
                            }
                            Text(skill.description, style = DeskType.of(11.5f), color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                        LeashSwitch(
                            checked = enabled,
                            onCheckedChange = { on ->
                                shell.localWorkspace.updateConfig({ cfg0 ->
                                    val nextDisabled = cfg0.disabledSkills.filterNot { it == skill.name } + if (on) emptyList() else listOf(skill.name)
                                    cfg0.copy(disabledSkills = nextDisabled)
                                })
                            },
                        )
                    }
                }
            }
        }
    }

    // Add / Edit MCP Server Sheet
    val modalTarget = editingServer
    val showModal = addingServer || modalTarget != null
    DesktopSheet(visible = showModal, onDismiss = { addingServer = false; editingServer = null }, maxWidth = 460.dp) {
        McpServerEditorDialogContent(
            existing = modalTarget,
            takenIds = cfg.mcpServers.mapTo(HashSet()) { it.id },
            onDismiss = { addingServer = false; editingServer = null },
            onSave = { saved ->
                if (modalTarget == null) {
                    shell.localWorkspace.updateConfig({ it.copy(mcpServers = it.mcpServers + saved) }, reloadRuntime = true)
                } else {
                    shell.localWorkspace.updateConfig(
                        { cfg0 -> cfg0.copy(mcpServers = cfg0.mcpServers.map { if (it.id == modalTarget.id) saved else it }) },
                        reloadRuntime = true,
                    )
                }
                addingServer = false
                editingServer = null
            },
        )
    }
}

@Composable
private fun PillBadge(text: String) {
    val c = Leash.colors
    Box(
        Modifier.clip(CircleShape).background(c.hairline.copy(alpha = 0.65f)).padding(horizontal = 6.dp, vertical = 1.dp),
    ) {
        Text(text, style = DeskType.of(10f, FontWeight.SemiBold, mono = true), color = c.textSecondary)
    }
}

@Composable
private fun IconButtonSmall(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, onClick: () -> Unit) {
    Box(
        Modifier.size(24.dp).pressable(scale = PressScale.Compact, onClickLabel = label, onClick = onClick).deskHover(6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, label, Modifier.size(15.dp), tint = Leash.colors.textTertiary)
    }
}

@Composable
private fun McpServerEditorDialogContent(
    existing: DesktopLocalMcpServerConfig?,
    takenIds: Set<String>,
    onDismiss: () -> Unit,
    onSave: (DesktopLocalMcpServerConfig) -> Unit,
) {
    val c = Leash.colors
    var name by remember(existing) { mutableStateOf(existing?.name.orEmpty()) }
    var transport by remember(existing) { mutableStateOf(existing?.transport ?: "stdio") }
    var command by remember(existing) { mutableStateOf(existing?.command.orEmpty()) }
    var argsText by remember(existing) { mutableStateOf(DesktopLocalWorkspaceConfig.argsToText(existing?.args.orEmpty())) }
    var url by remember(existing) { mutableStateOf(existing?.url.orEmpty()) }
    var kvText by remember(existing) {
        mutableStateOf(
            if (existing?.transport == "http") {
                existing.headers.entries.sortedBy { it.key }.joinToString("\n") { "${it.key}: ${it.value}" }
            } else {
                existing?.env?.entries?.sortedBy { it.key }?.joinToString("\n") { "${it.key}=${it.value}" }.orEmpty()
            },
        )
    }
    val canSave = name.isNotBlank() && if (transport == "http") url.isNotBlank() else command.isNotBlank()

    fun commit() {
        val trimmedName = name.trim()
        val id = existing?.id ?: DesktopLocalWorkspaceConfig.uniqueServerId(trimmedName, takenIds)
        val args = DesktopLocalWorkspaceConfig.argsFromText(argsText, existing?.args.orEmpty())
        val env = linkedMapOf<String, String>()
        val headers = linkedMapOf<String, String>()
        for (line in kvText.lines()) {
            val t = line.trim()
            if (t.isEmpty()) continue
            if (transport == "http") {
                val i = t.indexOf(':')
                if (i > 0) headers[t.substring(0, i).trim()] = t.substring(i + 1).trim()
            } else {
                val i = t.indexOf('=')
                if (i > 0) env[t.substring(0, i).trim()] = t.substring(i + 1).trim()
            }
        }
        onSave(
            DesktopLocalMcpServerConfig(
                id = id,
                name = trimmedName,
                transport = transport,
                command = command.trim(),
                args = args,
                env = env,
                url = url.trim(),
                headers = headers,
                enabled = existing?.enabled ?: true,
            ),
        )
    }

    Column {
        SheetHeader(
            title = stringResource(if (existing == null) Res.string.ws_mcp_editor_add_title else Res.string.ws_mcp_editor_edit_title),
            close = onDismiss,
        )
        Column(Modifier.padding(horizontal = 20.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(stringResource(Res.string.ws_mcp_name), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
            FormField(name, { name = it }, "postgres")

            Text(stringResource(Res.string.ws_mcp_transport), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf("stdio" to stringResource(Res.string.ws_mcp_stdio), "http" to stringResource(Res.string.ws_mcp_http)).forEach { (id, label) ->
                    val sel = transport == id
                    val shape = ContinuousShape(7.dp)
                    Box(
                        Modifier.clip(shape)
                            .background(if (sel) c.accent.copy(alpha = 0.14f) else c.bgSunken)
                            .border(1.dp, if (sel) c.accent.copy(alpha = 0.55f) else c.hairline, shape)
                            .pressable(scale = PressScale.Compact, onClick = { transport = id })
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                    ) {
                        Text(label, style = DeskType.of(12f, if (sel) FontWeight.SemiBold else FontWeight.Medium), color = if (sel) c.accent else c.textSecondary)
                    }
                }
            }

            if (transport == "stdio") {
                Text(stringResource(Res.string.ws_mcp_command), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(command, { command = it }, "npx", mono = true)
                Text(stringResource(Res.string.ws_mcp_args), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(argsText, { argsText = it }, "-y\n@modelcontextprotocol/server-postgres", mono = true, singleLine = false, minLines = 2, maxLines = 6)
                Text(stringResource(Res.string.ws_mcp_env), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(kvText, { kvText = it }, "DATABASE_URL=postgres://...", mono = true, singleLine = false, minLines = 3, maxLines = 5)
            } else {
                Text(stringResource(Res.string.ws_mcp_url), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(url, { url = it }, "http://127.0.0.1:8080/mcp", mono = true)
                Text(stringResource(Res.string.ws_mcp_headers), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(kvText, { kvText = it }, "Authorization: Bearer ...", mono = true, singleLine = false, minLines = 3, maxLines = 5)
            }
        }
        SheetFooter(leading = {}) {
            LeashButton(stringResource(Res.string.newsession_cancel), onDismiss, style = ButtonStyle.Plain, size = ButtonSize.Large)
            LeashButton(stringResource(Res.string.ws_mcp_save), ::commit, style = ButtonStyle.Prominent, size = ButtonSize.Large, enabled = canSave)
        }
    }
}
