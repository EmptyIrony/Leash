package dev.leash.personal.core

import dev.leash.personal.core.protocol.LinkPathKind
import dev.leash.personal.core.protocol.LinkPathPush
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class LinkPathTest {
    @Test
    fun latencySmoothingAndReset() {
        val lat = LinkLatency()
        assertNull(lat.roundedMs)
        assertNull(lat.record(-1.0))
        assertNull(lat.record(Double.NaN))
        assertEquals(20, lat.record(20.0))
        // A single spike is smoothed instead of jumping straight to 120 ms.
        assertEquals(55, lat.record(120.0))
        assertEquals(43, lat.record(20.0))
        assertEquals(35, lat.record(20.0))
        lat.reset()
        assertNull(lat.roundedMs)
        assertEquals(180, lat.record(180.0))
    }

    @Test
    fun wordingForDirectRelayedLocalAndUnknown() {
        val direct = LinkPathPush(LinkPathKind.Direct, null)
        val relayedTok = LinkPathPush(LinkPathKind.Relayed, "tok")
        val relayedUnknown = LinkPathPush(LinkPathKind.Relayed, "xyz")
        val local = LinkPathPush(LinkPathKind.Local, null)
        val unknown = LinkPathPush(LinkPathKind.Unknown, null)

        assertEquals("Direct · 24 ms", LinkPathFormat.badgeText(direct, 24, "Direct", "Relayed", null))
        assertEquals("直连 · 24 ms", LinkPathFormat.badgeText(direct, 24, "直连", "中转", null))
        assertEquals("直连", LinkPathFormat.badgeText(direct, null, "直连", "中转", null))

        assertEquals("Relayed · Tokyo · 180 ms", LinkPathFormat.badgeText(relayedTok, 180, "Direct", "Relayed", "Tokyo"))
        assertEquals("中转 · 东京 · 180 ms", LinkPathFormat.badgeText(relayedTok, 180, "直连", "中转", "东京"))
        assertEquals("中转 · xyz · 210 ms", LinkPathFormat.badgeText(relayedUnknown, 210, "直连", "中转", "xyz"))

        assertEquals("4 ms", LinkPathFormat.badgeText(local, 4, "直连", "中转", null))
        assertNull(LinkPathFormat.badgeText(local, null, "直连", "中转", null))
        assertEquals("32 ms", LinkPathFormat.badgeText(unknown, 32, "Direct", "Relayed", null))
        assertNull(LinkPathFormat.badgeText(unknown, null, "Direct", "Relayed", null))

        assertTrue(LinkPathFormat.isRelayed(relayedTok))
        assertFalse(LinkPathFormat.isRelayed(direct))
        assertFalse(LinkPathFormat.isRelayed(local))
        assertTrue("tok" in LinkPathFormat.KNOWN_DERP_CODES)
        assertFalse("xyz" in LinkPathFormat.KNOWN_DERP_CODES)
    }

    @Test
    fun shorteningDropsAgentsBeforePath() {
        val badge = "中转 · 东京 · 180 ms"
        val agents = "3 个 agent 就绪"

        assertEquals(
            "Mac mini · 中转 · 东京 · 180 ms · 3 个 agent 就绪",
            LinkPathFormat.statusLine("Mac mini", badge, agents, maxUnits = 60),
        )
        assertEquals(
            "Mac mini · 中转 · 东京 · 180 ms",
            LinkPathFormat.statusLine("Mac mini", badge, agents, maxUnits = 34),
        )
        val longBridge = LinkPathFormat.statusLine("Jerry-Studio-Workstation-2026.local", badge, agents, maxUnits = 34)
        assertTrue("path badge stays intact: $longBridge", longBridge.endsWith(" · $badge"))
        assertTrue("long bridge truncates: $longBridge", longBridge.contains("…"))
        assertFalse("agents count gives way first: $longBridge", longBridge.contains(agents))
    }

    @Test
    fun bridgeConnectionMeasuresSmoothedLatencyFromPingsAndResetsOnDisconnect() = runTest {
        val transport = FakeTransport()
        val link = BridgeConnection(backgroundScope, transport, now = { testScheduler.currentTime })
        val latencies = mutableListOf<Int?>()
        link.onLatency = { latencies += it }
        link.visible = true
        link.configure("bridge.example.ts.net", 8787, "tok-123")
        link.connect()
        transport.last.answersPings = false
        transport.last.ready()
        runCurrent()

        // On screen: sends an initial ping 500 ms after connect.
        advanceTimeBy(500); runCurrent()
        assertEquals(1, transport.last.pings)

        // Pong arrives 40 ms later -> latency = 40 ms.
        advanceTimeBy(40); runCurrent()
        transport.last.receive(jsonObj("op" to "pong", "t" to 1))
        runCurrent()
        assertEquals(40, latencies.last())

        // Disconnect clears latency back to null.
        link.disconnect()
        assertNull(latencies.last())
    }

    @Test
    fun appModelHandlesLinkPathPushAndClearsOnDisconnect() = runTest {
        val link = FakeLink()
        val settings = InMemorySettingsStore(Settings(host = "mac.ts.net", port = 8787, token = "tok", bridgeName = "Mac mini"))
        val model = AppModel(backgroundScope, settings, link)
        model.start(); runCurrent()

        link.set(LinkState.Connected)
        link.emit(jsonObj("op" to "link_path", "kind" to "relayed", "relay" to "hkg"))
        runCurrent()
        assertEquals(LinkPathPush(LinkPathKind.Relayed, "hkg"), model.state.value.linkPath)

        link.emit(jsonObj("op" to "link_path", "kind" to "direct"))
        runCurrent()
        assertEquals(LinkPathPush(LinkPathKind.Direct, null), model.state.value.linkPath)

        link.disconnect()
        runCurrent()
        assertNull(model.state.value.linkPath)
        assertNull(model.state.value.linkLatencyMs)
    }
}
