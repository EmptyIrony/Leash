package dev.leash.personal.desktop.projects

import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectContextResult
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The coordinator may save the notes while the user edits them: neither text may vanish without a word. */
class NotesDraftTest {
    private fun version(revision: Long, text: String) =
        ProjectContextResult(markdown = text, info = ProjectContextInfo(revision = revision, chars = text.length.toLong(), preview = text))

    @Test fun withoutAnEditTheNewestVersionShows() {
        val draft = NotesDraft().arrived(version(1, "one")).arrived(version(2, "two"))
        assertEquals("two", draft.text)
        assertFalse(draft.canSave)
        // An older answer that comes late changes nothing.
        assertEquals(draft, draft.arrived(version(1, "one")))
    }

    @Test fun anEditIsKeptWhenTheCoordinatorSaves() {
        val editing = NotesDraft().arrived(version(1, "one")).copy(text = "one, mine")
        assertTrue(editing.canSave)
        val conflict = editing.arrived(version(2, "two"))
        assertEquals("one, mine", conflict.text)
        assertFalse("the user has to choose first", conflict.canSave)

        val mine = conflict.keepMine()
        assertEquals("one, mine", mine.text)
        assertEquals(2L, mine.loaded?.info?.revision)
        assertTrue(mine.canSave)

        val theirs = conflict.takeNewer()
        assertEquals("two", theirs.text)
        assertNull(theirs.newer)
        assertFalse(theirs.canSave)
    }

    @Test fun whatIsTypedDuringASaveStays() {
        val sent = NotesDraft().arrived(version(1, "one")).copy(text = "two")
        assertEquals("two", sent.saved("two", version(2, "two")).text)
        val typedOn = sent.copy(text = "two and more").saved("two", version(2, "two"))
        assertEquals("two and more", typedOn.text)
        assertTrue(typedOn.canSave)
    }

    @Test fun textTypedBeforeTheNotesLoadedIsNotReplaced() {
        val conflict = NotesDraft(text = "early").arrived(version(1, "one"))
        assertEquals("early", conflict.text)
        assertEquals("one", conflict.newer?.markdown)
    }
}
