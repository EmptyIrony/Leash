package dev.leash.personal.desktop.team

import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.unit.sp
import dev.leash.personal.desktop.ui.Desk
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.outlined.AddComment
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.team.TEAM_NEEDS_FOLDER_CODE
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.DeskAttachment
import dev.leash.personal.desktop.chat.DesktopChatHost
import dev.leash.personal.desktop.chat.KeepUnsent
import dev.leash.personal.desktop.chat.UnsentMessage
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.team_desk_back_help
import dev.leash.personal.desktop.res.team_desk_chip_live_help
import dev.leash.personal.desktop.res.team_desk_continue_fresh_help
import dev.leash.personal.desktop.res.team_desk_file_too_large
import dev.leash.personal.desktop.res.team_desk_hand_over_help
import dev.leash.personal.desktop.res.team_desk_hand_over_to_name
import dev.leash.personal.desktop.res.team_desk_holds_baton
import dev.leash.personal.desktop.res.team_desk_holds_baton_borrowed
import dev.leash.personal.desktop.res.team_desk_live_help
import dev.leash.personal.desktop.res.team_desk_menu_hand_over_to
import dev.leash.personal.desktop.res.team_desk_menu_hand_over_to_usual
import dev.leash.personal.desktop.res.team_desk_open_standalone_conv
import dev.leash.personal.desktop.res.team_desk_reopen_help
import dev.leash.personal.desktop.res.team_desk_scroll_bottom
import dev.leash.personal.desktop.res.team_desk_timeline_help
import dev.leash.personal.desktop.res.team_desk_who_gets_it
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToolbarItems
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.deskShadow
import dev.leash.personal.desktop.welcome.LocalWelcomeEnvironment
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.shimmer
import dev.leash.personal.ui.markdown.LocalReturnFocus
import dev.leash.personal.ui.markdown.SelectableRow
import dev.leash.personal.ui.markdown.TranscriptRows
import dev.leash.personal.ui.markdown.rememberTranscriptSelection
import dev.leash.personal.ui.team.FollowLiveSession
import dev.leash.personal.ui.team.TeamApprovalCard
import dev.leash.personal.ui.team.TeamPromptCard
import dev.leash.personal.ui.team.TeamStrings
import dev.leash.personal.ui.team.TeamThreadStatus
import dev.leash.personal.ui.team.TeamTimelineEntry
import dev.leash.personal.ui.team.TeamTimelineRow
import dev.leash.personal.ui.team.TeamWorkingCard
import dev.leash.personal.ui.team.TeamWritingRow
import dev.leash.personal.ui.team.messageBlocks
import dev.leash.personal.ui.team.rememberLiveStepLine
import dev.leash.personal.ui.team.teamComposerCanSubmit
import dev.leash.personal.ui.team.teamComposerEnabled
import dev.leash.personal.ui.team.teamComposerHandsOver
import dev.leash.personal.ui.team.teamComposerTarget
import dev.leash.personal.ui.team.teamIsWriting
import dev.leash.personal.ui.team.teamLiveAgent
import dev.leash.personal.ui.team.teamThreadStatus
import dev.leash.personal.ui.team.teamTimelineRows
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement
import org.jetbrains.compose.resources.stringResource

/** The composer and the hand-over it sets up (ios TeamThreadView's @State), kept apart so typing never recomposes the timeline. */
private class TeamThreadComposer(val unsent: UnsentMessage) {
    var draft: String
        get() = unsent.draft.text
        set(value) = unsent.setText(value)
    var handOverTarget by mutableStateOf<String?>(null)
    var handOverFolder by mutableStateOf("")
    var handOverNeedsFolder by mutableStateOf(false)
    var handOverBusy by mutableStateOf(false)
    var handOverError by mutableStateOf<String?>(null)
    val files: List<PendingFile> get() = unsent.files.mapNotNull { (it as? DeskAttachment.Upload)?.file }
    val uploading: Boolean get() = unsent.sending && unsent.files.isNotEmpty()
    var composerError by mutableStateOf<String?>(null)
    /** Files already stored on an agent's computer ("agent|file id"): a hand-over retried after the folder question doesn't upload them again. */
    val uploaded = mutableMapOf<String, JsonElement>()
    val focus = FocusRequester()

