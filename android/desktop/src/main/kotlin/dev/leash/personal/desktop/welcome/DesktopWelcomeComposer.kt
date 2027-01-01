package dev.leash.personal.desktop.welcome

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.PendingFile
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.DeskAttachment
import dev.leash.personal.desktop.chat.HOME_MESSAGE
import dev.leash.personal.desktop.chat.UnsentMessage
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.shell_close
import dev.leash.personal.desktop.res.welcome_agent_not_ready
import dev.leash.personal.desktop.res.welcome_attach_files
import dev.leash.personal.desktop.res.welcome_attach_help
import dev.leash.personal.desktop.res.welcome_attach_race
import dev.leash.personal.desktop.res.welcome_cc_mapped_help
import dev.leash.personal.desktop.res.welcome_cc_unmounted
import dev.leash.personal.desktop.res.welcome_mode_fallback
import dev.leash.personal.desktop.res.welcome_mode_help
import dev.leash.personal.desktop.res.welcome_placeholder
import dev.leash.personal.desktop.res.welcome_restart
import dev.leash.personal.desktop.res.welcome_send_help
import dev.leash.personal.desktop.res.welcome_starter_bugs
import dev.leash.personal.desktop.res.welcome_starter_bugs_prompt
import dev.leash.personal.desktop.res.welcome_starter_ideas
import dev.leash.personal.desktop.res.welcome_starter_ideas_prompt
import dev.leash.personal.desktop.res.welcome_starter_map
import dev.leash.personal.desktop.res.welcome_starter_map_prompt
import dev.leash.personal.desktop.res.welcome_starter_review
import dev.leash.personal.desktop.res.welcome_starter_review_prompt
import dev.leash.personal.desktop.res.welcome_switch_workspace
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.deskShadow
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.desktop.voice.DesktopVoiceButton
import dev.leash.personal.ui.chat.ComposerAttachments
import dev.leash.personal.ui.chat.effortName
import dev.leash.personal.ui.chat.modeIcon
import dev.leash.personal.ui.chat.modeName
import dev.leash.personal.ui.chat.shortModel
import dev.leash.personal.ui.components.ProviderIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.voice.VoiceInPlaceField
import dev.leash.personal.ui.welcome.ModelCatalog
import dev.leash.personal.ui.welcome.WorkspaceMapper
import dev.leash.personal.ui.welcome.WorkspaceResolution
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonPrimitive
import org.jetbrains.compose.resources.stringResource

/** What the home composer holds: the [unsent] message, the picked agent / model / effort / mode / workspace (ios MacWelcomeView @State). */
internal class WelcomeComposerState(val unsent: UnsentMessage) {
    var draft: String
        get() = unsent.draft.text
        set(value) = unsent.setText(value)
    val files: List<PendingFile> get() = unsent.files.mapNotNull { (it as? DeskAttachment.Upload)?.file }
    var agent by mutableStateOf("agy")
    var modelValue by mutableStateOf("")
    var modelName by mutableStateOf("")
    var effort by mutableStateOf<String?>(null)
    var mode by mutableStateOf<String?>(null)
    var workspace by mutableStateOf("~")
    var launching by mutableStateOf(false)
    var launchError by mutableStateOf<String?>(null)
    var browsing by mutableStateOf(false)
    private var initialized = false
    private var catalog: ModelCatalog? = null
    val focus = FocusRequester()

    /** Picks the last launch (or the first ready agent) once, when the home first shows with agents known. */
    @Composable
    fun Bind(catalog: ModelCatalog, mapper: WorkspaceMapper) {
        this.catalog = catalog
        val shell = LocalDesktopShell.current
        val state by shell.model.state.collectAsState()
        val agentIds = state.agents.map { it.id }
        LaunchedEffect(agentIds) {
            if (initialized) return@LaunchedEffect
            val initial = catalog.initialSelection(shell.model.state.value, mapper)
            agent = initial.agentId
            modelValue = initial.modelValue
            modelName = initial.modelName
            effort = initial.effortValue
            mode = initial.modeValue
            workspace = initial.canonicalWorkspace ?: "~"
            initialized = true
            // what the open conversations already told about their agents' models
            shell.model.state.value.sessions.forEach { s -> shell.model.existingStore(s.id)?.let(catalog::learn) }
        }
    }

    fun persist() {
        catalog?.recordLaunch(ModelCatalog.LaunchSelection(agent, modelValue, modelName, effort, mode, workspace))
    }

    fun pickWorkspace(canonical: String) {
        workspace = canonical
        persist()
        runCatching { focus.requestFocus() }
    }

