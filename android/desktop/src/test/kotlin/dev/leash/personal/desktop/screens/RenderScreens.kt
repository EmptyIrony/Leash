package dev.leash.personal.desktop.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerButton
import androidx.compose.ui.input.pointer.PointerButtons
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.UnsupportedThoughtTranslationBackend
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalTitleBar
import dev.leash.personal.desktop.app.TitleBar
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.ui.DesktopTheme
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.system.exitProcess
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import kotlinx.coroutines.withTimeout
import org.jetbrains.skia.EncodedImageFormat

private const val WIDTH = 1100
private const val HEIGHT = 860
// enough frames for the overlays' enter animations to settle
private const val FRAMES = 40
private const val FRAME_NANOS = 16_000_000L

private val locales = listOf("en" to Locale.US, "zh" to Locale.SIMPLIFIED_CHINESE)

/**
 * `:desktop:renderScreens`: every [screens] entry off-screen at 1100x860, light and dark, en and zh, each on a fresh model
 * connected to the demo bridge. Args: the output directory, then an optional comma-separated list of screen names.
 */
fun main(args: Array<String>) {
    val out = File(args.getOrElse(0) { "build/screens" }).apply { mkdirs() }
    val only = args.getOrElse(1) { "" }.split(',').map { it.trim() }.filter { it.isNotEmpty() }.toSet()
    val picked = screens.filter { only.isEmpty() || it.name in only }
    require(picked.isNotEmpty()) { "no registered screen is named $only" }

    // the model is confined to one thread, as on the Swing thread in the app
    val modelThread = Executors.newSingleThreadExecutor { r -> Thread(r, "demo-model").apply { isDaemon = true } }.asCoroutineDispatcher()
    for (spec in picked) {
        val scope = CoroutineScope(SupervisorJob() + modelThread)
        val shell = runBlocking(modelThread) { demoShell(scope, spec) }
        for ((tag, locale) in locales) {
            Locale.setDefault(locale)
            for (dark in listOf(false, true)) {
                val file = File(out, "${spec.name}-$tag-${if (dark) "dark" else "light"}.png")
                file.writeBytes(renderPng(dark, spec.waitMs, spec.drag, spec.menuAt) { spec.content(shell) })
                println("rendered ${file.absolutePath}")
            }
        }
        scope.cancel()
    }
    modelThread.close()
    exitProcess(0)
}

/**
 * A shell on a model on the demo bridge, connected with the conversations listed, then driven by the screen's
 * [ScreenSpec.prepare]. No cold-boot ignition and no window preferences on disk.
 */
private suspend fun demoShell(scope: CoroutineScope, spec: ScreenSpec): DesktopShell {
    val own = spec.shell?.invoke(scope)
    val model = own?.model ?: desktopModel(
        scope, InMemorySettingsStore(Settings(useDemo = true)), translation = spec.translation ?: UnsupportedThoughtTranslationBackend,
    )
    model.start()
    withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
    delay(500)   // the quota and agent calls that follow ready
    val shell = own ?: DesktopShell(model, scope, coldIgnition = false)
    spec.prepare(shell)
    return shell
}

/**
 * Effects run on the Swing thread between frames, as in the app's window. ImageComposeScene's default
 * (Dispatchers.Unconfined) runs a snapshotFlow collector inside the frame that changed it, so a scroll from one lands in
 * the middle of measuring ("performMeasureAndLayout called during measure layout") and the scene stops animating.
 */
@OptIn(ExperimentalComposeUiApi::class)
private fun renderPng(dark: Boolean, waitMs: Long, drag: Pair<Offset, Offset>?, menuAt: Offset?, content: @Composable () -> Unit): ByteArray = runBlocking(Dispatchers.Swing) {
    val titleBar = TitleBar().apply { fused = true }
    val scene = ImageComposeScene(
        width = WIDTH, height = HEIGHT, density = Density(1f), coroutineContext = Dispatchers.Swing,
        // as in the app's window: no native title bar, the window's buttons in the top row
        content = { DesktopTheme(dark) { CompositionLocalProvider(LocalTitleBar provides titleBar) { content() } } },
    )
    try {
        var t = 0L
        suspend fun frames(n: Int) = repeat(n) {
            scene.render(t)
            t += FRAME_NANOS
            yield()   // the effects that frame dispatched
        }
        frames(FRAMES)
        if (waitMs > 0) {
            delay(waitMs)
            frames(FRAMES)
        }
        if (drag != null) {
            val down = PointerButtons(isPrimaryPressed = true)
            scene.sendPointerEvent(PointerEventType.Press, drag.first, buttons = down, button = PointerButton.Primary)
            scene.sendPointerEvent(PointerEventType.Move, (drag.first + drag.second) / 2f, buttons = down)
            scene.sendPointerEvent(PointerEventType.Move, drag.second, buttons = down)
            scene.sendPointerEvent(PointerEventType.Release, drag.second, button = PointerButton.Primary)
            frames(4)
        }
        if (menuAt != null) {
            scene.sendPointerEvent(PointerEventType.Move, menuAt)
            scene.sendPointerEvent(PointerEventType.Press, menuAt, buttons = PointerButtons(isSecondaryPressed = true), button = PointerButton.Secondary)
            frames(2)
            scene.sendPointerEvent(PointerEventType.Release, menuAt, button = PointerButton.Secondary)
            delay(300)   // it looks at the disk first
            frames(FRAMES)
        }
        val png = scene.render(t).encodeToData(EncodedImageFormat.PNG) ?: error("PNG encoding failed")
        png.bytes
    } finally {
        scene.close()
    }
}
