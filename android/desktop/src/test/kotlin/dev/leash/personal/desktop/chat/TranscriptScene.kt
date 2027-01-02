package dev.leash.personal.desktop.chat

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.pointer.PointerButton
import androidx.compose.ui.input.pointer.PointerButtons
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerKeyboardModifiers
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.Clipboard
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.NativeClipboard
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.platform.asAwtTransferable
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.Settings
import dev.leash.personal.core.ThoughtTranslationBackend
import dev.leash.personal.core.UnsupportedThoughtTranslationBackend
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.draw
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.markdown.LocalLinkMenu
import dev.leash.personal.ui.markdown.LocalReturnFocus
import java.awt.datatransfer.DataFlavor
import java.io.File
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull

@OptIn(ExperimentalComposeUiApi::class)
internal class FakeClipboard : Clipboard {
    var text: String? = null
    var writes = 0
    override val nativeClipboard: NativeClipboard get() = error("the real clipboard is not for tests")
    override suspend fun getClipEntry(): ClipEntry? = null
    override suspend fun setClipEntry(clipEntry: ClipEntry?) {
        writes++
        text = clipEntry?.asAwtTransferable?.getTransferData(DataFlavor.stringFlavor) as String?
    }
}

/** An off-screen scene with a mouse and a keyboard. */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
internal abstract class PointerScene {
    abstract val scene: ImageComposeScene
    val clipboard = FakeClipboard()
    var t = 0L

    suspend fun frames(n: Int = 8) = repeat(n) {
        scene.draw(t)
        t += 16_000_000L
        yield()
    }

    private fun nodes(): List<SemanticsNode> {
        fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
        return scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }
    }

    fun shows(text: String): Boolean = place(text) != null

    /** Where [text] is drawn: the middle of its first and of its last letter. */
    fun place(text: String): Pair<Offset, Offset>? = nodes().firstNotNullOfOrNull { n ->
        val action = n.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action ?: return@firstNotNullOfOrNull null
        val out = mutableListOf<TextLayoutResult>()
        if (!action(out)) return@firstNotNullOfOrNull null
        val layout = out.first()
        // a path is drawn with characters one does not see
        val drawn = layout.layoutInput.text.text
        val seen = drawn.indices.filter { drawn[it].category != CharCategory.FORMAT }
        val at = seen.map { drawn[it] }.joinToString("").replace('\u00A0', ' ').indexOf(text).takeIf { it >= 0 } ?: return@firstNotNullOfOrNull null
        val a = layout.getBoundingBox(seen[at])
        val b = layout.getBoundingBox(seen[at + text.length - 1])
        // just inside the outer edges, so that the letters themselves are selected
        val o = n.positionInWindow
        o + Offset(a.left + 0.5f, a.center.y) to o + Offset(b.right - 0.5f, b.center.y)
    }

    /** The slanted parts of the text that has [text] in it. */
    fun italics(text: String): List<String> = nodes().firstNotNullOf { n ->
        val out = mutableListOf<TextLayoutResult>()
        n.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(out)
        val input = out.firstOrNull()?.layoutInput?.takeIf { text in it.text.text } ?: return@firstNotNullOf null
        assertFalse("the whole text is slanted: ${input.text}", input.style.fontStyle == FontStyle.Italic)
        input.text.spanStyles.filter { it.item.fontStyle == FontStyle.Italic }.sortedBy { it.start }.map { input.text.text.substring(it.start, it.end) }
    }

    fun start(text: String): Offset = assertNotNull("not on screen: $text", place(text)).let { place(text)!!.first }
    fun end(text: String): Offset = assertNotNull("not on screen: $text", place(text)).let { place(text)!!.second }
    fun middle(text: String): Offset = (start(text) + end(text)) / 2f

    /** The window bounds of the text node displaying [text]. */
    fun bounds(text: String): Rect = checkNotNull(nodes().firstNotNullOfOrNull { n ->
        val action = n.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action ?: return@firstNotNullOfOrNull null
        val out = mutableListOf<TextLayoutResult>()
        if (!action(out)) return@firstNotNullOfOrNull null
        val drawn = out.first().layoutInput.text.text
        val seen = drawn.filter { it.category != CharCategory.FORMAT }.replace('\u00A0', ' ')
        if (text in seen) n.boundsInWindow else null
    }) { "not on screen: $text" }

    fun event(type: PointerEventType, at: Offset, button: PointerButton? = null, primary: Boolean = false, secondary: Boolean = false, shift: Boolean = false) =
        scene.sendPointerEvent(
            type, at, timeMillis = t / 1_000_000L, buttons = PointerButtons(isPrimaryPressed = primary, isSecondaryPressed = secondary), button = button,
            keyboardModifiers = PointerKeyboardModifiers(isShiftPressed = shift),
        )

    suspend fun press(at: Offset, shift: Boolean = false) {
        event(PointerEventType.Move, at)
        frames(1)
        event(PointerEventType.Press, at, PointerButton.Primary, primary = true, shift = shift)
        frames(1)
    }

    suspend fun moveTo(from: Offset, to: Offset, steps: Int = 6) = repeat(steps) { i ->
        event(PointerEventType.Move, from + (to - from) * ((i + 1f) / steps), primary = true)
        frames(1)
    }

    suspend fun release(at: Offset) {
        event(PointerEventType.Release, at, PointerButton.Primary)
        frames(3)
    }

    suspend fun drag(from: Offset, to: Offset) {
        t += 1_000_000_000L   // not a double click with what came before
        press(from)
        moveTo(from, to)
        release(to)
    }

    suspend fun click(at: Offset, times: Int = 1, shift: Boolean = false) {
        t += 1_000_000_000L
        repeat(times) {
            press(at, shift)
            release(at)
        }
    }

    suspend fun rightClick(at: Offset) {
        t += 1_000_000_000L
        event(PointerEventType.Move, at)
        event(PointerEventType.Press, at, PointerButton.Secondary, secondary = true)
        frames(2)
        event(PointerEventType.Release, at, PointerButton.Secondary)
        delay(50)   // the menu's words are read from resources
        frames(20)
    }

    /** What Ctrl+C puts on the clipboard now; null when nothing was copied. */
    suspend fun copy(): String? {
        clipboard.text = null
        ctrl(Key.C)
        return clipboard.text
    }

    suspend fun selectAll() = ctrl(Key.A)

    private suspend fun ctrl(key: Key) {
        for (type in listOf(KeyEventType.KeyDown, KeyEventType.KeyUp)) scene.sendKeyEvent(KeyEvent(key, type, isCtrlPressed = true))
        frames(2)
    }
}

