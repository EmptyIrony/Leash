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
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.graphics.toComposeImageBitmap
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.pointer.PointerButton
import androidx.compose.ui.input.pointer.PointerButtons
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.Clipboard
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.NativeClipboard
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.platform.FrameRecomposer
import androidx.compose.ui.platform.PlatformContext
import androidx.compose.ui.platform.asAwtTransferable
import androidx.compose.ui.scene.CanvasLayersComposeScene
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.Settings
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectNote
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.chat.AnswerView
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.markdown.LocalLinkMenu
import dev.leash.personal.ui.markdown.LocalReturnFocus
import java.awt.datatransfer.DataFlavor
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Text in the transcript is selected with the mouse and copied with Ctrl+C. The clipboard here is a fake one. */
@OptIn(ExperimentalComposeUiApi::class, InternalComposeUiApi::class)
class MessageSelectionTest {

    private class FakeClipboard : Clipboard {
        var text: String? = null
        var writes = 0
        override val nativeClipboard: NativeClipboard get() = error("the real clipboard is not for tests")
        override suspend fun getClipEntry(): ClipEntry? = null
        override suspend fun setClipEntry(clipEntry: ClipEntry?) {
            writes++
            text = clipEntry?.asAwtTransferable?.getTransferData(DataFlavor.stringFlavor) as String?
        }
    }

