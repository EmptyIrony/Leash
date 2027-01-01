package dev.leash.personal.desktop.chat

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.unit.Density
import dev.leash.personal.core.ActivityGroup
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.Settings
import dev.leash.personal.core.ToolItem
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectNote
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.team.TeamThreadView
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.components.LocalAppModel
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** One selection runs through all messages of a conversation, on screen or not. */
@OptIn(ExperimentalComposeUiApi::class)
class ConversationSelectionTest {

    private fun thought(text: String, id: String) = MessageItem(MessageItem.Role.Thought, text, id)

    @Test
    fun aDragRunsThroughMessagesInBothDirections() = chat(
        user("A question"), answer("First answer.\n\n- one\n- two"), answer("Second answer with `code`.", "a-2"),
        DisplayItem.Thought(thought("A thought about it", "t-1")), answer("Third answer.", "a-3"),
    ) {
        val all = "question\n\nFirst answer.\n\none\ntwo\n\nSecond answer with code.\n\nA thought about it\n\nThird"
        drag(start("question"), end("Third"))
        assertEquals(all, copy())
        drag(end("Third"), start("question"))
        assertEquals("upwards", all, copy())
        // from the lower of two answers into the one above it
        drag(end("Second"), start("one"))
        assertEquals("one\ntwo\n\nSecond", copy())
        // back over where it started
        val from = start("Second")
        t += 1_000_000_000L
        press(from)
        moveTo(from, start("First"))
        moveTo(start("First"), end("Third"))
        release(end("Third"))
        assertEquals("Second answer with code.\n\nA thought about it\n\nThird", copy())
    }

    @Test
    fun aDragAfterADoubleClickGoesWordByWord() = chat(answer("Some words here."), answer("And more words there.", "a-2")) {
        t += 1_000_000_000L
        val from = middle("words")
        press(from)
        release(from)
        press(from)
        moveTo(from, middle("more"))
        release(middle("more"))
        assertEquals("words here.\n\nAnd more", copy())
        press(from.also { t += 1_000_000_000L })
        release(from)
        press(from)
        moveTo(from, middle("Some"))
        release(middle("Some"))
        assertEquals("Some words", copy())
    }

    private fun tools(id: UUID = UUID.randomUUID(), vararg more: ChatEntry) =
        DisplayItem.Activity(ActivityGroup(id, mutableListOf<ChatEntry>(ChatEntry.Tool(ToolItem("call-1").apply { title = "Run the tests"; kind = "execute"; status = "completed" })).apply { addAll(more) }))

    @Test
    fun whatIsNoTextIsSkipped() {
        val group = UUID.randomUUID()
        val card = DisplayItem.User(MessageItem(MessageItem.Role.User, "The note's words.", "n-1").apply { synthetic = true; project = ProjectNote(ProjectNoteKind.Brief, null) })
        chat(
            answer("Before the tools."), tools(group, ChatEntry.Message(thought("Thinking in the group", "t-1")), ChatEntry.Message(MessageItem(MessageItem.Role.Agent, "A note in it", "m-1"))),
            answer("After the tools.", "a-2"), card, answer("The end.", "a-3"),
        ) {
            drag(start("tools"), end("After"))
            assertEquals("a folded group is passed over", "tools.\n\nAfter", copy())
            store.expandedGroups = setOf(group)
            version++
            frames(40)
            assertTrue(shows("Thinking in the group"))
            drag(start("tools"), end("The end"))
            assertEquals("tools.\n\nThinking in the group\n\nA note in it\n\nAfter the tools.\n\nThe note's words.\n\nThe end", copy())
            // a click on a step still opens it, a press on a tool row selects nothing
            click(middle("Thinking in"))
            assertEquals(1, store.expandedSteps.size)
            assertNull(copy())
        }
    }

    private val rows = (0 until 60).map { i ->
        if (i % 3 == 0) user("Question $i", "u-$i") else answer("Answer $i **bold**.\n\n- item $i\n- next", "a-$i")
    }

    private fun words(i: Int) = if (i % 3 == 0) "Question $i" else "Answer $i bold.\n\nitem $i\nnext"