/** A transcript over a text field that stands for the composer. */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
internal class Chat(
    items: List<DisplayItem>, val width: Int = 900, val height: Int = 900, running: Boolean = false, motion: Boolean = false,
    translation: ThoughtTranslationBackend = UnsupportedThoughtTranslationBackend,
) : PointerScene() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
    val model = desktopModel(scope, InMemorySettingsStore(Settings()), translation = translation)
    private val shell = DesktopShell(model, scope, coldIgnition = false, workspaceConfig = File("build/no-workspace.json"))
    val opened = mutableListOf<String>()
    val store = ChatStore("s-select", model.thoughtTranslator).apply {
        loading = false
        attached = true
        items.forEach { d -> (d as? DisplayItem.User)?.let { entries.add(ChatEntry.Message(it.item)) } ?: (d as? DisplayItem.Answer)?.let { entries.add(ChatEntry.Message(it.item)) } }
        this.running = running
    }
    val list = LazyListState()
    var items by mutableStateOf(items)
    var version by mutableStateOf(1L)
    var pinned by mutableStateOf(true)
    var draft by mutableStateOf("")
    var composerFocused = false
    private val composer = FocusRequester()

    override val scene = ImageComposeScene(width, height, Density(1f), coroutineContext = Dispatchers.Swing) { Content(motion) }

    @Composable
    private fun Content(motion: Boolean) {
        DesktopTheme(dark = false) {
            CompositionLocalProvider(
                LocalDesktopShell provides shell,
                LocalAppModel provides model,
                LocalChatVersion provides version,
                LocalTranscript provides Transcript("claude", store.sessionId),
                LocalReduceMotion provides !motion,
                LocalClipboard provides clipboard,
                LocalUriHandler provides object : UriHandler { override fun openUri(uri: String) { opened += uri } },
                LocalOpenFile provides { opened += it },
                LocalLinkMenu provides DesktopLinkMenu({ store.sessionId }, { store.agent }),
                LocalReturnFocus provides { composer.requestFocus() },
            ) {
                Column {
                    DesktopTranscript(
                        model = model, state = AppState(), store = store, items = items, listState = list,
                        pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = 0, bottomInset = 12.dp,
                        blocked = false, agentReady = true, composerEnabled = true,
                        canUndoBase = true, canForkBase = true, onUndoTarget = {},
                        onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                        modifier = Modifier.weight(1f),
                    )
                    BasicTextField(draft, { draft = it }, Modifier.fillMaxWidth().focusRequester(composer).onFocusChanged { composerFocused = it.isFocused })
                    LaunchedEffect(Unit) { composer.requestFocus() }
                }
            }
        }
    }

    fun close() {
        scene.close()
        scope.cancel()
    }
}

internal fun answer(text: String, id: String = "a-1") = DisplayItem.Answer(MessageItem(MessageItem.Role.Agent, text, id))
internal fun user(text: String, id: String = "u-1") = DisplayItem.User(MessageItem(MessageItem.Role.User, text, id))

internal fun chat(
    vararg items: DisplayItem, width: Int = 900, height: Int = 900, running: Boolean = false, motion: Boolean = false,
    translation: ThoughtTranslationBackend = UnsupportedThoughtTranslationBackend, block: suspend Chat.() -> Unit,
) =
    runBlocking(Dispatchers.Swing) {
        val was = Locale.getDefault()
        Locale.setDefault(Locale.US)
        val chat = Chat(items.toList(), width, height, running, motion, translation)
        try {
            chat.frames()
            delay(50)
            chat.frames()
            chat.block()
        } finally {
            chat.close()
            Locale.setDefault(was)
        }
    }
