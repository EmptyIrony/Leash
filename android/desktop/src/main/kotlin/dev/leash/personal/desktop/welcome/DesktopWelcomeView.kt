package dev.leash.personal.desktop.welcome

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.ExperimentalComposeUiApi
import dev.leash.personal.core.minFraction
import dev.leash.personal.core.parsePairingLink
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.HOME_MESSAGE
import dev.leash.personal.desktop.chat.KeepUnsent
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.welcome_clipboard_found
import dev.leash.personal.desktop.res.welcome_connect
import dev.leash.personal.desktop.res.welcome_connect_now
import dev.leash.personal.desktop.res.welcome_connected_toast
import dev.leash.personal.desktop.res.welcome_copied
import dev.leash.personal.desktop.res.welcome_copied_toast
import dev.leash.personal.desktop.res.welcome_copy
import dev.leash.personal.desktop.res.welcome_host
import dev.leash.personal.desktop.res.welcome_manual_hide
import dev.leash.personal.desktop.res.welcome_manual_show
import dev.leash.personal.desktop.res.welcome_no_link
import dev.leash.personal.desktop.res.welcome_paired_toast
import dev.leash.personal.desktop.res.welcome_paste_link
import dev.leash.personal.desktop.res.welcome_pending_go
import dev.leash.personal.desktop.res.welcome_pending_many
import dev.leash.personal.desktop.res.welcome_pending_one
import dev.leash.personal.desktop.res.welcome_port
import dev.leash.personal.desktop.res.welcome_quota_details
import dev.leash.personal.desktop.res.welcome_recent_projects
import dev.leash.personal.desktop.res.welcome_reroll_help
import dev.leash.personal.desktop.res.welcome_slogan_default
import dev.leash.personal.desktop.res.welcome_step1_sub
import dev.leash.personal.desktop.res.welcome_step1_title
import dev.leash.personal.desktop.res.welcome_step2_sub
import dev.leash.personal.desktop.res.welcome_step2_title
import dev.leash.personal.desktop.res.welcome_subtitle
import dev.leash.personal.desktop.res.welcome_tailscale_note
import dev.leash.personal.desktop.res.welcome_title
import dev.leash.personal.desktop.res.welcome_token
import dev.leash.personal.desktop.ui.AgentOrb
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.SheetErrorBanner
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.sheetSunken
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.RingGauge
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.quota.quotaTint
import dev.leash.personal.ui.welcome.CanonicalWorkspace
import dev.leash.personal.ui.welcome.Slogan
import dev.leash.personal.ui.welcome.SloganEngine
import dev.leash.personal.ui.welcome.WorkspaceMapper
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource
import java.awt.Toolkit
import java.awt.datatransfer.StringSelection

/**
 * The detail pane with nothing selected (ios MacWelcomeView): the pairing guide before a bridge is set, then the home
 * canvas: a slogan, the instant composer that starts a conversation on any agent, pending approvals, starters and recent
 * projects. [topInset]: the toolbar's height, which floats over the page here.
 */
@Composable
fun DesktopWelcomeView(onOpenSwitcher: () -> Unit, onOpenQuota: () -> Unit, topInset: Dp) {
    val shell = LocalDesktopShell.current
    val state by shell.model.state.collectAsState()
    // what was saved is known once the settings are read, and only then there is a home
    val composer = remember(state.isConfigured) {
        shell.homeStarts.pageOpened()
        WelcomeComposerState(shell.unsent.of(HOME_MESSAGE), shell.homeStarts)
    }
    if (state.isConfigured) KeepUnsent(composer.unsent)
    val c = Leash.colors
    BoxWithConstraints(Modifier.fillMaxSize().background(Desk.colors.canvas)) {
        val compact = maxWidth < 600.dp
        val aura = c.agentTint(composer.agent)
        Box(Modifier.fillMaxSize().background(Brush.radialGradient(listOf(aura.copy(alpha = 0.085f), aura.copy(alpha = 0.03f), Color.Transparent), radius = 1080f)))
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = if (compact) 16.dp else 32.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            // the toolbar floats over the aura; the page starts below it
            Spacer(Modifier.height(topInset + if (compact) 20.dp else 32.dp))
            Box(Modifier.widthIn(max = 680.dp).fillMaxWidth()) {
                if (!state.isConfigured) OnboardingCanvas() else HomeCanvas(composer, compact, onOpenQuota)
            }
            Spacer(Modifier.height(if (compact) 28.dp else 56.dp))
        }
        composer.BrowserOverlay()
    }
}

