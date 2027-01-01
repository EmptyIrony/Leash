package dev.leash.personal.desktop.soak

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.WindowPosition
import androidx.compose.ui.window.WindowState
import androidx.compose.ui.window.application
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.DemoScript
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopSettingsRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.InspectorTab
import dev.leash.personal.desktop.app.KeepFieldWhileHidden
import dev.leash.personal.desktop.app.LocalTitleBar
import dev.leash.personal.desktop.app.RestWhileMinimized
import dev.leash.personal.desktop.app.SurviveLostGpu
import dev.leash.personal.desktop.app.TeamTab
import dev.leash.personal.desktop.app.TitleBar
import dev.leash.personal.desktop.app.WindowChrome
import dev.leash.personal.desktop.screens.ProjectScreens
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.design.Leash
import java.awt.Component
import java.awt.Container
import java.awt.event.MouseEvent
import java.awt.event.MouseWheelEvent
import java.io.File
import kotlin.system.exitProcess
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull

/**
 * `:desktop:soak`: the app's real window, far off the screen and never focused, on the [SoakBridge].
 *
 * - `leaks`: the same round of use over and over (new long conversations opened, scrolled and left, answers streamed, pictures,
 *   files and diffs, projects and tasks, every page and sheet, the window hidden and minimised, the bridge lost), and after
 *   each round what is still held once everything is closed and collected. It has to level off.
 * - `cpu`: what the process spends in each state, and how even the frames are while it scrolls and streams.
 * - `visit`: a little of everything and then a minute of rest, to look at the process from outside.
 *
 * Nothing of the user's is touched: settings in memory, `user.home` and the workspace config in a folder of its own, no tray,
 * no toasts.
 */
fun main(args: Array<String>) {
    val mode = args.getOrElse(0) { "leaks" }
    val rounds = args.getOrElse(1) { "20" }.toInt()
    val out = File(args.getOrElse(2) { "build/soak" }).apply { mkdirs() }
    val home = File(out, "home").apply { mkdirs() }
    System.setProperty("user.home", home.absolutePath)
    println("soak pid=" + ProcessHandle.current().pid())
    val log = File(out, "$mode.txt").apply { delete() }
    fun say(s: String) { println(s); log.appendText(s + "\n") }

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val projects = (1..4).map { n ->
        val p = ProjectScreens.sampleProject()
        p.copy(
            id = "proj-$n", name = "Project $n", coordinator = p.coordinator.copy(sessionId = "coord-$n"),
            tasks = p.tasks.map { it.copy(id = it.id + "-$n", sessionId = it.sessionId + "-$n", running = it.running && n == 1) },
        )
    }
    val bridge = SoakBridge(scope, projects, turns = Integer.getInteger("soak.turns", 60), quietTeam = mode != "leaks")
    val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true, ignitionEnabled = false, teamSampleBoard = false)), bridge, demoLink = { bridge })
    val shell = DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File(home, "workspace.json"))
    var visible by mutableStateOf(true)
    var settings by mutableStateOf(false)
    val window = WindowState(position = WindowPosition(OFF_SCREEN.dp, 100.dp), size = DpSize(1400.dp, 900.dp))
    model.start()
    application(exitProcessOnExit = false) {
        Window(onCloseRequest = ::exitApplication, state = window, visible = visible, title = "Leash soak", focusable = false) {
            val frame = this.window
            val titleBar = remember { TitleBar() }
            DesktopTheme(dark = false) {
                WindowChrome(frame, titleBar, Desk.colors.sunkenBg, Leash.colors.textPrimary, dark = false)
                if (System.getProperty("soak.old") == null) RestWhileMinimized(frame)
                SurviveLostGpu(frame)
                KeepFieldWhileHidden(frame)
                CompositionLocalProvider(LocalTitleBar provides titleBar) { DesktopRoot(shell) }
            }
            LaunchedEffect(Unit) {
                scope.launch {
                    val run = SoakRun(shell, bridge, frame, ::say, out, { visible = it }, { window.isMinimized = it }, { settings = it })
                    try {
                        model.activityChanged(true, inView = true)
                        withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
                        delay(1500)
                        when (mode) {
                            "cpu" -> run.cpu(args.getOrElse(3) { "" })
                            "visit" -> run.visit()
                            else -> run.leaks(rounds, args.getOrElse(3) { "" })
                        }
                    } catch (e: Throwable) {
                        say("failed: " + e.stackTraceToString())
                        exitProcess(1)
                    }
                    exitProcess(0)
                }
            }
        }
        if (settings) {
            Window(onCloseRequest = {}, state = WindowState(position = WindowPosition(OFF_SCREEN.dp, 100.dp), size = DpSize(560.dp, 600.dp)), focusable = false) {
                DesktopTheme(dark = false) { DesktopSettingsRoot(shell) }
            }
        }
    }
}

private const val OFF_SCREEN = -6000

