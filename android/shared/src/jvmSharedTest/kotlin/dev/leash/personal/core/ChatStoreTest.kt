package dev.leash.personal.core

import dev.leash.personal.core.protocol.CompactionCause
import dev.leash.personal.core.protocol.NoticeKind
import dev.leash.personal.core.protocol.QueuedPrompt
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Frames shaped like the ones the bridge records (bridge/test/mock-agent.mjs, hub.mjs #echo / #recordTurnStats). */
class ChatStoreTest {
    private fun text(t: String) = jsonObj("type" to "text", "text" to t)
    private fun chunk(kind: String, t: String, mid: String? = null, meta: JsonElement? = null) =
        jsonObj("sessionUpdate" to kind, "content" to text(t), "messageId" to mid, "_meta" to meta)

    private fun ChatStore.feed(vararg updates: JsonElement) = updates.forEach { ingest(lastSeq + 1, it) }

    /** This app's message p1 on its way, and what its echo carries. */
    private fun ChatStore.sends(item: MessageItem) { outgoing = listOf(OutgoingMessage("p1", item, OutboxItem.State.Waiting, underWay = true, opensTurn = true)) }
    private val own = jsonObj("leash" to jsonObj("synthetic" to true, "promptId" to "p1"))

    /** The bridge's notes on a tool event (`_meta.leash.tool`, bridge-rs hub/toolnotes.rs). */
    private fun notes(path: String? = null, adds: Int = 0, dels: Int = 0, created: Boolean = false, commit: Boolean = false) =
        jsonObj("leash" to jsonObj("tool" to jsonObj("editedPath" to path, "adds" to adds, "dels" to dels, "created" to created, "commit" to commit)))

    @Test fun textChunksOfOneMessageMergeAndANewIdStartsANewRow() {
        val s = ChatStore("s1")
        s.feed(chunk("agent_message_chunk", "Hi! ", "m1"), chunk("agent_message_chunk", "How can I help?", "m1"), chunk("agent_message_chunk", "Second", "m2"))
        assertEquals(listOf("Hi! How can I help?", "Second"), s.entries.map { (it as ChatEntry.Message).item.text })
    }

    @Test fun ingestDropsAlreadySeenSequenceNumbers() {
        val s = ChatStore("s1")
        s.ingest(1, chunk("agent_message_chunk", "a"))
        s.ingest(1, chunk("agent_message_chunk", "dup"))
        s.ingest(3, chunk("agent_message_chunk", "b"))
        s.ingest(2, chunk("agent_message_chunk", "late"))
        assertEquals("ab", (s.entries.single() as ChatEntry.Message).item.text)
        assertEquals(3, s.lastSeq)
    }

    @Test fun versionBumpsOnEveryChange() {
        val s = ChatStore("s1")
        val v0 = s.version.value
        s.ingest(1, chunk("agent_message_chunk", "a"))
        val v1 = s.version.value
        s.running = true
        assertTrue(v1 > v0)
        assertTrue(s.version.value > v1)
        val v2 = s.version.value
        s.running = true   // unchanged
        assertEquals(v2, s.version.value)
    }

    @Test fun toolCallThenUpdateKeepsOneRowAndParsesTheDiff() {
        val s = ChatStore("s1")
        s.feed(
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t1", "title" to "Edit README.md", "kind" to "edit", "status" to "pending",
                "locations" to listOf(jsonObj("path" to "/tmp/proj/README.md", "line" to 3)),
                "content" to listOf(jsonObj("type" to "diff", "path" to "/tmp/proj/README.md", "oldText" to "a\nb\n", "newText" to "a\nc\n")),
                "_meta" to notes("/tmp/proj/README.md", 1, 1)),
            jsonObj("sessionUpdate" to "tool_call_update", "toolCallId" to "t1", "status" to "completed", "_meta" to notes("/tmp/proj/README.md", 1, 1)),
        )
        val t = (s.entries.single() as ChatEntry.Tool).item
        assertEquals("completed", t.status)
        assertEquals("Edit README.md", t.title)
        assertEquals(listOf("/tmp/proj/README.md:3"), t.locations)
        assertEquals(1, t.diffAdds)
        assertEquals(1, t.diffDels)
        assertEquals("/tmp/proj/README.md", t.editedPath)
    }

    @Test fun anUpdateForAnUnknownToolCreatesTheRow() {
        val s = ChatStore("s1")
        s.feed(jsonObj("sessionUpdate" to "tool_call_update", "toolCallId" to "x", "status" to "failed", "title" to "Bash"))
        assertEquals("failed", (s.entries.single() as ChatEntry.Tool).item.status)
    }

    @Test fun agyStepsToolBecomesAChecklistAndStaysOutOfTheVisibleTools() {
        val s = ChatStore("s1")
        s.feed(jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "p", "name" to "update_steps", "args" to
            jsonObj("steps" to listOf(jsonObj("title" to "Read", "status" to "done"), jsonObj("title" to "Write", "status" to "in progress"), "Test"))))
        val t = (s.entries.single() as ChatEntry.Tool).item
        assertTrue(t.isStepsTool)
        assertEquals(listOf("completed", "in_progress", "pending"), t.checklist.map { it.status })
        val g = (s.displayItems().single() as DisplayItem.Activity).group
        assertTrue(g.visibleTools.isEmpty())
        assertEquals("Write", g.checklist.first { it.status == "in_progress" }.title)
    }

    @Test fun displayGroupsATurnIntoUserActivityAnswerStats() {
        val s = ChatStore("s1")
        s.feed(
            chunk("user_message_chunk", "fix it", "u1", jsonObj("leash" to jsonObj("synthetic" to true))),
            chunk("agent_thought_chunk", "Thinking about it"),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t1", "title" to "Read a.kt", "kind" to "read", "status" to "completed", "locations" to listOf(jsonObj("path" to "/p/a.kt"))),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t2", "title" to "ls", "kind" to "execute", "status" to "completed", "rawInput" to jsonObj("command" to "ls")),
            chunk("agent_message_chunk", "Done."),
            jsonObj("sessionUpdate" to "leash_turn_stats", "usage" to jsonObj("inputTokens" to 1000, "outputTokens" to 40), "durationMs" to 4200, "model" to "m", "stopReason" to "end_turn"),
        )
        val items = s.displayItems()
        assertEquals(listOf("User", "Activity", "Answer", "Stats"), items.map { it::class.simpleName })
        val g = (items[1] as DisplayItem.Activity).group
        assertEquals(ActivitySummary(listOf(SummaryClause(SummaryKind.Explored, 1), SummaryClause(SummaryKind.Ran, 1))), g.summary)
        assertEquals(40, g.stats!!.outputTokens)
        assertEquals("Done.", (items[2] as DisplayItem.Answer).item.text)
    }

    @Test fun anInterimAgentMessageFoldsIntoTheActivityWhenATool_followsIt() {
        val s = ChatStore("s1")
        s.feed(chunk("user_message_chunk", "go", "u"), chunk("agent_message_chunk", "Let me look.", "a1"),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t", "title" to "grep", "kind" to "search", "status" to "completed"),
            chunk("agent_message_chunk", "Found it.", "a2"))
        val items = s.displayItems()
        assertEquals(listOf("User", "Answer", "Activity", "Answer"), items.map { it::class.simpleName })
        assertEquals("Let me look.", (items[1] as DisplayItem.Answer).item.text)
        assertEquals(1, (items[2] as DisplayItem.Activity).group.steps.size)
        assertEquals("Found it.", (items[3] as DisplayItem.Answer).item.text)
    }

    @Test fun aRunningTurnShowsALiveTimeline() {
        val s = ChatStore("s1")
        s.running = true
        s.feed(chunk("user_message_chunk", "go", "u"), chunk("agent_thought_chunk", "hmm"),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t", "title" to "npm test", "kind" to "execute", "status" to "in_progress", "rawInput" to jsonObj("command" to "npm test")))
        val items = s.displayItems()
        assertEquals(listOf("User", "Activity", "Thought", "Segment"), items.map { it::class.simpleName })
        assertTrue((items[1] as DisplayItem.Activity).group.live)
        assertEquals("hmm", (items[2] as DisplayItem.Thought).item.text)
        assertEquals(LiveAction.Running("npm test"), (items[3] as DisplayItem.Segment).segment.liveLine)
        // expanded: no timeline, just the header
        s.expandedGroups = setOf(items[1].id)
        assertEquals(listOf("User", "Activity"), s.displayItems().map { it::class.simpleName })
    }

    @Test fun aRunningTurnWithNoOutputYetStillHasALiveGroupAfterTheUserMessage() {
        val s = ChatStore("s1")
        s.running = true
        s.feed(chunk("user_message_chunk", "go", "u"))
        val items = s.displayItems()
        assertEquals(listOf("User", "Activity"), items.map { it::class.simpleName })
        assertEquals(LiveAction.Thinking, (items[1] as DisplayItem.Activity).group.liveAction)
    }

    @Test fun theOptimisticBubbleIsAdoptedByTheEchoInPlace() {
        val s = ChatStore("s1")
        val bubble = MessageItem(MessageItem.Role.User, "hello", null).also { it.synthetic = true }
        s.sends(bubble)
        s.running = true
        // before the echo: the bubble is the last user row, and no live group yet
        assertEquals(listOf("User"), s.displayItems().map { it::class.simpleName })
        var echoed: String? = null
        s.onEcho = { echoed = it }
        s.feed(chunk("user_message_chunk", "hello", "srv-1", own))
        assertEquals("p1", echoed)
        assertTrue(s.outgoing.isEmpty())
        val row = (s.entries.single() as ChatEntry.Message).item
        assertSame(bubble, row)
        assertEquals("srv-1", row.messageId)
        assertEquals("hello", row.text)
        assertEquals(listOf("User", "Activity"), s.displayItems().map { it::class.simpleName })
    }

    @Test fun anEchoWithoutABubbleIsAnOrdinaryUserRowAndShellEntriesNeverAdoptABubble() {
        val s = ChatStore("s1")
        s.feed(chunk("user_message_chunk", "from another device", "u9", jsonObj("leash" to jsonObj("synthetic" to true))))
        assertEquals("from another device", (s.entries.single() as ChatEntry.Message).item.text)
        val b = MessageItem(MessageItem.Role.User, "typed", null)
        s.sends(b)
        s.feed(chunk("user_message_chunk", "<bash-input>ls</bash-input>", "sh1", jsonObj("leash" to jsonObj("synthetic" to true, "shell" to true))))
        assertEquals(1, s.outgoing.size)
        assertEquals(2, s.entries.size)
        // the same words from someone else are not this app's message
        s.feed(chunk("user_message_chunk", "typed", "u10", jsonObj("leash" to jsonObj("synthetic" to true, "promptId" to "theirs"))))
        assertEquals(1, s.outgoing.size)
        assertEquals(3, s.entries.size)
    }

    @Test fun messagesTheBridgeSentAsOnePromptStayApartAndCountAsOneTurn() {
        fun meta(id: String) = jsonObj("leash" to jsonObj("synthetic" to true, "promptId" to id))
        val s = ChatStore("s1")
        s.feed(
            chunk("user_message_chunk", "one", "u1", meta("p1")), chunk("user_message_chunk", "one more block", "u1", meta("p1")),
            chunk("user_message_chunk", "two", "u1", meta("p2")), chunk("agent_message_chunk", "ok", "a1"), chunk("user_message_chunk", "three", "u2", meta("p3")),
        )
        val users = s.entries.mapNotNull { (it as? ChatEntry.Message)?.item?.takeIf { m -> m.role == MessageItem.Role.User } }
        assertEquals(listOf("one\none more block", "two", "three"), users.map { it.text })
        assertEquals(listOf(0, 0, 1), users.map(s::userTurnIndex))
    }

    @Test fun anEchoInASnapshotAlsoTellsWhichMessageArrived() {
        val s = ChatStore("s1")
        val seen = mutableListOf<String>()
        s.onEcho = { seen += it }
        s.reset(listOf(jsonObj("seq" to 1, "update" to chunk("user_message_chunk", "hello", "u1", own))))
        assertEquals(listOf("p1"), seen)
    }

    @Test fun whatWaitsIsDrawnAfterTheTranscriptAndHidesNoRunningTurn() {
        val s = ChatStore("s1")
        s.running = true
        s.feed(chunk("user_message_chunk", "go", "u"))
        s.outgoing = listOf(OutgoingMessage("p2", MessageItem(MessageItem.Role.User, "later", null), OutboxItem.State.Waiting))
        assertEquals(listOf("User", "Activity", "User"), s.displayItems().map { it::class.simpleName })
    }

    @Test fun syntheticUserBlocksOfOnePromptJoinWithANewline() {
        val s = ChatStore("s1")
        val meta = jsonObj("leash" to jsonObj("synthetic" to true))
        s.feed(chunk("user_message_chunk", "ctx", "u", meta), chunk("user_message_chunk", "ask", "u", meta))
        assertEquals("ctx\nask", (s.entries.single() as ChatEntry.Message).item.text)
    }

    @Test fun imageAndResourceBlocksAttachToTheMessage() {
        val s = ChatStore("s1")
        val png = java.util.Base64.getEncoder().encodeToString(byteArrayOf(1, 2, 3))
        s.feed(
            jsonObj("sessionUpdate" to "user_message_chunk", "messageId" to "u", "content" to jsonObj("type" to "text", "text" to "see"), "_meta" to jsonObj("leash" to jsonObj("synthetic" to true))),
            jsonObj("sessionUpdate" to "user_message_chunk", "messageId" to "u", "content" to jsonObj("type" to "image", "mimeType" to "image/jpeg", "data" to png), "_meta" to jsonObj("leash" to jsonObj("synthetic" to true))),
            jsonObj("sessionUpdate" to "user_message_chunk", "messageId" to "u", "content" to jsonObj("type" to "resource_link", "uri" to "file:///Users/me/.leash/uploads/s/My%20File.txt", "name" to "My File.txt"), "_meta" to jsonObj("leash" to jsonObj("synthetic" to true))),
        )
        val m = (s.entries.single() as ChatEntry.Message).item
        assertEquals(1, m.images.size)
        assertEquals(listOf(FileRef("My File.txt", "/Users/me/.leash/uploads/s/My File.txt")), m.files)
    }

    private fun ref(id: String, w: Int? = 1080, h: Int? = 2400) =
        jsonObj("type" to "image", "mimeType" to "image/png", "ref" to id, "size" to 302114, "width" to w, "height" to h)
    private val synthetic = jsonObj("leash" to jsonObj("synthetic" to true))
    private fun userBlock(block: JsonElement, mid: String = "u", meta: JsonElement? = synthetic) =
        jsonObj("sessionUpdate" to "user_message_chunk", "messageId" to mid, "content" to block, "_meta" to meta)

    @Test fun referenceBlocksParseWithAndWithoutASize() {
        assertEquals(ChatImage.Remote("m_1", "image/png", 302114, 1080, 2400), ChatImage.parse(ref("m_1")))
        assertEquals(ChatImage.Remote("m_1", "image/png", 302114), ChatImage.parse(ref("m_1", null, null)))
        // a size is both numbers or none
        assertEquals(ChatImage.Remote("m_1", "image/png", 302114), ChatImage.parse(ref("m_1", 10, null)))
        assertTrue(ChatImage.parse(jsonObj("type" to "image", "data" to "AQI=")) is ChatImage.Local)
        assertNull(ChatImage.parse(jsonObj("type" to "image", "mimeType" to "image/png")))
        assertNull(ChatImage.parse(jsonObj("type" to "text", "text" to "x")))
        assertNull(ChatImage.parse(jsonObj("type" to "image", "data" to "", "uri" to "https://example.com/a.png")))
    }

    @Test fun toolContentKeepsReferencedImagesInOrderWithItsText() {
        val s = ChatStore("s1")
        s.feed(jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t1", "title" to "Screenshot", "kind" to "other", "status" to "pending"),
            jsonObj("sessionUpdate" to "tool_call_update", "toolCallId" to "t1", "status" to "completed", "content" to listOf(
                jsonObj("type" to "content", "content" to text("shot")), jsonObj("type" to "content", "content" to ref("m_a")))))
        val t = (s.entries.single() as ChatEntry.Tool).item
        assertEquals(listOf("Text", "Image"), t.content.map { it::class.simpleName })
        assertEquals(listOf("m_a"), t.images.map { (it as ChatImage.Remote).ref })
    }

    @Test fun messagesThatAreOnlyAReferencedImageSurvive() {
        val s = ChatStore("s1")
        val child = jsonObj("leash" to jsonObj("subagent" to "c1"))
        s.feed(
            userBlock(ref("m_user"), "u"),
            jsonObj("sessionUpdate" to "agent_message_chunk", "messageId" to "a", "content" to ref("m_agent")),
            jsonObj("sessionUpdate" to "subagent_update", "sessionId" to "c1", "state" to jsonObj("state" to "running")),
            jsonObj("sessionUpdate" to "session_message", "messageId" to "in", "senderSessionId" to "s1", "recipientSessionId" to "c1", "content" to listOf(text("look"), ref("m_prompt")), "_meta" to child),
            jsonObj("sessionUpdate" to "session_message_chunk", "messageId" to "in2", "content" to ref("m_chunk"), "_meta" to child),
            jsonObj("sessionUpdate" to "agent_thought_chunk", "messageId" to "th", "content" to ref("m_thought"), "_meta" to child),
        )
        fun refs(entries: List<ChatEntry>) = entries.filterIsInstance<ChatEntry.Message>().map { e -> e.item.images.map { (it as ChatImage.Remote).ref } }
        assertEquals(listOf(listOf("m_user"), listOf("m_agent")), refs(s.entries))
        assertEquals(listOf(listOf("m_prompt"), listOf("m_chunk"), listOf("m_thought")), refs(s.subagent("c1")!!.entries))
        assertEquals("look", (s.subagent("c1")!!.entries.first() as ChatEntry.Message).item.text)
        // a replaced prompt replaces its images too
        s.feed(jsonObj("sessionUpdate" to "session_message", "messageId" to "in", "recipientSessionId" to "c1", "content" to listOf(text("look"), ref("m_prompt")), "_meta" to child))
        assertEquals(listOf("m_prompt"), refs(s.subagent("c1")!!.entries).first())
    }

    @Test fun theBubbleKeepsItsOwnBytesWhenTheEchoRefersToThem() {
        for (textFirst in listOf(true, false)) {
            val s = ChatStore("s1")
            val photos = listOf(ChatImage.Local(byteArrayOf(1)), ChatImage.Local(byteArrayOf(2)))
            val bubble = MessageItem(MessageItem.Role.User, if (textFirst) "see" else "", null).also { it.synthetic = true; it.images += photos }
            s.sends(bubble)
            if (textFirst) s.feed(userBlock(text("see"), meta = own))
            s.feed(userBlock(ref("m_1"), meta = own), userBlock(ref("m_2"), meta = own))
            assertTrue(s.outgoing.isEmpty())
            val row = (s.entries.single() as ChatEntry.Message).item
            assertSame(bubble, row)
            assertEquals(photos, row.images.toList())
        }
    }

    @Test fun aBubbleWithoutPhotosTakesTheEchosFirstImage() {
        val s = ChatStore("s1")
        s.sends(MessageItem(MessageItem.Role.User, "", null))
        s.feed(userBlock(ref("m_held"), meta = own))
        assertEquals(1, (s.entries.single() as ChatEntry.Message).item.images.size)
    }

    @Test fun theTruncationMarkerIsFlaggedSoTheUiCanWordIt() {
        val s = ChatStore("s1")
        s.reset(listOf(
            jsonObj("seq" to 7, "update" to jsonObj("sessionUpdate" to "notice", "notice" to "historyTruncated", "severity" to "info",
                "_meta" to jsonObj("leash" to jsonObj("synthetic" to true, "historyTruncated" to true)))),
            jsonObj("seq" to 8, "update" to jsonObj("sessionUpdate" to "notice", "notice" to "subagentFailed", "severity" to "error", "description" to "gave up")),
            jsonObj("seq" to 9, "update" to jsonObj("sessionUpdate" to "notice", "notice" to "someNewKind", "severity" to "info")),
        ))
        val items = s.entries.map { (it as ChatEntry.Notice).item }
        assertEquals(listOf(NoticeKind.HistoryTruncated, NoticeKind.SubagentFailed, null), items.map { it.kind })
        assertEquals(listOf(null, "gave up", null), items.map { it.detail })
        assertEquals(listOf("info", "error", "info"), items.map { it.severity })
    }

    @Test fun planPlanUpdateAndRemoval() {
        val s = ChatStore("s1")
        s.feed(jsonObj("sessionUpdate" to "plan", "entries" to listOf(jsonObj("content" to "a", "status" to "completed"), jsonObj("content" to "b", "status" to "pending", "priority" to "high"))))
        val p = (s.entries.single() as ChatEntry.Plan).item
        assertEquals(listOf("a", "b"), p.entries.map { it.content })
        assertEquals("medium", p.entries[0].priority)
        s.feed(jsonObj("sessionUpdate" to "plan_update", "plan" to jsonObj("type" to "markdown", "content" to "# Plan", "path" to "/p/plan.md")))
        assertEquals("# Plan", p.markdown)
        assertTrue(s.displayItems().any { it is DisplayItem.PlanDoc })
        s.feed(jsonObj("sessionUpdate" to "plan_removed"))
        assertTrue(s.entries.isEmpty())
    }

    @Test fun sessionLevelUpdatesFeedTheStoreFields() {
        val s = ChatStore("s1")
        s.feed(
            jsonObj("sessionUpdate" to "session_info_update", "title" to "Chat: hello"),
            jsonObj("sessionUpdate" to "current_mode_update", "currentModeId" to "plan"),
            jsonObj("sessionUpdate" to "usage_update", "used" to 1200, "size" to 200000),
            jsonObj("sessionUpdate" to "available_commands_update", "availableCommands" to listOf(
                jsonObj("name" to "/review", "description" to "Review a PR", "input" to jsonObj("hint" to "pr-number")), jsonObj("name" to "review", "description" to "dup"), jsonObj("name" to "init"))),
            jsonObj("sessionUpdate" to "prompt_suggestions_update", "suggestions" to listOf(
                jsonObj("prompt" to listOf(text("Run the tests"))),
                jsonObj("prompt" to listOf(text("Run the tests"))),
                jsonObj("prompt" to listOf(text("Inspect "), jsonObj("type" to "resource_link", "name" to "main.rs", "uri" to "file:///main.rs"))),
            )),
            jsonObj("sessionUpdate" to "config_option_update", "configOptions" to listOf(
                jsonObj("id" to "model", "name" to "Model", "category" to "model", "type" to "select", "currentValue" to "b",
                    "options" to listOf(jsonObj("value" to "a", "name" to "A"), jsonObj("value" to "b", "name" to "B"))),
                jsonObj("id" to "mode", "name" to "Mode", "category" to "mode", "type" to "select", "currentValue" to "default",
                    "options" to listOf(jsonObj("group" to "Safe", "options" to listOf(jsonObj("value" to "default", "name" to "Default"))))))),
            jsonObj("sessionUpdate" to "notice", "notice" to "promptFailed", "severity" to "error", "description" to "boom"),
        )
        assertEquals("Chat: hello", s.title)
        assertEquals("plan", s.currentMode)
        assertEquals(1200 to 200000, s.usage)
        assertEquals(listOf("review", "init"), s.commands.map { it.name })
        assertEquals("pr-number", s.commands[0].hint)
        assertEquals(listOf("Run the tests", "Inspect main.rs"), s.promptSuggestions)
        s.running = true
        assertTrue(s.promptSuggestions.isEmpty())
        s.feed(jsonObj("sessionUpdate" to "prompt_suggestions_update", "suggestions" to listOf(jsonObj("prompt" to listOf(text("Ship it"))))))
        assertEquals(listOf("Ship it"), s.promptSuggestions)
        s.running = false
        assertEquals(listOf("Ship it"), s.promptSuggestions)
        s.feed(jsonObj("sessionUpdate" to "prompt_suggestions_update", "suggestions" to emptyList<Any>()))
        assertTrue(s.promptSuggestions.isEmpty())
        assertEquals("B", s.modelOption!!.currentName)
        assertEquals("Safe", s.modeOption!!.choices.single().group)
        assertEquals(NoticeKind.PromptFailed to "boom", (s.entries.last() as ChatEntry.Notice).item.let { it.kind to it.detail })
        s.setLocalConfigValue("model", j("a"))
        assertEquals("A", s.modelOption!!.currentName)
    }

    @Test fun whatTheComposerOffersOutlivesAnEmptyAnswer() {
        fun option(id: String, current: String) = jsonObj("id" to id, "category" to id, "currentValue" to current, "options" to listOf(jsonObj("value" to current, "name" to current)))
        val s = ChatStore("s1")
        s.setConfigOptions(j(listOf(option("model", "opus"), option("mode", "auto"))))
        s.setModes(parseJson("""{"currentModeId":"auto","availableModes":[{"id":"auto","name":"Auto"}]}"""))
        for (nothing in listOf(null, JsonNull, j(emptyList<Any>()), j(listOf(jsonObj("name" to "no id"))))) {
            s.setConfigOptions(nothing)
            s.feed(jsonObj("sessionUpdate" to "config_option_update", "configOptions" to nothing))
            assertEquals(listOf("model", "mode"), s.configOptions.map { it.id })
        }
        s.feed(jsonObj("sessionUpdate" to "config_option_update"), jsonObj("sessionUpdate" to "current_mode_update"))
        s.setModes(jsonObj())
        assertEquals(listOf("auto"), s.modes.map { it.id })
        assertEquals("auto", s.currentMode)
        // the list is always the whole one: an agent that no longer has the choice leaves it out
        s.setConfigOptions(j(listOf(option("model", "haiku"))))
        assertNull(s.modeOption)
        assertEquals("haiku", s.modelOption!!.currentName)
    }

    @Test fun theModeOptionFollowsTheAgentsMode() {
        val s = ChatStore("s1")
        s.setConfigOptions(parseJson("""[{"id":"mode","category":"mode","currentValue":"plan","options":[{"value":"plan","name":"Plan"},{"value":"auto","name":"Auto"}]}]"""))
        s.feed(jsonObj("sessionUpdate" to "current_mode_update", "currentModeId" to "auto"))
        assertEquals("auto", s.modeOption!!.current.string)
        assertEquals("auto", s.currentMode)
    }

    @Test fun modesComeFromAttachResults() {
        val s = ChatStore("s1")
        s.setModes(parseJson("""{"currentModeId":"auto","availableModes":[{"id":"auto","name":"Auto"},{"id":"plan"}]}"""))
        assertEquals(listOf(SessionMode("auto", "Auto"), SessionMode("plan", "plan")), s.modes)
        assertEquals("auto", s.currentMode)
        s.setModes(null)
        assertEquals(2, s.modes.size)
    }

    @Test fun subagentUpdatesRouteIntoTheChildAndNeverTouchTheRoot() {
        val s = ChatStore("root")
        val child = jsonObj("leash" to jsonObj("subagent" to "c1"))
        s.feed(
            jsonObj("sessionUpdate" to "subagent_update", "sessionId" to "c1", "title" to "Explore the repo", "description" to "Explore", "state" to jsonObj("state" to "running")),
            jsonObj("sessionUpdate" to "session_message", "messageId" to "m-in", "senderSessionId" to "root", "recipientSessionId" to "c1", "content" to listOf(text("look around")), "_meta" to child),
            jsonObj("sessionUpdate" to "config_option_update", "_meta" to child, "configOptions" to listOf(jsonObj("id" to "model", "category" to "model", "currentValue" to "fable", "options" to listOf(jsonObj("value" to "fable", "name" to "Fable 5.2"))))),
            jsonObj("sessionUpdate" to "agent_message_chunk", "content" to text("child looks"), "_meta" to child),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "ct1", "title" to "Edit a.txt", "kind" to "edit", "status" to "pending", "_meta" to child),
            jsonObj("sessionUpdate" to "subagent_update", "sessionId" to "g1", "title" to "Nested", "state" to jsonObj("state" to "running"), "_meta" to child),
            jsonObj("sessionUpdate" to "session_info_update", "title" to "not the root title", "_meta" to jsonObj("leash" to jsonObj("subagent" to "g1"))),
        )
        assertNull(s.title)
        val sub = s.subagent("c1")!!
        assertEquals(1, s.entries.size)
        assertTrue(sub.isRunning)
        assertEquals("Explore", sub.agentType)
        assertEquals("Fable 5.2", sub.model)
        assertEquals(listOf("user", "agent", "tool", "subagent"), sub.entries.map { e ->
            when (e) { is ChatEntry.Message -> if (e.item.role == MessageItem.Role.User) "user" else "agent"; is ChatEntry.Tool -> "tool"; is ChatEntry.Subagent -> "subagent"; else -> "?" }
        })
        assertEquals("look around", (sub.entries[0] as ChatEntry.Message).item.text)
        assertEquals(setOf("c1", "g1"), sub.lineage)
        assertNotNull(s.subagent("g1"))   // nested ones are indexed too
        assertEquals(listOf("c1"), s.runningSubagents.map { it.sessionId })
        val line = sub.secondaryLine
        assertEquals("Explore", line.agentType)
        assertEquals("Fable 5.2", line.model)
        assertNotNull(line.action)   // running: what it does now, not a step count
        assertNull(line.steps)
        // the tool inside the child still counts as a root-level tool lookup (permission requests find it)
        s.feed(jsonObj("sessionUpdate" to "tool_call_update", "toolCallId" to "ct1", "status" to "completed", "_meta" to child))
        assertEquals("completed", sub.entries.filterIsInstance<ChatEntry.Tool>().single().item.status)
        s.feed(jsonObj("sessionUpdate" to "subagent_update", "sessionId" to "c1", "state" to jsonObj("state" to "idle", "stopReason" to "end_turn")))
        assertFalse(sub.isRunning)
        assertEquals("end_turn", sub.stopReason)
        assertEquals("Explore the repo", sub.title)   // patch: an absent title leaves it
        assertTrue(s.runningSubagents.isEmpty())
    }

    @Test fun aChildUpdateBeforeItsAnnouncementPlacesTheSubagent() {
        val s = ChatStore("root")
        s.feed(jsonObj("sessionUpdate" to "agent_message_chunk", "content" to text("x"), "_meta" to jsonObj("leash" to jsonObj("subagent" to "late"))))
        assertEquals(1, s.entries.size)
        assertNotNull(s.subagent("late"))
    }

    @Test fun resetReplaysEventsFromScratch() {
        val s = ChatStore("s1")
        s.feed(chunk("agent_message_chunk", "old"))
        s.reset(listOf(jsonObj("seq" to 1, "update" to chunk("agent_message_chunk", "fresh")), jsonObj("seq" to 2, "update" to chunk("agent_message_chunk", " text"))))
        assertEquals("fresh text", (s.entries.single() as ChatEntry.Message).item.text)
    }

    @Test fun turnChangesGroupEditsByFileAndDetectACommit() {
        val s = ChatStore("s1")
        s.feed(chunk("user_message_chunk", "edit", "u"),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "e1", "title" to "Write new.txt", "kind" to "edit", "status" to "completed",
                "content" to listOf(jsonObj("type" to "diff", "path" to "/p/new.txt", "newText" to "one\ntwo")), "_meta" to notes("/p/new.txt", 2, 0, created = true)),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "e2", "title" to "Edit a.txt", "kind" to "edit", "status" to "completed",
                "content" to listOf(jsonObj("type" to "diff", "path" to "/p/a.txt", "oldText" to "x\ny", "newText" to "x\nz")), "_meta" to notes("/p/a.txt", 1, 1)),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "e3", "title" to "Edit a.txt", "kind" to "edit", "status" to "failed", "_meta" to notes("/p/a.txt", 5, 5)),
            chunk("agent_message_chunk", "ok"))
        val c = s.displayItems().filterIsInstance<DisplayItem.Changes>().single().changes
        assertEquals(listOf("/p/new.txt", "/p/a.txt"), c.files.map { it.path })
        assertTrue(c.files[0].created)
        assertFalse(c.files[1].created)
        assertEquals(3, c.adds)
        assertEquals(1, c.dels)
        assertEquals("new.txt", c.files[0].relative("/p"))
        assertEquals("/p/new.txt", c.files[0].relative("/p/n"))
        assertEquals("src\\a b.kt", TurnChanges.File("C:\\App\\src\\a b.kt", created = false).relative("c:\\app"))
        assertTrue(c.canCommit)
        s.feed(jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "g", "title" to "git commit", "kind" to "execute", "status" to "completed", "rawInput" to jsonObj("command" to "git -C /p commit -m x"), "_meta" to notes(commit = true)))
        assertFalse(s.displayItems().filterIsInstance<DisplayItem.Changes>().single().changes.canCommit)
    }

    @Test fun aCommitIsTheBridgesNoteOnTheTool() {
        // which commands commit is the bridge's call (hub/toolnotes.rs is_git_commit); the client only reads it
        fun ran(vararg updates: JsonElement): Boolean {
            val t = ToolItem("x")
            updates.forEach(t::apply)
            return TurnChanges.ranCommit(listOf(ChatEntry.Tool(t)))
        }
        val git = jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "x", "kind" to "execute", "rawInput" to jsonObj("command" to "git commit -m hi"))
        assertTrue(ran(jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "x", "kind" to "execute", "_meta" to notes(commit = true))))
        assertFalse("no note (a log from before the bridge sent them): no commit", ran(git))
        assertFalse("the latest note wins", ran(jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "x", "_meta" to notes(commit = true)),
            jsonObj("sessionUpdate" to "tool_call_update", "toolCallId" to "x", "status" to "failed", "_meta" to notes(commit = false))))
    }

    @Test fun lineDiffKeepsContextAndCollapsesTheRest() {
        val old = (1..20).joinToString("\n")
        val new = old.replace("\n10\n", "\nten\n")
        val d = LineDiff.compute(old, new)
        assertEquals(1 to 1, LineDiff.stats(d))
        val h = LineDiff.hunks(d)
        assertTrue(h.first() is DiffLine.Gap)
        assertTrue(h.last() is DiffLine.Gap)
        assertEquals(DiffLine.Del("10"), h.first { it is DiffLine.Del })
        assertEquals(20 + 1, d.size)
        assertEquals(listOf(DiffLine.Add("a"), DiffLine.Add("b")), LineDiff.compute(null, "a\nb"))
    }

    @Test fun durationsAndPercentDecoding() {
        assertEquals(listOf(DurationPart(DurationUnit.Minute, 1), DurationPart(DurationUnit.Second, 3)), durationParts(63.0))
        assertEquals(listOf(DurationPart(DurationUnit.Second, 42)), durationParts(42.4))
        assertEquals(listOf(DurationPart(DurationUnit.Hour, 1), DurationPart(DurationUnit.Minute, 5)), durationParts(3900.0))
        // at most two units by default, zero ones left out; the notification asks for three
        assertEquals(listOf(DurationPart(DurationUnit.Hour, 1)), durationParts(3605.0))
        assertEquals(listOf(DurationPart(DurationUnit.Hour, 1), DurationPart(DurationUnit.Second, 5)), durationParts(3605.0, maxUnits = 3))
        assertEquals(listOf(DurationPart(DurationUnit.Hour, 2), DurationPart(DurationUnit.Minute, 3), DurationPart(DurationUnit.Second, 5)), durationParts(7385.0, maxUnits = 3))
        assertEquals(listOf(DurationPart(DurationUnit.Second, 0)), durationParts(-5.0))
        assertEquals("/a b/ü", FileRef.pathFromUri("file:///a%20b/%C3%BC"))
        assertEquals("/plain", FileRef.pathFromUri("/plain"))
        assertNull(FileRef.pathFromUri("https://x"))
        val (t, refs) = FileRef.extractLinks("look [@a.txt](file:///x/a.txt) here")
        assertEquals("look  here", t)
        assertEquals(listOf(FileRef("a.txt", "/x/a.txt")), refs)
    }

    @Test fun queueAndConfigParsing() {
        val q = QueuedMessage.of(QueuedPrompt(id = "agy:q1", text = "later", imageCount = 1, fileCount = 2, at = 1_000))
        assertEquals(QueuedMessage("agy:q1", "later", 1, 2), q)
        assertNull(ConfigOption.parse(parseJson("{}")))
    }

    @Test fun aSummaryKeepsThreeClausesAndCountsTheRest() {
        fun tool(id: String, kind: String) = jsonObj("sessionUpdate" to "tool_call", "toolCallId" to id, "title" to id, "kind" to kind, "status" to "completed")
        val s = ChatStore("s1")
        s.feed(chunk("user_message_chunk", "go", "u"), tool("a", "read"), tool("b", "read"), tool("c", "execute"), tool("d", "fetch"), tool("e", "think"), chunk("agent_message_chunk", "ok", "m"))
        val g = (s.displayItems()[1] as DisplayItem.Activity).group
        assertEquals(
            ActivitySummary(listOf(SummaryClause(SummaryKind.Explored, 2), SummaryClause(SummaryKind.Ran, 1), SummaryClause(SummaryKind.Browsed, 1)), more = 1),
            g.summary,
        )
        assertFalse(g.summary.isEmpty)
    }

    @Test fun aQuestionToolKeepsTheQuestionAsItsTitleAndSaysSo() {
        val t = ToolItem("q")
        t.apply(jsonObj("name" to "ask_question", "args" to jsonObj("questions" to listOf(jsonObj("question" to "Which one?")))))
        assertEquals("Which one?", t.title)
        assertTrue(t.asked)
        t.apply(jsonObj("title" to "Done asking"))
        assertFalse(t.asked)
    }

    @Test fun aProblemKeepsLeashsOwnIssueAndTheSystemsTextAsItIs() {
        val own = BridgeError.timeout().toProblem()
        assertEquals(Issue.TimedOut, own.issue)
        assertEquals(Problem("boom"), java.io.IOException("boom").toProblem())
        assertEquals(Problem("bridge says no"), BridgeError(-32603, "bridge says no").toProblem())
    }

    @Test fun userTurnIndexAndFirstSeqTrackUndoTargetsAndSkipShellEntries() {
        val s = ChatStore("s1")
        s.reset(listOf(
            jsonObj("seq" to 10, "update" to chunk("user_message_chunk", "turn zero", "u0")),
            jsonObj("seq" to 11, "update" to chunk("agent_message_chunk", "reply zero", "a0")),
            jsonObj("seq" to 12, "update" to chunk("user_message_chunk", "<bash-input>ls</bash-input>", "sh1")),
            jsonObj("seq" to 13, "update" to chunk("user_message_chunk", "<bash-stdout>ok</bash-stdout>", "sh2")),
            jsonObj("seq" to 14, "update" to chunk("user_message_chunk", "turn one", "u1")),
        ))
        val users = s.entries.mapNotNull { (it as? ChatEntry.Message)?.item?.takeIf { m -> m.role == MessageItem.Role.User } }
        assertEquals(4, users.size)
        assertEquals(10, users[0].firstSeq)
        assertEquals(14, users[3].firstSeq)
        assertEquals(0, s.userTurnIndex(users[0]))
        assertNull(s.userTurnIndex(users[1]))
        assertNull(s.userTurnIndex(users[2]))
        assertEquals(1, s.userTurnIndex(users[3]))
    }

    @Test fun isStreamingMessageClosesWhenFollowedByToolPlanOrOutgoingTurn() {
        val s = ChatStore("s1")
        s.running = true
        s.feed(chunk("user_message_chunk", "go", "u1"), chunk("agent_message_chunk", "Let me check.", "a1"))
        val answer = (s.entries.last() as ChatEntry.Message).item
        assertTrue(s.isStreamingMessage(answer))

        // While awaiting echo for a new outgoing prompt, the previous answer is not streaming.
        s.sends(MessageItem(MessageItem.Role.User, "next", null))
        assertFalse(s.isStreamingMessage(answer))
        s.outgoing = emptyList()
        assertTrue(s.isStreamingMessage(answer))

        // While loading history, nothing is streaming.
        s.loading = true
        assertFalse(s.isStreamingMessage(answer))
        s.loading = false
        assertTrue(s.isStreamingMessage(answer))

        // A plan or tool call after the answer closes it even if Answer stays last in displayItems.
        s.feed(jsonObj("sessionUpdate" to "plan", "entries" to listOf(jsonObj("content" to "step 1", "status" to "in_progress"))))
        assertFalse(s.isStreamingMessage(answer))
    }

    @Test fun aCompactionNoticeReplacesItsToolCallLive() {
        val s = ChatStore("cache-2")
        s.ingest(1, jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t-keep", "title" to "Read README.md", "kind" to "read", "status" to "completed"), live = true)
        s.ingest(2, jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "c1", "title" to "Compact conversation", "kind" to "think", "status" to "in_progress"), live = true)
        assertEquals(2, s.entries.size)

        s.ingest(
            3,
            jsonObj(
                "sessionUpdate" to "notice",
                "notice" to "contextCompacted",
                "severity" to "info",
                "compaction" to jsonObj(
                    "cause" to "idle",
                    "at" to 1_797_299_500_000L,
                    "beforeTokens" to 372_000L,
                    "afterTokens" to 19_000L,
                    "toolCallId" to "c1",
                ),
            ),
            live = true,
        )
        assertEquals(2, s.entries.size)
        assertEquals("t-keep", (s.entries[0] as ChatEntry.Tool).item.toolCallId)
        val notice = (s.entries[1] as ChatEntry.Notice).item
        assertEquals(NoticeKind.ContextCompacted, notice.kind)
        assertEquals(CompactionCause.Idle, notice.compaction?.cause)
        assertNull(s.toolIndex["c1"])

        // When no matching tool call exists (unknown id or no compaction payload), nothing else is removed.
        s.ingest(
            4,
            jsonObj(
                "sessionUpdate" to "notice",
                "notice" to "contextCompacted",
                "severity" to "info",
                "compaction" to jsonObj("cause" to "manual", "at" to 1_797_299_600_000L, "toolCallId" to "missing"),
            ),
            live = true,
        )
        s.ingest(
            5,
            jsonObj(
                "sessionUpdate" to "notice",
                "notice" to "contextCompacted",
                "severity" to "info",
            ),
            live = true,
        )
        assertEquals(4, s.entries.size)
        assertEquals("t-keep", (s.entries[0] as ChatEntry.Tool).item.toolCallId)
        assertEquals(CompactionCause.Manual, (s.entries[2] as ChatEntry.Notice).item.compaction?.cause)
        assertNull((s.entries[3] as ChatEntry.Notice).item.compaction)
    }

    @Test fun aCompactionNoticeReplacesItsToolCallInHistoryAndOlderPages() {
        val s = ChatStore("cache-hist")
        s.reset(listOf(
            jsonObj("seq" to 10, "update" to jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "c-hist", "title" to "Compact conversation", "kind" to "think", "status" to "in_progress")),
            jsonObj(
                "seq" to 11,
                "update" to jsonObj(
                    "sessionUpdate" to "notice",
                    "notice" to "contextCompacted",
                    "severity" to "info",
                    "compaction" to jsonObj("cause" to "automatic", "at" to 1_797_299_500_000L, "beforeTokens" to 198_000L, "toolCallId" to "c-hist"),
                ),
            ),
            jsonObj("seq" to 12, "update" to chunk("agent_message_chunk", "newer reply", "m-new")),
        ))
        assertEquals(2, s.entries.size)
        assertEquals(CompactionCause.Automatic, (s.entries[0] as ChatEntry.Notice).item.compaction?.cause)
        assertEquals("newer reply", (s.entries[1] as ChatEntry.Message).item.text)
        assertNull(s.toolIndex["c-hist"])

        val inserted = s.prependHistory(listOf(
            jsonObj("seq" to 1, "update" to jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "t-old", "title" to "Read a.kt", "kind" to "read", "status" to "completed")),
            jsonObj("seq" to 2, "update" to jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "c-old", "title" to "Compact conversation", "kind" to "think", "status" to "in_progress")),
            jsonObj(
                "seq" to 3,
                "update" to jsonObj(
                    "sessionUpdate" to "notice",
                    "notice" to "contextCompacted",
                    "severity" to "info",
                    "compaction" to jsonObj("cause" to "manual", "at" to 1_797_290_000_000L, "toolCallId" to "c-old"),
                ),
            ),
        ))
        assertEquals(2, inserted)
        assertEquals(4, s.entries.size)
        assertEquals("t-old", (s.entries[0] as ChatEntry.Tool).item.toolCallId)
        assertEquals(CompactionCause.Manual, (s.entries[1] as ChatEntry.Notice).item.compaction?.cause)
        assertEquals(CompactionCause.Automatic, (s.entries[2] as ChatEntry.Notice).item.compaction?.cause)
        assertEquals("newer reply", (s.entries[3] as ChatEntry.Message).item.text)
        assertNull(s.toolIndex["c-old"])
    }
}
