package dev.leash.personal.core.platform

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeConnection
import dev.leash.personal.core.Endpoint
import dev.leash.personal.core.FrameSocket
import dev.leash.personal.core.FrameTransport
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.InMemoryTailnetPrefs
import dev.leash.personal.core.TailnetConfig
import dev.leash.personal.core.TailnetController
import dev.leash.personal.core.TailnetNode
import dev.leash.personal.core.TranslationAvailability
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runTest

/**
 * Pure multiplatform `commonTest` verifying platform-neutral primitives and explicit multi-platform wiring
 * (e.g. Windows desktop Tailnet hostname and default unsupported thought translator) without any Android runtime.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class PlatformPrimitivesTest {
    @Test
    fun formatFixedIsLocaleIndependentAndHandlesRounding() {
        assertEquals("0.00", formatFixed(0.0, 2))
        assertEquals("0.00", formatFixed(-0.001, 2))
        assertEquals("12.4", formatFixed(12.4, 1))
        assertEquals("10.00", formatFixed(9.996, 2))
        assertEquals("-1.3", formatFixed(-1.25, 1))
        assertEquals("150", formatFixed(150.4, 0))
        assertEquals(0L, safeRoundToLong(Double.NaN))
        assertEquals("NaN", formatFixed(Double.NaN, 0))
        assertEquals("08", padTwoDigits(8))
        assertEquals("12", padTwoDigits(12))
    }

    @Test
    fun urlEncodingRoundTripsUtf8AndHandlesMalformedEscapes() {
        val raw = "session 1/a+b&c=中文?"
        val encoded = UrlEncoding.encodeFormUtf8(raw)
        assertEquals("session+1%2Fa%2Bb%26c%3D%E4%B8%AD%E6%96%87%3F", encoded)
        assertEquals(raw, UrlEncoding.decodeFormUtf8(encoded))
        assertEquals("bad%ZZ", UrlEncoding.decodeFormUtf8("bad%ZZ"))
        assertEquals("/tmp/a+b c/文件.txt", UrlEncoding.percentDecodeUtf8("/tmp/a+b%20c/%E6%96%87%E4%BB%B6.txt"))
    }

    @Test
    fun base64CodecHandlesStandardStrictAndMimeInputs() {
        val bytes = ByteArray(257) { (it * 37 + 13).toByte() }
        val encoded = Base64Codec.encode(bytes)
        assertContentEquals(bytes, Base64Codec.decodeStrict(encoded))
        assertContentEquals(bytes, Base64Codec.decodeOrNull(encoded)!!)
        assertContentEquals(bytes, Base64Codec.decodeMime(encoded.chunked(16).joinToString("\r\n")))
        assertNull(Base64Codec.decodeOrNull("not!base64!"))
        assertFailsWith<IllegalArgumentException> { Base64Codec.decodeStrict("aGk=\n") }
        assertFailsWith<IllegalArgumentException> { Base64Codec.decodeStrict("aG=k") }
    }

    @Test
    fun uuidDerivationIsDeterministicAndDistinct() {
        val id = randomUuid()
        val d1 = id.derived(1)
        val d2 = id.derived(2)
        assertNotEquals(id, d1)
        assertNotEquals(d1, d2)
        assertEquals(d1, id.derived(1))
    }

    @Test
    fun desktopWindowsTailnetUsesExplicitHostnameAndDefaultTranslatorIsExplicitlyUnsupported() = runTest {
        var startedHostname: String? = null
        val node = object : TailnetNode {
            override suspend fun start(stateDir: String, authKey: String, controlUrl: String, hostname: String) {
                startedHostname = hostname
            }
            override fun stop() {}
            override suspend fun logout() {}
            override suspend fun proxyPort(host: String, port: Int): Int = 40123
            override suspend fun waitConnected(seconds: Int) {}
            override suspend fun status(): String = """{"state":"connected","ips":["100.64.0.10"],"name":"leash-windows"}"""
        }
        val tailnet = TailnetController(
            scope = backgroundScope,
            node = node,
            prefs = InMemoryTailnetPrefs(TailnetConfig(enabled = true, authKey = "tskey-auth-win")),
            stateDir = "/tmp/tailnet",
            defaultHostname = TailnetController.WINDOWS_DEFAULT_HOSTNAME,
        ).also { it.start() }

        assertEquals(40123, tailnet.proxyPort("bridge.ts.net", 8787))
        assertEquals("leash-windows", startedHostname)

        val noopTransport = object : FrameTransport {
            override fun open(endpoint: Endpoint, listener: FrameTransport.Listener): FrameSocket = object : FrameSocket {
                override fun send(text: String): Boolean = false
                override fun close() {}
            }
        }
        val model = AppModel(
            scope = backgroundScope,
            settings = InMemorySettingsStore(),
            realLink = BridgeConnection(backgroundScope, noopTransport),
            tailnet = tailnet,
        )
        assertEquals(TranslationAvailability.Unsupported, model.thoughtTranslator.refreshAvailability())
    }
}
