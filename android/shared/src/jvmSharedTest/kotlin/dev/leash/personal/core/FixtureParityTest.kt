package dev.leash.personal.core

import java.io.File
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Golden parity for the chat reducer. Every recorded ACP stream in the repo-root `fixtures/chat` is replayed through
 * [ChatStore] by the cases of its `<name>.expected.json`, and a platform-neutral projection of [ChatStore.displayItems]
 * must equal the case's `expect`. ios/LeashMacTests/FixtureParityTests.swift replays the same cases through the Swift
 * ChatStore against the same files, so the two clients cannot drift apart silently. See fixtures/README.md.
 *
 * `LEASH_REGEN_FIXTURES=1` rewrites every `expect` from this implementation instead of comparing.
 */
class FixtureParityTest {
    @Test fun everyRecordedStreamProjectsToItsExpectation() {
        val dir = fixturesDir()
        val regen = System.getenv("LEASH_REGEN_FIXTURES") == "1"
        val streams = dir.listFiles { f -> f.name.endsWith(".json") && !f.name.endsWith(EXPECTED) }.orEmpty().sortedBy { it.name }
        assertTrue("no recorded streams in $dir", streams.isNotEmpty())
        val failures = mutableListOf<String>()
        for (stream in streams) {
            val name = stream.name.removeSuffix(".json")
            val specFile = File(dir, name + EXPECTED)
            if (!specFile.isFile) { failures += "$name: no $name$EXPECTED"; continue }
            val fixture = parseJson(stream.readText())
            val spec = parseJson(specFile.readText()) as JsonObject
            val cases = spec["cases"].array.orEmpty()
            if (cases.isEmpty()) failures += "$name: $name$EXPECTED has no cases"
            val out = cases.map { c ->
                val actual = projectAll(replay(fixture, c["steps"].array.orEmpty()).displayItems())
                val expected = c["expect"] ?: JsonNull
                if (!regen && expected != actual) {
                    failures += "$name / ${c["name"].string}:\n  expected ${expected.encoded()}\n  actual   ${actual.encoded()}"
                }
                JsonObject((c as JsonObject) + ("expect" to actual))
            }
            val rewritten = pretty.encodeToString(JsonElement.serializer(), JsonObject(spec + ("cases" to JsonArray(out)))) + "\n"
            if (regen) {
                specFile.writeText(rewritten)
            } else if (failures.any { it.startsWith("$name /") }) {
                // what this implementation produced, for a side-by-side diff with the checked-in expectation
                File("build/fixture-parity").apply { mkdirs() }.resolve(name + EXPECTED).writeText(rewritten)
            }
        }
        if (failures.isNotEmpty()) {
            fail("ChatStore diverges from fixtures/chat (actual output in app/build/fixture-parity):\n" + failures.joinToString("\n"))
        }
    }

    /**
     * The bridge counts a tool's diff lines (bridge-rs hub/toolnotes.rs line_stats) and the clients only show its counts,
     * but they still draw the hunks with [LineDiff]: on every tool event of the streams that carries its content, the
     * bridge's counts must be what [LineDiff] counts.
     */
    @Test fun bridgeLineCountsAreTheClientLineDiffs() {
        val dir = fixturesDir()
        var checked = 0
        val failures = mutableListOf<String>()
        fun walk(v: JsonElement?, where: String) {
            when (v) {
                is JsonArray -> v.forEachIndexed { i, x -> walk(x, "$where[$i]") }
                is JsonObject -> {
                    val note = v["_meta"]["leash"]["tool"]
                    val content = v["content"].array
                    if (note != null && content != null) {
                        var adds = 0
                        var dels = 0
                        for (b in content) {
                            if (b["type"].string != "diff") continue
                            val (a, d) = LineDiff.stats(LineDiff.compute(b["oldText"].string, b["newText"].string ?: ""))
                            adds += a
                            dels += d
                        }
                        checked++
                        if (note["adds"].int != adds || note["dels"].int != dels) {
                            failures += "$where: bridge +${note["adds"].int} -${note["dels"].int}, LineDiff +$adds -$dels"
                        }
                    }
                    v.forEach { (k, x) -> walk(x, "$where.$k") }
                }
                else -> {}
            }
        }
        val streams = dir.listFiles { f -> f.name.endsWith(".json") && !f.name.endsWith(EXPECTED) }.orEmpty().sortedBy { it.name }
        for (stream in streams) walk(parseJson(stream.readText()), stream.name)
        assertTrue("no annotated tool content in $dir", checked > 0)
        if (failures.isNotEmpty()) fail(failures.joinToString("\n"))
    }

