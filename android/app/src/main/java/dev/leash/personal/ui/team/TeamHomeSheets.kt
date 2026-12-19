package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamPresence
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.GroupCard
import dev.leash.personal.ui.design.components.GroupRow
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.SectionFooter
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.components.TextArea
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import dev.leash.personal.text.res
import dev.leash.personal.text.errorText

private enum class NewThreadSource { New, Existing }

/**
 * Creates a new Team thread (either a brand-new conversation or promoting an existing standalone one).
 * Mirrors `IOSTeamNewThreadSheet`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TeamNewThreadSheet(
    model: AppModel,
    team: TeamController,
    members: List<TeamMember>,
    initialAgent: String? = null,
    onDismiss: () -> Unit,
    onCreated: (String) -> Unit,
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val sample by team.sampleState.collectAsStateWithLifecycle()
    val board = remember(state, sample) { team.board(state, sample) }
    val isSample = team.isSample(state)
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()

    var agent by remember { mutableStateOf("") }
    var source by remember { mutableStateOf(NewThreadSource.New) }
    var existingId by remember { mutableStateOf<String?>(null) }
    var folder by remember { mutableStateOf("") }
    var title by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var browsing by remember { mutableStateOf(false) }

    fun conversationsOf(a: String): List<SessionSummary> =
        state.sessions.filter { it.agent == a && it.thread == null }.take(30)

    fun pickAgent(a: String) {
        agent = a
        folder = state.sessions.firstOrNull { it.agent == a && it.cwd.isNotEmpty() }?.cwd
            ?: members.firstOrNull { it.id == a }?.home.orEmpty()
        existingId = if (source == NewThreadSource.Existing) conversationsOf(a).firstOrNull { it.lockedBy == null }?.id else null
        error = null
    }

    LaunchedEffect(Unit) {
        if (agent.isEmpty()) {
            pickAgent(initialAgent ?: members.firstOrNull()?.id.orEmpty())
        }
    }

    val agentName = members.firstOrNull { it.id == agent }?.name ?: agent
    val convs = remember(state.sessions, agent) { conversationsOf(agent) }
    val picked = remember(convs, existingId) { convs.firstOrNull { it.id == existingId && it.lockedBy == null } }
    val offline = agent.isNotEmpty() && if (isSample) board.presence(agent) == TeamPresence.Offline else !state.isReady(agent)
    val ready = agent.isNotEmpty() && !busy && !offline && when (source) {
        NewThreadSource.New -> text.isNotBlank()
        NewThreadSource.Existing -> picked != null
    }
    val titlePlaceholder = when (source) {
        NewThreadSource.New -> text.trim().lineSequence().firstOrNull()?.take(60)?.ifEmpty { null } ?: TeamStrings.optional
        NewThreadSource.Existing -> picked?.displayTitle ?: TeamStrings.optional
    }

    fun start() {
        if (!ready) return
        val isNew = source == NewThreadSource.New
        val sid = if (isNew) null else picked?.id
        busy = true
        error = null
        scope.launch {
            try {
                val tid = team.start(
                    agent = agent,
                    folder = if (isNew) folder.trim() else null,
                    title = title,
                    text = if (isNew) text else "",
                    sessionId = sid,
                )
                haptics.touch(Haptic.Medium)
                if (tid != null) onCreated(tid) else onDismiss()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = words.errorText(e)
                haptics.touch(Haptic.Error)
            } finally {
                busy = false
            }
        }
    }

    LeashSheet(
        onDismiss = onDismiss,
        title = TeamStrings.newThread,
        doneLabel = TeamStrings.cancel,
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            SegmentedControl(
                options = listOf(TeamStrings.startFromNew, TeamStrings.startFromExisting(convs.size)),
                selected = if (source == NewThreadSource.New) 0 else 1,
                onSelect = { idx ->
                    source = if (idx == 0) NewThreadSource.New else NewThreadSource.Existing
                    error = null
                    if (source == NewThreadSource.Existing && picked == null) {
                        existingId = convs.firstOrNull { it.lockedBy == null }?.id
                    }
                },
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            )

            SectionHeader(TeamStrings.agent)
            TeamAgentPods(
                members = members,
                board = board,
                team = team,
                state = state,
                selected = agent,
                onSelect = ::pickAgent,
            )
            if (offline) {
                Row(Modifier.padding(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(LeashIcons.agentExited, null, Modifier.size(15.dp), tint = c.attention)
                    Text(TeamStrings.agentOffline(agentName), style = Leash.type.footnote, color = c.attention)
                }
            }

            if (source == NewThreadSource.New) {
                SectionHeader(TeamStrings.message)
                GroupCard {
                    TextArea(
                        value = text,
                        onValueChange = { text = it },
                        placeholder = TeamStrings.whatShouldItWorkOn,
                        maxLines = 8,
                        modifier = Modifier.padding(12.dp),
                    )
                }
                SectionHeader(TeamStrings.folder)
                GroupCard {
                    TeamFolderField(
                        state = state,
                        isSample = isSample,
                        agent = agent,
                        folder = folder,
                        onFolderChange = { folder = it },
                        onBrowse = { browsing = true },
                        modifier = Modifier.padding(12.dp),
                    )
                }
            } else {
                SectionHeader(TeamStrings.conversation)
                if (convs.isEmpty()) {
                    EmptyState(
                        icon = LeashIcons.sideQuestion,
                        title = TeamStrings.noStandaloneConvs,
                        message = TeamStrings.noStandaloneConvsDesc(agentName),
                    )
                } else {
                    GroupCard {
                        convs.forEachIndexed { idx, s ->
                            val locked = s.lockedBy != null
                            val selected = s.id == existingId && !locked
                            GroupRow(
                                last = idx == convs.lastIndex,
                                onClick = if (!locked) ({ existingId = s.id; haptics.touch(Haptic.Selection) }) else null,
                            ) {
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Text(s.displayTitle ?: s.shortId, style = Leash.type.body, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                                        if (s.running) Box(Modifier.size(6.dp).clip(CircleShape).background(c.running))
                                        Text(state.shortPath(s.cwd, s.agent), style = Leash.type.caption, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.StartEllipsis, modifier = Modifier.weight(1f, fill = false))
                                        s.updatedAtMs?.let { ts ->
                                            Text("· ${TeamScheduleText.relativeTime(ts)}", style = Leash.type.caption, color = c.textSecondary, maxLines = 1)
                                        }
                                    }
                                }
                                when {
                                    locked -> Icon(LeashIcons.locked, null, Modifier.size(16.dp), tint = c.textTertiary)
                                    selected -> Icon(LeashIcons.check, null, Modifier.size(18.dp), tint = c.accent)
                                }
                            }
                        }
                    }
                }
            }

            SectionHeader(TeamStrings.title)
            GroupCard {
                TextArea(
                    value = title,
                    onValueChange = { title = it },
                    placeholder = titlePlaceholder,
                    singleLine = true,
                    modifier = Modifier.padding(12.dp),
                )
            }

            error?.let { err -> GroupCard { TeamFormError(err, Modifier.padding(14.dp)) } }

            Spacer(Modifier.height(6.dp))
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                LeashButton(TeamStrings.cancel, onDismiss, Modifier.weight(1f), style = ButtonStyle.Tinted)
                if (busy) {
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { Spinner(size = 20.dp, color = c.accent) }
                } else {
                    LeashButton(if (source == NewThreadSource.New) TeamStrings.start else TeamStrings.addAction, ::start, Modifier.weight(1f), enabled = ready)
                }
            }
        }
    }

    if (browsing && agent.isNotEmpty()) {
        TeamFolderBrowserSheet(model = model, agent = agent, onPick = { folder = it; browsing = false }, onDismiss = { browsing = false })
    }
}

/** Remote computer folder prompt (used when approving a hand-over to a remote agent for the first time). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TeamRemoteFolderSheet(
    model: AppModel,
    team: TeamController,
    member: TeamMember,
    confirmTitle: String = TeamStrings.approve,
    onDismiss: () -> Unit,
    onConfirm: suspend (String) -> Unit,
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()
    var folder by remember(member.id) { mutableStateOf(member.home.orEmpty()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var browsing by remember { mutableStateOf(false) }

    fun submit() {
        val f = folder.trim()
        if (busy || f.isEmpty()) return
        busy = true
        error = null
        scope.launch {
            try {
                onConfirm(f)
                haptics.touch(Haptic.Success)
                onDismiss()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = words.errorText(e)
                haptics.touch(Haptic.Error)
            } finally {
                busy = false
            }
        }
    }

    LeashSheet(
        onDismiss = onDismiss,
        title = member.name,
        doneLabel = TeamStrings.cancel,
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SectionHeader(TeamStrings.folderOnComputer(member.name))
            GroupCard {
                TeamFolderField(
                    state = state,
                    isSample = team.isSample(state),
                    agent = member.id,
                    folder = folder,
                    onFolderChange = { folder = it },
                    placeholder = TeamStrings.folderOnComputer(member.name),
                    onBrowse = { browsing = true },
                    modifier = Modifier.padding(12.dp),
                )
            }
            SectionFooter(TeamStrings.remoteFolderHint(member.name))
            error?.let { GroupCard { TeamFormError(it, Modifier.padding(14.dp)) } }
            Spacer(Modifier.height(6.dp))
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                LeashButton(TeamStrings.cancel, onDismiss, Modifier.weight(1f), style = ButtonStyle.Tinted)
                if (busy) {
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { Spinner(size = 20.dp, color = Leash.colors.accent) }
                } else {
                    LeashButton(confirmTitle, ::submit, Modifier.weight(1f), enabled = folder.isNotBlank())
                }
            }
        }
    }

    if (browsing) {
        TeamFolderBrowserSheet(model = model, agent = member.id, onPick = { folder = it; browsing = false }, onDismiss = { browsing = false })
    }
}

/** Per-agent standing instructions editor (sent with every start and hand-over). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TeamStandingSheet(
    team: TeamController,
    members: List<TeamMember>,
    standing: Map<String, String>,
    onDismiss: () -> Unit,
) {
    val words = res()
    val limit = 4000
    val drafts = remember(members, standing) {
        mutableStateMapOf<String, String>().apply {
            for (m in members) put(m.id, standing[m.id].orEmpty())
        }
    }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()

    val changes = members.mapNotNull { m ->
        val d = drafts[m.id].orEmpty().trim()
        val orig = standing[m.id].orEmpty().trim()
        if (d != orig) m.id to d else null
    }.toMap()
    val tooLong = members.any { drafts[it.id].orEmpty().trim().length > limit }

    fun save() {
        if (busy || changes.isEmpty() || tooLong) return
        busy = true
        error = null
        scope.launch {
            try {
                team.setStanding(changes)
                haptics.touch(Haptic.Success)
                onDismiss()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = words.errorText(e)
                haptics.touch(Haptic.Error)
            } finally {
                busy = false
            }
        }
    }

    LeashSheet(
        onDismiss = onDismiss,
        title = TeamStrings.standingInstructions,
        doneLabel = TeamStrings.cancel,
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier.fillMaxWidth().navigationBarsPadding().verticalScroll(rememberScrollState()).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for (m in members) {
                SectionHeader(m.name, leading = { AgentIcon(m.id, size = 16.dp) })
                GroupCard {
                    Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        TextArea(
                            value = drafts[m.id].orEmpty(),
                            onValueChange = { drafts[m.id] = it },
                            placeholder = TeamStrings.standingPlaceholder,
                            maxLines = 8,
                        )
                        if (drafts[m.id].orEmpty().trim().length > limit) {
                            TeamFormError(TeamStrings.keepUnderLimit(limit))
                        }
                    }
                }
            }
            SectionFooter(TeamStrings.standingFooter)
            error?.let { GroupCard { TeamFormError(it, Modifier.padding(14.dp)) } }
            Spacer(Modifier.height(6.dp))
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                LeashButton(TeamStrings.cancel, onDismiss, Modifier.weight(1f), style = ButtonStyle.Tinted)
                if (busy) {
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { Spinner(size = 20.dp, color = Leash.colors.accent) }
                } else {
                    LeashButton(TeamStrings.save, ::save, Modifier.weight(1f), enabled = changes.isNotEmpty() && !tooLong)
                }
            }
        }
    }
}

/** Local device role note editor for a team member. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TeamRoleSheet(
    team: TeamController,
    state: AppState,
    member: TeamMember,
    onDismiss: () -> Unit,
) {
    val haptics = rememberHaptics()
    var text by remember(member.id) { mutableStateOf(state.teamCustomRoles[member.id].orEmpty()) }
    fun save() {
        team.setRole(text, member.id)
        haptics.touch(Haptic.Selection)
        onDismiss()
    }
    LeashSheet(
        onDismiss = onDismiss,
        title = TeamStrings.editRole,
        doneLabel = TeamStrings.cancel,
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SectionHeader(member.name, leading = { AgentIcon(member.id, size = 16.dp) })
            GroupCard {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextArea(value = text, onValueChange = { text = it }, placeholder = TeamStrings.rolePlaceholder, singleLine = true)
                    if (text.isNotEmpty()) {
                        LeashButton(TeamStrings.clear, { text = "" }, style = ButtonStyle.Destructive, modifier = Modifier.fillMaxWidth())
                    }
                }
            }
            SectionFooter(TeamStrings.roleFooter)
            Spacer(Modifier.height(6.dp))
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                LeashButton(TeamStrings.cancel, onDismiss, Modifier.weight(1f), style = ButtonStyle.Tinted)
                LeashButton(TeamStrings.save, ::save, Modifier.weight(1f))
            }
        }
    }
}
