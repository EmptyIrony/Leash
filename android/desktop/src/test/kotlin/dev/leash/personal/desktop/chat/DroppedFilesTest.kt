package dev.leash.personal.desktop.chat

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTransferAction
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.scene.ComposeScene
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.screens.ProjectScreens
import dev.leash.personal.desktop.soak.SoakBridge
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.desktop.welcome.LocalWelcomeEnvironment
import dev.leash.personal.desktop.welcome.WelcomeEnvironment
import java.awt.datatransfer.DataFlavor
import java.awt.datatransfer.Transferable
import java.awt.dnd.DnDConstants
import java.awt.dnd.DropTarget
import java.awt.dnd.DropTargetDropEvent
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** One pane shows one conversation after the other: a file dropped on the composer goes with the one that is open. */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
class DroppedFilesTest {
    @get:Rule val folder = TemporaryFolder()

    internal open class Root(private val shell: DesktopShell, welcome: WelcomeEnvironment = WelcomeEnvironment.Windows) : PointerScene() {
        override val scene = ImageComposeScene(1100, 900, Density(1f), coroutineContext = Dispatchers.Swing) {
            DesktopTheme(false) {
                CompositionLocalProvider(LocalClipboard provides clipboard, LocalWelcomeEnvironment provides welcome) { DesktopRoot(shell) }
            }
        }

        suspend fun open(id: String) {
            shell.navigation.openConversation(id)
            withTimeout(8_000) { while (shell.model.existingStore(id)?.let { it.entries.isNotEmpty() && !it.loading } != true) { frames(1); delay(5) } }
            frames(20)
        }

        private fun composer(): Offset {
            fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
            val field = scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }.filter { SemanticsActions.SetText in it.config }.maxBy { it.positionInWindow.y }
            return field.boundsInWindow.center
        }

        /** What Windows tells the window when [file] is let go over the composer. */
        fun drop(file: File): Boolean {
            val inner = ImageComposeScene::class.java.getDeclaredField("scene").apply { isAccessible = true }.get(scene) as ComposeScene
            val at = composer()
            val make = DragAndDropEvent::class.java.declaredConstructors.minBy { it.parameterCount }.apply { isAccessible = true }
            val event = make.newInstance(DragAndDropTransferAction.Copy, FileDrop.of(file), at.packedValue) as DragAndDropEvent
            val node = inner.rootDragAndDropNode
            if (!node.acceptDragAndDropTransfer(event)) return false
            node.onStarted(event)
            node.onEntered(event)
            node.onMoved(event)
            return node.onDrop(event).also { node.onEnded(event) }
        }
    }

    /** Without a screen there is no DropTarget to make one for, so it is made without its constructor. */
    private class FileDrop private constructor() : DropTargetDropEvent(DropTarget().dropTargetContext, java.awt.Point(), DnDConstants.ACTION_COPY, DnDConstants.ACTION_COPY) {
        private lateinit var file: File
        override fun getTransferable(): Transferable = object : Transferable {
            override fun getTransferDataFlavors() = arrayOf(DataFlavor.javaFileListFlavor)
            override fun isDataFlavorSupported(flavor: DataFlavor) = flavor == DataFlavor.javaFileListFlavor
            override fun getTransferData(flavor: DataFlavor): Any = listOf(file)
        }

        companion object {
            fun of(file: File): FileDrop {
                val unsafe = sun.misc.Unsafe::class.java.getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null) as sun.misc.Unsafe
                return (unsafe.allocateInstance(FileDrop::class.java) as FileDrop).also { it.file = file }
            }
        }
    }

    @Test
    fun aFileDroppedAfterAnotherConversationWasOpenedGoesThere() = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val bridge = SoakBridge(scope, listOf(ProjectScreens.sampleProject()), turns = 1)
        val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), bridge, demoLink = { bridge })
        val root = Root(DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json")))
        suspend fun dropped(name: String) {
            assertTrue(root.drop(folder.newFile(name).apply { writeText("hello") }))
            withTimeout(5_000) { while (!root.shows(name)) { root.frames(2); delay(10) } }
        }
        try {
            model.start()
            withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
            root.open("soak-1")
            dropped("first.txt")
            root.open("soak-2")
            assertFalse(root.shows("first.txt"))
            dropped("second.txt")
            assertFalse(root.shows("first.txt"))
            root.open("soak-1")
            assertFalse(root.shows("second.txt"))
        } finally {
            root.scene.close()
            scope.cancel()
        }
    }
}