    // MARK: replay (mirrors AppModel: attach, then live frames one by one)

    private fun replay(fixture: JsonElement, steps: List<JsonElement>): ChatStore {
        val session = fixture["session"]
        val st = ChatStore(session["sessionId"].string ?: "fixture")
        session["_leash"]["agent"].string?.let { st.agent = it }
        st.cwd = session["cwd"].string
        for (step in steps) {
            val from = step["from"].string?.let { key -> fixture[key] ?: error("fixture has no \"$key\"") }
            when (val op = step["op"].string) {
                // a bridge/attach result: a reset replaces the transcript, a catch-up adds the missed events (not live)
                "attach" -> {
                    val events = from["events"].array.orEmpty()
                    val isReset = from["reset"].bool == true
                    if (isReset) st.reset(events) else for (e in events) st.ingest(e["seq"].int ?: 0, e["update"] ?: JsonNull)
                    from["lastSeq"].int?.let { st.lastSeq = if (isReset) it else maxOf(st.lastSeq, it) }
                    st.running = from["running"].bool ?: false
                }
                // live socket frames: `update` ingests live, `turn` flips running; requests and the rest don't touch the transcript
                "frames" -> {
                    val frames = from.array.orEmpty()
                    for (f in frames.take(step["count"].int ?: frames.size)) {
                        when (f["op"].string) {
                            "turn" -> st.running = f["running"].bool == true
                            "update" -> st.ingest(f["seq"].int ?: 0, f["update"] ?: JsonNull, live = true)
                        }
                    }
                }
                "reset" -> st.reset(from.array.orEmpty())
                "ingest" -> for (e in from.array.orEmpty()) st.ingest(e["seq"].int ?: 0, e["update"] ?: JsonNull)
                "running" -> st.running = step["value"].bool == true
                else -> error("unknown step op $op")
            }
        }
        return st
    }

    // MARK: projection (keep in step with FixtureParityTests.swift)

    private fun projectAll(items: List<DisplayItem>): JsonElement = JsonArray(items.map(::project))

    private fun project(d: DisplayItem): JsonObject = when (d) {
        is DisplayItem.User -> obj(
            "kind" to "user", "text" to d.item.text, "images" to d.item.images.size, "files" to d.item.files.map { it.path },
        )
        is DisplayItem.Answer -> obj("kind" to "answer", "text" to d.item.text)
        is DisplayItem.Thought -> obj("kind" to "thought", "text" to d.item.text)
        is DisplayItem.Activity -> d.group.let { g ->
            obj(
                "kind" to "activity", "live" to g.live, "answerFollows" to g.answerFollows, "failed" to g.failedCount,
                "hasStats" to (g.stats != null), "turnModel" to g.turnModel,
                "planEntries" to g.planEntries.map { obj("title" to it.content, "status" to it.status) },
                "checklist" to checklist(g.visibleChecklist), "steps" to g.steps.map(::entry),
                "working" to g.working.takeIf { it },
                "carried" to g.carried?.let { obj("step" to entry(it.step), "messageNext" to it.messageNext, "listed" to (g.carriedGroup != null)) },
            )
        }
        is DisplayItem.Segment -> obj("kind" to "segment", "live" to (d.segment.liveLine != null), "steps" to d.segment.steps.map(::entry))
        is DisplayItem.Checklist -> obj("kind" to "checklist", "isLatest" to d.checklist.isLatest, "steps" to checklist(d.checklist.steps))
        is DisplayItem.Stats -> stats(d.stats)
        is DisplayItem.Notice -> obj("kind" to "notice", "severity" to d.notice.severity)
        is DisplayItem.PlanDoc -> obj("kind" to "planDoc", "markdown" to d.plan.markdown, "path" to d.plan.path)
        is DisplayItem.Changes -> d.changes.let { c ->
            obj(
                "kind" to "changes", "canCommit" to c.canCommit, "adds" to c.adds, "dels" to c.dels,
                "files" to c.files.map { f ->
                    obj("path" to f.path, "adds" to f.adds, "dels" to f.dels, "created" to f.created, "deleted" to f.deleted)
                },
            )
        }
    }