    @Test
    fun aDragBeyondTheEdgeScrollsAndKeepsWhatLeftTheScreen() = chat(*rows.toTypedArray(), height = 500) {
        assertFalse(list.canScrollForward)
        val from = end("Answer 58")
        press(from)
        moveTo(from, Offset(300f, -5f))
        suspend fun framesFor(rows: Int): Int {
            val to = list.firstVisibleItemIndex - rows
            var n = 0
            while (list.firstVisibleItemIndex > to && n < 3000) { frames(1); n++ }
            return n
        }
        val slow = framesFor(10)
        moveTo(Offset(300f, -5f), Offset(300f, -90f), steps = 2)
        val fast = framesFor(10)
        assertTrue("further out is faster: $slow then $fast frames for ten rows", fast * 3 < slow)
        assertFalse("leaving the end unpins it", pinned)
        assertFalse("the row it started in is gone", list.layoutInfo.visibleItemsInfo.any { it.index == 58 })
        while (list.canScrollBackward) frames(1)
        frames(3)
        release(Offset(300f, -90f))
        val copied = copy()!!
        val expected = (0..57).joinToString("\n\n", transform = ::words) + "\n\nAnswer 58"
        assertEquals(expected, copied.replaceBefore('Q', ""))
        assertEquals("and it stays there", 0, list.firstVisibleItemIndex)
    }

    @Test
    fun aDragBelowTheListScrollsToTheEnd() = chat(*rows.toTypedArray(), height = 500) {
        pinned = false
        frames()
        list.scrollToItem(0)
        frames(20)
        val from = start("Answer 1")
        press(from)
        moveTo(from, Offset(500f, 560f))
        var n = 0
        while (list.canScrollForward && n++ < 3000) frames(1)
        frames(3)
        release(Offset(500f, 560f))
        assertFalse(list.canScrollForward)
        assertTrue("at the end it follows again", pinned)
        assertEquals((1..59).joinToString("\n\n", transform = ::words), copy())
    }

    @Test
    fun theWheelScrollsDuringADrag() = chat(*rows.toTypedArray(), height = 500) {
        val from = end("Answer 58")
        press(from)
        moveTo(from, Offset(300f, 250f))
        repeat(12) {
            scene.sendPointerEvent(PointerEventType.Scroll, Offset(300f, 250f), scrollDelta = Offset(0f, -4f), timeMillis = t / 1_000_000L, buttons = androidx.compose.ui.input.pointer.PointerButtons(isPrimaryPressed = true))
            frames(12)
        }
        val top = list.firstVisibleItemIndex
        assertTrue("scrolled to row $top", top < 50)
        release(Offset(300f, 250f))
        val copied = copy()!!
        assertTrue(copied, copied.endsWith("\n\n" + (top + 5..57).joinToString("\n\n", transform = ::words) + "\n\nAnswer 58"))
    }

    @Test
    fun shiftClickExtendsAlsoOverRowsThatWereNeverOnScreen() = chat(*rows.toTypedArray(), height = 500) {
        click(end("Answer 58"))
        assertTrue(composerFocused)
        pinned = false
        frames()
        list.scrollToItem(0)
        frames(20)
        click(start("Question 0"), shift = true)
        assertEquals((0..57).joinToString("\n\n", transform = ::words) + "\n\nAnswer 58", copy())
        // shorter again, from the same start
        list.scrollToItem(55)
        frames(20)
        click(start("Question 57"), shift = true)
        assertEquals("Question 57\n\nAnswer 58", copy())
        // and to the other side of it
        click(end("item 59"), shift = true)
        assertEquals(" bold.\n\nitem 58\nnext\n\nAnswer 59 bold.\n\nitem 59", copy())
    }

    @Test
    fun ctrlATakesAllLoadedMessagesButNotFromTheComposer() = chat(*rows.toTypedArray(), height = 500) {
        draft = "typed"
        frames()
        selectAll()
        assertNull("the composer's own Ctrl+A", copy()?.takeIf { it != "typed" })
        drag(start("Answer 58"), end("Answer 58"))
        selectAll()
        assertEquals(rows.indices.joinToString("\n\n", transform = ::words), copy())
        assertFalse(composerFocused)
    }

    @Test
    fun theRightClickCopiesTheSelectionOnItAndTheMessageBesideIt() = chat(
        answer("First **answer** here."), answer("Second answer here.", "a-2"), answer("Third **answer** here.", "a-3"),
    ) {
        drag(start("here"), end("Second"))
        rightClick(middle("Second"))
        assertEquals("one menu", 1, scene.semanticsOwners.size - 1)
        click(middle("Copy"))
        assertEquals("here.\n\nSecond", clipboard.text)
        frames(20)
        assertEquals("the selection is still there", "here.\n\nSecond", copy())
        rightClick(middle("Third"))
        click(middle("Copy"))
        assertEquals("Third **answer** here.", clipboard.text)
        frames(20)
        assertEquals("here.\n\nSecond", copy())
    }

