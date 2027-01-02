package dev.leash.personal.core.protocol

import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.Issue
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.QueuedMessage
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.parseIsoMillis
import dev.leash.personal.core.toProblem
import java.io.File
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.serializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * The bridge writes one sample per protocol type to the repo-root `fixtures/protocol` (bridge-rs/src/protocol/fixtures.rs);
 * each must decode into the generated Kotlin type and encode back to the same JSON. ios/LeashMacTests does the same with
 * the Swift copies. See fixtures/README.md.
 */
class ProtocolFixturesTest {
    /** Every generated type with a fixture; a fixture without an entry here fails, so a new type cannot go untested. */
    private val types: Map<String, KSerializer<*>> = mapOf(
        "UsageReport" to serializer<UsageReport>(),
        "UsageQueryParams" to serializer<UsageQueryParams>(),
        "UsageBudgetParams" to serializer<UsageBudgetParams>(),
        "UsageBudgetResult" to serializer<UsageBudgetResult>(),
        "QuotaInfo" to serializer<QuotaInfo>(),
        "QuotaPush" to serializer<QuotaPush>(),
        "QuotaResult" to serializer<QuotaResult>(),
        "BoardSnapshot" to serializer<BoardSnapshot>(),
        "TeamPush" to serializer<TeamPush>(),
        "TeamThreadResult" to serializer<TeamThreadResult>(),
        "TeamScheduleResult" to serializer<TeamScheduleResult>(),
        "TeamSettingsResult" to serializer<TeamSettingsResult>(),
        "TeamStartParams" to serializer<TeamStartParams>(),
        "TeamSendParams" to serializer<TeamSendParams>(),
        "TeamHandOverParams" to serializer<TeamHandOverParams>(),
        "TeamThreadParams" to serializer<TeamThreadParams>(),
        "TeamApproveParams" to serializer<TeamApproveParams>(),
        "TeamRenameParams" to serializer<TeamRenameParams>(),
        "TeamSettingsParams" to serializer<TeamSettingsParams>(),
        "TeamScheduleParams" to serializer<TeamScheduleParams>(),
        "TeamScheduleIdParams" to serializer<TeamScheduleIdParams>(),
        "ProjectsPush" to serializer<ProjectsPush>(),
        "ProjectsResult" to serializer<ProjectsResult>(),
        "ProjectResult" to serializer<ProjectResult>(),
        "ProjectTaskResult" to serializer<ProjectTaskResult>(),
        "ProjectTaskDetail" to serializer<ProjectTaskDetail>(),
        "ProjectContextResult" to serializer<ProjectContextResult>(),
        "ProjectReport" to serializer<ProjectReport>(),
        "ProjectCreateParams" to serializer<ProjectCreateParams>(),
        "ProjectUpdateParams" to serializer<ProjectUpdateParams>(),
        "ProjectIdParams" to serializer<ProjectIdParams>(),
        "ProjectContextSetParams" to serializer<ProjectContextSetParams>(),
        "ProjectTaskParams" to serializer<ProjectTaskParams>(),
        "ProjectTaskReplyParams" to serializer<ProjectTaskReplyParams>(),
        "ProjectTaskStatusParams" to serializer<ProjectTaskStatusParams>(),
        "ProjectTaskHandoffParams" to serializer<ProjectTaskHandoffParams>(),
        "ProjectTaskWorktreeParams" to serializer<ProjectTaskWorktreeParams>(),
        "ProjectReportParams" to serializer<ProjectReportParams>(),
        "AgentFlagsPush" to serializer<AgentFlagsPush>(),
        "AgentParams" to serializer<AgentParams>(),
        "AgentPush" to serializer<AgentPush>(),
        "AgentsResult" to serializer<AgentsResult>(),
        "AgentUpdatePush" to serializer<AgentUpdatePush>(),
        "AgentUpdateResult" to serializer<AgentUpdateResult>(),
        "AutoApproveParams" to serializer<AutoApproveParams>(),
        "AutoApproveResult" to serializer<AutoApproveResult>(),
        "BridgeInfo" to serializer<BridgeInfo>(),
        "DeskPush" to serializer<DeskPush>(),
        "LinkPathPush" to serializer<LinkPathPush>(),
        "DetachParams" to serializer<DetachParams>(),
        "NoticedParams" to serializer<NoticedParams>(),
        "OkResult" to serializer<OkResult>(),
        "OrchestratorParams" to serializer<OrchestratorParams>(),
        "OrchestratorResult" to serializer<OrchestratorResult>(),
        "ReadParams" to serializer<ReadParams>(),
        "SessionCreatedPush" to serializer<SessionCreatedPush>(),
        "SessionFlagsPush" to serializer<SessionFlagsPush>(),
        "SessionInfoPush" to serializer<SessionInfoPush>(),
        "SessionList" to serializer<SessionList>(),
        "SessionLockedPush" to serializer<SessionLockedPush>(),
        "SessionRead" to serializer<SessionRead>(),
        "SessionRewoundPush" to serializer<SessionRewoundPush>(),
        "SessionUnlockedPush" to serializer<SessionUnlockedPush>(),
        "AgentRequest" to serializer<AgentRequest>(),
        "AttachParams" to serializer<AttachParams>(),
        "AttachResult" to serializer<AttachResult>(),
        "CancelParams" to serializer<CancelParams>(),
        "ContinueParams" to serializer<ContinueParams>(),
        "ErrorPush" to serializer<ErrorPush>(),
        "HistoryParams" to serializer<HistoryParams>(),
        "HistoryResult" to serializer<HistoryResult>(),
        "PromptCache" to serializer<PromptCache>(),
        "PromptCachePush" to serializer<PromptCachePush>(),
        "PromptHandling" to serializer<PromptHandling>(),
        "PromptParams" to serializer<PromptParams>(),
        "PromptBasis" to serializer<PromptBasis>(),
        "PromptStatus" to serializer<PromptStatus>(),
        "UnsendParams" to serializer<UnsendParams>(),
        "UnsendResult" to serializer<UnsendResult>(),
        "BulkPush" to serializer<BulkPush>(),
        "QueuePush" to serializer<QueuePush>(),
        "RequeueParams" to serializer<RequeueParams>(),
        "RequeueResult" to serializer<RequeueResult>(),
        "ResolvedPush" to serializer<ResolvedPush>(),
        "TurnPush" to serializer<TurnPush>(),
        "UnqueueParams" to serializer<UnqueueParams>(),
        "UnqueueResult" to serializer<UnqueueResult>(),
        "UpdatePush" to serializer<UpdatePush>(),
        "QuotaParams" to serializer<QuotaParams>(),
        "MediaParams" to serializer<MediaParams>(),
        "MediaChunk" to serializer<MediaChunk>(),
        "BrowseParams" to serializer<BrowseParams>(),
        "BrowseResult" to serializer<BrowseResult>(),
        "ReadFileParams" to serializer<ReadFileParams>(),
        "FileText" to serializer<FileText>(),
        "FileData" to serializer<FileData>(),
        "ReadFileChunkParams" to serializer<ReadFileChunkParams>(),
        "FileChunk" to serializer<FileChunk>(),
        "UploadParams" to serializer<UploadParams>(),
        "UploadResult" to serializer<UploadResult>(),
        "ShellParams" to serializer<ShellParams>(),
        "ShellResult" to serializer<ShellResult>(),
        "ShellPush" to serializer<ShellPush>(),
        "BtwParams" to serializer<BtwParams>(),
        "BtwAnswer" to serializer<BtwAnswer>(),
        "AgentLogResult" to serializer<AgentLogResult>(),
        "UsageChangedPush" to serializer<UsageChangedPush>(),
        "NotificationPush" to serializer<NotificationPush>(),
        "BridgeNotice" to serializer<BridgeNotice>(),
        "ContextCompaction" to serializer<ContextCompaction>(),
        "UndoPreviewParams" to serializer<UndoPreviewParams>(),
        "UndoParams" to serializer<UndoParams>(),
        "UndoPreview" to serializer<UndoPreview>(),
        "UndoResult" to serializer<UndoResult>(),
        "ForkParams" to serializer<ForkParams>(),
        "ForkResult" to serializer<ForkResult>(),
        "PhoneRequestPush" to serializer<PhoneRequestPush>(),
        "PhoneResponse" to serializer<PhoneResponse>(),
        "PhoneRelayFrame" to serializer<PhoneRelayFrame>(),
        "PresenceFrame" to serializer<PresenceFrame>(),
        "WorkspaceAnnounceFrame" to serializer<WorkspaceAnnounceFrame>(),
        "WorkspacesPush" to serializer<WorkspacesPush>(),
        "WorkspaceRequestPush" to serializer<WorkspaceRequestPush>(),
        "WorkspaceResponseFrame" to serializer<WorkspaceResponseFrame>(),
        "WorkspaceCancelPush" to serializer<WorkspaceCancelPush>(),
        "WorkspaceToolPayload" to serializer<WorkspaceToolPayload>(),
        "WorkspaceReadResult" to serializer<WorkspaceReadResult>(),
        "WorkspaceChangeResult" to serializer<WorkspaceChangeResult>(),
        "WorkspaceGlobResult" to serializer<WorkspaceGlobResult>(),
        "WorkspaceGrepResult" to serializer<WorkspaceGrepResult>(),
        "WorkspaceBashResult" to serializer<WorkspaceBashResult>(),
        "WorkspaceCommandState" to serializer<WorkspaceCommandState>(),
        "WorkspaceContextArgs" to serializer<WorkspaceContextArgs>(),
        "WorkspaceContext" to serializer<WorkspaceContext>(),
        "WorkspaceSameComputerArgs" to serializer<WorkspaceSameComputerArgs>(),
        "WorkspaceSameComputerResult" to serializer<WorkspaceSameComputerResult>(),
        "SessionWorkspaceRef" to serializer<SessionWorkspaceRef>(),
        "LeashMeta" to serializer<LeashMeta>(),
        "CallProblem" to serializer<CallProblem>(),
    )