    fun beginHandOver(to: String, t: TeamThread, b: TeamBoard) {
        handOverTarget = to
        handOverNeedsFolder = false
        handOverError = null
        handOverFolder = b.member(to)?.home.orEmpty()
        val ask = t.ask
        if (draft.isEmpty() && !ask.isNullOrEmpty()) draft = ask
        runCatching { focus.requestFocus() }
    }

    fun switchTarget(m: TeamMember) {
        handOverTarget = m.id
        handOverNeedsFolder = false
        handOverFolder = m.home.orEmpty()
        handOverError = null
    }

    fun cancelHandOver() {
        handOverTarget = null
        handOverNeedsFolder = false
        handOverError = null
    }
}

/**
 * One Team thread in the workspace (ios LeashMac TeamThreadView): the baton bar (relay order, who holds it, Hand Over, Return
 * to, Live), the merged timeline or a participant's live conversation in place, and the dock (approval and prompt cards, the
 * hand-over being set up, the composer). The toolbar has Stop Hand-Over, Continue in New Conversation and Mark as Done / Reopen.
 */
@Composable
internal fun TeamThreadView(threadId: String) {
    val shell = LocalDesktopShell.current
    val team = shell.team
    val state by shell.model.state.collectAsState()
    val sample by team.sampleState.collectAsState()
    val board = remember(state, sample) { team.board(state, sample) }
    val ui = shell.teamUi
    val errorText = LocalErrorText.current
    val t = board.thread(threadId)
    if (t == null) {
        DesktopToolbarItems(TeamStrings.threadNotFound, null) {}
        Column(Modifier.fillMaxSize()) {
            BackRow(shell)
            EmptyState(icon = LeashIcons.question, title = TeamStrings.threadNotFound, message = TeamStrings.threadNotFoundDesc, modifier = Modifier.padding(top = 80.dp))
        }
        return
    }
    val composer = remember(threadId) { TeamThreadComposer(shell.unsent.of(DesktopNavigation.threadTag(threadId))) }
    KeepUnsent(composer.unsent)
    /** The participant whose live conversation shows in place of the timeline (null: the timeline). */
    var watching by remember(threadId) { mutableStateOf<String?>(null) }
    // the baton moved while watching the old holder: follow it
    LaunchedEffect(t.holder) {
        val w = watching ?: return@LaunchedEffect
        val h = t.holder
        if (w != h && h != null && t.sessions[h] != null) watching = h
    }
    val watchedSid = watching?.let { t.sessions[it] }

    ThreadToolbar(shell, t, board, ui, errorText)
    Column(
        Modifier.fillMaxSize().onPreviewKeyEvent { e ->
            if (e.type == KeyEventType.KeyDown && e.key == Key.Escape && composer.handOverTarget != null) {
                composer.cancelHandOver(); true
            } else false
        },
    ) {
        BatonBar(shell, t, board, composer, watching, onWatch = { watching = it })
        if (watching != null && watchedSid != null) {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                androidx.compose.runtime.key(watchedSid) { DesktopChatHost(watchedSid) { shell.navigation.select(it) } }
            }
        } else {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                CompositionLocalProvider(LocalReturnFocus provides { runCatching { composer.focus.requestFocus() } }) {
                    Timeline(shell, t, board, onWatch = { watching = it })
                }
            }
            Dock(shell, t, board, ui, composer, errorText)
        }
    }
}

/** Back to the board, for a thread that is gone. */
@Composable
private fun BackRow(shell: DesktopShell) {
    Row(Modifier.fillMaxWidth().height(42.dp).padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically) {
        ToolbarIconButton(LeashIcons.back, stringResource(Res.string.team_desk_back_help)) { shell.navigation.closeThread() }
    }
}

