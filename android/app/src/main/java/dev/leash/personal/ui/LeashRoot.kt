package dev.leash.personal.ui

import android.net.Uri
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedContentTransitionScope
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ChatBubble
import androidx.compose.material.icons.rounded.ChatBubbleOutline
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.invisibleToUser
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.TailnetStatus
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.ui.chat.ChatScreen
import dev.leash.personal.ui.chat.SubagentScreen
import dev.leash.personal.ui.chat.TranscriptPlaces
import dev.leash.personal.ui.chat.UnsentAttachments
import dev.leash.personal.ui.files.ProjectFolderScreen
import dev.leash.personal.ui.list.FolderSessionsScreen
import dev.leash.personal.ui.list.ParallelRaceScreen
import dev.leash.personal.ui.list.SessionListScreen
import dev.leash.personal.ui.newsession.FolderBrowserScreen
import dev.leash.personal.ui.newsession.NewSessionController
import dev.leash.personal.ui.newsession.NewSessionScreen
import dev.leash.personal.ui.settings.ScannerScreen
import dev.leash.personal.ui.settings.SettingsScreen
import dev.leash.personal.ui.team.TeamHomeScreen
import dev.leash.personal.ui.team.TeamStrings
import dev.leash.personal.ui.team.TeamThreadScreen
import dev.leash.personal.ui.design.GlassScope
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.MotionCurve
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.SpaceBackground
import dev.leash.personal.ui.design.ToastOverlay
import dev.leash.personal.ui.design.components.dockInsets
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.glassSource
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular

private fun NavBackStackEntry.arg(name: String): String = arguments?.getString(name).orEmpty()
private fun enc(s: String) = Uri.encode(s)