/** Not in [SoakProbe], which the installed app's runtime cannot load. */
internal fun findComponent(root: Component, test: (Component) -> Boolean): Component? =
    if (test(root)) root else (root as? Container)?.components?.firstNotNullOfOrNull { findComponent(it, test) }

private class SoakRun(
    private val shell: DesktopShell,
    private val bridge: SoakBridge,
    private val window: Component,
    private val say: (String) -> Unit,
    private val out: File,
    private val show: (Boolean) -> Unit,
    private val minimize: (Boolean) -> Unit,
    private val settings: (Boolean) -> Unit,
) {
    private val nav = shell.navigation
    private val model = shell.model
    private val jobs = shell.scope.coroutineContext[Job]!!
    private var next = 0

    private suspend fun open(id: String) {
        nav.openConversation(id)
        loaded(id)
    }

    private suspend fun loaded(id: String) {
        withTimeoutOrNull(8_000) { while (model.existingStore(id)?.let { it.entries.isNotEmpty() && !it.loading } != true) delay(20) } ?: error("$id did not load")
        delay(250)
    }

    private fun wheel(clicks: Int, x: Int = 800, y: Int = 400) {
        val target = findComponent(window) { it.mouseWheelListeners.isNotEmpty() } ?: error("nothing takes the wheel")
        val now = System.currentTimeMillis()
        target.dispatchEvent(MouseEvent(target, MouseEvent.MOUSE_MOVED, now, 0, x, y, 0, false))
        target.dispatchEvent(MouseWheelEvent(target, MouseEvent.MOUSE_WHEEL, now, 0, x, y, 0, false, MouseWheelEvent.WHEEL_UNIT_SCROLL, 3, clicks))
    }

    private suspend fun scroll(steps: Int, clicks: Int, everyMs: Long = 30) = repeat(steps) { wheel(clicks); delay(everyMs) }

    private fun home() {
        nav.showInspector = false
        nav.clearInspectorTarget()
        nav.select(null)
    }

    /** What one round does, part by part: a part that turns out to hold something can be repeated alone (`leaks 10 <out> settings`). */
    private val parts: List<Pair<String, suspend (Int) -> Unit>> = listOf(
        "conversations" to { _ ->
            repeat(5) {
                bridge.newest = ++next
                open("soak-$next")
                scroll(20, -6)
                scroll(5, 8)
            }
            bridge.stream("soak-$next", 400, 8)
        },
        // one from long ago, with the panel: diff, files, a picture
        "panel" to { _ ->
            open("soak-" + maxOf(1, next - 23))
            nav.inspectorTab = InspectorTab.Changes
            nav.showInspector = true
            delay(300)
            for (f in listOf("/src/Parser.kt", "/docs/flow.png", "/docs/big-shot.png", "/docs/spec.pdf")) { nav.inspectFile(DemoScript.PROJECT + f); delay(250) }
            nav.openSplitView("soak-" + maxOf(1, next))
            delay(300)
            nav.showInspector = false
        },
        "demo" to { _ -> for (id in listOf("demo-refactor", "demo-files", "demo-changes", "demo-subagent")) { nav.openConversation(id); delay(200) } },
        "projects" to { n ->
            for (p in 1..4) {
                nav.openProject("proj-$p")
                loaded("coord-$p")
                bridge.pushProjects()
                for (t in listOf("t-rev-1-$p", "t-done-${1 + n % 49}-$p", "t-work-1-$p")) { shell.projectDrafts("proj-$p").openTask(t); delay(150) }
                shell.projectDrafts("proj-$p").closeTask()
            }
        },
        "pages" to { _ ->
            nav.openTeam(TeamTab.Board); delay(300)
            nav.openTeam(TeamTab.Schedules); delay(200)
            nav.openUsage(); delay(400)
            nav.showQuota = true; delay(400); nav.showQuota = false; delay(200)
            nav.showDailyReceipt = true; delay(400); nav.showDailyReceipt = false; delay(200)
            nav.showQuickSwitcher = true; delay(300); nav.showQuickSwitcher = false; delay(200)
            nav.showNew = true; delay(400); nav.showNew = false; delay(200)
        },
        "settings" to { _ -> settings(true); delay(500); settings(false); delay(200) },
        "window" to { _ ->
            show(false); delay(200); show(true); delay(300)
            minimize(true); delay(300); minimize(false); delay(300)
        },
        "link" to { _ ->
            model.link.disconnect(); delay(150); model.link.ensureConnected()
            withTimeout(5_000) { model.state.first { it.agentReady && it.isConnected } }
            delay(300)
        },
    )

    private suspend fun round(n: Int, only: String) {
        if (only.isEmpty()) parts.forEach { (_, part) -> part(n) }
        else parts.first { it.first == only }.let { (_, part) -> repeat(10) { part(n * 10 + it) } }
    }

    suspend fun leaks(rounds: Int, only: String) {
        var first: Map<String, Pair<Long, Long>>? = null
        var last = emptyMap<String, Pair<Long, Long>>()
        for (n in 0..rounds) {
            val t = System.nanoTime()
            if (n > 0) round(n, only)
            home()
            delay(1_500)   // detaching, exit animations
            withContext(Dispatchers.IO) { SoakProbe.collect() }
            last = withContext(Dispatchers.IO) { SoakProbe.histogram() }
            if (n == WARM) first = last
            if (n % 5 == 0) say(withContext(Dispatchers.IO) { SoakProbe.gpu() })
            say("round=$n took=${(System.nanoTime() - t) / 1_000_000_000}s stores=${last["dev.leash.personal.core.ChatStore"]?.first ?: 0} " + SoakProbe.line(jobs) + " " +
                WATCHED.joinToString(" ") { c -> c.substringAfterLast('.') + "=" + (last[c]?.first ?: 0) })
        }
        say("grew between round $WARM and $rounds (class, instances, KB):")
        val from = first ?: return
        last.mapNotNull { (k, v) -> val b = from[k] ?: (0L to 0L); if (v.first > b.first) Triple(k, v.first - b.first, v.second - b.second) else null }
            .sortedByDescending { it.third }.take(45).forEach { say("  ${it.first} +${it.second} +${it.third / 1024}") }
        File(out, "histogram.txt").writeText(last.entries.sortedByDescending { it.value.second }.joinToString("\n") { "${it.value.second} ${it.value.first} ${it.key}" })
        runCatching { File(out, "native.txt").writeText(SoakProbe.command("vmNativeMemory", "summary")) }
    }

    /** Something of everything, then a minute of nothing: for the installed app's runtime, which cannot look at itself. */
    suspend fun visit() {
        for (n in 1..2) parts.forEach { (_, part) -> part(n) }
        home()
        say("resting")
        delay(60_000)
        say("still running")
    }

    suspend fun cpu(only: String) {
        val layer = SoakProbe.layer(window) ?: error("no layer")
        val frames = SoakProbe.Frames(layer)
        val pictures = System.getProperty("soak.pictures") != null
        suspend fun state(name: String, settleMs: Long = 5_000, block: suspend () -> Unit = { delay(10_000) }) {
            if (only.isNotEmpty() && only !in name) return
            delay(settleMs)
            say(SoakProbe.measure(name, frames, block))
            if (pictures) {
                say("    changes: " + SoakProbe.restless(1_000))
                SoakProbe.picture(layer, File(out, name.trim().replace(Regex("[^a-z]+"), "-") + ".png"))
            }
        }
        open("soak-1"); scroll(40, -6); scroll(40, 6); bridge.stream("soak-1", 300, 8)   // compiled by now
        home(); state("home, idle")
        say("  " + SoakProbe.line(jobs) + " " + withContext(Dispatchers.IO) { SoakProbe.gpu() })
        open("soak-2"); state("conversation, idle")
        bridge.turn("soak-2", true); state("conversation, turn running"); bridge.turn("soak-2", false)
        nav.openProject("proj-2"); loaded("coord-2"); state("project, nothing running")
        nav.openUsage(); state("usage, idle")
        nav.openTeam(TeamTab.Board); state("team, idle")
        bridge.busy = true; bridge.pushProjects()
        nav.openProject("proj-1"); loaded("coord-1"); state("project, tasks running")
        show(false); model.activityChanged(false, inView = false); state("  the same, in the tray")
        show(true); model.activityChanged(true, inView = true); delay(500)
        minimize(true); model.activityChanged(false, inView = false); state("  the same, minimised")
        frames.take()
        val restored = System.nanoTime()
        minimize(false); model.activityChanged(true, inView = true); delay(500)
        frames.take().first.firstOrNull()?.let { say("  its first frame came " + (it - restored) / 1_000_000 + " ms after it was asked for") }
        bridge.busy = false; bridge.pushProjects()
        // the demo's conversations go on working in the sidebar from here
        nav.openUsage(); state("usage, others working")
        open("soak-1"); state("conversation, others working")
        open("soak-3")
        state("streaming", 2_000) { bridge.stream("soak-3", 1200, 12) }
        open("soak-4")
        state("scrolling", 2_000) { scroll(250, -4, 20); scroll(250, 4, 20) }
        open("soak-5")
        state("scrolling (again)", 2_000) { scroll(250, -4, 20); scroll(250, 4, 20) }
        say(SoakProbe.line(jobs) + " " + withContext(Dispatchers.IO) { SoakProbe.gpu() })
        runCatching { File(out, "native-cpu.txt").writeText(SoakProbe.command("vmNativeMemory", "summary")) }
    }

    private companion object {
        /** By then every screen was there once and the caches with a limit are full. */
        const val WARM = 4
        val WATCHED = listOf(
            "kotlinx.coroutines.StandaloneCoroutine", "androidx.compose.ui.node.LayoutNode", "androidx.compose.runtime.RecomposeScopeImpl",
            "org.jetbrains.skia.impl.Managed\$CleanerThunk", "dev.leash.personal.core.MessageItem", "dev.leash.personal.core.ToolItem",
        )
    }
}