@OptIn(ExperimentalComposeUiApi::class, ExperimentalLayoutApi::class)
@Composable
private fun HomeCanvas(composer: WelcomeComposerState, compact: Boolean, onOpenQuota: () -> Unit) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val nav = shell.navigation
    val state by model.state.collectAsState()
    val env = LocalWelcomeEnvironment.current
    val c = Leash.colors
    val aura = c.agentTint(composer.agent)
    val mapper = WorkspaceMapper(state)
    val catalog = remember(shell.prefs) { modelCatalog(shell.prefs) }
    composer.Bind(catalog, mapper)

    // the slogan: rolled when the home appears and on the dice
    var slogan by remember { mutableStateOf<Slogan?>(null) }
    fun roll(forceNew: Boolean) {
        val now = env.now()
        val ctx = SloganEngine.context(model.state.value, now.hour, now.minute, now.dayOfWeek.value, env.battery())
        slogan = SloganEngine.pick(SloganEngine.candidates(ctx), slogan, forceNew) ?: slogan
    }
    LaunchedEffect(Unit) { roll(false) }
    var sloganHovered by remember { mutableStateOf(false) }
    val pendingList = state.pending.values.sortedBy { it.key }
    val recents = mapper.recentWorkspaces()
    val picked = mapper.canonicalize(composer.workspace).canonicalPath

    Column(verticalArrangement = Arrangement.spacedBy(if (compact) 18.dp else 24.dp)) {
        Column(
            Modifier.fillMaxWidth()
                .onPointerEvent(PointerEventType.Enter) { sloganHovered = true }
                .onPointerEvent(PointerEventType.Exit) { sloganHovered = false },
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                slogan?.let { s ->
                    Text(
                        sloganBadgeText(s), style = DeskType.of(11f, FontWeight.SemiBold), color = aura,
                        modifier = Modifier.background(aura.copy(alpha = 0.14f), CircleShape).height(24.dp).padding(horizontal = 10.dp, vertical = 4.dp),
                    )
                }
                val reroll = stringResource(Res.string.welcome_reroll_help)
                DeskTooltip(reroll) {
                    Box(
                        Modifier.size(24.dp).alpha(if (sloganHovered) 1f else 0.65f)
                            .pressable(scale = PressScale.Compact, onClickLabel = reroll) { roll(true) }
                            .background(c.bgSunken, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) { Icon(LeashIcons.refresh, null, Modifier.size(12.dp), tint = c.textTertiary) }
                }
            }
            Text(
                slogan?.let { sloganText(it, env.userName()) } ?: stringResource(Res.string.welcome_slogan_default),
                style = DeskType.of(if (compact) 21f else 25f, FontWeight.SemiBold), color = c.textPrimary,
                textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth(),
            )
        }

        HomeComposerCard(composer, compact)

        val first = pendingList.firstOrNull { it.sessionId != null }
        if (first != null) {
            val shape = RoundedCornerShape(14.dp)
            Row(
                Modifier.fillMaxWidth().pressable(scale = PressScale.Row) { first.sessionId?.let(nav::select) }
                    .background(c.attention.copy(alpha = 0.10f), shape).border(1.dp, c.attention.copy(alpha = 0.28f), shape)
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(11.dp),
            ) {
                Box(Modifier.size(30.dp).background(c.attention.copy(alpha = 0.16f), CircleShape), contentAlignment = Alignment.Center) {
                    Icon(LeashIcons.needsYou, null, Modifier.size(15.dp), tint = c.attention)
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text(
                        if (pendingList.size == 1) stringResource(Res.string.welcome_pending_one) else stringResource(Res.string.welcome_pending_many, pendingList.size),
                        style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary,
                    )
                    first.toolTitle?.let { Text(it, style = DeskType.of(11.5f), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                }
                Text(stringResource(Res.string.welcome_pending_go), style = DeskType.of(12f, FontWeight.SemiBold), color = c.attention)
                Icon(LeashIcons.chevronRight, null, Modifier.size(12.dp), tint = c.attention)
            }
        }

        QuickStarterRow(composer)

        if (recents.isNotEmpty()) {
            Column(Modifier.padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(Res.string.welcome_recent_projects), style = DeskType.of(11.5f, FontWeight.SemiBold), color = c.textTertiary)
                    Spacer(Modifier.weight(1f))
                    if (state.isConnected) {
                        val tight = state.tightestPool?.minFraction
                        Row(
                            Modifier.pressable(scale = PressScale.Compact, onClick = onOpenQuota).deskHover(cornerRadius = 6.dp).padding(horizontal = 6.dp, vertical = 3.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            RingGauge(tight?.toFloat(), size = 11.dp, stroke = 1.8.dp, tint = if ((tight ?: 1.0) < 0.4) quotaTint(tight) else c.accent)
                            Text(stringResource(Res.string.welcome_quota_details), style = DeskType.of(11.5f, FontWeight.Medium), color = c.textSecondary)
                        }
                    }
                }
                val columns = if (compact) 2 else 3
                recents.take(6).chunked(columns).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                        row.forEach { ws -> RecentWorkspaceTile(ws, ws.canonicalPath == picked, aura, Modifier.weight(1f)) { composer.pickWorkspace(ws.canonicalPath) } }
                        repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
            }
        }
    }
}