/** The screens and the way between them: list, folder, conversation, subagent, new conversation and its folder browser, project files, settings, scanner. */
@Composable
fun LeashRoot(model: AppModel, places: TranscriptPlaces, unsent: UnsentAttachments) {
    val nav = rememberNavController()
    val scope = rememberCoroutineScope()
    val state by model.state.collectAsStateWithLifecycle()
    val tailnetState = model.tailnet?.state?.collectAsStateWithLifecycle()?.value
    val newSession = remember { NewSessionController(model, scope) }
    val team = remember(model) { TeamController(model) }
    val teamSample by team.sampleState.collectAsStateWithLifecycle()
    val teamBoard = remember(state, teamSample) { team.board(state, teamSample) }
    val teamAvailable = state.teamSampleBoard || (if (state.agents.isEmpty()) state.teamTabs else state.teamSupported)
    var rootTab by rememberSaveable { mutableStateOf("chats") }
    var rootSearchOpen by remember { mutableStateOf(false) }
    LaunchedEffect(teamAvailable) { if (!teamAvailable && rootTab != "chats") rootTab = "chats" }

    val backEntry by nav.currentBackStackEntryAsState()
    val onSettingsFlow = backEntry?.destination?.route in setOf("settings", "scan")
    val ready = state.settingsLoaded && (tailnetState == null || tailnetState.loaded)
    val gateActive = ready && model.tailnet != null && !state.tailnetGateDismissed &&
        tailnetState?.enabled == true && state.isConfigured && !state.useDemo
    val showGate = gateActive && !onSettingsFlow

    // First launch before pairing: open Settings straight away (matches iOS RootView).
    var autoOpenedSettings by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(ready, state.isConfigured, state.openRequest) {
        if (ready && !state.isConfigured && state.openRequest == null && !autoOpenedSettings) {
            autoOpenedSettings = true
            nav.navigate("settings")
        }
    }

    // Cold-boot Orbit Ignition overlay (runs once when configured & no Tailnet gate or deep-link)
    var bootGateWasShown by remember { mutableStateOf(false) }
    LaunchedEffect(showGate) { if (showGate) bootGateWasShown = true }
    var ignitionChecked by remember { mutableStateOf(false) }
    var showIgnition by remember { mutableStateOf(false) }
    LaunchedEffect(ready, showGate, state.isConfigured, state.ignitionEnabled, state.openRequest) {
        if (!ignitionChecked && ready) {
            ignitionChecked = true
            if (state.isConfigured && !showGate && !bootGateWasShown && state.openRequest == null && state.ignitionEnabled) {
                showIgnition = true
            }
        }
    }

    // a notification tap or a leash://session or leash://thread link: show that screen with the list under it
    val request = state.openRequest
    LaunchedEffect(request, ready, gateActive) {
        if (request != null && ready && !gateActive) {
            model.openHandled(request)
            when {
                request.threadId != null -> {
                    val threadId = request.threadId
                    if (threadId != null) {
                        rootTab = "team"
                        nav.openTeamThread(threadId)
                    }
                }
                request.sessionId.isNotEmpty() && model.visibleSessionId != request.sessionId -> {
                    nav.openChat(request.sessionId)
                }
            }
        }
    }

    val reduced = LocalReduceMotion.current
    val layoutF = MotionCurve.Layout.spec<Float>(reduced, 0.001f)
    val contentAlpha by animateFloatAsState(if (!ready || showGate) 0f else 1f, layoutF, label = "rootAlpha")
    val contentScale by animateFloatAsState(if (!ready || showGate) (if (reduced) 1f else 0.96f) else 1f, layoutF, label = "rootScale")

    GlassScope(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().glassSource()) {
            SpaceBackground()
            // push: the new screen slides in from the end 30% and fades in, the old one fades (DESIGN.md §7). Pop follows
            // the platform's predictive back: the outgoing screen shrinks to 0.9 and fades while the gesture scrubs it.
            val layoutI = MotionCurve.Layout.spec<IntOffset>(reduced, IntOffset(1, 1))
            val quickF = MotionCurve.Quick.spec<Float>(reduced, 0.001f)
            val push: AnimatedContentTransitionScope<NavBackStackEntry>.() -> EnterTransition = {
                if (reduced) fadeIn(layoutF)
                else slideIntoContainer(AnimatedContentTransitionScope.SlideDirection.Start, layoutI) { it * 3 / 10 } + fadeIn(layoutF)
            }
            val pushOut: AnimatedContentTransitionScope<NavBackStackEntry>.() -> ExitTransition = { fadeOut(quickF) }
            val popIn: AnimatedContentTransitionScope<NavBackStackEntry>.() -> EnterTransition = { fadeIn(layoutF) }
            val popOut: AnimatedContentTransitionScope<NavBackStackEntry>.() -> ExitTransition = {
                if (reduced) fadeOut(quickF) else scaleOut(layoutF, targetScale = 0.9f) + fadeOut(layoutF)
            }
            NavHost(
                nav, startDestination = "list",
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        alpha = contentAlpha
                        scaleX = contentScale
                        scaleY = contentScale
                    }
                    .then(if (!ready || showGate) Modifier.semantics { invisibleToUser() } else Modifier),
                enterTransition = push, exitTransition = pushOut, popEnterTransition = popIn, popExitTransition = popOut,
            ) {
                composable("list") {
                    AnimatedContent(
                        targetState = if (teamAvailable) rootTab else "chats",
                        transitionSpec = { fadeIn(quickF) togetherWith fadeOut(quickF) },
                        label = "rootTab",
                    ) { tab ->
                        if (tab == "team") {
                            TeamHomeScreen(
                                model = model,
                                team = team,
                                onOpenThread = { nav.navigate("team/" + enc(it)) },
                                onOpenSession = { nav.navigate("chat/" + enc(it)) },
                                onSettings = { nav.navigate("settings") },
                                inTabBar = true,
                                onSearchOpenChange = { rootSearchOpen = it },
                            )
                        } else {
                            SessionListScreen(
                                model,
                                onOpenChat = { nav.navigate("chat/" + enc(it)) },
                                onOpenFolder = { agent, folder -> nav.navigate("folder/" + enc(agent) + "/" + enc(folder)) },
                                onNew = { nav.navigate("new") },
                                onSettings = { nav.navigate("settings") },
                                onParallelRace = { nav.navigate("race") },
                                inTabBar = teamAvailable,
                                activeTeamSessionIds = teamBoard.activeSessionIds,
                                onSearchOpenChange = { rootSearchOpen = it },
                            )
                        }
                    }
                }
                composable("team/{id}") { e ->
                    TeamThreadScreen(
                        model = model,
                        team = team,
                        threadId = e.arg("id"),
                        onBack = { nav.popBackStack() },
                        onOpenSession = { nav.navigate("chat/" + enc(it)) },
                    )
                }
                composable("race") {
                    ParallelRaceScreen(
                        model = model,
                        onClose = { nav.popBackStack() },
                        onAdoptChat = { id -> nav.openChat(id) },
                    )
                }
                composable("folder/{agent}/{cwd}") { e ->
                    FolderSessionsScreen(model, e.arg("agent"), e.arg("cwd"), onBack = { nav.popBackStack() }, onOpenChat = { nav.navigate("chat/" + enc(it)) })
                }
                composable("chat/{id}") { e ->
                    ChatScreen(
                        model, e.arg("id"), places, unsent, onBack = { nav.popBackStack() },
                        onOpenSubagent = { root, child -> nav.navigate("subagent/" + enc(root) + "/" + enc(child)) },
                        onBrowseFiles = { agent, cwd -> nav.navigate("project/" + enc(agent) + "/" + enc(cwd)) },
                        onOpenChat = { nav.openChat(it) },
                        team = team,
                        onOpenTeamThread = { tid ->
                            rootTab = "team"
                            nav.openTeamThread(tid)
                        },
                    )
                }
                composable("subagent/{root}/{child}") { e ->
                    val root = e.arg("root")
                    SubagentScreen(model, root, e.arg("child"), onBack = { nav.popBackStack() }, onOpenSubagent = { child -> nav.navigate("subagent/" + enc(root) + "/" + enc(child)) })
                }
                composable("new") {
                    NewSessionScreen(model, newSession, onBack = { nav.popBackStack() }, onBrowse = { nav.navigate("browse") }, onCreated = { nav.openChat(it) })
                }
                composable("browse?path={path}", arguments = listOf(navArgument("path") { type = NavType.StringType; nullable = true; defaultValue = null })) { e ->
                    val path = e.arguments?.getString("path")
                    FolderBrowserScreen(
                        model, newSession, path, onBack = { nav.popBackStack() },
                        onOpenFolder = { nav.navigate("browse?path=" + enc(it)) }, onCreated = { nav.openChat(it) },
                    )
                }
                composable("project/{agent}/{path}") { e ->
                    val agent = e.arg("agent")
                    ProjectFolderScreen(model, agent, e.arg("path"), onBack = { nav.popBackStack() }, onOpenFolder = { nav.navigate("project/" + enc(agent) + "/" + enc(it)) })
                }
                composable("settings") {
                    SettingsScreen(
                        model,
                        onBack = { nav.popBackStack() },
                        onScan = { nav.navigate("scan") },
                        onReplayIgnition = {
                            nav.popBackStack()
                            showIgnition = true
                        },
                    )
                }
                composable("scan") {
                    ScannerScreen(
                        onResult = { info ->
                            model.hooks.haptic(Haptic.Success)
                            model.pair(info)
                            nav.popBackStack("list", inclusive = false)
                        },
                        onBack = { nav.popBackStack() },
                    )
                }
            }
        }

        val showTabBar = ready && !showGate && teamAvailable && backEntry?.destination?.route == "list" && !rootSearchOpen
        AnimatedVisibility(
            visible = showTabBar,
            modifier = Modifier.align(Alignment.BottomStart).dockInsets().padding(start = 12.dp),
            enter = Motion.popEnter(reduced),
            exit = Motion.popExit(reduced),
        ) {
            FloatingRootTabBar(
                selected = rootTab,
                teamBadge = teamBoard.needsYouCount,
                onSelect = { rootTab = it },
            )
        }

        AnimatedVisibility(
            visible = showGate,
            enter = fadeIn(layoutF),
            exit = if (reduced) fadeOut(layoutF) else scaleOut(layoutF, targetScale = 1.04f) + fadeOut(layoutF),
        ) {
            TailnetBootGate(
                status = tailnetState?.status ?: TailnetStatus.Stopped,
                onRetry = { model.retryTailnet() },
                onOpenSettings = { nav.navigate("settings") },
                onContinueAnyway = { model.dismissTailnetGate() },
                onConnectedDone = { model.dismissTailnetGate() },
            )
        }
        if (showIgnition) {
            IgnitionOverlay(
                agents = state.agents,
                onComplete = { showIgnition = false },
            )
        }
        ToastOverlay()
    }
}

