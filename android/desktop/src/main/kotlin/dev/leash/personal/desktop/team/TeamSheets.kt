package dev.leash.personal.desktop.team

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddComment
import androidx.compose.material.icons.outlined.Forum
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.TextFields
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.RadioButtonUnchecked
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.folderShown
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamPresence
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.team_desk_add_to_board
import dev.leash.personal.desktop.res.team_desk_enter_hint
import dev.leash.personal.desktop.res.team_desk_existing_conv
import dev.leash.personal.desktop.res.team_desk_existing_sub
import dev.leash.personal.desktop.res.team_desk_locked_help
import dev.leash.personal.desktop.res.team_desk_new_sub
import dev.leash.personal.desktop.res.team_desk_no_standalone
import dev.leash.personal.desktop.res.team_desk_runs_elsewhere
import dev.leash.personal.desktop.res.team_desk_standing_footer_more
import dev.leash.personal.desktop.res.team_desk_standing_for
import dev.leash.personal.desktop.res.team_desk_start_thread
import dev.leash.personal.desktop.sidebar.relativeAgeText
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.SheetSectionLabel
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.sheetSunken
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.team.TEAM_STANDING_LIMIT
import dev.leash.personal.ui.team.TeamNewThreadSource
import dev.leash.personal.ui.team.TeamPresenceStyle
import dev.leash.personal.ui.team.TeamStrings
import dev.leash.personal.ui.team.teamDefaultFolder
import dev.leash.personal.ui.team.teamFirstPickable
import dev.leash.personal.ui.team.teamNewThreadReady
import dev.leash.personal.ui.team.teamNewThreadTitleHint
import dev.leash.personal.ui.team.teamPickedConversation
import dev.leash.personal.ui.team.teamStandaloneConversations
import dev.leash.personal.ui.team.teamStandingChanges
import dev.leash.personal.ui.team.teamStandingTooLong
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/** Your standing instructions per agent (ios TeamStandingSheet): sent as your words when a thread starts and with every hand-over. */
@Composable
internal fun TeamStandingSheet(visible: Boolean, members: List<TeamMember>, standing: Map<String, String>, onDismiss: () -> Unit) {
    DesktopSheet(visible, onDismiss, maxWidth = 560.dp) {
        val shell = LocalDesktopShell.current
        val c = Leash.colors
        val errorText = LocalErrorText.current
        val drafts = remember { mutableStateMapOf<String, String>().apply { putAll(standing) } }
        var busy by remember { mutableStateOf(false) }
        var error by remember { mutableStateOf<String?>(null) }
        val changes = teamStandingChanges(members, drafts, standing)
        val tooLong = members.any { teamStandingTooLong(drafts[it.id]) }

        fun save() {
            if (busy || changes.isEmpty() || tooLong) return
            busy = true
            error = null
            shell.scope.launch {
                try {
                    shell.team.setStanding(changes)
                    onDismiss()
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    error = errorText(e)
                } finally {
                    busy = false
                }
            }
        }

        SheetHeader(TeamStrings.standingInstructions, onDismiss)
        Column(
            Modifier.fillMaxWidth().heightIn(max = 520.dp).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            for (m in members) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        AgentIcon(m.id, size = 14.dp)
                        Text(m.name, style = DeskType.of(12.5f, FontWeight.SemiBold), color = c.textSecondary)
                    }
                    TeamField(
                        drafts[m.id].orEmpty(), { drafts[m.id] = it },
                        placeholder = stringResource(Res.string.team_desk_standing_for, m.name),
                        singleLine = false, minLines = 3, maxLines = 10,
                    )
                    if (teamStandingTooLong(drafts[m.id])) TeamErrorLine(TeamStrings.keepUnderLimit(TEAM_STANDING_LIMIT))
                }
            }
            Text(stringResource(Res.string.team_desk_standing_footer_more), style = DeskType.of(12f), color = c.textSecondary)
            error?.let { TeamErrorLine(it) }
        }
        SheetFooter(leading = { if (busy) Spinner(size = 14.dp) }) {
            TeamButton(TeamStrings.cancel, onDismiss, large = true)
            TeamButton(TeamStrings.save, ::save, kind = TeamButtonKind.Prominent, enabled = !busy && changes.isNotEmpty() && !tooLong, large = true)
        }
    }
}