    @Test
    fun everyFixtureRoundTripsThroughItsGeneratedType() {
        val files = protocolFixturesDir().listFiles { f -> f.name.endsWith(".json") }.orEmpty().sortedBy { it.name }
        assertTrue("no protocol fixtures", files.isNotEmpty())
        assertEquals("fixtures without a type here, or types without a fixture", files.map { it.nameWithoutExtension }.toSet(), types.keys)
        for (f in files) {
            val sample = ProtocolJson.parseToJsonElement(f.readText())
            @Suppress("UNCHECKED_CAST")
            val ser = types.getValue(f.nameWithoutExtension) as KSerializer<Any>
            val decoded = try {
                ProtocolJson.decodeFromJsonElement(ser, sample)
            } catch (e: Exception) {
                fail("${f.name} does not decode: ${e.message}"); return
            }
            val back = ProtocolJson.encodeToJsonElement(ser, decoded)
            if (!same(sample, back)) fail("${f.name} does not round-trip:\n want $sample\n  got $back")
        }
    }

    @Test
    fun decodingIsStrict() {
        val missing = ProtocolJson.parseToJsonElement("""{"pools":[]}""")
        val error = runCatching { decodeProtocol<QuotaInfo>(missing, "quota") }.exceptionOrNull()
        assertTrue("fetchedAt is required: $error", error is ProtocolError)
        val wrongType = ProtocolJson.parseToJsonElement("""{"pools":[],"fetchedAt":"now"}""")
        assertTrue(runCatching { decodeProtocol<QuotaInfo>(wrongType, "quota") }.exceptionOrNull() is ProtocolError)
        val unknownKind = ProtocolJson.parseToJsonElement("""{"key":"k","mode":"reset"}""")
        assertTrue(runCatching { decodeProtocol<UsageBudgetParams>(unknownKind, "params") }.exceptionOrNull() is ProtocolError)
        // absent and null are "none"; keys this build does not know are skipped
        assertEquals(null, decodeProtocol<QuotaInfo>(JsonNull, "quota"))
        val extra = ProtocolJson.parseToJsonElement("""{"op":"quota","agentId":"agy","quota":{"pools":[],"fetchedAt":1,"later":true}}""")
        assertEquals("agy", decodeProtocol<QuotaPush>(extra, "push")!!.agentId)
    }

