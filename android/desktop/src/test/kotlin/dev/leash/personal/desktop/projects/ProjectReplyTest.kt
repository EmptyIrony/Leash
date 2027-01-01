package dev.leash.personal.desktop.projects

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.protocol.ArchivedProject
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.UploadResult
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.desktop.chat.DeskAttachment
import dev.leash.personal.desktop.chat.DesktopAttachmentLoader.ClipboardContent
import dev.leash.personal.desktop.projects.ProjectTaskBridge.Companion.AT
import dev.leash.personal.desktop.projects.ProjectTaskBridge.Companion.task
import dev.leash.personal.ui.chat.AttachmentMapper
import java.awt.image.BufferedImage
import java.io.File
import java.io.RandomAccessFile
import java.util.Base64
import javax.imageio.ImageIO
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Pictures and files in the reply to a task, in the drawn window over a scripted bridge. */
class ProjectReplyTest {
    @get:Rule val folder = TemporaryFolder()

    private fun text(name: String) = folder.newFile(name).apply { writeText("hello " + name) }
    private fun image() = BufferedImage(40, 30, BufferedImage.TYPE_INT_RGB)
    private fun picture(name: String) = folder.newFile(name).also { ImageIO.write(image(), "png", it) }
    private fun linkTo(call: ProjectTaskBridge.Call): JsonElement =
        call.text("name")!!.let { UploadResult("/up/" + it, "file:///up/" + it, it, 1, "text/plain").toProtocolJson() }

    private suspend fun ProjectWindow.openReply(id: String = "t1") {
        drafts.openTask(id, openReply = true)
        until("the field") { icon("Add") != null && shows("Reply to this task…") }
        frames(40)
        delay(220)   // it takes the cursor a moment later
        frames(10)
    }

    private fun ProjectWindow.names(id: String = "t1") = drafts.attachments(id).files.map { it.name }
    private fun ProjectWindow.pictures(id: String = "t1") = drafts.attachments(id).pictures.size

    /** The reply field, beside its "+". */
    private fun ProjectWindow.field(): Offset = icon("Add")!! + Offset(60f, 0f)
    private fun ProjectWindow.sent() = bridge.asked("projects/taskReply")
    private fun JsonObject.items(key: String) = this[key]?.jsonArray.orEmpty().map { it.jsonObject }

    @Test fun addedByButtonPasteAndDropAndTakenOutAgain() = projectWindow(task("t1")) {
        openReply()
        picked = listOf(text("picked.txt"))
        click(icon("Add")!!)
        until("the menu") { shows("Choose files") }
        frames(20)
        assertTrue(shows("Photo library"))
        click(middle("Choose files"))
        until("the picked one") { shows("picked.txt") }

        click(field())
        copied = ClipboardContent.Files(listOf(text("copied.txt")))
        key(Key.V, ctrl = true)
        until("the copied one") { shows("copied.txt") }
        copied = ClipboardContent.Picture(image())
        key(Key.V, ctrl = true)
        until("the picture") { pictures() == 1 }

        assertTrue(drop(field(), text("dropped.txt"), picture("dropped.png")))
        until("the dropped ones") { shows("dropped.txt") && pictures() == 2 }
        assertEquals(listOf("picked.txt", "copied.txt", "dropped.txt"), names())

        frames(40)
        click(icon("Remove copied.txt")!!)
        frames(20)
        assertEquals(listOf("picked.txt", "dropped.txt"), names())
        click(icon("Remove photo")!!)
        frames(20)
        assertEquals(1, pictures())
        assertFalse(shows("copied.txt"))
    }

    @Test fun theComposersLimitsAndWords() = projectWindow(task("t1")) {
        openReply()
        val many = (1..5).map { picture("p" + it + ".png") }.toTypedArray()
        drop(field(), *many)
        until("the pictures") { pictures() == 4 && names().size == 1 }
        copied = ClipboardContent.Picture(image())
        click(field())
        key(Key.V, ctrl = true)
        frames(20)
        assertEquals("no fifth", 4, pictures())

        val big = folder.newFile("big.bin").also { f -> RandomAccessFile(f, "rw").use { it.setLength(FileLimits.MAX_UPLOAD_BYTES + 1L) } }
        drop(field(), big)
        until("the words") { shows("Files over 11 MB can’t be attached: big.bin") }
        frames(40)
        click(icon("Dismiss")!!)
        frames(40)
        assertFalse(shows("big.bin"))
        drop(field(), folder.newFolder("docs"))
        until("the words") { shows("Folders can only be linked when the agent runs on this PC: docs") }
        assertEquals("nothing else was added", 5, drafts.attachments("t1").count)
    }

