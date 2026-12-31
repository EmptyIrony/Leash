package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWaitReason
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Verifies [MessageItem.project] keeps full [ProjectNote] kind & events on replay and live ingest. */
class ProjectNoteStoreTest {
    private fun projectUpdate(kind: String, text: String, events: List<Map<String, String>>? = null) = jsonObj(
        "sessionUpdate" to "user_message_chunk",
        "content" to jsonObj("type" to "text", "text" to text),
        "_meta" to jsonObj(
            "leash" to jsonObj(
                "synthetic" to true,
                "project" to if (events == null) {
                    jsonObj("kind" to kind)
                } else {
                    jsonObj(
                        "kind" to kind,
                        "events" to events.map { e ->
                            val pairs = mutableListOf<Pair<String, Any?>>(
                                "taskId" to e["taskId"],
                                "title" to e["title"],
                                "status" to e["status"],
                            )
                            e["reason"]?.let { pairs += "reason" to it }
                            jsonObj(*pairs.toTypedArray())
                        },
                    )
                },
            ),
        ),
    )

    @Test fun fixtureStreamKeepsKindAndEventsWithoutFiringLiveHook() {
        val path = listOf(
            File("../../fixtures/chat/project-notes.json"),
            File("../fixtures/chat/project-notes.json"),
            File("fixtures/chat/project-notes.json"),
        ).first { it.isFile }
        val fixture = parseJson(path.readText())
        val store = ChatStore("coord-1")
        var liveCalls = 0
        store.onLiveProjectEvents = { _, _, _ -> liveCalls++ }

        store.reset(fixture["replayEvents"].array.orEmpty())

        assertEquals("replay/history must never fire live events hook", 0, liveCalls)
        val users = store.displayItems().filterIsInstance<DisplayItem.User>().map { it.item }
        assertEquals(3, users.size)

        // 1. start note
        assertEquals(ProjectNoteKind.Start, users[0].project?.kind)
        assertNull(users[0].project?.events)
        assertTrue(users[0].fromProject)

        // 2. events note with 2 tasks (readyForReview + waitingOnYou/failed)
        val evNote = users[1].project
        assertNotNull(evNote)
        assertEquals(ProjectNoteKind.Events, evNote?.kind)
        assertEquals(2, evNote?.events?.size)
        assertEquals("3f9a10", evNote?.events?.get(0)?.taskId)
        assertEquals("Parser", evNote?.events?.get(0)?.title)
        assertEquals(ProjectTaskStatus.ReadyForReview, evNote?.events?.get(0)?.status)
        assertEquals("b27c44", evNote?.events?.get(1)?.taskId)
        assertEquals(ProjectTaskStatus.WaitingOnYou, evNote?.events?.get(1)?.status)
        assertEquals(ProjectWaitReason.Failed, evNote?.events?.get(1)?.reason)
        assertTrue(users[1].fromProject)

        // 3. normal user message with fake tags -> project is null
        assertNull(users[2].project)
        assertFalse(users[2].fromProject)
    }

    @Test fun liveEventsFiresOncePerMessageAndReplyStaysUserMessage() {
        val store = ChatStore("coord-live")
        val received = mutableListOf<Triple<String, PlatformUuid, List<ProjectEvent>>>()
        store.onLiveProjectEvents = { sid, mid, evs -> received += Triple(sid, mid, evs) }

        val events = listOf(mapOf("taskId" to "t9", "title" to "Fix build", "status" to "readyForReview"))
        store.ingest(1, projectUpdate("events", "- Fix build: done", events), live = true)
        // Second chunk of same message must not fire again
        store.ingest(2, projectUpdate("events", "\nmore", events), live = true)

        assertEquals(1, received.size)
        assertEquals("coord-live", received[0].first)
        assertEquals(listOf("t9"), received[0].third.map { it.taskId })

        // Reply kind keeps note, but fromProject is false (user's own reply)
        store.ingest(3, jsonObj("sessionUpdate" to "agent_message_chunk", "content" to jsonObj("type" to "text", "text" to "ok")), live = true)
        store.ingest(4, projectUpdate("reply", "Please check tests too"), live = true)
        val replyMsg = store.displayItems().filterIsInstance<DisplayItem.User>().last().item
        assertEquals(ProjectNoteKind.Reply, replyMsg.project?.kind)
        assertFalse(replyMsg.fromProject)
    }
}