@Composable
private fun RecentWorkspaceTile(ws: CanonicalWorkspace, picked: Boolean, aura: Color, modifier: Modifier, onClick: () -> Unit) {
    val c = Leash.colors
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier.pressable(scale = PressScale.Row, onClickLabel = ws.canonicalPath, onClick = onClick)
            .background(if (picked) aura.copy(alpha = 0.16f) else c.bgRaised.copy(alpha = 0.7f), shape)
            .border(1.dp, if (picked) aura.copy(alpha = 0.4f) else c.hairline, shape)
            .padding(horizontal = 11.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(if (ws.isGeneral) LeashIcons.general else LeashIcons.folder, null, Modifier.size(13.dp), tint = if (picked) aura else c.textSecondary)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(workspaceTitle(ws), style = DeskType.of(12.5f, if (picked) FontWeight.SemiBold else FontWeight.Medium), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(ws.canonicalPath, style = DeskType.of(10.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
        }
        if (picked) Icon(LeashIcons.doneFilled, null, Modifier.size(12.dp), tint = aura)
    }
}

/** The guided setup before a bridge is set (ios onboardingCanvas): a leash:// link from the clipboard, or host/port/token. */
@Composable
private fun OnboardingCanvas() {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val env = LocalWelcomeEnvironment.current
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    var detected by remember { mutableStateOf(env.clipboardText()?.let(::parsePairingLink)) }
    var showManual by remember { mutableStateOf(false) }
    var host by remember { mutableStateOf("") }
    var port by remember { mutableStateOf("8787") }
    var token by remember { mutableStateOf("") }
    var pairError by remember { mutableStateOf<String?>(null) }
    var copied by remember { mutableStateOf(false) }
    // the clipboard changes while the window is in the background: look again every few seconds
    LaunchedEffect(Unit) { while (true) { delay(2500); detected = env.clipboardText()?.let(::parsePairingLink) } }
    val connectedToast = stringResource(Res.string.welcome_connected_toast)
    val pairedToast = stringResource(Res.string.welcome_paired_toast)
    val copiedToast = stringResource(Res.string.welcome_copied_toast)
    val noLink = stringResource(Res.string.welcome_no_link)

    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(24.dp)) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            AgentOrb("agy", 58.dp)
            Text(stringResource(Res.string.welcome_title), style = DeskType.of(26f, FontWeight.Bold), color = c.textPrimary)
            Text(stringResource(Res.string.welcome_subtitle), style = DeskType.of(14f), color = c.textSecondary, textAlign = TextAlign.Center, modifier = Modifier.widthIn(max = 440.dp))
        }

        detected?.let { info ->
            val shape = RoundedCornerShape(14.dp)
            Row(
                Modifier.fillMaxWidth().background(c.success.copy(alpha = 0.08f), shape).border(1.dp, c.success.copy(alpha = 0.32f), shape).padding(14.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Icon(LeashIcons.embed, null, Modifier.size(22.dp), tint = c.success)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(stringResource(Res.string.welcome_clipboard_found), style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary)
                    Text(info.name.ifEmpty { info.host }, style = DeskType.of(11.5f), color = c.textSecondary, maxLines = 1)
                }
                LeashButton(stringResource(Res.string.welcome_connect_now), {
                    model.pair(info)
                    detected = null
                    DesktopToasts.show(connectedToast, LeashIcons.doneFilled, ToastTint.Success)
                }, size = ButtonSize.Small)
            }
        }

        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            OnboardingStep("1", stringResource(Res.string.welcome_step1_title), stringResource(Res.string.welcome_step1_sub)) {
                Row(Modifier.fillMaxWidth().sheetSunken(9.dp).padding(horizontal = 12.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
                    SelectionContainer(Modifier.weight(1f)) { Text(PAIR_COMMAND, style = DeskType.of(13f, mono = true), color = c.textPrimary) }
                    LeashButton(
                        stringResource(if (copied) Res.string.welcome_copied else Res.string.welcome_copy),
                        {
                            runCatching { Toolkit.getDefaultToolkit().systemClipboard.setContents(StringSelection(PAIR_COMMAND), null) }
                            copied = true
                            DesktopToasts.show(copiedToast, LeashIcons.copy)
                            scope.launch { delay(1500); copied = false }
                        },
                        style = ButtonStyle.Tinted, size = ButtonSize.Small, icon = if (copied) LeashIcons.check else LeashIcons.copy,
                    )
                }
            }
            OnboardingStep("2", stringResource(Res.string.welcome_step2_title), stringResource(Res.string.welcome_step2_sub)) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LeashButton(stringResource(Res.string.welcome_paste_link), {
                        val info = env.clipboardText()?.trim()?.let(::parsePairingLink)
                        if (info == null) pairError = noLink
                        else { pairError = null; model.pair(info); DesktopToasts.show(pairedToast, LeashIcons.doneFilled, ToastTint.Success) }
                    }, size = ButtonSize.Small, icon = LeashIcons.paste)
                    LeashButton(
                        stringResource(if (showManual) Res.string.welcome_manual_hide else Res.string.welcome_manual_show),
                        { showManual = !showManual }, style = ButtonStyle.Tinted, size = ButtonSize.Small,
                    )
                }
            }
        }

        pairError?.let { SheetErrorBanner(it) }

        if (showManual) {
            val shape = RoundedCornerShape(12.dp)
            Column(Modifier.fillMaxWidth().background(c.bgRaised, shape).border(1.dp, c.hairline, shape).padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(Modifier.weight(1f).sheetSunken(8.dp).padding(horizontal = 10.dp, vertical = 8.dp)) { DeskTextField(host, { host = it }, stringResource(Res.string.welcome_host)) }
                    Row(Modifier.width(84.dp).sheetSunken(8.dp).padding(horizontal = 10.dp, vertical = 8.dp)) { DeskTextField(port, { v -> port = v.filter(Char::isDigit).take(5) }, stringResource(Res.string.welcome_port)) }
                }
                Row(Modifier.fillMaxWidth().sheetSunken(8.dp).padding(horizontal = 10.dp, vertical = 8.dp)) { DeskTextField(token, { token = it }, stringResource(Res.string.welcome_token), secret = true) }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Spacer(Modifier.weight(1f))
                    LeashButton(
                        stringResource(Res.string.welcome_connect),
                        { model.setConnection(host.trim(), port.toIntOrNull() ?: 8787, token.trim()) },
                        size = ButtonSize.Small,
                        enabled = host.isNotBlank() && token.isNotBlank(),
                    )
                }
            }
        }

        SheetBanner(stringResource(Res.string.welcome_tailscale_note), LeashIcons.tailnet, c.accent, bordered = false)
    }
}

@Composable
private fun OnboardingStep(n: String, title: String, sub: String, content: @Composable () -> Unit) {
    val c = Leash.colors
    val shape = RoundedCornerShape(13.dp)
    Column(Modifier.fillMaxWidth().background(c.bgRaised, shape).border(1.dp, c.hairline, shape).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(22.dp).background(c.accent, CircleShape), contentAlignment = Alignment.Center) {
                Text(n, style = DeskType.of(11.5f, FontWeight.Bold), color = c.onAccent)
            }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary)
                Text(sub, style = DeskType.of(12f), color = c.textSecondary)
            }
        }
        Box(Modifier.padding(start = 32.dp)) { content() }
    }
}

private const val PAIR_COMMAND = "leash pair"
