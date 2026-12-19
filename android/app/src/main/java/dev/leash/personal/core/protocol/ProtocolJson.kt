package dev.leash.personal.core.protocol

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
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
