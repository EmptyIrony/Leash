package dev.leash.personal.desktop.screens

import androidx.compose.runtime.Composable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.width
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import dev.leash.personal.core.ThoughtTranslationBackend
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.settings.SettingsTab
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.welcome.DesktopIgnitionOverlay
import dev.leash.personal.ui.design.LeashIcons
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * A screen `:desktop:renderScreens` draws, on a [DesktopShell] whose model is connected to the demo bridge. [name] names the
 * PNGs (`<name>-<en|zh>-<light|dark>.png`); [prepare] drives the shell first (select a conversation, open a sheet…), and [drag]
 * is one drag of the mouse before the picture is taken.
 */
class ScreenSpec(
    val name: String,
    val prepare: suspend (DesktopShell) -> Unit = {},
    /** What translates thoughts; null: nothing does. */
    val translation: ThoughtTranslationBackend? = null,
    /** A shell of its own instead of one on the plain demo bridge. */
    val shell: ((CoroutineScope) -> DesktopShell)? = null,
    /** How long what the page asks the bridge for takes to arrive. */
    val waitMs: Long = 0,
    val drag: Pair<Offset, Offset>? = null,
    /** Where the right button is pressed before the picture is taken. */
    val menuAt: Offset? = null,
    /** The window in dp, and how many pixels a dp is. */
    val size: IntSize = IntSize(1100, 860),
    val scale: Float = 1f,
    val content: @Composable (DesktopShell) -> Unit = { DesktopRoot(it) },
)