    /** The hot-path reader of `_meta.leash` reads what the generated decoder reads, and refuses what it refuses. */
    @Test
    fun leashMetaIsReadLikeTheGeneratedDecoderReadsIt() {
        val sample = ProtocolJson.parseToJsonElement(File(protocolFixturesDir(), "LeashMeta.json").readText())
        val update = JsonObject(mapOf("sessionUpdate" to JsonPrimitive("tool_call"), "_meta" to JsonObject(mapOf("leash" to sample))))
        assertEquals(decodeProtocol<LeashMeta>(sample, "leash"), leashMetaOf(update))
        assertEquals(null, leashMetaOf(JsonObject(mapOf("sessionUpdate" to JsonPrimitive("agent_message_chunk")))))
        assertEquals(null, leashMetaOf(ProtocolJson.parseToJsonElement("""{"_meta":{"other":1}}""")))
        assertEquals(LeashMeta(synthetic = true), leashMetaOf(ProtocolJson.parseToJsonElement("""{"_meta":{"leash":{"synthetic":true,"later":1}}}""")))
        for (bad in listOf(
            """{"leash":"yes"}""", """{"leash":{"synthetic":"true"}}""", """{"leash":{"clientId":3}}""",
            """{"leash":{"tool":{"adds":1,"dels":0,"created":false}}}""", """{"leash":{"tool":{"adds":-1,"dels":0,"created":false,"commit":false}}}""",
            """{"leash":{"tool":{"adds":1.5,"dels":0,"created":false,"commit":false}}}""",
        )) {
            val u = ProtocolJson.parseToJsonElement("""{"_meta":$bad}""")
            assertTrue(bad, runCatching { leashMetaOf(u) }.exceptionOrNull() is ProtocolError)
            assertEquals(null, leashMetaOrNull(u))
        }
    }

