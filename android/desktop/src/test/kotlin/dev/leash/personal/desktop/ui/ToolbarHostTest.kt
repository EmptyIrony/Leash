package dev.leash.personal.desktop.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.unit.Density
import dev.leash.personal.desktop.draw
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** A page's items in the window's toolbar, which is drawn elsewhere. */
class ToolbarHostTest {
    private val host = ToolbarHost()
    private var page by mutableStateOf<String?>("one")
    private var ready by mutableStateOf(false)
    private var drawn: Boolean? = null

    @Composable private fun Bar() = DesktopToolbarRow(host.spec) {}
    @Composable private fun Page(title: String, ready: Boolean) = DesktopToolbarItems(title) { drawn = ready }

    private fun window(test: suspend (frame: suspend () -> Unit) -> Unit) = runBlocking(Dispatchers.Swing) {
        val scene = ImageComposeScene(400, 100, Density(1f), coroutineContext = Dispatchers.Swing) {
            CompositionLocalProvider(LocalToolbarHost provides host) {
                DesktopTheme(false) {
                    Column {
                        Bar()
                        page?.let { Page(it, ready) }
                    }
                }
            }
        }
        var t = 0L
        try {
            test { scene.draw(t); t += 16_000_000L; yield() }
        } finally {
            scene.close()
        }
    }

    /** One page shows one conversation after the other; Home has no items of its own. */
    @Test fun theyGoWithThePageAlsoAfterItsTitleChanged() = window { frame ->
        repeat(3) { frame() }
        page = "two"
        repeat(3) { frame() }
        assertEquals("two", host.spec?.title)
        page = null
        repeat(3) { frame() }
        assertNull(host.spec?.title)
    }

    @Test fun whatTheyShowIsWhatThePageKnows() = window { frame ->
        repeat(3) { frame() }
        assertEquals(false, drawn)
        ready = true
        repeat(3) { frame() }
        assertEquals(true, drawn)
    }
}