    /** The bridge's folder browser for Browse Host…, over the detail column. */
    @Composable
    fun BrowserOverlay() {
        val shell = LocalDesktopShell.current
        val state by shell.model.state.collectAsState()
        val mapper = WorkspaceMapper(state)
        DesktopFolderBrowserSheet(
            visible = browsing,
            initialPath = (mapper.resolve(workspace, agent) as? WorkspaceResolution.Mapped)?.agentPath,
            agent = agent,
            onPick = { picked -> pickWorkspace(mapper.canonicalize(picked, agent).canonicalPath) },
            onDismiss = { browsing = false },
        )
    }
}

/** Starts the conversation: a session in the mapped folder, the picked model / effort / mode, the files, then the prompt. */
private suspend fun AppModel.launchFromHome(s: WelcomeComposerState, cwd: String, catalog: ModelCatalog, onStarted: (String) -> Unit) {
    val text = s.draft.trim()
    val files = s.files
    val modelVal = s.modelValue
    val effortVal = s.effort
    val modeVal = s.mode
    s.persist()
    s.launching = true
    s.launchError = null
    try {
        val sid = newSession(cwd, s.agent)
        val st = store(sid)
        catalog.learn(st)
        st.modelOption?.let { opt -> if (modelVal.isNotEmpty() && opt.choices.any { it.value == modelVal } && (opt.current as? JsonPrimitive)?.content != modelVal) setConfig(st, opt, JsonPrimitive(modelVal)) }
        st.effortOption?.let { opt -> if (!effortVal.isNullOrEmpty() && opt.choices.any { it.value == effortVal } && (opt.current as? JsonPrimitive)?.content != effortVal) setConfig(st, opt, JsonPrimitive(effortVal)) }
        if (!modeVal.isNullOrEmpty()) choose(modeVal, st)
        send(st, text, files = files)
        s.draft = ""
        // one that was still being read has not gone with it
        s.unsent.files = s.unsent.files.filter { a -> files.none { it.id == a.id } }
        onStarted(sid)
    } catch (e: Exception) {
        s.launchError = desktopErrorText(e)
    } finally {
        s.launching = false
    }
}