    @Test
    fun aSelectionIntoAnAnswerThatGrowsKeepsItsEnd() {
        val growing = MessageItem(MessageItem.Role.Agent, "The start of a long enough answer to be there at once, and", "a-live")
        chat(user("A question"), answer("A finished answer."), DisplayItem.Answer(growing), running = true, motion = true) {
            suspend fun grow(words: String) {
                growing.text += words
                version++
                frames(4)
            }
            drag(start("finished"), end("long enough"))
            repeat(20) { grow(" more$it") }
            assertEquals("finished answer.\n\nThe start of a long enough", copy())
            // while the button is down the end follows the pointer
            val from = start("question")
            t += 1_000_000_000L
            press(from)
            moveTo(from, end("finished"))
            repeat(10) { grow("\n\nparagraph $it") }
            frames(60)   // it is typed out
            moveTo(end("finished"), end("paragraph 9"))
            release(end("paragraph 9"))
            val copied = copy()!!
            assertTrue(copied, copied.startsWith("question\n\nA finished answer.\n\nThe start") && copied.endsWith("paragraph 8\n\nparagraph 9"))
            repeat(30) { grow("\n\nlast $it") }
            assertEquals(copied, copy())
            assertTrue(pinned)
            assertFalse("the end is followed", list.canScrollForward)
        }
    }

    @Test
    fun aMessageFoldedAwayEndsTheSelectionInIt() = chat(answer("One."), answer("Two.", "a-2"), answer("Three.", "a-3")) {
        drag(start("One"), end("Three"))
        items = listOf(items[0], items[2])
        frames()
        assertEquals("One.\n\nThree", copy())
        items = listOf(items[0])
        frames()
        assertNull(copy())
        assertTrue(composerFocused)
    }

    @Test
    fun aNotesCardCopiesItsStatusOffScreenAndAnOutputKeepsItsOwnSelection() {
        val card = DisplayItem.User(
            MessageItem(MessageItem.Role.User, "Folded words.", "n-1").apply {
                synthetic = true
                project = ProjectNote(ProjectNoteKind.Events, listOf(ProjectEvent("t1", "First task", ProjectTaskStatus.ReadyForReview), ProjectEvent("t2", "Second task", ProjectTaskStatus.Done)))
            },
        )
        val shell = user("<bash-input>ls</bash-input><bash-stdout>file-a file-b</bash-stdout>", "u-sh")
        chat(answer("Top."), card, shell, answer("Bottom.", "a-2")) {
            drag(start("Top"), end("Bottom"))
            val onScreen = copy()!!
            assertTrue(onScreen, Regex("Top\\.\\n\\nFirst task\\t[^\\n]+\\nSecond task\\t[^\\n]+\\n\\nls\\n\\nBottom").matches(onScreen))
            // a drag inside a command's output is that block's own
            drag(start("file-a"), end("file-a"))
            assertEquals("file-a", copy())
        }
    }

    @Test
    fun aTeamThreadIsSelectedAsOne() = runBlocking(Dispatchers.Swing) {
        val was = Locale.getDefault()
        Locale.setDefault(Locale.US)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings(useDemo = true)))
        val shell = DesktopShell(model, scope, coldIgnition = false)
        val team = object : PointerScene() {
            override val scene by lazy {
                ImageComposeScene(900, 800, Density(1f), coroutineContext = Dispatchers.Swing) {
                    DesktopTheme(dark = false) {
                        CompositionLocalProvider(LocalDesktopShell provides shell, LocalAppModel provides model, LocalClipboard provides clipboard) { TeamThreadView("44") }
                    }
                }
            }
        }
        try {
            model.start()
            withTimeout(15_000) { model.state.first { it.agentReady && it.sessions.isNotEmpty() } }
            delay(500)
            with(team) {
                frames(20)
                delay(100)
                frames(20)
                drag(start("结算接口加了"), end("按请求 id 去重"))
                assertEquals("结算接口加了服务端校验，PR #44 已开。\n\nCodex 退回：重复请求会发两次奖励，需要幂等键。\n\n加了幂等键，按请求 id 去重", copy())
                drag(end("超时重试"), start("重复请求"))
                assertEquals("重复请求会发两次奖励，需要幂等键。\n\n加了幂等键，按请求 id 去重。\n\nCodex 退回：幂等键没覆盖到超时重试", copy())
            }
        } finally {
            team.scene.close()
            scope.cancel()
            Locale.setDefault(was)
        }
    }
}
