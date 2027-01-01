package dev.leash.personal.ui.chat

import dev.leash.personal.core.AppState
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.SessionSummary
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class UnsentAttachmentsTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val state = MutableStateFlow(AppState())
    private var open: String? = null
    private val unsent = UnsentAttachments(scope, state) { it == open }

    private val photos = List(3) { byteArrayOf(it.toByte()) }
    private val files = List(3) { PendingFile("f$it.txt", byteArrayOf(it.toByte())) }

    private fun list(vararg ids: String) {
        state.value = state.value.copy(sessions = ids.map { SessionSummary(it, "claude", "/p", it, 0L, false, 0) })
    }

    @After fun close() = scope.cancel()

    @Test fun theyAreThereAgainInOrder() {
        list("a", "b")
        unsent.add("a", images = photos.take(2))
        unsent.add("a", files = files.take(2))
        unsent.add("b", files = files.drop(2))
        unsent.add("a", images = photos.drop(2))
        assertEquals(photos, unsent["a"].images)
        assertEquals(files.take(2), unsent["a"].files)
        assertEquals(files.drop(2), unsent["b"].files)
        unsent.clear("b")
        unsent.putBack("a", emptyList(), files.drop(2))
        assertEquals("what comes back was written first", listOf(files[2], files[0], files[1]), unsent["a"].files)
    }

    @Test fun onlyConversationsWithAttachmentsHoldAnything() {
        list("a", "b", "c")
        assertTrue(unsent["a"].isEmpty)
        unsent.add("a")
        assertTrue("looking and adding nothing keeps nothing", unsent.sessionIds.isEmpty())
        unsent.add("a", photos.take(2), files.take(1))
        unsent.add("b", photos.take(1))
        unsent.clear("b")
        assertEquals("sent", setOf("a"), unsent.sessionIds)
        unsent.removeImage("a", 0)
        assertEquals(listOf(photos[1]), unsent["a"].images)
        unsent.removeFile("a", files[0])
        unsent.removeImage("a", 0)
        assertTrue("removed", unsent.sessionIds.isEmpty())
    }

    @Test fun theyGoWithTheirConversation() {
        list("a", "b", "open")
        open = "open"
        for (id in listOf("a", "b", "open", "elsewhere")) unsent.add(id, photos)
        list("b")
        assertEquals("not under the user's hands, and not for one the list never had", setOf("b", "open", "elsewhere"), unsent.sessionIds)
        open = null
        list("b", "new")
        assertEquals(setOf("b", "elsewhere"), unsent.sessionIds)
    }

    @Test fun aLostConnectionTakesNothing() {
        list("a")
        unsent.add("a", photos)
        list()
        assertEquals(setOf("a"), unsent.sessionIds)
        list("a")
        assertEquals(photos, unsent["a"].images)
    }
}
