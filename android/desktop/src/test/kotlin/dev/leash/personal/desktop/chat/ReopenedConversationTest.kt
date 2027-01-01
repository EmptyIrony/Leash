package dev.leash.personal.desktop.chat

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.screens.ProjectScreens
import dev.leash.personal.desktop.soak.SoakBridge
import dev.leash.personal.desktop.ui.DesktopTheme
import java.io.File
import java.lang.ref.WeakReference
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A conversation left so long ago that its transcript was let go: opened again it is whole, and its selection did not hold the old one. */
@OptIn(ExperimentalComposeUiApi::class)
class ReopenedConversationTest {
    private class Root(private val shell: DesktopShell) : PointerScene() {
        override val scene = ImageComposeScene(1100, 1400, Density(1f), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(false) { CompositionLocalProvider(LocalClipboard provides clipboard) { DesktopRoot(shell) } }
        }

        suspend fun open(id: String) {
            shell.navigation.openConversation(id)
            withTimeout(8_000) { while (shell.model.existingStore(id)?.let { it.entries.isNotEmpty() && !it.loading } != true) { frames(1); delay(5) } }
        }

        suspend fun selectIn(id: String) {
            open(id)
            withTimeout(8_000) { while (!shows("Result 1") || !shows("Before")) { frames(2); delay(10) } }
            frames(40)
            drag(start("Result 1"), end("Before"))
            val copied = copy()
            assertTrue("$id: $copied", copied != null && copied.startsWith("Result 1\n") && "fun f" in copied && copied.endsWith("Before"))
        }

        fun store(id: String): WeakReference<ChatStore> = WeakReference(shell.model.existingStore(id))
    }

    @Test
    fun itShowsItsTranscriptAgainAndIsSelectedInAndTheOldStoreIsGone() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val bridge = SoakBridge(scope, listOf(ProjectScreens.sampleProject()), turns = 1)
        val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), bridge, demoLink = { bridge })
        val root = Root(DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json")))
        try {
            model.start()
            withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
            // the chat view's own effects and drop target hold the first conversation they were made for; this is about another one
            root.open("soak-30")
            root.selectIn("soak-1")
            val old = root.store("soak-1")
            assertNotNull(old.get())
            for (n in 2..24) root.open("soak-$n")
            withTimeout(10_000) { while (model.existingStore("soak-1") != null) { root.frames(2); delay(50) } }
            root.frames(20)
            withTimeout(10_000) { while (old.get() != null) { System.gc(); root.frames(2); delay(50) } }
            assertNull(old.get())
            root.selectIn("soak-1")
        } finally {
            root.scene.close()
            scope.cancel()
        }
    }
}
