package dev.leash.personal.desktop.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material.icons.outlined.Terminal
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.LeashLink
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.parsePairingLink
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.set_address
import dev.leash.personal.desktop.res.set_address_hint
import dev.leash.personal.desktop.res.set_bridge
import dev.leash.personal.desktop.res.set_copied_pair
import dev.leash.personal.desktop.res.set_copy_pair
import dev.leash.personal.desktop.res.set_demo
import dev.leash.personal.desktop.res.set_demo_detail
import dev.leash.personal.desktop.res.set_manual
import dev.leash.personal.desktop.res.set_no_link
import dev.leash.personal.desktop.res.set_pair_footer
import dev.leash.personal.desktop.res.set_paired
import dev.leash.personal.desktop.res.set_paste_link
import dev.leash.personal.desktop.res.set_port
import dev.leash.personal.desktop.res.set_quick_pair
import dev.leash.personal.desktop.res.set_reconnect
import dev.leash.personal.desktop.res.set_save_connect
import dev.leash.personal.desktop.res.set_saved
import dev.leash.personal.desktop.res.set_status
import dev.leash.personal.desktop.res.set_tailnet
import dev.leash.personal.desktop.res.set_tailnet_footer
import dev.leash.personal.desktop.res.set_tailnet_row
import dev.leash.personal.desktop.res.set_tailnet_value
import dev.leash.personal.desktop.res.set_token
import dev.leash.personal.desktop.res.set_token_footer
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.desktop.ui.linkText
import dev.leash.personal.desktop.welcome.LocalWelcomeEnvironment
import dev.leash.personal.ui.components.LinkStatusLine
import dev.leash.personal.ui.components.StatusKind
import dev.leash.personal.ui.components.connectionStatus
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSwitch
import java.awt.Toolkit
import java.awt.datatransfer.StringSelection
import org.jetbrains.compose.resources.stringResource

private const val PAIR_COMMAND = "leash pair"

/**
 * Connection (ios MacConnectionSettingsTab): the link's status, pairing by a pasted leash:// link, the bridge's address,
 * port and token by hand, and how Windows reaches the tailnet. The token is sealed with DPAPI by FileSettingsStore.
 */
@Composable
internal fun ConnectionSettingsTab() {
    val c = Leash.colors
    val model = LocalDesktopShell.current.model
    val state by model.state.collectAsState()
    val clipboardText = LocalWelcomeEnvironment.current.clipboardText
    var host by remember { mutableStateOf(state.host) }
    var port by remember { mutableStateOf(state.port.toString()) }
    var token by remember { mutableStateOf(state.token) }
    var pasteError by remember { mutableStateOf<String?>(null) }
    // as the Mac's onChange(of: model.token): a new pairing refills the fields
    LaunchedEffect(state.host, state.port, state.token) {
        host = state.host
        port = state.port.toString()
        token = state.token
    }
    val noLink = stringResource(Res.string.set_no_link)
    val paired = stringResource(Res.string.set_paired)
    val copiedPair = stringResource(Res.string.set_copied_pair)
    val saved = stringResource(Res.string.set_saved)

    FormSection(stringResource(Res.string.set_status)) {
        val status = connectionStatus(state)
        FormRow(stringResource(Res.string.set_bridge)) {
            FormDot(
                when (status.kind) {
                    StatusKind.Ok -> c.success
                    StatusKind.Warn -> c.attention
                    StatusKind.Bad -> c.danger
                    StatusKind.Idle -> c.textTertiary
                },
            )
            LinkStatusLine(status, DeskType.of(12.5f, FontWeight.Medium), Modifier.weight(1f, fill = false), baseColor = c.textSecondary)
        }
        when (val link = state.connection) {
            is LinkState.Waiting -> FormBlock { Text(linkText(link.reason, link.issue, link.detail), style = DeskType.of(11.5f), color = c.textSecondary) }
            is LinkState.Failed -> FormBlock { Text(linkText(link.reason, link.issue, link.detail), style = DeskType.of(11.5f), color = c.danger) }
            else -> Unit
        }
        FormDivider()
        FormBlock {
            LeashButton(stringResource(Res.string.set_reconnect), model::reconfigure, style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = state.isConfigured)
        }
    }

    FormSection(stringResource(Res.string.set_quick_pair), footer = stringResource(Res.string.set_pair_footer)) {
        FormBlock {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LeashButton(
                    stringResource(Res.string.set_paste_link),
                    {
                        val info = clipboardText()?.trim()?.let(::parsePairingLink)
                        if (info == null) {
                            pasteError = noLink
                        } else {
                            pasteError = null
                            model.pair(info)
                            DesktopToasts.show(paired, LeashIcons.doneFilled, ToastTint.Success)
                        }
                    },
                    style = ButtonStyle.Prominent,
                    size = ButtonSize.Small,
                    icon = Icons.Outlined.ContentPaste,
                )
                Spacer(Modifier.weight(1f))
                LeashButton(
                    stringResource(Res.string.set_copy_pair),
                    {
                        runCatching { Toolkit.getDefaultToolkit().systemClipboard.setContents(StringSelection(PAIR_COMMAND), null) }
                        DesktopToasts.show(copiedPair, LeashIcons.copy)
                    },
                    style = ButtonStyle.Tinted,
                    size = ButtonSize.Small,
                    icon = Icons.Outlined.Terminal,
                )
            }
            pasteError?.let { Text(it, style = DeskType.of(11.5f), color = c.danger) }
        }
    }

    FormSection(stringResource(Res.string.set_manual), footer = stringResource(Res.string.set_token_footer)) {
        LabeledField(stringResource(Res.string.set_address)) { FormField(host, { host = it }, stringResource(Res.string.set_address_hint), Modifier.weight(1f)) }
        FormDivider()
        LabeledField(stringResource(Res.string.set_port)) {
            FormField(port, { v -> port = v.filter(Char::isDigit).take(5) }, LeashLink.DEFAULT_PORT.toString(), Modifier.weight(1f))
        }
        FormDivider()
        LabeledField(stringResource(Res.string.set_token)) { FormField(token, { token = it }, "", Modifier.weight(1f), secret = true, mono = true) }
        FormDivider()
        FormBlock {
            Row {
                Spacer(Modifier.weight(1f))
                LeashButton(
                    stringResource(Res.string.set_save_connect),
                    {
                        val h = host.trim()
                        model.setConnection(h, port.toIntOrNull() ?: LeashLink.DEFAULT_PORT, token.trim(), state.bridgeName.ifEmpty { h })
                        DesktopToasts.show(saved, LeashIcons.doneFilled, ToastTint.Success)
                    },
                    style = ButtonStyle.Prominent,
                    size = ButtonSize.Small,
                    enabled = host.isNotBlank() && token.isNotBlank(),
                )
            }
        }
    }

    FormSection(stringResource(Res.string.set_tailnet), footer = stringResource(Res.string.set_tailnet_footer)) {
        FormRow(stringResource(Res.string.set_tailnet_row)) {
            Text(stringResource(Res.string.set_tailnet_value), style = DeskType.of(12.5f), color = c.textSecondary)
        }
    }

    if (model.demoAvailable) {
        FormSection(null) {
            FormRow(stringResource(Res.string.set_demo), detail = stringResource(Res.string.set_demo_detail)) {
                LeashSwitch(state.useDemo, model::setUseDemo)
            }
        }
    }
}

/** A field with its label in a fixed column (ios TextField in a grouped Form). */
@Composable
private fun LabeledField(label: String, field: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    FormRow(label) { Row(Modifier.width(320.dp), verticalAlignment = Alignment.CenterVertically) { field() } }
}
