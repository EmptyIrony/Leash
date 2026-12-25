package dev.leash.personal.core

import kotlinx.serialization.json.JsonElement

/** A FrameTransport the test drives by hand. */
class FakeTransport : FrameTransport {
    class Sock(val endpoint: Endpoint, val listener: FrameTransport.Listener) : FrameSocket {
        val sent = mutableListOf<JsonElement>()
        var closed = false
        var accept = true
        /** False: a link that went silent. The pings are counted, not in [sent]. */
        var answersPings = true
        var pings = 0
        override fun send(text: String): Boolean {
            if (!accept) return false
            val m = parseJson(text)
            if (m["op"].string != "ping") { sent += m; return true }
            pings++
            if (answersPings) receive(jsonObj("op" to "pong", "t" to m["t"].int))
            return true
        }
        override fun close() { closed = true }
        fun receive(m: JsonElement) = listener.onText(m.encoded())
        fun ready(extra: Map<String, Any?> = emptyMap()) = receive(jsonObj("op" to "ready", "agents" to emptyList<Any>(), *extra.toList().toTypedArray()))
    }

    val sockets = mutableListOf<Sock>()
    val last: Sock get() = sockets.last()
    var openError: Exception? = null

    override fun open(endpoint: Endpoint, listener: FrameTransport.Listener): FrameSocket {
        openError?.let { throw it }
        return Sock(endpoint, listener).also { sockets += it }
    }
}