@Composable
private fun ThreadToolbar(shell: DesktopShell, t: TeamThread, b: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val team = shell.team
    val isSample = team.isSample(shell.model.state.value)
    val subtitle = when (val s = teamThreadStatus(t)) {
        TeamThreadStatus.Done -> TeamStrings.markedAsDone
        TeamThreadStatus.Unassigned -> TeamStrings.unassigned
        is TeamThreadStatus.Holds ->
            if (s.borrowed) stringResource(Res.string.team_desk_holds_baton_borrowed, b.name(s.holder)) else stringResource(Res.string.team_desk_holds_baton, b.name(s.holder))
    }
    val stopWords = TeamStrings.stopHandOver
    val holderMember = t.holder?.takeIf { !t.merged }?.let { b.member(it) }
    val freshHelp = holderMember?.let { stringResource(Res.string.team_desk_continue_fresh_help, it.name) }.orEmpty()
    val doneWords = TeamStrings.markAsDone
    val reopenHelp = stringResource(Res.string.team_desk_reopen_help)
    DesktopToolbarItems(t.label, subtitle) {
        if (t.handoff != null) {
            ToolbarIconButton(Icons.Outlined.StopCircle, stopWords) { ui.act(shell, errorText) { cancelHandOver(t.id) } }
        }
        if (holderMember != null) {
            var restarting by remember { mutableStateOf(false) }
            Box {
                ToolbarIconButton(
                    Icons.Outlined.AddComment,
                    freshHelp,
                    enabled = t.handoff == null && (t.sessions[holderMember.id] != null || isSample),
                ) { restarting = true }
                TeamPopover(restarting, onDismiss = { restarting = false }) {
                    TeamHandoverPopoverContent(
                        thread = t, to = holderMember, fromName = holderMember.name, fresh = true, errorText = errorText,
                        confirm = { q, _ -> team.handOver(t.id, to = holderMember.id, question = q, fresh = true); restarting = false },
                        cancel = { restarting = false },
                    )
                }
            }
        }
        if (t.merged) {
            ToolbarIconButton(Icons.AutoMirrored.Rounded.Undo, reopenHelp) { ui.act(shell, errorText) { reopen(t.id) } }
        } else {
            ToolbarIconButton(Icons.Outlined.CheckCircle, doneWords) { ui.markDone(shell, t, errorText) }
        }
    }
}

/** A flat 26 dp control in the thread's top bar: hover fill, a subtle border. */
@Composable
private fun BarButton(text: String, icon: androidx.compose.ui.graphics.vector.ImageVector, tint: Color, border: Color, active: Boolean = false, onClick: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(7.dp)
    Row(
        Modifier.height(26.dp)
            .pressable(scale = PressScale.Compact, onClickLabel = text, onClick = onClick)
            .background(if (active) c.accent.copy(alpha = 0.12f) else Color.Transparent, shape)
            .deskHover(7.dp)
            .border(1.dp, border, shape)
            .padding(horizontal = 9.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.size(13.dp), tint = tint)
        Text(text, style = DeskType.of(12f, FontWeight.Medium), color = tint, maxLines = 1)
    }
}

@Composable
private fun handOverOptionLabel(m: TeamMember, t: TeamThread, b: TeamBoard): String {
    val usual = TeamStrings.usual
    val presence = TeamStrings.presenceWords()
    val tags = buildList {
        if (t.usual == m.id) add(usual)
        add(presence(b.presence(m.id)))
    }
    return "${m.name} · ${tags.joinToString(" · ")}"
}

