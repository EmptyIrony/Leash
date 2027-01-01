package dev.leash.personal.desktop.chat

import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.MessageItem
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** A Windows path in an answer, over several lines: a link that is copied as it was written. */
class WindowsPathTest {
    // of nobody here: what the menu offers depends on what is on this PC
    private val shown = """C:\Users\Nobody\workspace\Leash\android\desktop\build\compose\binaries\main\msi\Leash-0.0.21.msi"""
    private val words = "The installer is $shown, built from android\\desktop\\PLAN.md now."
    private val text = "The installer is `$shown`, built from `android\\desktop\\PLAN.md` now."

    @Test fun aClickOnAnyOfItsLinesOpensIt() = chat(answer(text)) {
        val (first, last) = place(shown)!!
        assertTrue("it is on one line", last.y > first.y + 10)
        click(first)
        click(last)
        click(middle("PLAN.md"))
        assertEquals(listOf(shown, shown, "android\\desktop\\PLAN.md"), opened)
    }

    @Test fun whatIsSelectedOfItIsCopiedAsWritten() = chat(answer(text)) {
        drag(start(shown), end(shown))
        assertEquals(shown, copy())
        assertEquals("the drag opened it", emptyList<String>(), opened)
        drag(start("desktop\\build"), end("Leash-0.0"))
        assertEquals("desktop\\build\\compose\\binaries\\main\\msi\\Leash-0.0", copy())
        drag(start("The installer"), end("now."))
        assertEquals(words, copy())
        click(middle("binaries"), times = 2)
        assertEquals("binaries", copy())
        click(middle("binaries"), times = 3)
        assertEquals(words, copy())
        selectAll()
        assertEquals(words, copy())
    }

    @Test fun aPathWithSpacesIsCopiedWithThem() {
        val path = """C:\Program Files (x86)\Leash\发布 说明.md:12"""
        chat(answer("See `$path` first.")) {
            drag(start(path), end(path))
            assertEquals(path, copy())
            click(middle("说明"))
            assertEquals(listOf(path), opened)
        }
    }

    @Test fun itsMenuCopiesThePathAndTheMessagesMenuTheMessage() = chat(answer(text)) {
        rightClick(end(shown))
        repeat(50) { if (!shows("Copy Path")) { delay(20); frames(2) } }   // it looks at the disk first
        assertTrue(shows("Open in Viewer"))
        click(middle("Copy Path"))
        frames()
        assertEquals(shown, clipboard.text)
        rightClick(middle("The installer"))
        click(middle("Copy"))
        frames()
        assertEquals("the message as written", text, clipboard.text)
    }

    @Test fun aScreenReaderGetsItAsWritten() = chat(answer(text)) {
        fun all(n: SemanticsNode): List<SemanticsNode> = listOf(n) + n.children.flatMap(::all)
        val read = scene.semanticsOwners.flatMap { all(it.unmergedRootSemanticsNode) }.flatMap { it.config.getOrNull(SemanticsProperties.Text).orEmpty() }.map { it.text }
        assertTrue(read.toString(), words in read)
    }

    /** The lines above stay where they are, and what is selected stays selected. */
    @Test fun itStreamsInUnderASelection() {
        val growing = MessageItem(MessageItem.Role.Agent, "Some words first.\n\nThe", "a-live")
        chat(user("A question"), DisplayItem.Answer(growing), running = true) {
            frames(60)
            drag(start("The"), end("The"))
            val first = start("The")
            for (piece in text.drop(3).chunked(3)) {
                growing.text += piece
                version++
                frames(2)
            }
            assertEquals("The", copy())
            assertTrue("the first line moved", (start("The") - first).getDistance() < 1)
            drag(start("Nobody"), end("PLAN.md"))
            assertEquals(words.substringAfter("Users\\").substringBefore(" now."), copy())
        }
    }
}