/** Starts a thread: a new conversation of one agent's, or one you already have (ios TeamNewThreadSheet). */
@Composable
internal fun TeamNewThreadSheet(visible: Boolean, members: List<TeamMember>, initialAgent: String?, onDismiss: () -> Unit) {
    DesktopSheet(visible, onDismiss, maxWidth = 564.dp) {
        androidx.compose.runtime.key(initialAgent) { NewThreadForm(members, initialAgent, onDismiss) }
    }
}

@Composable
private fun NewThreadForm(members: List<TeamMember>, initialAgent: String?, onDismiss: () -> Unit) {
    val shell = LocalDesktopShell.current
    val c = Leash.colors
    val team = shell.team
    val errorText = LocalErrorText.current
    val state by shell.model.state.collectAsState()
    val sample by team.sampleState.collectAsState()
    val board = remember(state, sample) { team.board(state, sample) }
    val isSample = team.isSample(state)

    val firstAgent = initialAgent ?: members.firstOrNull()?.id.orEmpty()
    var agent by remember { mutableStateOf(firstAgent) }
    var source by remember { mutableStateOf(TeamNewThreadSource.New) }
    var existing by remember { mutableStateOf<String?>(null) }
    var folder by remember { mutableStateOf(teamDefaultFolder(state.sessions, members, firstAgent)) }
    var title by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val messageFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { messageFocus.requestFocus() } }

    val agentName = members.firstOrNull { it.id == agent }?.name ?: agent
    val conversations = teamStandaloneConversations(state.sessions, agent)
    val picked = teamPickedConversation(conversations, existing)
    val offline = agent.isNotEmpty() && (if (isSample) board.presence(agent) == TeamPresence.Offline else !state.isReady(agent))
    val ready = teamNewThreadReady(agent, busy, offline, source, text, picked)

    fun pick(a: String) {
        agent = a
        folder = teamDefaultFolder(state.sessions, members, a)
        existing = if (source == TeamNewThreadSource.Existing) teamFirstPickable(teamStandaloneConversations(state.sessions, a)) else null
        error = null
    }

    fun show(value: TeamNewThreadSource) {
        source = value
        error = null
        if (value == TeamNewThreadSource.New) runCatching { messageFocus.requestFocus() }
        else if (picked == null) existing = teamFirstPickable(conversations)
    }

    fun start() {
        if (!ready) return
        val isNew = source == TeamNewThreadSource.New
        val sessionId = if (isNew) null else picked?.id
        busy = true
        error = null
        shell.scope.launch {
            try {
                val tid = team.start(agent, folder = if (isNew) folder.trim() else null, title = title, text = if (isNew) text else "", sessionId = sessionId)
                onDismiss()
                if (tid != null) shell.navigation.openThread(tid)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = errorText(e)
            } finally {
                busy = false
            }
        }
    }

    SheetHeader(
        TeamStrings.newThread, onDismiss,
        subtitle = if (source == TeamNewThreadSource.New) stringResource(Res.string.team_desk_new_sub) else stringResource(Res.string.team_desk_existing_sub),
    )
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SheetSectionLabel(TeamStrings.agent)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                for (m in members) {
                    AgentPod(m, board.presence(m.id), team.role(m, state), m.id == agent, Modifier.weight(1f)) { if (m.id != agent) pick(m.id) }
                }
            }
            if (offline) SheetBanner(TeamStrings.agentOffline(agentName), LeashIcons.warning, c.attention)
        }
        SourceSwitcher(source, conversations.size, ::show)
        Box {
            Column(Modifier.alpha(if (source == TeamNewThreadSource.New) 1f else 0f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SheetSectionLabel(TeamStrings.message)
                TeamField(
                    text, { text = it }, TeamStrings.whatShouldItWorkOn,
                    singleLine = false, minLines = 5, maxLines = 5,
                    enabled = source == TeamNewThreadSource.New,
                    style = DeskType.of(14f),
                    focus = messageFocus,
                    onSubmit = ::start,
                )
                FolderRow(folder, { folder = it }, agent, members.firstOrNull { it.id == agent }, state.recentFolders(agent), { state.shortPath(it, agent) }, enabled = source == TeamNewThreadSource.New)
            }
            if (source == TeamNewThreadSource.Existing) {
                Box(Modifier.matchParentSize().sheetSunken()) {
                    if (conversations.isEmpty()) {
                        Column(Modifier.fillMaxSize().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically)) {
                            Icon(Icons.Outlined.Forum, null, Modifier.size(24.dp), tint = c.textTertiary)
                            Text(stringResource(Res.string.team_desk_no_standalone), style = DeskType.of(13f, FontWeight.Medium), color = c.textSecondary)
                            Text(TeamStrings.noStandaloneConvsDesc(agentName), style = DeskType.of(12f), color = c.textTertiary)
                        }
                    } else {
                        LazyColumn(Modifier.fillMaxSize().padding(4.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            items(conversations, key = { it.id }) { s ->
                                ConversationRow(s, state.folderShown(s), s.lockedBy != null, s.id == existing && s.lockedBy == null, onSelect = { existing = s.id })
                            }
                        }
                    }
                }
            }
        }
        val hint = teamNewThreadTitleHint(source, text, picked)
        Row(
            Modifier.fillMaxWidth().height(34.dp).sheetSunken().padding(horizontal = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RowLabel(TeamStrings.title, Icons.Outlined.TextFields)
            TeamField(title, { title = it }, hint?.takeIf { it.isNotEmpty() } ?: TeamStrings.optional, Modifier.weight(1f), bordered = false, onSubmit = ::start)
        }
        error?.let { TeamErrorLine(it) }
    }
    SheetFooter(leading = {
        if (busy) Spinner(size = 14.dp)
        else if (source == TeamNewThreadSource.New) Text(stringResource(Res.string.team_desk_enter_hint), style = DeskType.of(11f), color = c.textTertiary)
    }) {
        TeamButton(TeamStrings.cancel, onDismiss, large = true)
        TeamButton(
            if (source == TeamNewThreadSource.New) stringResource(Res.string.team_desk_start_thread) else stringResource(Res.string.team_desk_add_to_board),
            ::start, kind = TeamButtonKind.Prominent, enabled = ready, large = true,
        )
    }
}