/** Who has had the thread, in relay order with the holder last; Hand Over, Return to, and the Live / Timeline switch. */
@Composable
private fun BatonBar(shell: DesktopShell, t: TeamThread, b: TeamBoard, composer: TeamThreadComposer, watching: String?, onWatch: (String?) -> Unit) {
    val c = Leash.colors
    val trail = remember(t.participants, t.holder) { t.participants.filter { it != t.holder } + listOfNotNull(t.holder) }
    val liveAgent = teamLiveAgent(t, watching)
    val liveSid = liveAgent?.let { t.sessions[it] }
    val viewing = watching != null
    Column {
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        Row(
            Modifier.fillMaxWidth().heightIn(min = 42.dp).padding(horizontal = 14.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            ToolbarIconButton(LeashIcons.back, stringResource(Res.string.team_desk_back_help)) { shell.navigation.closeThread() }
            Row(
                Modifier.weight(1f).horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                trail.forEachIndexed { i, p ->
                    if (i > 0) Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(11.dp), tint = c.textTertiary)
                    BatonChip(shell, p, t, b, composer, watching, onWatch)
                }
                if (!t.merged && t.handoff == null) {
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        BarButton(TeamStrings.handOver, Icons.Rounded.SwapHoriz, c.accent, c.accent.copy(alpha = 0.3f)) { menu = true }
                        LeashMenu(menu, onDismiss = { menu = false }) {
                            for (m in b.members.filter { it.id != t.holder }) {
                                LeashMenuItem(handOverOptionLabel(m, t, b), { menu = false; onWatch(null); composer.beginHandOver(m.id, t, b) })
                            }
                        }
                    }
                }
                val home = t.borrowedFrom?.takeIf { t.handoff == null }?.let { b.member(it) }
                if (home != null) {
                    BarButton(TeamStrings.returnTo(home.name), Icons.AutoMirrored.Rounded.Undo, c.accent, c.accent.copy(alpha = 0.3f)) {
                        onWatch(null)
                        composer.beginHandOver(home.id, t, b)
                    }
                }
            }
            if (liveAgent != null && liveSid != null) {
                val help = if (viewing) stringResource(Res.string.team_desk_timeline_help) else stringResource(Res.string.team_desk_live_help, b.name(liveAgent))
                DeskTooltip(help) {
                    BarButton(
                        if (viewing) TeamStrings.timeline else TeamStrings.live,
                        if (viewing) LeashIcons.note else LeashIcons.terminal,
                        if (viewing) c.accent else c.textSecondary,
                        if (viewing) c.accent.copy(alpha = 0.35f) else c.hairline,
                        active = viewing,
                    ) { onWatch(if (viewing) null else liveAgent) }
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
    }
}

/** One participant: who, holding (a dot) or paused, writing its note; click shows its live conversation, right-click its menu. */
@Composable
private fun BatonChip(shell: DesktopShell, p: String, t: TeamThread, b: TeamBoard, composer: TeamThreadComposer, watching: String?, onWatch: (String?) -> Unit) {
    val c = Leash.colors
    val holding = p == t.holder
    val writing = teamIsWriting(t, p)
    val sid = t.sessions[p]
    val live = watching == p
    val aura = TeamAura.color(p, c)
    var menu by remember { mutableStateOf(false) }
    val phase = rememberLivePhase(writing)
    val help = if (sid != null) stringResource(Res.string.team_desk_chip_live_help, b.name(p)) else b.name(p)
    Box {
        DeskTooltip(help) {
            Row(
                Modifier
                    .alpha(if (holding || writing || live) 1f else 0.72f)
                    .pressable(scale = PressScale.Compact, enabled = sid != null) { onWatch(if (live) null else p) }
                    .onRightClick { menu = true }
                    .background(if (live) aura.copy(alpha = 0.22f) else if (holding) aura.copy(alpha = 0.14f) else c.bgSunken.copy(alpha = 0.75f), LeashShapes.capsule)
                    .border(if (holding || live) 1.25.dp else 1.dp, if (live) aura else if (holding) aura.copy(alpha = 0.55f) else c.hairline, LeashShapes.capsule)
                    .padding(horizontal = 9.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                AgentIcon(p, size = 15.dp)
                Text(b.name(p), style = DeskType.of(12f, if (holding) FontWeight.SemiBold else FontWeight.Medium), color = c.textPrimary, maxLines = 1)
                when {
                    writing -> Text(TeamStrings.writingNoteChip, style = DeskType.of(11f), color = aura, modifier = Modifier.shimmer(true, phase))
                    holding -> Box(Modifier.size(6.dp).background(if (t.running) c.running else aura, CircleShape))
                    else -> Text(TeamStrings.paused, style = DeskType.of(11f), color = c.textTertiary)
                }
            }
        }
        LeashMenu(menu, onDismiss = { menu = false }) {
            if (sid != null) {
                LeashMenuItem(TeamStrings.viewLiveHere, { menu = false; onWatch(p) }, icon = LeashIcons.terminal)
                LeashMenuItem(stringResource(Res.string.team_desk_open_standalone_conv), { menu = false; shell.navigation.select(sid) }, icon = LeashIcons.openExternal)
            }
            if (!holding && !t.merged && t.handoff == null) {
                LeashMenuItem(stringResource(Res.string.team_desk_hand_over_to_name, b.name(p)), { menu = false; onWatch(null); composer.beginHandOver(p, t, b) }, icon = Icons.AutoMirrored.Rounded.ArrowForward)
            }
            val earlier = t.earlier[p].orEmpty()
            if (earlier.isNotEmpty()) {
                LeashMenuDivider()
                earlier.withIndex().reversed().forEach { (i, old) ->
                    LeashMenuItem(TeamStrings.openEarlierConv(i + 1), { menu = false; shell.navigation.select(old) })
                }
            }
        }
    }
}

/** The merged timeline, following its end while you are there; a jump button when you scrolled up. */
@Composable
private fun Timeline(shell: DesktopShell, t: TeamThread, b: TeamBoard, onWatch: (String) -> Unit) {
    val c = Leash.colors
    val team = shell.team
    val model = shell.model
    val isSample = team.isSample(model.state.value)
    val rows = remember(t.entries, t.handoff, t.running, t.holder) { teamTimelineRows(t) }
    val list = rememberLazyListState()
    val blocks = remember(rows) { TranscriptRows(rows.size, { rows[it].key }) { i, _ -> (rows[i] as? TeamTimelineRow.Entry)?.entry?.messageBlocks().orEmpty() } }
    val selection = rememberTranscriptSelection(t.id, blocks, list)
    val scope = rememberCoroutineScope()
    val atEnd = !list.canScrollForward
    val lastKey = rows.lastOrNull()?.key
    LaunchedEffect(lastKey) {
        if (rows.isEmpty()) return@LaunchedEffect
        val mine = t.entries.lastOrNull()?.kind is dev.leash.personal.core.team.TeamEntry.Kind.You
        if (atEnd || mine || list.firstVisibleItemIndex == 0) list.animateScrollToItem(rows.lastIndex)
    }
    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.fillMaxSize().then(selection.modifier),
            state = list,
            contentPadding = PaddingValues(vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (rows.isEmpty()) {
                item("empty") {
                    EmptyState(icon = LeashIcons.note, title = TeamStrings.nothingHereYet, message = TeamStrings.nothingHereDesc, modifier = Modifier.padding(top = 40.dp))
                }
            }
            items(rows, key = { it.key }) { row ->
                Box(Modifier.widthIn(max = 760.dp).fillMaxWidth().padding(horizontal = 24.dp)) {
                    when (row) {
                        is TeamTimelineRow.Entry -> TeamFileLinks(shell.teamUi, t, t.filesOf(row.entry)) {
                            SelectableRow(selection, row.key) { TeamTimelineEntry(row.entry, b) }
                        }
                        is TeamTimelineRow.Writing -> TeamWritingRow(row.from, b) {
                            shell.scope.launch { runCatching { team.cancelHandOver(t.id) } }
                        }
                        is TeamTimelineRow.Working -> {
                            val sid = if (isSample) null else t.sessions[row.holder]
                            FollowLiveSession(model, team, sid)
                            val store = sid?.let { model.existingStore(it) }
                            val live = rememberLiveStepLine(store)
                            val started = sid?.let { model.turnStartedAtMs(it) } ?: store?.turnStartedAtMs
                            TeamWorkingCard(
                                agent = row.holder, name = b.name(row.holder), live = live, startedMs = started,
                                canOpen = t.sessions[row.holder] != null,
                                onOpenLive = { if (t.sessions[row.holder] != null) onWatch(row.holder) },
                            )
                        }
                    }
                }
            }
        }
        AnimatedVisibility(!atEnd && rows.isNotEmpty(), Modifier.align(Alignment.BottomCenter).padding(bottom = 10.dp)) {
            val label = stringResource(Res.string.team_desk_scroll_bottom)
            DeskTooltip(label) {
                Box(
                    Modifier.size(34.dp)
                        .pressable(scale = PressScale.Compact, onClickLabel = label) { scope.launch { list.animateScrollToItem((rows.size - 1).coerceAtLeast(0)) } }
                        .deskShadow(CircleShape, Color.Black.copy(alpha = 0.18f), 24.dp, y = 12.dp)
                        .background(c.bgRaised, CircleShape)
                        .border(1.dp, c.hairline, CircleShape),
                    contentAlignment = Alignment.Center,
                ) { Icon(LeashIcons.scrollDown, null, Modifier.size(15.dp), tint = c.textPrimary) }
            }
        }
    }
}

/** What docks under the timeline: what waits for you here, the hand-over being set up, and the composer. */
@Composable
private fun Dock(shell: DesktopShell, t: TeamThread, b: TeamBoard, ui: TeamDeskUi, composer: TeamThreadComposer, errorText: (Throwable) -> String) {
    val prompts = remember(b.prompts, t.id) { b.prompts.filter { it.thread == t.id } }
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
        Column(
            Modifier.widthIn(max = 760.dp).fillMaxWidth().padding(start = 24.dp, end = 24.dp, top = 8.dp, bottom = 14.dp).animateContentSize(),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (t.approval != null) {
                TeamFileLinks(ui, t, t.approval?.from) {
                    TeamApprovalCard(t, b, shell.team, onRequestRemoteFolder = { ui.approvalFolder = it }, docked = true)
                }
            }
            for (p in prompts) {
                TeamPromptCard(p, b, shell.team, onOpen = {}, docked = true)
            }
            if (!t.merged) {
                val target = composer.handOverTarget?.let { b.member(it) }
                if (target != null) HandOverBanner(t, b, target, composer)
                ComposerCard(shell, t, b, composer, errorText)
            }
        }
    }
}

/** The hand-over being set up: who gets it, what happens, and the folder on the other computer when the bridge needs one. */
@Composable
private fun HandOverBanner(t: TeamThread, b: TeamBoard, target: TeamMember, composer: TeamThreadComposer) {
    val c = Leash.colors
    val shape = ContinuousShape(DeskRadius.tray)
    Column(
        Modifier.fillMaxWidth()
            .background(c.bgRaised, shape)
            .background(c.accent.copy(alpha = 0.08f), shape)
            .border(1.dp, c.accent.copy(alpha = 0.35f), shape)
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            t.holder?.let { h ->
                AgentIcon(h, size = 15.dp)
                Text(b.name(h), style = DeskType.of(12.5f, FontWeight.Medium), color = c.textPrimary)
                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(11.dp), tint = c.accent)
            }
            var menu by remember { mutableStateOf(false) }
            Box {
                Row(
                    Modifier.height(24.dp).pressable(scale = PressScale.Compact) { menu = true }
                        .background(c.accent.copy(alpha = 0.14f), LeashShapes.capsule).padding(horizontal = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    AgentIcon(target.id, size = 15.dp)
                    Text(target.name, style = DeskType.of(12.5f, FontWeight.SemiBold), color = c.textPrimary)
                    Icon(LeashIcons.chevronDown, null, Modifier.size(11.dp), tint = c.textPrimary)
                }
                LeashMenu(menu, onDismiss = { menu = false }) {
                    for (m in b.members.filter { it.id != t.holder }) {
                        LeashMenuItem(m.name, { menu = false; composer.switchTarget(m) }, checkable = true, checked = m.id == target.id)
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            ToolbarIconButton(LeashIcons.close, TeamStrings.cancelHandOver) { composer.cancelHandOver() }
        }
        val holder = t.holder
        Text(
            if (holder != null) TeamStrings.handOverExplain(b.name(holder), target.name) else TeamStrings.assignExplain(target.name),
            style = DeskType.of(12f), color = c.textSecondary,
        )
        if (composer.handOverNeedsFolder) {
            TeamField(composer.handOverFolder, { composer.handOverFolder = it }, TeamStrings.folderOnComputer(target.name))
            Text(TeamStrings.remoteFolderHint(target.name), style = DeskType.of(12f), color = c.textSecondary)
        }
        composer.handOverError?.let { TeamErrorLine(it) }
    }
}

/** The thread's composer card: an error line and the attachments on top, the field, and a control bar. */
@Composable
private fun ComposerCard(shell: DesktopShell, t: TeamThread, b: TeamBoard, composer: TeamThreadComposer, errorText: (Throwable) -> String) {
    val c = Leash.colors
    val team = shell.team
    val isHandOverMode = composer.handOverTarget != null
    val target = teamComposerTarget(t, b, composer.handOverTarget)
    val enabled = teamComposerEnabled(t)
    val busy = composer.handOverBusy || composer.uploading
    val folderMissing = isHandOverMode && composer.handOverNeedsFolder && composer.handOverFolder.isBlank()
    val canSubmit = teamComposerCanSubmit(t, target, isHandOverMode, busy, folderMissing, composer.draft, composer.files.isNotEmpty())
    val tooLarge = stringResource(Res.string.team_desk_file_too_large, "%NAME%")
    val shape = ContinuousShape(DeskRadius.composer)
    val env = LocalWelcomeEnvironment.current

    fun submit() {
        val unsent = composer.unsent
        if (!canSubmit || unsent.sending) return
        val text = composer.draft.trim()
        val picked = composer.files
        val handing = teamComposerHandsOver(t, target, isHandOverMode)
        val folder = if (handing && composer.handOverNeedsFolder) composer.handOverFolder.trim() else null
        if (handing) { composer.handOverBusy = true; composer.handOverError = null }
        composer.composerError = null
        // it stays the thread's message until it is sent, also when the thread is left meanwhile
        unsent.sending = true
        shell.unsent.shown(unsent)
        shell.scope.launch {
            try {
                val links = picked.map { f ->
                    val key = "$target|${f.id}"
                    composer.uploaded[key] ?: team.uploadForTeam(f, target, t.sessions[target] ?: t.id).also { composer.uploaded[key] = it }
                }
                if (handing) {
                    team.handOver(t.id, to = target, question = text, folder = folder, attachments = links)
                    composer.cancelHandOver()
                } else {
                    team.send(text, attachments = links, threadId = t.id)
                }
                if (composer.draft.trim() == text) composer.draft = ""
                val ids = picked.mapTo(HashSet()) { it.id }
                unsent.files = unsent.files.filterNot { it.id in ids }
                composer.uploaded.clear()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (handing && e is BridgeError && e.code == TEAM_NEEDS_FOLDER_CODE) composer.handOverNeedsFolder = true
                else if (handing) composer.handOverError = errorText(e)
                else composer.composerError = errorText(e)
            } finally {
                composer.handOverBusy = false
                unsent.sending = false
                shell.unsent.left(unsent)
            }
        }
    }

    fun chooseFiles(title: String) {
        val (ok, big) = env.pickFiles(title).partition { it.length() <= FileLimits.MAX_UPLOAD_BYTES }
        val read = ok.mapNotNull { f: File -> runCatching { PendingFile(f.name, f.readBytes()) }.getOrNull() }
        shell.unsent.attach(composer.unsent.sessionId, emptyList(), read.map { DeskAttachment.Upload(it) })
        if (big.isNotEmpty()) composer.composerError = big.joinToString("\n") { tooLarge.replace("%NAME%", it.name) }
    }

    // ios composerCard: the conversation's card, an accent ring while typing
    var cardFocused by remember { mutableStateOf(false) }
    Column(
        Modifier.fillMaxWidth()
            .deskShadow(shape, Color.Black.copy(alpha = 0.06f), 10.dp, y = 4.dp)
            .onFocusChanged { cardFocused = it.hasFocus }
            .background(Desk.colors.cardBg, shape)
            .then(if (isHandOverMode) Modifier.background(c.accent.copy(alpha = 0.10f), shape) else Modifier)
            .border(if (cardFocused) 1.5.dp else 1.dp, if (cardFocused) c.accent.copy(alpha = 0.55f) else Desk.colors.promptBorder, shape),
    ) {
        if (composer.composerError != null || composer.files.isNotEmpty()) {
            Column(Modifier.padding(start = 12.dp, end = 12.dp, top = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                composer.composerError?.let { e ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        TeamErrorLine(e, Modifier.weight(1f))
                        ToolbarIconButton(LeashIcons.close, TeamStrings.dismiss) { composer.composerError = null }
                    }
                }
                if (composer.files.isNotEmpty()) {
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        for (f in composer.files) {
                            Row(
                                Modifier.height(28.dp).background(c.bgSunken, ContinuousShape(DeskRadius.row)).border(1.dp, c.hairline, ContinuousShape(DeskRadius.row)).padding(start = 8.dp, end = 2.dp),
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(LeashIcons.file, null, Modifier.size(13.dp), tint = c.textSecondary)
                                Text(f.name, style = DeskType.of(12f), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 180.dp))
                                Box(
                                    Modifier.size(22.dp).pressable(enabled = !composer.uploading, scale = PressScale.Compact) {
                                        composer.unsent.files = composer.unsent.files.filterNot { it.id == f.id }; composer.composerError = null
                                    },
                                    contentAlignment = Alignment.Center,
                                ) { Icon(LeashIcons.close, null, Modifier.size(11.dp), tint = c.textSecondary) }
                            }
                        }
                    }
                }
            }
        }
        val name = b.name(target)
        TeamField(
            composer.draft, { composer.draft = it },
            placeholder = if (isHandOverMode) TeamStrings.instructionPlaceholder(name) else TeamStrings.messagePlaceholder(name),
            // ios composerField: 14 / 12 / 8 around the text, at least 42 tall
            modifier = Modifier.fillMaxWidth().heightIn(min = 42.dp).padding(start = 14.dp, end = 14.dp, top = 12.dp, bottom = 8.dp),
            singleLine = false, minLines = 1, maxLines = 10,
            enabled = enabled,
            style = DeskType.of(14f).copy(lineHeight = 20.sp),
            bordered = false,
            focus = composer.focus,
            onSubmit = ::submit,
        )
        Row(
            Modifier.fillMaxWidth().heightIn(min = 36.dp).padding(start = 8.dp, end = 8.dp, bottom = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val chooseWords = TeamStrings.chooseFiles
            ToolbarIconButton(LeashIcons.plus, chooseWords, enabled = enabled) { chooseFiles(chooseWords) }
            if (!isHandOverMode) {
                var menu by remember { mutableStateOf(false) }
                Box {
                    DeskTooltip(stringResource(Res.string.team_desk_hand_over_help)) {
                        Row(
                            Modifier.height(28.dp).pressable(enabled = t.handoff == null, scale = PressScale.Compact) { menu = true }.deskHover(7.dp).padding(horizontal = 8.dp),
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.Rounded.SwapHoriz, null, Modifier.size(14.dp), tint = c.textSecondary)
                            Text(TeamStrings.handOver, style = DeskType.of(12.5f, FontWeight.Medium), color = c.textSecondary)
                            Icon(LeashIcons.chevronDown, null, Modifier.size(11.dp), tint = c.textTertiary)
                        }
                    }
                    LeashMenu(menu, onDismiss = { menu = false }) {
                        for (m in b.members.filter { it.id != t.holder }) {
                            val words = if (t.usual == m.id) stringResource(Res.string.team_desk_menu_hand_over_to_usual, m.name) else stringResource(Res.string.team_desk_menu_hand_over_to, m.name)
                            LeashMenuItem(words, { menu = false; composer.beginHandOver(m.id, t, b) })
                        }
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            if (target.isNotEmpty()) {
                DeskTooltip(stringResource(Res.string.team_desk_who_gets_it)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                        AgentIcon(target, size = 13.dp)
                        Text(name, style = DeskType.of(11.5f), color = c.textTertiary, maxLines = 1)
                    }
                }
                Spacer(Modifier.size(6.dp))
            }
            val live = canSubmit || busy
            val sendShape = ContinuousShape(8.dp)
            if (isHandOverMode) {
                Row(
                    Modifier.height(30.dp).pressable(enabled = canSubmit, scale = PressScale.Compact, onClickLabel = TeamStrings.handOver, onClick = ::submit)
                        .background(if (live) c.accentControl else c.hairline, sendShape).padding(horizontal = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (busy) Spinner(size = 12.dp, color = c.onAccent)
                    Text(TeamStrings.handOver, style = DeskType.of(12f, FontWeight.SemiBold), color = if (live) c.onAccent else c.textTertiary)
                    Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(13.dp), tint = if (live) c.onAccent else c.textTertiary)
                }
            } else {
                Box(
                    Modifier.size(30.dp).pressable(enabled = canSubmit, scale = PressScale.Compact, onClickLabel = TeamStrings.send, onClick = ::submit)
                        .background(if (canSubmit) c.accentControl else c.hairline, sendShape),
                    contentAlignment = Alignment.Center,
                ) {
                    if (busy) Spinner(size = 14.dp) else Icon(LeashIcons.send, null, Modifier.size(15.dp), tint = if (canSubmit) c.onAccent else c.textTertiary)
                }
            }
        }
    }
}