/** Floating Liquid Glass Chats | Team tab pill (mirrors iOS 26 floating TabView alongside trailing Search circle). */
@Composable
private fun FloatingRootTabBar(
    selected: String,
    teamBadge: Int,
    onSelect: (String) -> Unit,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    Row(
        Modifier
            .height(52.dp)
            .glass(LeashShapes.capsule, interactive = true, blur = true)
            .padding(4.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RootTabButton(
            label = TeamStrings.chats,
            icon = if (selected == "chats") Icons.Rounded.ChatBubble else Icons.Rounded.ChatBubbleOutline,
            selected = selected == "chats",
            badge = 0,
            onClick = {
                if (selected != "chats") {
                    haptics.touch(Haptic.Selection)
                    onSelect("chats")
                }
            },
        )
        RootTabButton(
            label = TeamStrings.team,
            icon = Icons.Rounded.Groups,
            selected = selected == "team",
            badge = teamBadge,
            onClick = {
                if (selected != "team") {
                    haptics.touch(Haptic.Selection)
                    onSelect("team")
                }
            },
        )
    }
}

@Composable
private fun RootTabButton(
    label: String,
    icon: ImageVector,
    selected: Boolean,
    badge: Int,
    onClick: () -> Unit,
) {
    val c = Leash.colors
    Row(
        Modifier
            .height(44.dp)
            .clip(LeashShapes.capsule)
            .background(if (selected) c.accent.copy(alpha = 0.16f) else androidx.compose.ui.graphics.Color.Transparent)
            .pressable(scale = PressScale.Compact, onClick = onClick)
            .padding(horizontal = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.size(18.dp), tint = if (selected) c.accent else c.textSecondary)
        Text(
            label,
            style = if (selected) Leash.type.subheadline.semibold() else Leash.type.subheadline.medium(),
            color = if (selected) c.accent else c.textSecondary,
            maxLines = 1,
        )
        if (badge > 0) {
            Box(
                Modifier
                    .clip(CircleShape)
                    .background(c.attention)
                    .padding(horizontal = 5.dp, vertical = 1.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    if (badge > 99) "99+" else badge.toString(),
                    style = Leash.type.caption2.semibold().tabular(),
                    color = c.onAccent,
                    maxLines = 1,
                )
            }
        }
    }
}

/** Shows a conversation with the list under it (replacing whatever was stacked above the list). */
private fun NavController.openChat(id: String) {
    navigate("chat/" + enc(id)) { popUpTo("list") }
}

/** Shows a Team thread with the root tabs under it (replacing whatever was stacked above the list). */
private fun NavController.openTeamThread(id: String) {
    navigate("team/" + enc(id)) { popUpTo("list") }
}
