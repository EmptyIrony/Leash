package dev.leash.personal.core.protocol

import dev.leash.personal.core.Issue
import dev.leash.personal.core.toProblem
import java.io.File
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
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

    @Test
    fun aMalformedMessageIsLeashsOwnProblem() {
        val e = runCatching { decodeProtocol<BoardSnapshot>(ProtocolJson.parseToJsonElement("""{"members":[]}"""), "team board") }.exceptionOrNull()
        assertTrue(e is ProtocolError)
        assertEquals(Issue.ProtocolMismatch, e!!.toProblem().issue)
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