/** Every rendered screen: add yours with one line. */
val screens: List<ScreenSpec> = listOf(
    // nothing selected: the sidebar on the demo conversations beside the welcome stub
    ScreenSpec("welcome", content = { WelcomeRoot(it) }),
    ScreenSpec("welcome-unpaired", prepare = { it.model.unpair() }, content = { WelcomeRoot(it) }),
    ScreenSpec("new-session", prepare = { it.navigation.showNew = true }, content = { WelcomeRoot(it) }),
    ScreenSpec("folder-browser", content = { FolderBrowserScreen(it) }),
    ScreenSpec("parallel-race", prepare = { it.navigation.parallelRacePrompt = "Why does the chat list jump when a new turn starts?"; it.navigation.showParallelRace = true }, content = { WelcomeRoot(it) }),
    // a conversation selected in the sidebar (the chat area is a stub)
    ScreenSpec("sidebar", prepare = { shell -> shell.model.state.value.sessions.firstOrNull()?.let { shell.navigation.openConversation(it.id) } }),
    // the sidebar with several folders: at its widest, at its narrowest, and with a request, an agent offline and a relay
    ScreenSpec("sidebar-wide", prepare = { it.sidebarWidth = DesktopShell.SIDEBAR_MAX; it.navigation.select("l3") }, content = { SidebarScreens.Sidebar(it) }),
    ScreenSpec("sidebar-min", prepare = { it.sidebarWidth = DesktopShell.SIDEBAR_MIN; it.navigation.select(null) }, content = { SidebarScreens.Sidebar(it) }),
    ScreenSpec("sidebar-attention", prepare = { it.navigation.select("ask") }, content = { SidebarScreens.Sidebar(it, attention = true) }),
    ScreenSpec("sidebar-projects", prepare = { it.sidebarWidth = DesktopShell.SIDEBAR_IDEAL; it.navigation.openProject("p-leash") }, content = { SidebarScreens.WithProjects(it) }),
    // Ctrl+K over the welcome screen
    ScreenSpec("quick-switcher", prepare = { it.navigation.showQuickSwitcher = true }),
    // the cold-boot ignition held at its peak
    ScreenSpec("ignition") { shell ->
        val state by shell.model.state.collectAsState()
        Box {
            DesktopRoot(shell)
            DesktopIgnitionOverlay(state.agents, freezeAtPeak = true) {}
        }
    },
    // a conversation: toolbar, transcript and composer card
    ScreenSpec("chat-demo", prepare = { ChatScreens.open(it, "demo-refactor") }),
    // text selected with the mouse through several messages and every kind of block
    ScreenSpec("chat-selection", drag = Offset(700f, 40f) to Offset(357f, 690f), content = { ChatScreens.Selection(it) }),
    // context compaction dividers: idle, automatic and manual (wide conversation + 400 dp narrow chat pane)
    ScreenSpec("chat-compaction", prepare = { ChatScreens.compaction(it) }),
    ScreenSpec("chat-compaction-narrow", content = { ChatScreens.CompactionNarrow() }),
    // the agent asks several questions: the compact question tray
    ScreenSpec("chat-question", prepare = { ChatScreens.question(it) }),
    // the last message written without a connection, not sent, and one the bridge cannot account for
    ScreenSpec("chat-waiting", prepare = { ChatScreens.waiting(it) }),
    ScreenSpec("chat-not-sent", prepare = { ChatScreens.unsent(it, "Then the chat moved on: please run the tests again") }),
    ScreenSpec("chat-unsure", prepare = { ChatScreens.unsent(it, "I am not sure this one arrived") }),
    // the workspace panel's Changes tab
    ScreenSpec("inspector-changes", prepare = { ChatScreens.changes(it) }),
    // two conversations in Split View
    ScreenSpec("inspector-split", prepare = { ChatScreens.split(it) }),
    // the narrowest window with the widest sidebar: the composer bar folds its chips, Split View's panes fold further
    ScreenSpec("chat-narrow", prepare = { it.sidebarWidth = DesktopShell.SIDEBAR_MAX; ChatScreens.open(it, "demo-refactor") }, content = { MinimumWindow(it) }),
    ScreenSpec("inspector-split-narrow", prepare = { it.sidebarWidth = DesktopShell.SIDEBAR_MAX; ChatScreens.split(it) }, content = { MinimumWindow(it) }),
    // the window's own buttons at every scaling, at rest, under the pointer and held down
    ScreenSpec("window-buttons", content = { WindowButtonStates() }),
    // the Settings window's content at its window size, one screen per tab
    ScreenSpec("settings", prepare = { UsageScreens.settings(it) }, content = { SettingsScreen(it, SettingsTab.General) }),
    ScreenSpec("settings-agents", prepare = { UsageScreens.settings(it) }, content = { SettingsScreen(it, SettingsTab.Agents) }),
    ScreenSpec("settings-connection", prepare = { UsageScreens.settings(it) }, content = { SettingsScreen(it, SettingsTab.Connection) }),
    // what is below the window's fold on General and Connection
    ScreenSpec("settings-general-end", content = { SettingsScreen(it, SettingsTab.General, scrolledToEnd = true) }),
    ScreenSpec("settings-notifications-off", prepare = { it.notificationsOff = MutableStateFlow(true) }, content = { SettingsScreen(it, SettingsTab.General, scrolledToEnd = true) }),
    ScreenSpec("settings-connection-end", content = { SettingsScreen(it, SettingsTab.Connection, scrolledToEnd = true) }),
    ScreenSpec("settings-shortcuts", content = { SettingsScreen(it, SettingsTab.Shortcuts) }),
    // on-device thought translation: the settings section off, downloading, after a failure and ready; then thoughts themselves
    ScreenSpec("translation-off", TranslationScreens::off, TranslationScreens.missing) { TranslationScreens.Settings(it) },
    ScreenSpec("translation-downloading", TranslationScreens::turnOn, TranslationScreens.downloading) { TranslationScreens.Settings(it) },
    ScreenSpec("translation-failed", TranslationScreens::turnOn, TranslationScreens.failing) { TranslationScreens.Settings(it) },
    ScreenSpec("translation-ready", TranslationScreens::turnOn, TranslationScreens.ready) { TranslationScreens.Settings(it) },
    ScreenSpec("translation-thoughts", TranslationScreens::translateThoughts, TranslationScreens.ready) { TranslationScreens.Thoughts(it) },
    ScreenSpec("team-board", prepare = { it.navigation.openTeam() }),
    // the narrowest window with the widest sidebar: the orbit's agent cards at their smallest
    ScreenSpec("team-board-narrow", prepare = { it.sidebarWidth = DesktopShell.SIDEBAR_MAX; it.navigation.openTeam() }, content = { MinimumWindow(it) }),
    ScreenSpec("team-thread", prepare = { it.navigation.openThread("44") }),
    ScreenSpec("team-schedules", prepare = { it.navigation.openTeam(dev.leash.personal.desktop.app.TeamTab.Schedules) }),
    ScreenSpec("team-new-thread", prepare = { it.navigation.openTeamNew(dev.leash.personal.desktop.app.TeamNewRequest.Thread) }),
    // the Usage workspace, the Quota sheet and the Orbit Debrief on demo usage
    ScreenSpec("usage", prepare = { UsageScreens.usage(it) }),
    // the narrowest window with the widest sidebar and Back shown: the toolbar's title beside the centred period picker
    ScreenSpec("usage-narrow", prepare = { UsageScreens.narrow(it) }, content = { MinimumWindow(it) }),
    ScreenSpec("usage-detail", prepare = { UsageScreens.usage(it) }, content = { UsageDetailScreen(it) }),
    ScreenSpec("quota-sheet", prepare = { UsageScreens.quota(it) }),
    ScreenSpec("daily-receipt", prepare = { UsageScreens.receipt(it) }),
    // demo-refactor's composer while dictating (a frozen dictation, no microphone)
    ScreenSpec("voice-recording", prepare = { ChatScreens.open(it, VoiceScreens.CHAT) }, content = { VoiceScreens.Dictating(it, VoiceScreens.recording) }),
    // the same composer while the microphone opens: empty, then slow under typed text
    ScreenSpec("voice-connecting", prepare = { ChatScreens.open(it, VoiceScreens.CHAT) }, content = { VoiceScreens.Dictating(it, VoiceScreens.connecting) }),
    ScreenSpec("voice-waiting", prepare = { ChatScreens.open(it, VoiceScreens.CHAT) }, content = { VoiceScreens.Dictating(it, VoiceScreens.waiting) }),
    // the Windows project side pane (Mac port): 360 dp & 300 dp min width, task detail page, ProjectNoteRow cards, thread flight frames
    ScreenSpec("project-pane", content = { ProjectScreens.Pane(it, 360.dp) }),
    ScreenSpec("project-pane-min", content = { ProjectScreens.Pane(it, 300.dp) }),
    ScreenSpec("project-task-detail", content = { ProjectScreens.TaskDetail(it) }),
    ScreenSpec("project-notes-card", content = { ProjectScreens.NoteCards(it) }),
    ScreenSpec("project-thread-flight", content = { ProjectScreens.ThreadFlightFrames(it) }),
    // the project page itself, and a file named on it open over it: a picture and a missing one from the coordinator's chat, a
    // source file in a folder of this PC, a PDF from the task's page
    ScreenSpec("project-page", prepare = { it.navigation.openProject("p1") }, shell = ProjectFileScreens::shell, waitMs = 600) { ProjectFileScreens.Page(it, null) },
    ScreenSpec("project-file", prepare = { it.navigation.openProject("p1") }, shell = ProjectFileScreens::shell, waitMs = 600) { ProjectFileScreens.Page(it, "docs/flow.png") },
    ScreenSpec("project-file-missing", prepare = { it.navigation.openProject("p1") }, shell = ProjectFileScreens::shell, waitMs = 600) { ProjectFileScreens.Page(it, "docs/gone.png") },
    ScreenSpec("project-file-here", prepare = { it.navigation.openProject("p1") }, shell = ProjectFileScreens::shellHere, waitMs = 600) { ProjectFileScreens.Page(it, "src/Parser.kt:12") },
    ScreenSpec("project-file-task", prepare = { it.navigation.openProject("p1") }, shell = ProjectFileScreens::shell, waitMs = 1_200) { ProjectFileScreens.Page(it, "docs/spec.pdf", task = true) },
    // Windows paths in an answer, in a wide and a narrow pane, and the menu of one that is on this PC
    ScreenSpec("winpath-1000", content = { WindowsPathScreens.Answer(it, 1000.dp) }),
    ScreenSpec("winpath-500", content = { WindowsPathScreens.Answer(it, 500.dp) }),
    ScreenSpec("winpath-menu", shell = ProjectFileScreens::shellHere, menuAt = Offset(300f, 26f)) { WindowsPathScreens.Answer(it, 1000.dp, "`" + WindowsPathScreens.here(it) + "`") },
    // a task given to another agent: the sheet, and after the bridge asked for the folder on the other computer
    ScreenSpec("handoff", prepare = { it.navigation.openProject("p1") }, shell = ProjectTaskScreens::shell, waitMs = 600) { ProjectTaskScreens.Handoff(it, needsFolder = false) },
    ScreenSpec("handoff-folder", prepare = { it.navigation.openProject("p1") }, shell = ProjectTaskScreens::shell, waitMs = 600) { ProjectTaskScreens.Handoff(it, needsFolder = true) },
    // the reply to a task with a picture and two files
    ScreenSpec("reply-attachments", prepare = { it.navigation.openProject("p1") }, shell = ProjectTaskScreens::shell, waitMs = 600) { ProjectTaskScreens.Reply(it) },
    // script-aware italics: mixed CJK/Latin/code markdown and Chinese/English thought rows
    ScreenSpec("markdown-italics", content = { MarkdownItalicsScreen() }),
) + ReportScreens.all + listOf(
    // the Quota sheet with a toast over it; last, as the toast outlives its screen
    ScreenSpec("sheet-toast", prepare = { shell ->
        shell.navigation.showQuota = true
        DesktopToasts.show("Synced with bridge", LeashIcons.refresh)
    }),
)

/** The main window at its minimum width (Main: 760 dp); the rest of the canvas stays empty. */
@Composable
fun MinimumWindow(shell: DesktopShell) {
    Box(Modifier.width(760.dp).fillMaxHeight()) { DesktopRoot(shell) }
}
