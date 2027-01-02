package dev.leash.personal.desktop.settings

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.WindowInfo
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.desktop.app.DesktopSettingsRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.draw
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.set_notif_off
import dev.leash.personal.desktop.res.set_notif_off_detail
import dev.leash.personal.desktop.res.set_notif_on
import dev.leash.personal.desktop.res.set_notif_open
import dev.leash.personal.desktop.ui.DesktopTheme
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import org.jetbrains.compose.resources.getString
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Settings > Notifications while the user has Leash's notifications switched off, or on again, in Windows. */
@OptIn(ExperimentalComposeUiApi::class)
class NotificationsSettingsTest {
    private class Focus : WindowInfo {
        override var isWindowFocused by mutableStateOf(true)
    }

    @Test
    fun itSaysWhatWindowsIsSetToAndLooksAgainWhenTheUserComesBack() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val shell = DesktopShell(desktopModel(scope, InMemorySettingsStore(Settings(useDemo = true))), scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json"))
        var windows = true   // Windows' switch: off
        val seen = MutableStateFlow(false)
        var looks = 0
        shell.notificationsOff = seen
        shell.lookAtNotifications = { looks++; seen.value = windows }
        val focus = Focus()
        val scene = ImageComposeScene(560, 1600, Density(1f), coroutineContext = Dispatchers.Swing) {
            CompositionLocalProvider(LocalWindowInfo provides focus) { DesktopTheme(false) { DesktopSettingsRoot(shell, SettingsTab.General) } }
        }
        try {
            var t = 0L
            suspend fun frames(n: Int = 30) = repeat(n) {
                scene.draw(t)
                t += 16_000_000L
                delay(1)
            }
            fun texts(n: SemanticsNode): List<String> = n.config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } + n.children.flatMap(::texts)
            fun shown() = scene.semanticsOwners.flatMap { texts(it.unmergedRootSemanticsNode) }
            val off = getString(Res.string.set_notif_off)
            val detail = getString(Res.string.set_notif_off_detail)
            frames()
            assertTrue("the button into Windows' settings", getString(Res.string.set_notif_open) in shown())
            assertTrue(shown().toString(), off in shown() && detail in shown())
            assertFalse(getString(Res.string.set_notif_on) in shown())

            // over to Windows' settings, and the switch there turned on
            focus.isWindowFocused = false
            frames()
            val before = looks
            windows = false
            frames(200)
            assertEquals("no looking while the user is elsewhere", before, looks)
            focus.isWindowFocused = true
            frames()
            assertEquals(before + 1, looks)
            assertFalse(off in shown() || detail in shown())
        } finally {
            scene.close()
            scope.cancel()
        }
    }
}