    @Test fun twoDropsAtOnceKeepToTheLimit() = projectWindow(task("t1")) {
        openReply()
        drop(field(), *(1..3).map { picture("a" + it + ".png") }.toTypedArray())
        drop(field(), *(1..3).map { picture("b" + it + ".png") }.toTypedArray())
        until("all") { drafts.attachments("t1").count == 6 }
        assertEquals(4, pictures())
    }

    @Test fun attachmentsAloneAreAReply() = projectWindow(task("t1")) {
        bridge.answers["bridge/upload"] = { linkTo(it) }
        openReply()
        click(field())
        key(Key.Enter)
        assertEquals("nothing to send", 0, sent().size)
        drop(field(), text("notes.txt"), picture("shot.png"))
        until("both") { drafts.attachments("t1").count == 2 }
        click(field())
        key(Key.Enter)
        until("the reply") { sent().size == 1 && "t1" !in drafts.sending }
        val reply = sent().single()
        assertNull(reply.params["text"])
        assertEquals("image/jpeg", reply.params.items("images").single().getValue("mimeType").jsonPrimitive.content)
        assertEquals("file:///up/notes.txt", reply.params.items("attachments").single().getValue("uri").jsonPrimitive.content)
        assertEquals("claude", bridge.asked("bridge/upload").single().text("agent"))
        assertEquals("session-t1", bridge.asked("bridge/upload").single().text("sessionId"))

        // it has left the field, which closes, for the record: with the number of what went with it
        assertTrue(drafts.attachments("t1").isEmpty)
        assertEquals(2, drafts.sentReplies["t1"]!!.single().attachments)
        frames(60)
        assertNull(icon("Add"))
        assertTrue(shows("2"))

        // the bridge keeps no entry for it: it goes when the agent has answered
        bridge.entries["t1"] = listOf(ProjectEntry("e1", drafts.sentReplies["t1"]!!.single().atMs + 5_000, ProjectEntryKind.Agent, agent = "claude", text = "Seen."))
        bridge.change { all -> all.map { it.copy(updatedAt = AT + 1) } }
        until("the answer") { shows("Seen.") }
        assertNull(drafts.sentReplies["t1"])
    }

    @Test fun theyStayWithTheirTask() = projectWindow(task("t1"), task("t2")) {
        openReply("t1")
        drop(field(), text("one.txt"))
        until("the first") { shows("one.txt") }

        // the next task's page: nothing of the first, and a drop is this one's
        openReply("t2")
        until("the other page") { !shows("one.txt") }
        drop(field(), text("two.txt"))
        until("the second") { shows("two.txt") }
        assertEquals(listOf(listOf("one.txt"), listOf("two.txt")), listOf(names("t1"), names("t2")))

        // away from the project, and back
        shell.navigation.select("demo-refactor")
        frames(40)
        shell.navigation.openProject("p1")
        drafts.openTask("t1")
        until("the first again") { shows("one.txt") }
        assertFalse(shows("two.txt"))

        // a page that is closing takes nothing more
        frames(40)
        val at = field()
        drafts.closeTask()
        assertFalse(drop(at, text("late.txt")))
        frames(40)
        assertEquals(listOf("one.txt"), names("t1"))
    }

    @Test fun aFileStillBeingReadGoesToTheTaskItWasDroppedOn() = projectWindow(task("t1"), task("t2")) {
        openReply("t1")
        drafts.reading.lock()
        drop(field(), text("slow.txt"))
        drafts.openTask("t2", openReply = true)
        frames(40)
        drafts.reading.unlock()
        until("it") { drafts.attachments("t1").count == 1 }
        assertTrue(drafts.attachments("t2").isEmpty)

        // and to none when that is gone by then
        drafts.openTask("t1")
        frames(40)
        drafts.reading.lock()
        drop(field(), text("slower.txt"))
        bridge.change { all -> all.filter { it.id != "t1" } }
        frames(10)
        drafts.reading.unlock()
        repeat(20) { frames(1); delay(10) }
        assertTrue(drafts.attachments("t1").isEmpty)
    }

    @Test fun theyGoWithTheirTaskButNotWithAnArchivedProject() = projectWindow(task("t1"), task("t2")) {
        for (id in listOf("t1", "t2")) drafts.attach(id, ReplyAttachments(pictures = listOf(ReplyPicture(byteArrayOf(1)))))
        bridge.change { all -> all.filter { it.id != "t1" } }
        frames(10)
        assertEquals(listOf(0, 1), listOf(pictures("t1"), pictures("t2")))
        val p = bridge.board.projects.single()
        bridge.show(bridge.board.copy(projects = emptyList(), archived = listOf(ArchivedProject(p.id, p.name, ProjectTint.entries.first(), p.agent, 1, AT))))
        frames(10)
        assertEquals(1, pictures("t2"))
        bridge.show(bridge.board.copy(archived = emptyList()))
        frames(10)
        assertEquals(0, pictures("t2"))
    }