    private fun entry(e: ChatEntry): JsonObject = when (e) {
        is ChatEntry.Message -> obj("type" to "message", "role" to e.item.role.name.lowercase(), "text" to e.item.text)
        is ChatEntry.Tool -> e.item.let { t ->
            obj(
                "type" to "tool", "id" to t.toolCallId, "name" to t.name, "kind" to t.kind, "status" to t.status,
                "adds" to t.diffAdds, "dels" to t.diffDels,
            )
        }
        is ChatEntry.Subagent -> e.item.let { s ->
            obj(
                "type" to "subagent", "sessionId" to s.sessionId, "title" to s.title, "agentType" to s.agentType, "state" to s.state,
                "stopReason" to s.stopReason, "model" to s.model, "entries" to s.entries.map(::entry),
            )
        }
        is ChatEntry.Plan -> obj(
            "type" to "plan", "entries" to e.item.entries.map { obj("title" to it.content, "status" to it.status) },
            "markdown" to e.item.markdown, "path" to e.item.path,
        )
        is ChatEntry.Notice -> obj("type" to "notice", "severity" to e.item.severity)
        is ChatEntry.Stats -> obj("type" to "stats")
    }

    private fun checklist(steps: List<ChecklistStep>) = steps.map { obj("title" to it.title, "status" to it.status) }

    private fun stats(s: TurnStats) = obj(
        "kind" to "stats", "inputTokens" to s.inputTokens, "outputTokens" to s.outputTokens, "thoughtTokens" to s.thoughtTokens,
        "cachedTokens" to s.cachedTokens, "cachedWriteTokens" to s.cachedWriteTokens, "durationMs" to s.durationMs,
        "generationMs" to s.generationMs, "ttftMs" to s.ttftMs, "tokensPerSecond" to num(s.tokensPerSecond),
        "costUsd" to num(s.costUsd), "model" to s.model, "effort" to s.effort, "stopReason" to s.stopReason,
    )

    /** Absent values are left out (never JSON null), so both platforms agree on what a missing field looks like. */
    private fun obj(vararg pairs: Pair<String, Any?>): JsonObject =
        JsonObject(pairs.filter { it.second != null }.associate { it.first to j(it.second) })

    /** A whole double is written as an integer (Swift's JSON has one number type; 42.0 and 42 must read the same). */
    private fun num(d: Double?): Any? = d?.let { if (it % 1.0 == 0.0 && Math.abs(it) < 9e15) it.toLong() else it }

    private fun fixturesDir(): File {
        var d: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (d != null) {
            val f = File(d, "fixtures/chat")
            if (f.isDirectory) return f
            d = d.parentFile
        }
        error("fixtures/chat not found above " + System.getProperty("user.dir"))
    }

    private companion object {
        const val EXPECTED = ".expected.json"

        @OptIn(ExperimentalSerializationApi::class)
        val pretty = Json { prettyPrint = true; prettyPrintIndent = "  " }
    }
}
