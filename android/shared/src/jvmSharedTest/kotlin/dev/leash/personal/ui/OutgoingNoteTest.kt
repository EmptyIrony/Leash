package dev.leash.personal.ui

import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.OutboxItem
import dev.leash.personal.core.OutgoingMessage
import dev.leash.personal.ui.chat.OutgoingNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OutgoingNoteTest {
    private fun note(state: OutboxItem.State, underWay: Boolean = false, online: Boolean = true, slow: Boolean = false) =
        OutgoingNote.of(OutgoingMessage("p", MessageItem(MessageItem.Role.User, "x", null), state, underWay), online, slow)

    @Test fun aMessageThatIsConfirmedQuicklySaysNothing() {
        assertNull(note(OutboxItem.State.Waiting, underWay = true))
        assertEquals(OutgoingNote.Sending, note(OutboxItem.State.Waiting, underWay = true, slow = true))
        assertEquals(OutgoingNote.Waiting, note(OutboxItem.State.Waiting, slow = true))
        assertEquals(OutgoingNote.Waiting, note(OutboxItem.State.Waiting, online = false))
    }

    @Test fun whatWasNotSentLeavesTheChoiceToTheUser() {
        for (s in listOf(OutboxItem.State.Late, OutboxItem.State.MovedOn, OutboxItem.State.Failed)) assertEquals(OutgoingNote.NotSent, note(s, online = false))
        assertEquals(OutgoingNote.Unsure, note(OutboxItem.State.Unsure))
        assertTrue(OutgoingNote.NotSent.offersSend && OutgoingNote.Unsure.offersSend)
        assertFalse(OutgoingNote.Waiting.offersSend || OutgoingNote.Sending.offersSend || OutgoingNote.Sending.offersDiscard)
        assertTrue(OutgoingNote.entries.filter { it != OutgoingNote.Sending }.all { it.offersDiscard })
    }
}
