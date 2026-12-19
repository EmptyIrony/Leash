package dev.leash.personal.core.protocol

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement

/**
 * How the bridge's own messages are read and written (BridgeProtocol.kt, generated from bridge-rs/src/protocol). Strict: a
 * missing required field or a wrong type fails. Keys this build does not know are skipped, and an absent optional is left
 * out rather than written as null, as the bridge does.
 */
val ProtocolJson = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
}

/** A bridge-owned message that did not match its type: shown as an error, never read with defaults. */
class ProtocolError(what: String, cause: Throwable) : Exception("the bridge sent a malformed $what: ${cause.message}", cause)

/** [j] as a [T]; null when it is absent or JSON null. A malformed one throws [ProtocolError] naming [what]. */
inline fun <reified T> decodeProtocol(j: JsonElement?, what: String): T? {
    if (j == null || j is JsonNull) return null
    return try {
        ProtocolJson.decodeFromJsonElement<T>(j)
    } catch (e: SerializationException) {
        throw ProtocolError(what, e)
    } catch (e: IllegalArgumentException) {
        throw ProtocolError(what, e)
    }
}

/** A call's result as a [T]: absent, null or malformed all throw [ProtocolError] naming [what]. */
inline fun <reified T> decodeResult(j: JsonElement?, what: String): T =
    decodeProtocol<T>(j, what) ?: throw ProtocolError(what, IllegalArgumentException("no result"))

/** A params struct (or a test value) as JSON. */
inline fun <reified T> T.toProtocolJson(): JsonElement = ProtocolJson.encodeToJsonElement(this)

/**
 * A params struct's JSON with [key] set to loose ACP content (a prompt's blocks) beside its typed fields. Reading works the
 * other way round without help: [decodeProtocol] never visits keys its type lacks (an event list, a request's params).
 */
fun JsonElement.withField(key: String, value: JsonElement): JsonElement = JsonObject((this as? JsonObject).orEmpty() + (key to value))

/**
 * An ACP update's `_meta.leash` ([LeashMeta], bridge-rs protocol/meta.rs); null when it has none. Every update a phone gets
 * comes through here (the streaming hot path), so this is one map lookup for an update without `_meta` and, for one with
 * `_meta.leash`, reads its few keys straight off the parsed tree instead of running the serializer. As strict as the
 * generated decoder (ProtocolFixturesTest holds it to it): a malformed one throws [ProtocolError].
 */
fun leashMetaOf(update: JsonElement): LeashMeta? {
    val meta = (update as? JsonObject)?.get("_meta") as? JsonObject ?: return null
    val l = meta["leash"] ?: return null
    if (l is JsonNull) return null
    val o = l as? JsonObject ?: throw leashField("leash")
    val tool = o["tool"]?.takeUnless { it is JsonNull }?.let { t ->
        val n = t as? JsonObject ?: throw leashField("tool")
        ToolNote(
            editedPath = n.text("editedPath"),
            adds = n.count("adds") ?: throw leashField("tool.adds"),
            dels = n.count("dels") ?: throw leashField("tool.dels"),
            created = n.flag("created") ?: throw leashField("tool.created"),
            commit = n.flag("commit") ?: throw leashField("tool.commit"),
        )
    }
    return LeashMeta(
        synthetic = o.flag("synthetic"), shell = o.flag("shell"), historyTruncated = o.flag("historyTruncated"),
        subagent = o.text("subagent"), clientId = o.text("clientId"), tool = tool,
    )
}

/** [leashMetaOf] for a request's `toolCall` shown on its own: one that does not read has no notes. */
fun leashMetaOrNull(update: JsonElement): LeashMeta? = try { leashMetaOf(update) } catch (e: ProtocolError) { null }

private fun leashField(name: String) = ProtocolError("_meta.leash", IllegalArgumentException("$name is of the wrong type or missing"))

/** A key's value: null when absent or JSON null, else of the right type or [ProtocolError]. */
private inline fun <T> JsonObject.field(key: String, read: (JsonPrimitive) -> T?): T? {
    val v = this[key] ?: return null
    if (v is JsonNull) return null
    return (v as? JsonPrimitive)?.let(read) ?: throw leashField(key)
}

private fun JsonObject.flag(key: String): Boolean? = field(key) { p -> if (p.isString) null else p.booleanOrNull }
private fun JsonObject.text(key: String): String? = field(key) { p -> if (p.isString) p.content else null }
private fun JsonObject.count(key: String): Long? = field(key) { p -> if (p.isString) null else p.longOrNull?.takeIf { it >= 0 } }

private const val BASE64_SLICE = 64 * 1024

/**
 * A large base64 payload (a whole file from bridge/readFile, a chunk of one) as bytes. The text is decoded a slice at a time
 * into the result, so it is not copied whole on the way (`Base64.Decoder.decode(String)` first copies it into a byte array as
 * big as itself). Strict: standard alphabet, padded, nothing else; a bad payload throws [ProtocolError] naming [what].
 */
fun decodeBase64(s: String, what: String): ByteArray {
    fun bad(why: String): Nothing = throw ProtocolError(what, IllegalArgumentException(why))
    if (s.length % 4 != 0) bad("base64 of length ${s.length}")
    val pad = if (s.endsWith("==")) 2 else if (s.endsWith("=")) 1 else 0
    val eq = s.indexOf('=')
    if (eq >= 0 && eq < s.length - pad) bad("base64 padding before the end")
    val out = ByteArray(s.length / 4 * 3 - pad)
    val decoder = java.util.Base64.getDecoder()
    val slice = ByteArray(BASE64_SLICE)
    val piece = ByteArray(BASE64_SLICE / 4 * 3)
    var at = 0
    var i = 0
    while (i < s.length) {
        val end = minOf(i + BASE64_SLICE, s.length)
        for (k in i until end) {
            val c = s[k].code
            if (c > 0x7f) bad("not base64")
            slice[k - i] = c.toByte()
        }
        val n = try {
            decoder.decode(if (end - i == BASE64_SLICE) slice else slice.copyOf(end - i), piece)
        } catch (e: IllegalArgumentException) {
            throw ProtocolError(what, e)
        }
        System.arraycopy(piece, 0, out, at, n)
        at += n
        i = end
    }
    return out
}
