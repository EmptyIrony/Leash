package dev.leash.personal.core

import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString

/**
 * OkHttp WebSocket. No ping interval here: OkHttp fails a link whose pong waits behind a long transfer, so [BridgeConnection]
 * pings and decides ([LinkTiming]). Incoming frames have no size
 * limit (iOS allows 64 MB; attach snapshots are the big ones). NOTE: OkHttp refuses to queue more than 16 MiB of outgoing
 * frames at once, so uploads are capped at [FileLimits.MAX_UPLOAD_BYTES] (11 MB of file); more needs a chunked upload in the bridge.
 */
class OkHttpTransport(
    /** Explicit client platform identifier sent in `X-Leash-Client` (e.g. [CLIENT_ANDROID] or [CLIENT_WINDOWS]). */
    private val clientName: String,
    /**
     * `X-Leash-Device`: "installation/process" ([deviceId]). A new connection with the same value ends the older one, which the
     * bridge may not have noticed is gone; by the first part it knows this installation's own messages.
     */
    private val device: String,
    private val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(LinkTiming.OPEN_MS, TimeUnit.MILLISECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .build(),
) : FrameTransport {
    override fun open(endpoint: Endpoint, listener: FrameTransport.Listener): FrameSocket {
        val request = Request.Builder()
            .url(endpoint.url)
            .header("Authorization", "Bearer " + endpoint.token)
            .header("X-Leash-Client", clientName)
            .header("X-Leash-Device", device)
            .build()
        val opened = java.util.concurrent.atomic.AtomicBoolean(false)
        val ws = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                opened.set(true)
                listener.onOpen()
            }

            override fun onMessage(webSocket: WebSocket, text: String) = listener.onText(text)
            override fun onMessage(webSocket: WebSocket, bytes: ByteString) = listener.onText(bytes.utf8())
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(code, null)
                listener.onClosed(if (reason.isEmpty()) "code $code" else reason)
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = listener.onFailure(t, response?.code)
        })
        return object : FrameSocket {
            override fun send(text: String): Boolean = ws.send(text)
            override fun close() {
                if (opened.get()) ws.close(1001, "going away") else ws.cancel()
            }
        }
    }

    companion object {
        const val CLIENT_ANDROID = "android"
        const val CLIENT_WINDOWS = "windows"

        /** This app process of the installation whose id is kept in [file] (made on first use). */
        fun deviceId(file: File): String {
            val saved = runCatching { file.readText().trim() }.getOrNull()?.takeIf { it.isNotEmpty() }
            val install = saved ?: UUID.randomUUID().toString().also { id ->
                runCatching { file.absoluteFile.parentFile?.mkdirs(); file.writeText(id) }
            }
            return install + "/" + UUID.randomUUID()
        }
    }
}