    @Test
    fun base64IsDecodedStrictlyASliceAtATime() {
        val bytes = ByteArray(200_003) { (it * 31 + 7).toByte() }
        val text = java.util.Base64.getEncoder().encodeToString(bytes)
        assertTrue(bytes.contentEquals(decodeBase64(text, "file")))
        assertEquals(0, decodeBase64("", "file").size)
        assertTrue("hi".toByteArray().contentEquals(decodeBase64("aGk=", "file")))
        for (bad in listOf("aGk", "aG=k", "aGk=\n", "aé==", "aGk-", "YWJjZGVm\n\n\n\n")) {
            assertTrue(bad, runCatching { decodeBase64(bad, "file") }.exceptionOrNull() is ProtocolError)
        }
    }

    @Test
    fun aMalformedMessageIsLeashsOwnProblem() {
        val e = runCatching { decodeProtocol<BoardSnapshot>(ProtocolJson.parseToJsonElement("""{"members":[]}"""), "team board") }.exceptionOrNull()
        assertTrue(e is ProtocolError)
        assertEquals(Issue.ProtocolMismatch, e!!.toProblem().issue)
    }

    /** The shared samples as the screens keep them: kinds and numbers in, nothing read with defaults. */
    @Test
    fun theHelloAndListSamplesBecomeTheScreensModels() {
        val info = fixture<BridgeInfo>("BridgeInfo")
        val agents = info.agents.map(AgentInfo::of)
        assertEquals(listOf("claude", "agy"), agents.map { it.id })
        assertTrue(agents[0].isReady && agents[0].canUndo && agents[0].imageInput)
        assertEquals("Claude Code", agents[0].name)
        assertEquals(AgentUpdateStage.Updated, agents[0].update?.state)
        assertEquals("down", agents[1].state)
        assertEquals(AgentProblemKind.Exited, agents[1].error?.kind)
        assertEquals(1, agents[1].error?.code)
        assertEquals(AgentUpdateFailure.RestartFailed, agents[1].update?.failure)
        assertEquals(true, agents[1].orchestrator)
        assertEquals(1L, info.bridge.protocolVersion)

        val list = fixture<SessionList>("SessionList")
        assertEquals(listOf("codex"), list.failed)
        val rows = list.sessions.map(SessionSummary::of)
        assertEquals("Fix the save migration", rows[0].thread)
        assertEquals(1, rows[0].pendingCount)
        assertEquals(1797299000000L, rows[0].turnEndedAtMs)
        assertEquals(parseIsoMillis("2026-12-15T09:30:00.000Z"), rows[0].updatedAtMs)
        assertTrue(rows[1].running)   // subagents still working
        assertEquals("", rows[1].cwd)
        assertEquals("claude-desktop", rows[1].lockedBy)
        assertTrue(rows[1].markedUnread)
    }