    /** A transcript over a text field that stands for the composer. */
    private inner class Chat(items: List<DisplayItem>, val height: Int = 900, running: Boolean = false, motion: Boolean = false) {
        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        private val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val clipboard = FakeClipboard()
        val opened = mutableListOf<String>()
        val store = ChatStore("s-select").apply {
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
        var t = 0L

        val scene = ImageComposeScene(900, height, Density(1f), coroutineContext = Dispatchers.Swing) { Content(motion) }

        @Composable
        private fun Content(motion: Boolean) {
            DesktopTheme(dark = false) {
                CompositionLocalProvider(
                    LocalAppModel provides model,
                    LocalChatVersion provides version,
                    LocalTranscript provides Transcript("claude", store.sessionId),
                    LocalReduceMotion provides !motion,
                    LocalClipboard provides clipboard,
                    LocalUriHandler provides object : UriHandler { override fun openUri(uri: String) { opened += uri } },
                    LocalOpenFile provides { opened += it },
                    LocalLinkMenu provides DesktopLinkMenu(model, store),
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

        suspend fun frames(n: Int = 8) = repeat(n) {
            scene.render(t)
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
            val at = layout.layoutInput.text.text.indexOf(text).takeIf { it >= 0 } ?: return@firstNotNullOfOrNull null
            val a = layout.getBoundingBox(at)
            val b = layout.getBoundingBox(at + text.length - 1)
            // just inside the outer edges, so that the letters themselves are selected
            val o = n.positionInWindow
            o + Offset(a.left + 0.5f, a.center.y) to o + Offset(b.right - 0.5f, b.center.y)
        }

        fun start(text: String): Offset = assertNotNull("not on screen: $text", place(text)).let { place(text)!!.first }
        fun end(text: String): Offset = assertNotNull("not on screen: $text", place(text)).let { place(text)!!.second }
        fun middle(text: String): Offset = (start(text) + end(text)) / 2f

        fun event(type: PointerEventType, at: Offset, button: PointerButton? = null, primary: Boolean = false, secondary: Boolean = false) =
            scene.sendPointerEvent(type, at, timeMillis = t / 1_000_000L, buttons = PointerButtons(isPrimaryPressed = primary, isSecondaryPressed = secondary), button = button)

        suspend fun press(at: Offset) {
            event(PointerEventType.Move, at)
            frames(1)
            event(PointerEventType.Press, at, PointerButton.Primary, primary = true)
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

        suspend fun click(at: Offset, times: Int = 1) {
            t += 1_000_000_000L
            repeat(times) {
                press(at)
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
            for (type in listOf(KeyEventType.KeyDown, KeyEventType.KeyUp)) scene.sendKeyEvent(KeyEvent(Key.C, type, isCtrlPressed = true))
            frames(2)
            return clipboard.text
        }

        fun close() {
            scene.close()
            scope.cancel()
        }
    }

    private fun answer(text: String, id: String = "a-1") = DisplayItem.Answer(MessageItem(MessageItem.Role.Agent, text, id))
    private fun user(text: String, id: String = "u-1") = DisplayItem.User(MessageItem(MessageItem.Role.User, text, id))

    private fun chat(vararg items: DisplayItem, height: Int = 900, running: Boolean = false, motion: Boolean = false, block: suspend Chat.() -> Unit) =
        runBlocking(Dispatchers.Swing) {
            val was = Locale.getDefault()
            Locale.setDefault(Locale.US)
            val chat = Chat(items.toList(), height, running, motion)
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

    @Test
    fun aDragOverParagraphsAndAListCopiesThemWithTheirLineBreaks() = chat(
        answer("# Heading here\n\nFirst paragraph with **bold** words.\n\nSecond paragraph.\n\n- one item\n- two items\n\n1. numbered one\n2. numbered two\n\n> A quoted line\n\nThe end."),
    ) {
        drag(start("Heading"), end("The end."))
        assertEquals(
            "Heading here\n\nFirst paragraph with bold words.\n\nSecond paragraph.\n\none item\ntwo items\nnumbered one\nnumbered two\n\nA quoted line\n\nThe end.",
            copy(),
        )
        assertEquals("the key's release must not copy again", 1, clipboard.writes)
        // a part of a block at both ends, dragged upwards
        drag(end("two"), start("with"))
        assertEquals("with bold words.\n\nSecond paragraph.\n\none item\ntwo", copy())
    }

    @Test
    fun codeKeepsItsIndentationAndTableRowsTheirLine() = chat(
        answer("Before\n\n```kotlin\nfun main() {\n    println(1)\n}\n```\n\n| Name | Note | Size |\n|---|---|---|\n| alpha | | 12 |\n| beta | second note | 7 |\n\nAfter"),
    ) {
        drag(start("Before"), end("After"))
        assertEquals(
            "Before\n\nfun main() {\n    println(1)\n}\n\nName\tNote\tSize\nalpha\t\t12\nbeta\tsecond note\t7\n\nAfter",
            copy(),
        )
        val inset = Offset(10f, 0f)   // the padding inside the code's scroller, which its position leaves out
        drag(start("println") + inset, end("println(1)") + inset)
        assertEquals("println(1)", copy())
    }

    @Test
    fun aDoubleClickTakesAWordAndATripleClickTheParagraph() = chat(answer("Some words here.\n\nAnother paragraph.")) {
        click(middle("words"), times = 2)
        assertEquals("words", copy())
        click(middle("words"), times = 3)
        assertEquals("Some words here.", copy())
    }

    @Test
    fun theUsersMessageAThoughtAndAProjectCardAreSelectable() {
        val note = DisplayItem.User(
            MessageItem(MessageItem.Role.User, "The note's own words.", "n-1").apply {
                synthetic = true
                project = ProjectNote(ProjectNoteKind.Events, listOf(ProjectEvent("t1", "First task", ProjectTaskStatus.ReadyForReview), ProjectEvent("t2", "Second task", ProjectTaskStatus.Done)))
            },
        )
        chat(user("What I asked\nin two lines"), DisplayItem.Thought(MessageItem(MessageItem.Role.Thought, "Thinking about `it` now", "t-1")), note) {
            drag(start("I asked"), end("in two"))
            assertEquals("I asked\nin two", copy())
            drag(start("about"), end("now"))
            assertEquals("about it now", copy())
            drag(start("First task"), end("Second task"))
            val copied = copy()!!
            assertTrue(copied, copied.startsWith("First task\t") && copied.endsWith("\nSecond task"))
            // the card's right-click menu copies the selection
            clipboard.text = null
            rightClick(middle("First task"))
            click(middle("Copy"))
            assertEquals(copied, clipboard.text)
        }
    }

    @Test
    fun aClickOnALinkOpensItAndADragOverItOnlySelects() = chat(
        answer("See [the site](https://example.com/a) and [Main.kt](/work/src/Main.kt) for more."),
    ) {
        drag(start("the site"), end("the site"))
        assertEquals("a drag inside the link", "the site", copy())
        drag(middle("the site"), end("for more"))
        assertTrue(copy()!!.endsWith("and Main.kt for more"))
        drag(start("See"), end("Main.kt"))
        assertEquals("See the site and Main.kt", copy())
        assertEquals("no drag may open a link", emptyList<String>(), opened)

        click(middle("the site"))
        assertEquals(listOf("https://example.com/a"), opened)
        click(middle("Main.kt"))
        assertEquals(listOf("https://example.com/a", "/work/src/Main.kt"), opened)
        assertNull("a click selects nothing", copy())
        // beside the text of the line nothing is a link
        click(end("for more.") + Offset(60f, 0f))
        assertEquals(2, opened.size)
    }

    @Test
    fun theRightClickMenuCopiesTheSelectionOrTheWholeMessage() = chat(answer("First **bold** paragraph.\n\nSecond [link](https://example.com/b).")) {
        rightClick(middle("paragraph"))
        assertTrue("our menu", shows("Select text") && shows("Fork from here"))
        click(middle("Copy"))
        assertEquals("without a selection: the message as written", "First **bold** paragraph.\n\nSecond [link](https://example.com/b).", clipboard.text)
        frames(20)

        drag(start("bold"), end("Second"))
        rightClick(middle("paragraph"))
        assertEquals("one menu, not Compose's own beside it", 1, scene.semanticsOwners.size - 1)
        click(middle("Copy"))
        assertEquals("bold paragraph.\n\nSecond", clipboard.text)
        frames(20)
        assertEquals("the right-click and the menu leave the selection", "bold paragraph.\n\nSecond", copy())

        rightClick(middle("link"))
        assertTrue("the link's own menu", shows("Copy Link"))
        assertFalse(shows("Select text"))
    }

    @Test
    fun theComposerKeepsTheKeyboardUnlessSomethingIsSelected() = chat(user("A question"), answer("An answer to it.\n\n```\ncode\n```"), answer("Another one.", "a-2")) {
        assertTrue(composerFocused)
        click(middle("answer"))
        click(middle("code"))
        click(middle("question"))
        assertTrue("a click on text leaves the composer its focus", composerFocused)
        assertNull(copy())

        drag(start("answer"), end("to it"))
        assertFalse(composerFocused)
        assertEquals("answer to it", copy())
        // a click in another message, or beside the text, ends the selection and gives the keyboard back
        click(middle("Another"))
        assertTrue(composerFocused)
        assertNull(copy())
        drag(start("answer"), end("to it"))
        click(middle("to it"))
        assertTrue(composerFocused)
        assertNull(copy())
        // the next message's selection takes over
        drag(start("answer"), end("to it"))
        drag(start("Another"), end("one"))
        assertEquals("Another one", copy())
        // and going to the composer ends it
        click(Offset(200f, height - 5f))
        assertTrue(composerFocused)
        assertNull(copy())
    }

    @Test
    fun aSelectionStaysWhileTheNextMessageGrowsAndWhileItIsScrolledAway() {
        val growing = MessageItem(MessageItem.Role.Agent, "Start of it", "a-live")
        chat(user("A question"), answer("A finished answer."), DisplayItem.Answer(growing), running = true, motion = true, height = 500) {
            drag(start("finished"), end("answer"))
            assertEquals("finished answer", copy())
            repeat(30) {
                growing.text += "\n\nmore text in paragraph $it"
                version++
                frames(4)
            }
            assertTrue(pinned)
            assertFalse("follows the end", list.canScrollForward)
            assertFalse("the finished answer is off screen", list.layoutInfo.visibleItemsInfo.any { it.index == 1 })
            assertEquals("finished answer", copy())
        }
    }

    @Test
    fun selectingInTheGrowingMessageKeepsWhatIsFinishedInIt() {
        val growing = MessageItem(MessageItem.Role.Agent, "First paragraph is done.\n\nSecond one", "a-live")
        chat(user("A question"), DisplayItem.Answer(growing), running = true, motion = true) {
            suspend fun grow(words: String) {
                growing.text += words
                version++
                frames(3)
            }
            frames(60)   // a short start is typed out
            drag(start("paragraph"), end("is done"))
            repeat(10) { grow(" more$it") }
            assertEquals("a finished block of the growing message keeps its selection", "paragraph is done", copy())

            // over the block that is being written, new text coming in while the button is down
            val from = start("First")
            t += 1_000_000_000L
            press(from)
            repeat(6) { i ->
                grow(" and$i")
                moveTo(from, end("Second one"), steps = 2)
            }
            release(end("Second one"))
            repeat(40) { frames(1) }
            assertTrue("the text goes on growing", shows("and5"))
            assertTrue(pinned)
            // once it is written, it is selected like any other
            running(false)
            frames(40)
            drag(start("Second"), end("and5"))
            assertTrue(copy()!!.startsWith("Second one more0"))
        }
    }

    private fun Chat.running(on: Boolean) {
        store.running = on
        version++
    }

    @Test
    fun scrollingAndSelectingDoNotDisturbEachOther() {
        val rows = (0 until 40).map { answer("Answer number $it with words.\n\nAnd its second paragraph $it.", "a-$it") }
        chat(*rows.toTypedArray(), height = 600) {
            assertFalse(list.canScrollForward)
            suspend fun wheel(by: Float) {
                event(PointerEventType.Move, Offset(400f, 300f))
                scene.sendPointerEvent(PointerEventType.Scroll, Offset(400f, 300f), scrollDelta = Offset(0f, by), timeMillis = t / 1_000_000L)
                frames(12)
            }
            // a press and a selection do not move the list
            val before = list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset
            drag(start("number 38"), end("38 with words"))
            assertEquals(before, list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset)
            assertTrue(pinned)
            wheel(-5f)
            assertTrue("the wheel scrolls", list.canScrollForward)
            assertFalse(pinned)
            repeat(12) { wheel(-10f) }
            assertFalse("scrolled out of sight", list.layoutInfo.visibleItemsInfo.any { it.index == 38 })
            assertTrue("the selection is kept", copy()!!.startsWith("number 38"))
            repeat(30) { wheel(10f) }
            assertTrue(pinned)
            // a drag beyond the list's edge scrolls it, and so counts as leaving the end
            val from = start("number 38")
            t += 1_000_000_000L
            press(from)
            repeat(12) { moveTo(from, Offset(from.x + it, -30f), steps = 1); frames(6) }
            assertTrue(list.canScrollForward)
            release(Offset(from.x, -30f))
            assertFalse(pinned)
        }
    }

    @Test
    fun buttonsAndRowsInAMessageStillWork() {
        val long = (1..12).joinToString("\n") { "Line $it of the note" }
        val note = DisplayItem.User(MessageItem(MessageItem.Role.User, long, "n-1").apply { synthetic = true; project = ProjectNote(ProjectNoteKind.Brief, null) })
        chat(answer("Text\n\n```\nval code = 1\n```"), note) {
            // the copy button at the right end of the code block's header
            click(Offset(826f, start("val code").y - 28f))
            assertEquals("val code = 1", clipboard.text)
            assertTrue(composerFocused)
            click(middle("Show more"))
            frames(20)
            assertTrue(shows("Show less"))
            drag(start("Line 2"), end("Line 9"))
            assertEquals((2..9).joinToString("\n") { if (it == 9) "Line 9" else "Line $it of the note" }, copy())
        }
    }

    @Test
    fun thePointerIsAHandOverALinkAndAnIBeamOverText() = runBlocking(Dispatchers.Swing) {
        var icon: PointerIcon = PointerIcon.Default
        val context = object : PlatformContext by PlatformContext.Empty() {
            override fun setPointerIcon(pointerIcon: PointerIcon) { icon = pointerIcon }
        }
        val recomposer = FrameRecomposer(Dispatchers.Swing)
        val scene = CanvasLayersComposeScene(recomposer, size = IntSize(400, 200), platformContext = context)
        try {
            scene.setContent {
                DesktopTheme(dark = false) {
                    CompositionLocalProvider(LocalOpenFile provides {}, LocalReduceMotion provides true, LocalChatVersion provides 1L) {
                        AnswerView(MessageItem(MessageItem.Role.Agent, "[aaaaaaaaaaaaaaaaaaaa](https://example.com) bbbbbbbbbbbb", "a-1"))
                    }
                }
            }
            suspend fun at(x: Float): PointerIcon {
                scene.sendPointerEvent(PointerEventType.Move, Offset(x, 10f))
                repeat(3) {
                    recomposer.performFrame(it * 16_000_000L)
                    scene.measureAndLayout()
                    yield()
                }
                scene.sendPointerEvent(PointerEventType.Move, Offset(x + 1f, 10f))
                return icon
            }
            repeat(3) { at(1f) }
            assertEquals(PointerIcon.Hand, at(20f))
            assertEquals(PointerIcon.Text, at(230f))
            assertEquals(PointerIcon.Hand, at(40f))
        } finally {
            scene.close()
            recomposer.close()
        }
    }

    @Test
    fun theSelectionIsPainted() = chat(answer("Plain words and `code` here.")) {
        fun colour(): Int = scene.render(t).toComposeImageBitmap().toPixelMap().let { p ->
            val at = start("words")
            p[at.x.toInt(), (at.y - 9).toInt()].value.hashCode()
        }
        val before = colour()
        drag(start("words"), end("here"))
        assertTrue("the text's ground must change under a selection", before != colour())
        click(middle("Plain"))
        assertEquals(before, colour())
    }
}