@Composable
private fun RowLabel(text: String, icon: ImageVector) {
    val c = Leash.colors
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(15.dp), tint = c.textSecondary)
        Text(text, style = DeskType.of(13f), color = c.textSecondary, maxLines = 1, modifier = Modifier.width(52.dp))
    }
}

/** The folder of a new conversation, with the agent's recent folders. (Browse waits for the desktop folder browser.) */
@Composable
private fun FolderRow(folder: String, onChange: (String) -> Unit, agent: String, member: TeamMember?, recent: List<String>, short: (String) -> String, enabled: Boolean) {
    var menu by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().height(34.dp).sheetSunken().padding(start = 10.dp, end = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RowLabel(TeamStrings.folder, LeashIcons.folder)
        val name = member?.name ?: agent
        TeamField(folder, onChange, if (member?.isRemote == true) TeamStrings.folderOnComputer(name) else TeamStrings.folder, Modifier.weight(1f), bordered = false, enabled = enabled)
        if (recent.isNotEmpty()) {
            Box {
                ToolbarIconButton(Icons.Outlined.History, TeamStrings.recentFolders, enabled = enabled) { menu = true }
                LeashMenu(menu, onDismiss = { menu = false }) {
                    for (f in recent) LeashMenuItem(short(f), { menu = false; onChange(f) })
                }
            }
        }
    }
}