    /** Messages with ACP content beside their typed fields decode without it, and the content stays as it came. */
    @Test
    fun looseContentStaysBesideTheTypedFields() {
        val sample = ProtocolJson.parseToJsonElement(File(protocolFixturesDir(), "UpdatePush.json").readText())
        val content = ProtocolJson.parseToJsonElement("""{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi"}}""")
        val frame = sample.withField("op", JsonPrimitive("update")).withField("update", content)
        assertEquals(fixture<UpdatePush>("UpdatePush"), decodeProtocol<UpdatePush>(frame, "update push"))
        for (key in listOf("agentId", "sessionId", "epoch", "seq")) {
            val without = JsonObject(frame.jsonObject - key)
            assertTrue(key, runCatching { decodeProtocol<UpdatePush>(without, "update push") }.exceptionOrNull() is ProtocolError)
        }

        val events = ProtocolJson.parseToJsonElement("""[{"seq":57,"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"x"}}}]""")
        val full = ProtocolJson.parseToJsonElement(File(protocolFixturesDir(), "AttachResult.json").readText()).withField("events", events).withField("pending", JsonArray(emptyList()))
        val a = decodeProtocol<AttachResult>(full, "attach")!!
        assertEquals(57L, a.lastSeq)
        assertEquals(listOf(1), a.queue.map(QueuedMessage::of).map { it.imageCount })
        assertEquals(events, full.jsonObject["events"])

        val r = fixture<AgentRequest>("AgentRequest")
        val req = PendingRequest.of(r, ProtocolJson.parseToJsonElement("""{"toolCall":{"title":"Bash"}}"""))
        assertTrue(req.isPermission)
        assertEquals("Bash", req.toolTitle)
        assertEquals("s-claude-sub-1", req.subagent?.sessionId)
        assertEquals(1797299200000L, req.createdAtMs)

        val missingReason = ProtocolJson.parseToJsonElement("""{"key":"claude:r3","sessionId":"s"}""")
        assertTrue("the reason is required", runCatching { decodeProtocol<ResolvedPush>(missingReason, "resolved") }.exceptionOrNull() is ProtocolError)

        val sent = PromptParams(sessionId = "s", id = "p", steer = true).toProtocolJson().withField("prompt", JsonArray(emptyList()))
        assertEquals("""{"sessionId":"s","id":"p","steer":true,"prompt":[]}""", sent.toString())
    }

    @Test
    fun optionalsAreLeftOutNotNull() {
        assertEquals("{}", QuotaResult().toProtocolJson().toString())
        assertEquals("""{"key":"k","mode":"auto"}""", UsageBudgetParams("k", QuotaBudgetMode.Auto).toProtocolJson().toString())
    }

    /** JSON equality, numbers by value: the bridge writes 40 where Kotlin writes 40.0. */
    private fun same(a: JsonElement, b: JsonElement): Boolean = when {
        a is JsonObject && b is JsonObject -> a.keys == b.keys && a.keys.all { same(a.getValue(it), b.getValue(it)) }
        a is JsonArray && b is JsonArray -> a.size == b.size && a.indices.all { same(a[it], b[it]) }
        a is JsonPrimitive && b is JsonPrimitive && !a.isString && !b.isString && a.doubleOrNull != null -> a.doubleOrNull == b.doubleOrNull
        else -> a == b
    }

    companion object {
        fun protocolFixturesDir(): File {
            var d: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
            while (d != null) {
                val f = File(d, "fixtures/protocol")
                if (f.isDirectory) return f
                d = d.parentFile
            }
            error("fixtures/protocol not found above " + System.getProperty("user.dir"))
        }

        /** A shared sample as its type, for tests that start from it and `copy` what they need. */
        inline fun <reified T> fixture(name: String): T =
            ProtocolJson.decodeFromString(serializer<T>(), File(protocolFixturesDir(), "$name.json").readText())
    }
}