    @Test fun aFailedReplyGivesEverythingBackAndUploadsNothingTwice() = projectWindow(task("t1")) {
        bridge.answers["bridge/upload"] = { linkTo(it) }
        bridge.answers["projects/taskReply"] = { throw BridgeError(-1, "The bridge said no") }
        openReply()
        click(field())
        type("Look at these")
        drop(field(), text("notes.txt"), picture("shot.png"))
        until("both") { drafts.attachments("t1").count == 2 }
        click(field())
        key(Key.Enter)
        until("the refusal") { shows("The bridge said no") }
        assertEquals("Look at these", drafts.replies["t1"])
        assertEquals(listOf("notes.txt"), names())
        assertEquals(1, pictures())
        assertNull(drafts.sentReplies["t1"])

        // also after a look at another page
        drafts.closeTask()
        frames(30)
        drafts.openTask("t1")
        frames(60)
        assertTrue(shows("notes.txt") && shows("Look at these") && shows("The bridge said no"))

        bridge.answers -= "projects/taskReply"
        click(field())
        key(Key.Enter)
        until("the second try") { sent().size == 2 && "t1" !in drafts.sending }
        assertEquals("Look at these", sent().last().text("text"))
        assertEquals(1, sent().last().params.items("attachments").size)
        assertEquals("the copy is there already", 1, bridge.asked("bridge/upload").size)
        assertTrue(drafts.attachments("t1").isEmpty)
        assertNull(drafts.replies["t1"])
        frames(40)
        assertFalse(shows("The bridge said no"))
    }

    @Test fun untilTheFilesAreThereTheFieldKeepsEverythingAndOneReplyIsSent() = projectWindow(task("t1")) {
        val answer = CompletableDeferred<Unit>()
        bridge.answers["bridge/upload"] = { answer.await(); linkTo(it) }
        openReply()
        click(field())
        type("Here")
        drop(field(), text("notes.txt"))
        until("it") { names().size == 1 }
        click(field())
        key(Key.Enter)
        until("the upload") { bridge.asked("bridge/upload").size == 1 }
        frames(20)
        key(Key.Enter)
        assertEquals(listOf("Here", listOf("notes.txt"), null), listOf(drafts.replies["t1"], names(), drafts.sentReplies["t1"]))
        assertNull("not taken out while it is on its way", icon("Remove notes.txt"))
        assertFalse(drop(field(), text("more.txt")))
        answer.completeExceptionally(BridgeError(-1, "No room there"))
        until("why") { shows("No room there") }
        assertEquals(0, sent().size)
        assertEquals(1, bridge.asked("bridge/upload").size)
        assertEquals(listOf("Here", listOf("notes.txt")), listOf(drafts.replies["t1"], names()))
    }

    @Test fun anAgentThatTakesNoPicturesGetsThemAsFiles() = projectWindow(task("t1", agent = "codex")) {
        bridge.answers["bridge/upload"] = { linkTo(it) }
        openReply()
        click(icon("Add")!!)
        until("the menu") { shows("Choose files") }
        frames(20)
        assertFalse(shows("Photo library"))
        click(field())   // closes the menu
        frames(30)
        click(field())
        copied = ClipboardContent.Picture(image())
        key(Key.V, ctrl = true)
        until("the picture") { pictures() == 1 }
        frames(20)
        click(field())
        key(Key.Enter)
        until("the reply") { sent().size == 1 }
        val upload = bridge.asked("bridge/upload").single()
        assertEquals("image.png", upload.text("name"))
        assertEquals("PNG", String(Base64.getDecoder().decode(upload.text("data")), 1, 3, Charsets.US_ASCII))
        assertNull(sent().single().params["images"])
        assertEquals(1, sent().single().params.items("attachments").size)
    }

    @Test fun aFileLinkedForTheAgentBeforeIsUploadedToTheNextOne() = projectWindow(task("t1")) {
        bridge.answers["bridge/upload"] = { linkTo(it) }
        val file = text("here.txt")
        openReply()
        drafts.attach("t1", ReplyAttachments(files = listOf(DeskAttachment.Linked(AttachmentMapper.MappedPath(file.path, file.path, file.name, false), file.length(), "text/plain"))))
        drafts.attach("t1", ReplyAttachments(files = listOf(DeskAttachment.Upload(PendingFile("there.txt", byteArrayOf(1))))))
        until("them") { shows("here.txt") }
        click(field())
        key(Key.Enter)
        until("the reply") { sent().size == 1 }
        assertEquals(listOf("here.txt", "there.txt"), bridge.asked("bridge/upload").map { it.text("name") })
        assertEquals("hello here.txt", String(Base64.getDecoder().decode(bridge.asked("bridge/upload").first().text("data"))))
    }
}