@Composable
internal fun HomeComposerCard(s: WelcomeComposerState, compact: Boolean) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val nav = shell.navigation
    val state by model.state.collectAsState()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val catalog = remember(shell.prefs) { modelCatalog(shell.prefs) }
    val mapper = WorkspaceMapper(state)
    val aura = c.agentTint(s.agent)
    val resolution = mapper.resolve(s.workspace, s.agent)
    val ws = mapper.canonicalize(s.workspace)
    val unmounted = resolution as? WorkspaceResolution.UnmountedInCC
    val ready = state.isReady(s.agent)
    val canSend = !s.launching && ready && unmounted == null && (s.draft.isNotBlank() || s.files.isNotEmpty())
    var focused by remember { mutableStateOf(false) }
    var showAttach by remember { mutableStateOf(false) }
    var showModels by remember { mutableStateOf(false) }
    var showWorkspaces by remember { mutableStateOf(false) }
    var showModes by remember { mutableStateOf(false) }
    val conciseModel = if (s.modelName.isNotEmpty()) shortModel(s.modelName) else state.agentLabel(s.agent)
    val chooseTitle = stringResource(Res.string.welcome_attach_files)
    val env = LocalWelcomeEnvironment.current

    fun send() {
        if (!canSend) return
        shell.voice.stopIfRecording(HOME_VOICE_OWNER, skipFinalDecode = true)
        val cwd = (resolution as? WorkspaceResolution.Mapped)?.agentPath ?: return
        scope.launch { model.launchFromHome(s, cwd, catalog) { nav.select(it) } }
    }
    // not the page's scope: what is still being read when it is left belongs to the message all the same
    fun chooseFiles() = shell.scope.launch {
        val picked = withContext(Dispatchers.IO) {
            env.pickFiles(chooseTitle).map { f -> runCatching { PendingFile(f.name, f.readBytes()) } }
        }
        shell.unsent.attach(HOME_MESSAGE, emptyList(), picked.mapNotNull { it.getOrNull() }.map { DeskAttachment.Upload(it) })
        picked.forEach { r -> r.onFailure { e -> s.launchError = desktopErrorText(e as? Exception ?: RuntimeException(e)) } }
    }
    LaunchedEffect(Unit) { runCatching { s.focus.requestFocus() } }
    // Ctrl+Shift+M dictates here while no conversation is selected (ios MacWelcomeView onChange(voiceToggleTick))
    val voiceSnap by shell.voice.state.collectAsState()
    val voiceActive = voiceSnap.isRecording(HOME_VOICE_OWNER)
    val voiceTick = nav.voiceToggleTick
    val seenTick = remember { intArrayOf(voiceTick) }
    LaunchedEffect(voiceTick) {
        if (voiceTick == seenTick[0]) return@LaunchedEffect
        seenTick[0] = voiceTick
        if (nav.selection != null || !model.state.value.isConfigured) return@LaunchedEffect
        runCatching { s.focus.requestFocus() }
        shell.voice.toggle(model, HOME_VOICE_OWNER, s.draft, s.unsent::dictate)
    }
    DisposableEffect(Unit) { onDispose { shell.voice.stopIfRecording(HOME_VOICE_OWNER) } }

    val shape = RoundedCornerShape(DeskRadius.composer)
    Column(
        Modifier.fillMaxWidth()
            .deskShadow(shape, if (focused) aura.copy(alpha = 0.12f) else Color.Black.copy(alpha = 0.06f), if (focused) 18.dp else 12.dp)
            .background(c.bgRaised, shape)
            .border(if (focused) 1.4.dp else 1.dp, if (focused) aura.copy(alpha = 0.55f) else c.hairline, shape),
    ) {
        // banners: the launch error, the agent down, the folder outside Claude Code's container, the files
        if (s.launchError != null || !ready || unmounted != null || s.files.isNotEmpty()) {
            Column(Modifier.padding(start = 12.dp, end = 12.dp, top = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                s.launchError?.let { err ->
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Icon(LeashIcons.warning, null, Modifier.size(13.dp), tint = c.danger)
                        Text(err, style = DeskType.of(12f), color = c.textPrimary, modifier = Modifier.weight(1f))
                        val close = stringResource(Res.string.shell_close)
                        Icon(LeashIcons.close, close, Modifier.size(12.dp).pressable(onClickLabel = close) { s.launchError = null }, tint = c.textSecondary)
                    }
                }
                if (!ready) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Icon(LeashIcons.agentExited, null, Modifier.size(13.dp), tint = c.attention)
                        Text(stringResource(Res.string.welcome_agent_not_ready, state.agentLabel(s.agent)), style = DeskType.of(12f, FontWeight.Medium), color = c.attention, modifier = Modifier.weight(1f))
                        if (state.isConnected) LeashButton(stringResource(Res.string.welcome_restart), { model.restartAgent(s.agent) }, style = ButtonStyle.Tinted, size = ButtonSize.Small)
                    }
                }
                unmounted?.let { u ->
                    Row(
                        Modifier.fillMaxWidth().background(c.attention.copy(alpha = 0.10f), RoundedCornerShape(9.dp)).padding(horizontal = 10.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(LeashIcons.warning, null, Modifier.size(12.dp), tint = c.attention)
                        Text(stringResource(Res.string.welcome_cc_unmounted, u.display), style = DeskType.of(11.5f), color = c.textPrimary, modifier = Modifier.weight(1f))
                        LeashButton(stringResource(Res.string.welcome_switch_workspace), { s.pickWorkspace("~/workspace") }, style = ButtonStyle.Tinted, size = ButtonSize.Small)
                    }
                }
                if (s.files.isNotEmpty()) ComposerAttachments(emptyList(), s.files, s.launching, onRemoveImage = {}, onRemoveFile = { f -> s.unsent.files = s.unsent.files.filter { it.id != f.id } })
            }
        }

        // the prompt: Enter sends, Shift+Enter breaks the line; while dictating the voice surface is drawn in its place
        Box {
            BasicTextField(
                value = s.draft,
                onValueChange = { s.draft = it },
                enabled = !s.launching,
                textStyle = DeskType.of(15f).copy(color = c.textPrimary, lineHeight = DeskType.of(15f).fontSize * 1.4f),
                cursorBrush = SolidColor(aura),
                modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp, max = 220.dp).alpha(if (voiceActive) 0f else 1f)
                    .focusRequester(s.focus).onFocusChanged { focused = it.isFocused }
                    .onPreviewKeyEvent { e ->
                        if (e.type == KeyEventType.KeyDown && (e.key == Key.Enter || e.key == Key.NumPadEnter) && !e.isShiftPressed) { send(); true } else false
                    }
                    .padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 10.dp),
                decorationBox = { inner ->
                    Box {
                        if (s.draft.isEmpty()) Text(stringResource(Res.string.welcome_placeholder, conciseModel), style = DeskType.of(15f), color = c.textTertiary, maxLines = 2)
                        inner()
                    }
                },
            )
            if (voiceActive) VoiceInPlaceField(
                voiceSnap, HOME_VOICE_OWNER, onStop = shell.voice::stop,
                textStyle = DeskType.of(15f).copy(lineHeight = DeskType.of(15f).fontSize * 1.4f), tint = aura,
                statusStyle = DeskType.of(12f, FontWeight.Medium),
                onTapToEdit = { runCatching { s.focus.requestFocus() } },
                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 10.dp),
            )
        }

        // the control bar
        Row(Modifier.fillMaxWidth().padding(start = 9.dp, end = 9.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Box {
                val attach = stringResource(Res.string.welcome_attach_help)
                DeskTooltip(attach) {
                    Box(
                        Modifier.size(28.dp).pressable(!s.launching, PressScale.Compact, onClickLabel = attach) { showAttach = true }.deskHover(cornerRadius = 7.dp),
                        contentAlignment = Alignment.Center,
                    ) { Icon(LeashIcons.plus, attach, Modifier.size(15.dp), tint = c.textSecondary) }
                }
                LeashMenu(showAttach, { showAttach = false }) {
                    LeashMenuItem(chooseTitle, { showAttach = false; chooseFiles() }, icon = LeashIcons.folder)
                    if (state.agents.count { it.isReady } >= 2) {
                        LeashMenuDivider()
                        LeashMenuItem(stringResource(Res.string.welcome_attach_race), {
                            showAttach = false
                            nav.parallelRacePrompt = s.draft
                            nav.parallelRaceWorkspace = s.workspace
                            nav.showParallelRace = true
                        }, icon = LeashIcons.raceFlag)
                    }
                }
            }

            // the aggregated model and effort picker
            Box {
                Row(
                    Modifier.height(28.dp).pressable(scale = PressScale.Compact, onClickLabel = conciseModel) { showModels = true }
                        .background(aura.copy(alpha = 0.09f), RoundedCornerShape(7.dp)).deskHover(cornerRadius = 7.dp).padding(horizontal = 8.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    ProviderIcon(providerOf(s.agent, s.modelValue.ifEmpty { null }), 14.dp)
                    Text(conciseModel, style = DeskType.of(12f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
                    val eff = s.effort
                    if (!compact && !eff.isNullOrEmpty()) {
                        Text("·", style = DeskType.of(12f), color = c.textTertiary)
                        Text(effortName(eff, eff), style = DeskType.of(11.5f), color = c.textSecondary, maxLines = 1)
                    }
                    Icon(LeashIcons.chevronDown, null, Modifier.size(11.dp), tint = c.textTertiary)
                }
                AnchoredPopover(showModels, { showModels = false }) {
                    ModelPopoverContent(
                        catalog, s.agent, s.modelValue, s.effort,
                        onEffort = { s.effort = it; s.persist() },
                        onPickModel = { agentId, choice ->
                            if (agentId != s.agent) { s.agent = agentId; s.mode = null }
                            s.modelValue = choice.value
                            s.modelName = choice.name
                            s.effort = catalog.effortAfterPicking(agentId, s.effort)
                            s.persist()
                            showModels = false
                        },
                    )
                }
            }

            // the workspace picker, with the Claude Code container mapping
            Box {
                Row(
                    Modifier.height(28.dp).pressable(scale = PressScale.Compact, onClickLabel = ws.canonicalPath) { showWorkspaces = true }.deskHover(cornerRadius = 7.dp).padding(horizontal = 8.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Icon(if (ws.isGeneral) LeashIcons.general else LeashIcons.folder, null, Modifier.size(12.dp), tint = if (unmounted != null) c.attention else c.accent)
                    Text(workspaceTitle(ws), style = DeskType.of(12f, FontWeight.Medium), color = if (unmounted != null) c.attention else c.textPrimary, maxLines = 1)
                    val container = (resolution as? WorkspaceResolution.Mapped)?.containerDisplay
                    if (container != null && !compact) {
                        val claude = c.agentTint("claude")
                        DeskTooltip(stringResource(Res.string.welcome_cc_mapped_help, container)) {
                            Text("CC", style = DeskType.of(9.5f, FontWeight.Bold, mono = true), color = claude, modifier = Modifier.background(claude.copy(alpha = 0.14f), CircleShape).padding(horizontal = 4.5.dp, vertical = 1.dp))
                        }
                    }
                    Icon(LeashIcons.chevronDown, null, Modifier.size(11.dp), tint = c.textTertiary)
                }
                AnchoredPopover(showWorkspaces, { showWorkspaces = false }) {
                    WorkspacePopoverContent(
                        mapper, s.agent, s.workspace, browseEnabled = ready,
                        onPick = { s.pickWorkspace(it); showWorkspaces = false },
                        onBrowseRemote = { showWorkspaces = false; s.browsing = true },
                    )
                }
            }

            // the permission mode
            val modes = catalog.modes(s.agent, state.hasTurbo(s.agent))
            if (modes.isNotEmpty()) {
                val current = s.mode ?: modes.first().value
                val approveAll = AppModel.approvesAll(current)
                val label = modeName(current, s.agent, modes.firstOrNull { it.value == current }?.name ?: stringResource(Res.string.welcome_mode_fallback))
                val tint = when { approveAll -> c.turbo; current == "plan" -> c.running; else -> c.textSecondary }
                Box {
                    DeskTooltip(stringResource(Res.string.welcome_mode_help, label)) {
                        Row(
                            Modifier.height(28.dp).pressable(scale = PressScale.Compact, onClickLabel = label) { showModes = true }
                                .background(if (approveAll) c.turbo.copy(alpha = 0.12f) else Color.Transparent, RoundedCornerShape(7.dp))
                                .deskHover(cornerRadius = 7.dp).padding(horizontal = 7.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Icon(modeIcon(current), null, Modifier.size(12.dp), tint = tint)
                            if (!compact) Text(label, style = DeskType.of(11.5f, FontWeight.Medium), color = tint, maxLines = 1)
                        }
                    }
                    LeashMenu(showModes, { showModes = false }) {
                        modes.forEach { m ->
                            LeashMenuItem(modeName(m.value, s.agent, m.name), { s.mode = m.value; s.persist(); showModes = false }, icon = modeIcon(m.value), checkable = true, checked = m.value == current)
                        }
                    }
                }
            }

            Spacer(Modifier.weight(1f))

            DesktopVoiceButton(HOME_VOICE_OWNER, { s.draft }, s.unsent::dictate, enabled = !s.launching, onFocus = { runCatching { s.focus.requestFocus() } })

            val sendHelp = stringResource(Res.string.welcome_send_help)
            DeskTooltip(sendHelp) {
                Box(
                    Modifier.size(30.dp).pressable(canSend, PressScale.Compact, onClickLabel = sendHelp, onClick = ::send)
                        .background(if (canSend || s.launching) aura else c.bgSunken, RoundedCornerShape(8.dp)),
                    contentAlignment = Alignment.Center,
                ) {
                    if (s.launching) Spinner(Modifier, 14.dp, Color.White)
                    else Icon(LeashIcons.send, sendHelp, Modifier.size(14.dp), tint = if (canSend) Color.White else c.textTertiary)
                }
            }
        }
    }
}

/** The home composer's dictation owner (ios MacWelcomeView.voiceOwnerID). */
private const val HOME_VOICE_OWNER = HOME_MESSAGE

/** One-click starters (ios quickStarterRow): each fills the draft. */
@Composable
internal fun QuickStarterRow(s: WelcomeComposerState) {
    val c = Leash.colors
    val aura = c.agentTint(s.agent)
    val starters = listOf(
        Triple(LeashIcons.folder, stringResource(Res.string.welcome_starter_map), stringResource(Res.string.welcome_starter_map_prompt)),
        Triple(LeashIcons.diff, stringResource(Res.string.welcome_starter_review), stringResource(Res.string.welcome_starter_review_prompt)),
        Triple(LeashIcons.scan, stringResource(Res.string.welcome_starter_bugs), stringResource(Res.string.welcome_starter_bugs_prompt)),
        Triple(LeashIcons.sparkles, stringResource(Res.string.welcome_starter_ideas), stringResource(Res.string.welcome_starter_ideas_prompt)),
    )
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally)) {
        starters.forEach { (icon, label, prompt) ->
            Row(
                Modifier.height(31.dp).pressable(!s.launching, PressScale.Compact, onClickLabel = label) { s.draft = prompt; runCatching { s.focus.requestFocus() } }
                    .background(c.bgRaised.copy(alpha = 0.75f), CircleShape).border(1.dp, c.hairline, CircleShape).padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(icon, null, Modifier.size(12.dp), tint = aura)
                Text(label, style = DeskType.of(12f, FontWeight.Medium), color = c.textPrimary, maxLines = 1)
            }
        }
    }
}
