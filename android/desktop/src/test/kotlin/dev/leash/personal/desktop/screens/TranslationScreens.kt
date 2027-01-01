package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.ThoughtTranslationBackend
import dev.leash.personal.core.TranslationAvailability
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.settings.ThoughtTranslationSection
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.ui.chat.ThoughtRow
import java.io.IOException
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay

/** Thought translation: the settings section in its states, and thoughts as the transcript shows them. */
internal object TranslationScreens {
    private const val SIZE = 51_934_991L

    /** No model and no network: the states are played; the Chinese is what the en-zh model really wrote. */
    private class PlayedBackend(private var installed: Boolean, private val download: suspend ((Float) -> Unit) -> Unit = {}) : ThoughtTranslationBackend {
        override suspend fun isModelDownloaded(targetLanguage: String) =
            if (installed) TranslationAvailability.Installed else TranslationAvailability.DownloadRequired
        override suspend fun downloadModel(targetLanguage: String) = Unit
        override suspend fun downloadModel(targetLanguage: String, onProgress: (Float) -> Unit) {
            download(onProgress)
            installed = true
        }
        override suspend fun translate(text: String, targetLanguage: String): String = TRANSLATED[text] ?: awaitCancellation()
        override fun modelSize(targetLanguage: String): Long = SIZE
        override suspend fun storedBytes(): Long = if (installed) SIZE else 0
    }

    val missing: ThoughtTranslationBackend = PlayedBackend(installed = false)
    val ready: ThoughtTranslationBackend = PlayedBackend(installed = true)
    val downloading: ThoughtTranslationBackend = PlayedBackend(installed = false) { progress -> progress(0.42f); awaitCancellation() }
    val failing: ThoughtTranslationBackend = PlayedBackend(installed = false) { throw IOException("no connection") }

    suspend fun turnOn(shell: DesktopShell) {
        off(shell)
        shell.model.setTranslateThoughts(true)
        delay(300)
    }

    /** Turned on, and every thought translated that can be, so each picture shows the same. */
    suspend fun translateThoughts(shell: DesktopShell) {
        turnOn(shell)
        val translator = shell.model.thoughtTranslator
        translator.translateIfNeeded(finished, live = false) {}
        translator.translateIfNeeded(streaming, live = true) {}
        delay(300)
        translator.translateIfNeeded(waiting, live = false) {}
        delay(100)
    }

    /** Off, with Chinese as the target whatever this machine's language is. */
    suspend fun off(shell: DesktopShell) {
        shell.model.setTranslateTargetLang("zh")
        delay(300)
    }

    @Composable
    fun Settings(shell: DesktopShell) {
        CompositionLocalProvider(LocalDesktopShell provides shell) {
            Box(Modifier.background(Desk.colors.canvas).width(560.dp).padding(20.dp)) { ThoughtTranslationSection() }
        }
    }

    private val finished = thought("**$HEADING**\n\n$FIRST\n\n- $ITEM\n- $TERMS")
    private val streaming = thought("$FIRST\n\nNow I'm looking at how the list decides which rows")
    private val waiting = thought("The commit looks good overall, though the naming is inconsistent.")

    private fun thought(text: String) = MessageItem(MessageItem.Role.Thought, text, null)

    /** A finished thought, one whose last paragraph still streams, and one that waits for its translation. */
    @Composable
    fun Thoughts(shell: DesktopShell) {
        val translator = shell.model.thoughtTranslator
        CompositionLocalProvider(LocalDesktopShell provides shell) {
            Column(Modifier.background(Desk.colors.canvas).width(720.dp).padding(24.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                ThoughtRow(finished, live = false, translateToTarget = true, translator = translator)
                ThoughtRow(streaming, live = true, translateToTarget = true, translator = translator)
                ThoughtRow(waiting, live = false, translateToTarget = true, translator = translator)
            }
        }
    }
}

private const val HEADING = "Refining the Scrolling Behavior"
private const val FIRST =
    "I'm now focusing on why the sidebar flickers when a new conversation arrives; the list seems to be rebuilt from scratch on every update."
private const val TERMS = "The race condition is gone, but the callback still fires twice."
private const val ITEM = "Let me check whether `SidebarRow` handles nested folders before I change the layout."

private val TRANSLATED = mapOf(
    HEADING to "完善滚动行为",
    FIRST to "我现在正关注当新对话到来时，侧边栏为何会闪烁；每次更新时，列表似乎都会从零开始重新构建。",
    "Let me check whether LEASHCODE0TOKEN handles nested folders before I change the layout." to "让我在更改布局之前，先检查 LEASHCODE0TOKEN 是否处理嵌套文件夹。",
    TERMS to "race condition 已经消失，但 callback 仍然会发射两次。",
)