/** New Conversation / Existing Conversation, with how many of the agent's conversations could come over. */
@Composable
private fun SourceSwitcher(source: TeamNewThreadSource, count: Int, onShow: (TeamNewThreadSource) -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(10.dp)
    Row(Modifier.fillMaxWidth().background(c.bgSunken, shape).border(1.dp, c.hairline, shape).padding(3.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        for ((value, label, icon) in listOf(
            Triple(TeamNewThreadSource.New, TeamStrings.newConversation, Icons.Outlined.AddComment),
            Triple(TeamNewThreadSource.Existing, stringResource(Res.string.team_desk_existing_conv), Icons.Outlined.Forum),
        )) {
            val active = source == value
            val tab = ContinuousShape(8.dp)
            Row(
                Modifier.weight(1f).height(30.dp)
                    .pressable(scale = PressScale.Row) { onShow(value) }
                    .then(if (active) Modifier.background(c.bgRaised, tab).border(1.dp, c.hairline, tab) else Modifier),
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(icon, null, Modifier.size(14.dp), tint = if (active) c.textPrimary else c.textSecondary)
                Text(label, style = DeskType.of(13f, if (active) FontWeight.SemiBold else FontWeight.Normal), color = if (active) c.textPrimary else c.textSecondary, maxLines = 1)
                if (value == TeamNewThreadSource.Existing && count > 0) {
                    Text("$count", style = DeskType.of(10.5f, FontWeight.SemiBold).tabular(), color = c.textSecondary, modifier = Modifier.background(c.hairline, LeashShapes.capsule).padding(horizontal = 5.dp, vertical = 1.dp))
                }
            }
        }
    }
}

/** One agent to give the thread to: icon, name, live state and role (ios TeamNewThreadAgentPod). */
@Composable
private fun AgentPod(m: TeamMember, presence: TeamPresence, role: String, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(DeskRadius.row)
    val tint = TeamPresenceStyle.tint(presence)
    Box(modifier) {
        Row(
            Modifier.fillMaxWidth()
                .pressable(scale = PressScale.Row, onClick = onClick)
                .background(c.bgRaised.copy(alpha = if (selected) 1f else 0.6f), shape)
                .then(if (selected) Modifier.background(c.accent.copy(alpha = 0.08f), shape) else Modifier)
                .border(if (selected) 1.5.dp else 1.dp, if (selected) c.accent.copy(alpha = 0.75f) else c.hairline, shape)
                .deskHover(DeskRadius.row)
                .padding(horizontal = 10.dp, vertical = 9.dp),
            horizontalArrangement = Arrangement.spacedBy(9.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier.size(32.dp).background(c.bgSunken, CircleShape).border(1.dp, if (selected) c.accent.copy(alpha = 0.55f) else c.hairline, CircleShape),
                contentAlignment = Alignment.Center,
            ) { AgentIcon(m.id, size = 17.dp) }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(m.name, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
                    if (m.isRemote) {
                        DeskTooltip(stringResource(Res.string.team_desk_runs_elsewhere, m.name)) {
                            Icon(LeashIcons.server, null, Modifier.size(11.dp), tint = c.textTertiary)
                        }
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(5.5.dp).background(tint, CircleShape))
                    Text(TeamPresenceStyle.label(presence), style = DeskType.of(11f), color = tint, maxLines = 1)
                    if (role.isNotEmpty()) Text("· $role", style = DeskType.of(11f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        if (selected) Icon(Icons.Rounded.CheckCircle, null, Modifier.align(Alignment.TopEnd).padding(6.dp).size(12.dp), tint = c.accent)
    }
}

/** One standalone conversation in Existing Conversation mode (ios TeamNewThreadConversationRow). */
@Composable
private fun ConversationRow(s: SessionSummary, path: String, locked: Boolean, selected: Boolean, onSelect: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(8.dp)
    val title = s.displayTitle ?: path
    DeskTooltip(if (locked) stringResource(Res.string.team_desk_locked_help) else title) {
        Row(
            Modifier.fillMaxWidth()
                .alpha(if (locked) 0.55f else 1f)
                .pressable(enabled = !locked, scale = PressScale.Row, onClick = onSelect)
                .background(if (selected) c.accent.copy(alpha = 0.12f) else Color.Transparent, shape)
                .deskHover(8.dp)
                .padding(horizontal = 8.dp, vertical = 5.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                if (locked) LeashIcons.locked else if (selected) Icons.Rounded.CheckCircle else Icons.Rounded.RadioButtonUnchecked, null, Modifier.size(15.dp),
                tint = if (selected) c.accent else c.textTertiary,
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(title, style = DeskType.of(13f, if (selected) FontWeight.SemiBold else FontWeight.Normal), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(path, style = DeskType.of(11f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.StartEllipsis)
            }
            if (s.running) Box(Modifier.size(5.5.dp).background(c.running, CircleShape))
            s.updatedAtMs?.let { Text(relativeAgeText(it), style = DeskType.of(11f), color = c.textTertiary, maxLines = 1) }
        }
    }
}
