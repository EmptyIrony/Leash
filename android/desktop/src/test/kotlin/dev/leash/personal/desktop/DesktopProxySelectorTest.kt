package dev.leash.personal.desktop

import dev.leash.personal.desktop.workspace.DesktopLocalMcpManager
import dev.leash.personal.desktop.workspace.DesktopLocalMcpServerConfig
import java.io.BufferedInputStream
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.ConnectException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketAddress
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.security.MessageDigest
import java.time.Duration
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager
import kotlin.concurrent.thread
import okhttp3.Call
import okhttp3.Dns
import okhttp3.EventListener
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Unit and local-proxy integration tests for [DesktopProxySelector] and [DesktopLocalMcpManager] proxy behaviour.
 * Never alters Windows' real proxy settings.
 */
class DesktopProxySelectorTest {

    // -------------------------------------------------------------------------
    // Unit tests: host classification, Windows settings, overrides, env, PAC, switching
    // -------------------------------------------------------------------------

    @Test fun alwaysDirectHostsBypassSystemProxyPacAndEnvironment() {
        val pacCalls = AtomicInteger(0)
        val pacDelegate = object : ProxySelector() {
            override fun select(uri: URI): List<Proxy> {
                pacCalls.incrementAndGet()
                return listOf(Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("127.0.0.1", 7890)))
            }
            override fun connectFailed(uri: URI, sa: SocketAddress, ioe: IOException) {}
        }

        val withManual = DesktopProxySelector(
            windows = WindowsProxySettingsSource { WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null) },
            env = { mapOf("HTTPS_PROXY" to "http://127.0.0.1:9999", "HTTP_PROXY" to "http://127.0.0.1:9999")[it] },
            pacFallback = pacDelegate,
            log = {},
        )
        val withPac = DesktopProxySelector(
            windows = WindowsProxySettingsSource { WindowsProxySettings(enabled = false, proxyServer = null, proxyOverride = null, autoConfigUrl = "http://127.0.0.1/proxy.pac") },
            env = { null },
            pacFallback = pacDelegate,
            log = {},
        )
        val withEnvOnly = DesktopProxySelector(
            windows = WindowsProxySettingsSource { WindowsProxySettings(enabled = false, proxyServer = null, proxyOverride = null) },
            env = { mapOf("HTTPS_PROXY" to "http://127.0.0.1:9999", "HTTP_PROXY" to "http://127.0.0.1:9999")[it] },
            log = {},
        )

        val directUris = listOf(
            // localhost & 127/8
            "http://localhost:8080/a",
            "https://LOCALHOST./a",
            "http://api.localhost/a",
            "http://127.0.0.1:8787/ws",
            "ws://127.255.255.254:8787/ws",
            // IPv6 loopback
            "http://[::1]:8080/a",
            "ws://[0:0:0:0:0:0:0:1]:8787/ws",
            // RFC 1918 & link-local IPv4
            "http://10.0.0.1/a",
            "http://10.255.255.254/a",
            "http://172.16.0.1/a",
            "http://172.31.255.254/a",
            "http://192.168.0.1/a",
            "http://192.168.255.254/a",
            "http://169.254.0.1/a",
            "http://169.254.169.254/a",
            // IPv6 link-local (fe80::/10) & ULA (fc00::/7)
            "http://[fe80::1]:8080/a",
            "http://[febf::1234]:8080/a",
            "http://[fe80::1%2512]:8080/a",
            "http://[fc00::1]/a",
            "http://[fd00::1]/a",
            "http://[fdff::1]/a",
            // Tailscale: 100.64/10, fd7a:115c:a1e0::/48, *.ts.net
            "ws://100.64.0.1:8787/ws",
            "ws://100.100.100.100:8787/ws",
            "ws://100.127.255.254:8787/ws",
            "ws://[fd7a:115c:a1e0::1]:8787/ws",
            "ws://[fd7a:115c:a1e0:ab12::34]:8787/ws",
            "ws://jerrymac-mini.tail1234.ts.net:8787/ws",
            "wss://bridge.ts.net/ws",
            "https://bridge.ts.net./ws",
            // IPv4-mapped IPv6 for private/Tailscale/loopback
            "http://[::ffff:127.0.0.1]:8080/a",
            "http://[::ffff:10.0.0.5]:8080/a",
            "http://[::ffff:100.64.1.2]:8787/ws",
            "http://[::ffff:192.168.1.5]:8080/a",
            // *.local & plain names without a dot
            "http://macbook.local:8787/ws",
            "https://printer.home.local/a",
            "http://intranet/a",
            "ws://my-mac:8787/ws",
        )

        for (raw in directUris) {
            val uri = URI.create(raw)
            assertEquals("manual should be direct for $raw", listOf(Proxy.NO_PROXY), withManual.select(uri))
            assertEquals("pac should be direct for $raw", listOf(Proxy.NO_PROXY), withPac.select(uri))
            assertEquals("env should be direct for $raw", listOf(Proxy.NO_PROXY), withEnvOnly.select(uri))
        }
        assertEquals("PAC must never be queried for always-direct hosts", 0, pacCalls.get())
    }

    @Test fun publicHostsAndBoundaryAddressesUseConfiguredProxyUnresolved() {
        val selector = DesktopProxySelector(
            windows = WindowsProxySettingsSource { WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null) },
            env = { null },
            log = {},
        )

        val publicUris = listOf(
            "https://example.com/",
            "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent",
            "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-models/",
            "http://8.8.8.8/",
            "https://1.1.1.1/",
            // Boundaries just outside always-direct IPv4 ranges
            "http://100.63.255.255/",
            "http://100.128.0.0/",
            "http://172.15.255.255/",
            "http://172.32.0.0/",
            "http://192.167.1.1/",
            "http://169.253.0.1/",
            // Boundaries just outside always-direct IPv6 ranges
            "http://[2606:4700:4700::1111]/",
            "http://[fec0::1]/",
            "http://[fe7f::1]/",
            "http://[fbff::1]/",
            "http://[fe00::1]/",
            "http://[::ffff:8.8.8.8]/",
            // Lookalike domains
            "https://notts.net/",
            "https://ts.net.example.com/",
            "https://notlocal.com/",
            "https://local.example.com/",
            "https://mylocalhost.com/",
        )

        for (raw in publicUris) {
            val proxies = selector.select(URI.create(raw))
            assertEquals("expected [HTTP, DIRECT] for $raw", 2, proxies.size)
            assertEquals(Proxy.Type.HTTP, proxies[0].type())
            val addr = proxies[0].address() as InetSocketAddress
            assertTrue("proxy address must stay unresolved for $raw", addr.isUnresolved)
            assertEquals("127.0.0.1", addr.hostString)
            assertEquals(7890, addr.port)
            assertEquals(Proxy.NO_PROXY, proxies[1])
        }
    }

    @Test fun parsesWindowsProxyServerFormatsIncludingSocksOnlyAndStripsCredentials() {
        val logs = CopyOnWriteArrayList<String>()
        fun selectWith(server: String, uri: String): List<Proxy> = DesktopProxySelector(
            windows = WindowsProxySettingsSource { WindowsProxySettings(enabled = true, proxyServer = server, proxyOverride = null) },
            env = { null },
            log = { logs += it },
        ).select(URI.create(uri))

        // Per-scheme HTTP + HTTPS
        val httpRes = selectWith("http=127.0.0.1:7890;https=127.0.0.1:7891", "http://example.com/")
        assertEquals(Proxy.Type.HTTP, httpRes[0].type())
        assertEquals(7890, (httpRes[0].address() as InetSocketAddress).port)

        val httpsRes = selectWith("http=127.0.0.1:7890;https=127.0.0.1:7891", "https://example.com/")
        assertEquals(Proxy.Type.HTTP, httpsRes[0].type())
        assertEquals(7891, (httpsRes[0].address() as InetSocketAddress).port)

        // ws -> http, wss -> https
        assertEquals(7890, (selectWith("http=127.0.0.1:7890;https=127.0.0.1:7891", "ws://example.com/ws")[0].address() as InetSocketAddress).port)
        assertEquals(7891, (selectWith("http=127.0.0.1:7890;https=127.0.0.1:7891", "wss://example.com/ws")[0].address() as InetSocketAddress).port)

        // SOCKS-only entry works for http, https, ws, wss
        for (u in listOf("http://example.com/", "https://example.com/", "ws://example.com/ws", "wss://example.com/ws")) {
            val res = selectWith("socks=127.0.0.1:1080", u)
            assertEquals("SOCKS-only must yield SOCKS for $u", Proxy.Type.SOCKS, res[0].type())
            val addr = res[0].address() as InetSocketAddress
            assertEquals("127.0.0.1", addr.hostString)
            assertEquals(1080, addr.port)
            assertEquals(Proxy.NO_PROXY, res[1])
        }

        // Global socks5:// entry
        val socksGlobal = selectWith("socks5://127.0.0.1:7891", "https://example.com/")
        assertEquals(Proxy.Type.SOCKS, socksGlobal[0].type())
        assertEquals(7891, (socksGlobal[0].address() as InetSocketAddress).port)

        // HTTP-only per-scheme does not proxy HTTPS
        assertEquals(listOf(Proxy.NO_PROXY), selectWith("http=127.0.0.1:7890", "https://example.com/"))

        // IPv6 proxy endpoint
        val v6 = selectWith("[::1]:7890", "https://example.com/")
        assertEquals("::1", (v6[0].address() as InetSocketAddress).hostString)
        assertEquals(7890, (v6[0].address() as InetSocketAddress).port)

        // Credentials stripped and NEVER logged
        logs.clear()
        val withCreds = selectWith("http://alice:top-secret-pw@127.0.0.1:7890/", "https://example.com/")
        assertEquals(Proxy.Type.HTTP, withCreds[0].type())
        assertEquals("127.0.0.1", (withCreds[0].address() as InetSocketAddress).hostString)
        assertEquals(7890, (withCreds[0].address() as InetSocketAddress).port)
        assertTrue(logs.none { "alice" in it || "top-secret-pw" in it })
    }

    @Test fun honoursWindowsProxyOverrideList() {
        val override = "*.corp.example.com;exact.example.org;203.0.113.*;*internal*;http://plain-only.example.net;port-match.example.net:8080;<local>"
        val selector = DesktopProxySelector(
            windows = WindowsProxySettingsSource {
                WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = override)
            },
            env = { null },
            log = {},
        )

        // Bypassed by ProxyOverride
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("https://api.corp.example.com/v1")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("https://exact.example.org/")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("http://203.0.113.42/")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("https://my-internal-app.example.com/")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("http://plain-only.example.net/")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("http://port-match.example.net:8080/")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("http://intranet/")))

        // Still proxied (does not match override)
        assertEquals(Proxy.Type.HTTP, selector.select(URI.create("https://corp.example.com/"))[0].type())
        assertEquals(Proxy.Type.HTTP, selector.select(URI.create("https://plain-only.example.net/"))[0].type())
        assertEquals(Proxy.Type.HTTP, selector.select(URI.create("http://port-match.example.net:9090/"))[0].type())
        assertEquals(Proxy.Type.HTTP, selector.select(URI.create("https://public.example.com/"))[0].type())

        // Direct check of <local> matcher itself
        assertTrue(DesktopProxySelector.matchesWindowsOverride("<local>", "myserver", 80, "http"))
        assertFalse(DesktopProxySelector.matchesWindowsOverride("<local>", "myserver.example.com", 80, "http"))
    }

    @Test fun fallsBackToEnvironmentVariablesWhenWindowsProxyIsOff() {
        val envMap = linkedMapOf(
            "HTTPS_PROXY" to "http://127.0.0.1:8443",
            "HTTP_PROXY" to "http://127.0.0.1:8080",
            "ALL_PROXY" to "socks5://127.0.0.1:1080",
            "NO_PROXY" to "skip.example.com, .subonly.example.org, 203.0.113.0/24, 2001:db8::/32, port.example.net:9000",
        )
        val winRef = AtomicReference(WindowsProxySettings(enabled = false, proxyServer = null, proxyOverride = null))
        val selector = DesktopProxySelector(
            windows = WindowsProxySettingsSource { winRef.get() },
            env = { envMap[it] },
            log = {},
        )

        // Windows off -> env vars used
        assertEquals(8443, (selector.select(URI.create("https://api.example.com/"))[0].address() as InetSocketAddress).port)
        assertEquals(8443, (selector.select(URI.create("wss://api.example.com/ws"))[0].address() as InetSocketAddress).port)
        assertEquals(8080, (selector.select(URI.create("http://api.example.com/"))[0].address() as InetSocketAddress).port)
        assertEquals(8080, (selector.select(URI.create("ws://api.example.com/ws"))[0].address() as InetSocketAddress).port)

        // NO_PROXY honoured
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("https://skip.example.com/")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("https://a.skip.example.com/")))
        assertEquals(Proxy.Type.HTTP, selector.select(URI.create("https://notskip.example.com/"))[0].type())
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("https://subonly.example.org/")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("https://x.subonly.example.org/")))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("http://203.0.113.55/")))
        assertEquals(Proxy.Type.HTTP, selector.select(URI.create("http://203.0.114.55/"))[0].type())
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("http://[2001:db8::1]/")))
        assertEquals(Proxy.Type.HTTP, selector.select(URI.create("http://[2001:db9::1]/"))[0].type())
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("http://port.example.net:9000/")))
        assertEquals(Proxy.Type.HTTP, selector.select(URI.create("http://port.example.net:9001/"))[0].type())

        // Remove HTTPS_PROXY -> falls back to ALL_PROXY (socks5)
        envMap.remove("HTTPS_PROXY")
        val allFallback = selector.select(URI.create("https://api.example.com/"))
        assertEquals(Proxy.Type.SOCKS, allFallback[0].type())
        assertEquals(1080, (allFallback[0].address() as InetSocketAddress).port)

        // Lowercase env var support
        envMap.clear()
        envMap["https_proxy"] = "http://127.0.0.1:7777"
        envMap["no_proxy"] = "bypass.example.com"
        assertEquals(7777, (selector.select(URI.create("https://api.example.com/"))[0].address() as InetSocketAddress).port)
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("https://bypass.example.com/")))

        // Windows proxy enabled -> takes precedence over env vars
        winRef.set(WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null))
        assertEquals(7890, (selector.select(URI.create("https://api.example.com/"))[0].address() as InetSocketAddress).port)
    }

    @Test fun delegatesPacAutoConfigUrlToJdkAndConvertsWebSocketSchemes() {
        val seenUris = CopyOnWriteArrayList<URI>()
        val pacDelegate = object : ProxySelector() {
            override fun select(uri: URI): List<Proxy> {
                seenUris += uri
                return listOf(Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("127.0.0.1", 8118)))
            }
            override fun connectFailed(uri: URI, sa: SocketAddress, ioe: IOException) {}
        }
        val winRef = AtomicReference(
            WindowsProxySettings(enabled = false, proxyServer = null, proxyOverride = null, autoConfigUrl = "http://127.0.0.1/proxy.pac"),
        )
        val selector = DesktopProxySelector(
            windows = WindowsProxySettingsSource { winRef.get() },
            env = { null },
            pacFallback = pacDelegate,
            log = {},
        )

        val wssRes = selector.select(URI.create("wss://example.com/ws"))
        assertEquals(Proxy.Type.HTTP, wssRes[0].type())
        assertEquals(8118, (wssRes[0].address() as InetSocketAddress).port)
        assertEquals(Proxy.NO_PROXY, wssRes[1])
        assertEquals("https", seenUris.last().scheme)

        val wsRes = selector.select(URI.create("ws://example.com/ws"))
        assertEquals(8118, (wsRes[0].address() as InetSocketAddress).port)
        assertEquals("http", seenUris.last().scheme)

        // Manual proxy takes precedence over AutoConfigURL
        val before = seenUris.size
        winRef.set(WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null, autoConfigUrl = "http://127.0.0.1/proxy.pac"))
        assertEquals(7890, (selector.select(URI.create("https://example.com/"))[0].address() as InetSocketAddress).port)
        assertEquals(before, seenUris.size)
    }

    @Test fun runtimeSwitchingAndDeadProxyCooldownBehaviour() {
        val now = AtomicLong(1_000L)
        val winRef = AtomicReference(WindowsProxySettings(enabled = false, proxyServer = null, proxyOverride = null))
        val selector = DesktopProxySelector(
            windows = WindowsProxySettingsSource { winRef.get() },
            env = { null },
            nowMs = { now.get() },
            deadProxyCooldownMs = 15_000L,
            log = {},
        )
        val target = URI.create("https://example.com/")

        // 1. Off -> direct
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(target))

        // 2. Switched on -> port 7890
        winRef.set(WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7890", proxyOverride = null))
        assertEquals(7890, (selector.select(target)[0].address() as InetSocketAddress).port)

        // 3. Proxy fails with ConnectException -> suppressed during cooldown
        selector.connectFailed(target, InetSocketAddress.createUnresolved("127.0.0.1", 7890), ConnectException("refused"))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(target))

        // 4. Non-connectivity IOException (e.g. 407 auth failure) does NOT suppress proxy
        now.addAndGet(16_000L)
        assertEquals(7890, (selector.select(target)[0].address() as InetSocketAddress).port)
        selector.connectFailed(target, InetSocketAddress.createUnresolved("127.0.0.1", 7890), IOException("Failed to authenticate with proxy"))
        assertEquals(7890, (selector.select(target)[0].address() as InetSocketAddress).port)

        // 5. Mark dead again, then switch port -> immediately active without waiting for cooldown
        selector.connectFailed(target, InetSocketAddress.createUnresolved("127.0.0.1", 7890), ConnectException("refused"))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(target))
        winRef.set(WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:7897", proxyOverride = null))
        assertEquals(7897, (selector.select(target)[0].address() as InetSocketAddress).port)

        // 6. Switched off -> direct immediately
        winRef.set(WindowsProxySettings(enabled = false, proxyServer = null, proxyOverride = null))
        assertEquals(listOf(Proxy.NO_PROXY), selector.select(target))
    }

    @Test fun readsRealWindowsRegistryWithoutModifyingOrCrashing() {
        // Read-only sanity check on Windows; off-Windows returns null.
        val snapshot = RegistryWindowsProxySettingsSource.read()
        if (System.getProperty("os.name").orEmpty().startsWith("Windows", ignoreCase = true)) {
            assertTrue("expected readable Windows Internet Settings key", snapshot != null)
        }
    }

    // -------------------------------------------------------------------------
    // Real network integration tests (local proxy on 127.0.0.1 + fake public host)
    // -------------------------------------------------------------------------

    @Test fun withoutProxySelectorFakePublicHostFailsAndProxySeesZeroRequests() {
        LocalHttpProxyServer().use { proxy ->
            val directOkHttp = OkHttpClient.Builder()
                .proxySelector(ProxySelector.of(null))
                .connectTimeout(3, TimeUnit.SECONDS)
                .build()
            try {
                directOkHttp.newCall(Request.Builder().url("http://$FAKE_PUBLIC_HOST/hello").build()).execute().close()
                fail("expected direct OkHttp call to fake public host to fail")
            } catch (_: IOException) {
                // expected UnknownHostException
            }

            val directJavaHttp = HttpClient.newBuilder()
                .proxy(HttpClient.Builder.NO_PROXY)
                .connectTimeout(Duration.ofSeconds(3))
                .build()
            try {
                directJavaHttp.send(
                    HttpRequest.newBuilder(URI.create("http://$FAKE_PUBLIC_HOST/hello")).timeout(Duration.ofSeconds(3)).GET().build(),
                    HttpResponse.BodyHandlers.ofString(),
                )
                fail("expected direct java.net.http call to fake public host to fail")
            } catch (_: IOException) {
                // expected
            }

            assertEquals(0, proxy.requestCount.get())
        }
    }

    @Test fun okHttpGetAndJavaNetHttpGetRouteUnresolvedFakeHostThroughLocalProxy() {
        LocalHttpProxyServer().use { proxy ->
            val selector = DesktopProxySelector(
                windows = WindowsProxySettingsSource {
                    WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${proxy.port}", proxyOverride = null)
                },
                env = { null },
                log = {},
            )

            // 1. OkHttp GET to fake public host only the proxy knows (no local DNS lookup)
            val okClient = OkHttpClient.Builder()
                .proxySelector(selector)
                .dns(dnsOf { host -> fail("OkHttp must not resolve target host $host locally when using HTTP proxy"); emptyList() })
                .connectTimeout(5, TimeUnit.SECONDS)
                .build()
            okClient.newCall(Request.Builder().url("http://$FAKE_PUBLIC_HOST/okhttp").build()).execute().use { resp ->
                assertEquals(200, resp.code)
                assertEquals("proxied:http://$FAKE_PUBLIC_HOST/okhttp", resp.body?.string())
            }
            assertEquals(1, proxy.requestCount.get())
            assertTrue(proxy.requestLines.any { it.startsWith("GET http://$FAKE_PUBLIC_HOST/okhttp HTTP/1.1") })

            // 2. java.net.http.HttpClient GET to fake public host
            val javaClient = HttpClient.newBuilder()
                .proxy(selector)
                .connectTimeout(Duration.ofSeconds(5))
                .build()
            val javaResp = javaClient.send(
                HttpRequest.newBuilder(URI.create("http://$FAKE_PUBLIC_HOST/java-http")).timeout(Duration.ofSeconds(5)).GET().build(),
                HttpResponse.BodyHandlers.ofString(),
            )
            assertEquals(200, javaResp.statusCode())
            assertEquals("proxied:http://$FAKE_PUBLIC_HOST/java-http", javaResp.body())
            assertEquals(2, proxy.requestCount.get())
            assertTrue(proxy.requestLines.any { it.startsWith("GET http://$FAKE_PUBLIC_HOST/java-http HTTP/1.1") })
        }
    }

    @Test fun okHttpGetThroughSocksOnlyProxySendsUnresolvedDomain() {
        LocalSocks5Server().use { socks ->
            val selector = DesktopProxySelector(
                windows = WindowsProxySettingsSource {
                    WindowsProxySettings(enabled = true, proxyServer = "socks=127.0.0.1:${socks.port}", proxyOverride = null)
                },
                env = { null },
                log = {},
            )
            val okClient = OkHttpClient.Builder()
                .proxySelector(selector)
                .dns(dnsOf { host -> fail("OkHttp must not resolve target host $host locally when using SOCKS proxy"); emptyList() })
                .connectTimeout(5, TimeUnit.SECONDS)
                .build()
            okClient.newCall(Request.Builder().url("http://$FAKE_PUBLIC_HOST/socks").build()).execute().use { resp ->
                assertEquals(200, resp.code)
                assertEquals("socks-ok:$FAKE_PUBLIC_HOST:80", resp.body?.string())
            }
            assertEquals(1, socks.connectCount.get())
            assertEquals(listOf(FAKE_PUBLIC_HOST), socks.requestedDomains.toList())
        }
    }

    @Test fun okHttpWssUsesConnectTunnelAndWsUsesPlainGetUpgradeThroughHttpProxy() {
        val tls = TestTls.load()
        LocalHttpProxyServer(tlsContext = tls.sslContext).use { proxy ->
            val selector = DesktopProxySelector(
                windows = WindowsProxySettingsSource {
                    WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${proxy.port}", proxyOverride = null)
                },
                env = { null },
                log = {},
            )
            val okClient = OkHttpClient.Builder()
                .proxySelector(selector)
                .sslSocketFactory(tls.sslContext.socketFactory, tls.trustManager)
                .dns(dnsOf { host -> fail("OkHttp must not resolve target host $host locally for proxied WebSocket"); emptyList() })
                .connectTimeout(5, TimeUnit.SECONDS)
                .build()

            // 1. wss:// -> CONNECT tunnel + TLS + WebSocket echo
            val wssOpened = CountDownLatch(1)
            val wssEcho = AtomicReference<String>()
            val wssEchoed = CountDownLatch(1)
            val wssFailure = AtomicReference<Throwable>()
            val wss = okClient.newWebSocket(
                Request.Builder().url("wss://$FAKE_PUBLIC_HOST:8443/ws").build(),
                object : WebSocketListener() {
                    override fun onOpen(webSocket: WebSocket, response: Response) {
                        wssOpened.countDown()
                        webSocket.send("ping-wss")
                    }
                    override fun onMessage(webSocket: WebSocket, text: String) {
                        wssEcho.set(text)
                        wssEchoed.countDown()
                    }
                    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                        wssFailure.set(t)
                        wssOpened.countDown()
                        wssEchoed.countDown()
                    }
                },
            )
            try {
                assertTrue("wss failed: ${wssFailure.get()}", wssOpened.await(5, TimeUnit.SECONDS) && wssFailure.get() == null)
                assertTrue("wss echo timeout: ${wssFailure.get()}", wssEchoed.await(5, TimeUnit.SECONDS))
                assertEquals("echo:ping-wss", wssEcho.get())
                assertTrue("wss must use CONNECT", proxy.requestLines.any { it.startsWith("CONNECT $FAKE_PUBLIC_HOST:8443 HTTP/1.1") })
            } finally {
                wss.close(1000, "done")
            }

            // 2. Plain ws:// -> OkHttp 4.12.0 sends a normal GET with Upgrade: websocket (not CONNECT)
            val wsOpened = CountDownLatch(1)
            val wsEcho = AtomicReference<String>()
            val wsEchoed = CountDownLatch(1)
            val wsFailure = AtomicReference<Throwable>()
            val ws = okClient.newWebSocket(
                Request.Builder().url("ws://$FAKE_PUBLIC_HOST:8787/ws").build(),
                object : WebSocketListener() {
                    override fun onOpen(webSocket: WebSocket, response: Response) {
                        wsOpened.countDown()
                        webSocket.send("ping-ws")
                    }
                    override fun onMessage(webSocket: WebSocket, text: String) {
                        wsEcho.set(text)
                        wsEchoed.countDown()
                    }
                    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                        wsFailure.set(t)
                        wsOpened.countDown()
                        wsEchoed.countDown()
                    }
                },
            )
            try {
                assertTrue("ws failed: ${wsFailure.get()}", wsOpened.await(5, TimeUnit.SECONDS) && wsFailure.get() == null)
                assertTrue("ws echo timeout: ${wsFailure.get()}", wsEchoed.await(5, TimeUnit.SECONDS))
                assertEquals("echo:ping-ws", wsEcho.get())
                assertTrue(
                    "OkHttp 4.12.0 sends GET http://... for plain ws://",
                    proxy.requestLines.any { it.startsWith("GET http://$FAKE_PUBLIC_HOST:8787/ws HTTP/1.1") },
                )
            } finally {
                ws.close(1000, "done")
            }
        }
    }

    @Test fun deadProxyFallsBackToDirectForOkHttpAndMcpManager() {
        val deadPort = unusedLoopbackPort()
        LocalTargetHttpServer().use { target ->
            val selector = DesktopProxySelector(
                windows = WindowsProxySettingsSource {
                    WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:$deadPort", proxyOverride = null)
                },
                env = { null },
                log = {},
            )
            val failedProxyPorts = CopyOnWriteArrayList<Int>()
            val succeededProxies = CopyOnWriteArrayList<Proxy.Type>()

            // 1. OkHttp: public host tries dead proxy, fails over directly to local target server (via test Dns).
            val okClient = OkHttpClient.Builder()
                .proxySelector(selector)
                .dns(dnsOf { listOf(InetAddress.getLoopbackAddress()) })
                .eventListener(object : EventListener() {
                    override fun connectFailed(
                        call: Call,
                        inetSocketAddress: InetSocketAddress,
                        proxy: Proxy,
                        protocol: Protocol?,
                        ioe: IOException,
                    ) {
                        if (proxy.type() == Proxy.Type.HTTP) failedProxyPorts += inetSocketAddress.port
                    }

                    override fun connectEnd(
                        call: Call,
                        inetSocketAddress: InetSocketAddress,
                        proxy: Proxy,
                        protocol: Protocol?,
                    ) {
                        succeededProxies += proxy.type()
                    }
                })
                .connectTimeout(3, TimeUnit.SECONDS)
                .build()
            val startedNs = System.nanoTime()
            okClient.newCall(Request.Builder().url("http://$FAKE_PUBLIC_HOST:${target.port}/direct-ok").build()).execute().use { resp ->
                assertEquals(200, resp.code)
                assertEquals("direct-target:/direct-ok", resp.body?.string())
            }
            val elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startedNs)
            assertTrue("dead proxy failover took too long: ${elapsedMs}ms", elapsedMs < 5_000L)
            assertEquals(1, target.requestCount.get())
            assertTrue("expected dead proxy port $deadPort to be attempted and refused, saw $failedProxyPorts", deadPort in failedProxyPorts)
            assertTrue("expected direct connection fallback, saw $succeededProxies", Proxy.Type.DIRECT in succeededProxies)

            // 2. DesktopLocalMcpManager: dead HTTP proxy notifies connectFailed and falls back directly to local HTTP MCP server.
            val mcpFailed = AtomicInteger(0)
            val mcpSelector = object : ProxySelector() {
                override fun select(uri: URI): List<Proxy> = listOf(
                    Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("127.0.0.1", deadPort)),
                    Proxy.NO_PROXY,
                )
                override fun connectFailed(uri: URI, sa: SocketAddress, ioe: IOException) {
                    mcpFailed.incrementAndGet()
                    selector.connectFailed(uri, sa, ioe)
                }
            }
            val manager = DesktopLocalMcpManager(probeTimeoutMs = 10_000L, proxySelector = mcpSelector)
            val info = manager.reload(
                listOf(
                    DesktopLocalMcpServerConfig(
                        id = "mcp-fallback",
                        name = "mcp-fallback",
                        transport = "http",
                        url = "http://127.0.0.1:${target.port}/mcp",
                    ),
                ),
            ).single()
            assertEquals("MCP dead-proxy fallback failed: ${info.error}", null, info.error)
            assertEquals(1L, info.toolCount)
            assertTrue("expected connectFailed to be notified by MCP manager", mcpFailed.get() >= 1)
            // After connectFailed, DesktopProxySelector suppresses the dead proxy during cooldown.
            assertEquals(listOf(Proxy.NO_PROXY), selector.select(URI.create("http://$FAKE_PUBLIC_HOST:${target.port}/after-cooldown")))
        }
    }

    @Test fun desktopLocalMcpManagerProbesPublicHttpMcpThroughLiveProxy() {
        LocalHttpProxyServer().use { proxy ->
            val selector = DesktopProxySelector(
                windows = WindowsProxySettingsSource {
                    WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${proxy.port}", proxyOverride = null)
                },
                env = { null },
                log = {},
            )
            val manager = DesktopLocalMcpManager(probeTimeoutMs = 10_000L, proxySelector = selector)
            val info = manager.reload(
                listOf(
                    DesktopLocalMcpServerConfig(
                        id = "remote-mcp",
                        name = "remote-mcp",
                        transport = "http",
                        url = "http://$FAKE_PUBLIC_HOST/mcp",
                    ),
                ),
            ).single()
            assertEquals("proxied MCP probe failed: ${info.error}", null, info.error)
            assertEquals(1L, info.toolCount)
            assertEquals(listOf("proxy_echo"), info.tools!!.map { it.name })
            assertTrue(proxy.requestCount.get() >= 2) // initialize + tools/list
        }
    }

    @Test fun proxyAuthRequiredFailsCleanlyWithoutCrashing() {
        LocalHttpProxyServer(requireAuth = true).use { proxy ->
            val selector = DesktopProxySelector(
                windows = WindowsProxySettingsSource {
                    WindowsProxySettings(enabled = true, proxyServer = "http://user:pass@127.0.0.1:${proxy.port}", proxyOverride = null)
                },
                env = { null },
                log = {},
            )
            val okClient = OkHttpClient.Builder()
                .proxySelector(selector)
                .connectTimeout(5, TimeUnit.SECONDS)
                .build()
            okClient.newCall(Request.Builder().url("http://$FAKE_PUBLIC_HOST/auth-test").build()).execute().use { resp ->
                assertEquals(407, resp.code)
            }
            assertEquals(1, proxy.requestCount.get())
        }
    }

    @Test fun switchingProxyPortAndTurningOffTakesEffectOnNextConnection() {
        LocalHttpProxyServer(tag = "proxyA").use { proxyA ->
            LocalHttpProxyServer(tag = "proxyB").use { proxyB ->
                val winRef = AtomicReference(
                    WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${proxyA.port}", proxyOverride = null),
                )
                val selector = DesktopProxySelector(
                    windows = WindowsProxySettingsSource { winRef.get() },
                    env = { null },
                    log = {},
                )
                val okClient = OkHttpClient.Builder()
                    .proxySelector(selector)
                    .connectTimeout(5, TimeUnit.SECONDS)
                    .build()

                // Request 1 -> proxyA (Connection: close so next request opens a fresh connection)
                okClient.newCall(Request.Builder().url("http://$FAKE_PUBLIC_HOST/one").header("Connection", "close").build()).execute().use { resp ->
                    assertEquals(200, resp.code)
                    assertEquals("proxyA:http://$FAKE_PUBLIC_HOST/one", resp.body?.string())
                }
                assertEquals(1, proxyA.requestCount.get())
                assertEquals(0, proxyB.requestCount.get())

                // Switch port at runtime -> proxyB
                winRef.set(WindowsProxySettings(enabled = true, proxyServer = "127.0.0.1:${proxyB.port}", proxyOverride = null))
                okClient.newCall(Request.Builder().url("http://$FAKE_PUBLIC_HOST/two").header("Connection", "close").build()).execute().use { resp ->
                    assertEquals(200, resp.code)
                    assertEquals("proxyB:http://$FAKE_PUBLIC_HOST/two", resp.body?.string())
                }
                assertEquals(1, proxyA.requestCount.get())
                assertEquals(1, proxyB.requestCount.get())

                // Switch off -> direct (fake host fails DNS, neither proxy receives it)
                winRef.set(WindowsProxySettings(enabled = false, proxyServer = null, proxyOverride = null))
                try {
                    okClient.newCall(Request.Builder().url("http://$FAKE_PUBLIC_HOST/three").header("Connection", "close").build()).execute().close()
                    fail("expected direct call to fake host to fail once proxy is turned off")
                } catch (_: IOException) {
                    // expected
                }
                assertEquals(1, proxyA.requestCount.get())
                assertEquals(1, proxyB.requestCount.get())
            }
        }
    }

    // -------------------------------------------------------------------------
    // Local test servers (127.0.0.1 only)
    // -------------------------------------------------------------------------

    private fun unusedLoopbackPort(): Int = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { it.localPort }

    private fun dnsOf(lookup: (String) -> List<InetAddress>): Dns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> = lookup(hostname)
    }

    /**
     * Minimal HTTP/CONNECT/WebSocket proxy server bound to 127.0.0.1 for tests.
     * Answers requests for [FAKE_PUBLIC_HOST] directly (so no DNS or external network is ever touched).
     */
    private class LocalHttpProxyServer(
        private val tag: String = "proxied",
        private val requireAuth: Boolean = false,
        private val tlsContext: SSLContext? = null,
    ) : AutoCloseable {
        private val server = ServerSocket(0, 32, InetAddress.getLoopbackAddress())
        val port: Int = server.localPort
        val requestCount = AtomicInteger(0)
        val requestLines = CopyOnWriteArrayList<String>()
        @Volatile private var closed = false

        private val acceptor = thread(isDaemon = true, name = "test-http-proxy-$port") {
            while (!closed) {
                val client = runCatching { server.accept() }.getOrNull() ?: break
                thread(isDaemon = true, name = "test-http-proxy-conn-$port") {
                    client.use { handle(it) }
                }
            }
        }

        private fun handle(socket: Socket) {
            socket.soTimeout = 5_000
            val input = BufferedInputStream(socket.getInputStream())
            val output = socket.getOutputStream()
            val req = readHttpRequest(input) ?: return
            requestCount.incrementAndGet()
            requestLines += req.requestLine

            if (requireAuth) {
                writeResponse(output, "407 Proxy Authentication Required", "Proxy-Authenticate: Basic realm=\"test\"\r\n", "auth required")
                return
            }

            val parts = req.requestLine.split(' ')
            if (parts.size < 2) return
            val method = parts[0]
            val target = parts[1]

            if (method.equals("CONNECT", ignoreCase = true)) {
                output.write("HTTP/1.1 200 Connection Established\r\n\r\n".toByteArray(StandardCharsets.US_ASCII))
                output.flush()
                val ctx = tlsContext ?: return
                val sslSocket = ctx.socketFactory.createSocket(socket, target.substringBefore(':'), target.substringAfter(':', "443").toInt(), true) as SSLSocket
                sslSocket.useClientMode = false
                sslSocket.startHandshake()
                val tlsIn = BufferedInputStream(sslSocket.getInputStream())
                val tlsOut = sslSocket.getOutputStream()
                val inner = readHttpRequest(tlsIn) ?: return
                if (inner.headers["upgrade"].equals("websocket", ignoreCase = true)) {
                    serveWebSocketEcho(inner, tlsIn, tlsOut)
                } else {
                    writeResponse(tlsOut, "200 OK", "", "$tag:https://$target")
                }
                return
            }

            if (req.headers["upgrade"].equals("websocket", ignoreCase = true)) {
                serveWebSocketEcho(req, input, output)
                return
            }

            if (target.endsWith("/mcp")) {
                val mcpReply = mcpJsonReply(req.body)
                writeResponse(output, "200 OK", "Content-Type: application/json\r\nMcp-Session-Id: sess-1\r\n", mcpReply)
                return
            }

            writeResponse(output, "200 OK", "", "$tag:$target")
        }

        override fun close() {
            closed = true
            runCatching { server.close() }
            acceptor.join(1_000)
        }
    }

    /** Minimal SOCKS5 server on 127.0.0.1 that accepts ATYP=0x03 (domain name) and serves an HTTP 200 reply. */
    private class LocalSocks5Server : AutoCloseable {
        private val server = ServerSocket(0, 16, InetAddress.getLoopbackAddress())
        val port: Int = server.localPort
        val connectCount = AtomicInteger(0)
        val requestedDomains = CopyOnWriteArrayList<String>()
        @Volatile private var closed = false

        private val acceptor = thread(isDaemon = true, name = "test-socks5-$port") {
            while (!closed) {
                val client = runCatching { server.accept() }.getOrNull() ?: break
                thread(isDaemon = true, name = "test-socks5-conn-$port") {
                    client.use { handle(it) }
                }
            }
        }

        private fun handle(socket: Socket) {
            socket.soTimeout = 5_000
            val input = BufferedInputStream(socket.getInputStream())
            val output = socket.getOutputStream()

            // Greeting: VER=5, NMETHODS, METHODS...
            val ver = input.read()
            val nMethods = input.read()
            if (ver != 5 || nMethods < 0) return
            readExact(input, nMethods)
            output.write(byteArrayOf(5, 0)) // NO AUTH
            output.flush()

            // Request: VER=5, CMD=1(CONNECT), RSV=0, ATYP
            val reqHead = readExact(input, 4) ?: return
            if (reqHead[0].toInt() != 5 || reqHead[1].toInt() != 1) return
            val atyp = reqHead[3].toInt() and 0xFF
            val host = when (atyp) {
                3 -> {
                    val len = input.read()
                    val nameBytes = readExact(input, len) ?: return
                    String(nameBytes, StandardCharsets.US_ASCII)
                }
                1 -> {
                    val ip = readExact(input, 4) ?: return
                    ip.joinToString(".") { (it.toInt() and 0xFF).toString() }
                }
                else -> return
            }
            val portBytes = readExact(input, 2) ?: return
            val targetPort = ((portBytes[0].toInt() and 0xFF) shl 8) or (portBytes[1].toInt() and 0xFF)
            connectCount.incrementAndGet()
            if (atyp == 3) requestedDomains += host

            // Reply: succeeded, bound 127.0.0.1:0
            output.write(byteArrayOf(5, 0, 0, 1, 127, 0, 0, 1, 0, 0))
            output.flush()

            // Serve tunneled HTTP request directly
            readHttpRequest(input) ?: return
            writeResponse(output, "200 OK", "", "socks-ok:$host:$targetPort")
        }

        override fun close() {
            closed = true
            runCatching { server.close() }
            acceptor.join(1_000)
        }
    }

    /** Local direct target server (serves both plain GET and Streamable HTTP MCP JSON-RPC). */
    private class LocalTargetHttpServer : AutoCloseable {
        private val server = ServerSocket(0, 16, InetAddress.getLoopbackAddress())
        val port: Int = server.localPort
        val requestCount = AtomicInteger(0)
        @Volatile private var closed = false

        private val acceptor = thread(isDaemon = true, name = "test-target-$port") {
            while (!closed) {
                val client = runCatching { server.accept() }.getOrNull() ?: break
                thread(isDaemon = true, name = "test-target-conn-$port") {
                    client.use { handle(it) }
                }
            }
        }

        private fun handle(socket: Socket) {
            socket.soTimeout = 5_000
            val input = BufferedInputStream(socket.getInputStream())
            val output = socket.getOutputStream()
            val req = readHttpRequest(input) ?: return
            requestCount.incrementAndGet()
            val path = req.requestLine.split(' ').getOrNull(1).orEmpty()
            if (path.endsWith("/mcp")) {
                writeResponse(output, "200 OK", "Content-Type: application/json\r\nMcp-Session-Id: sess-direct\r\n", mcpJsonReply(req.body))
            } else {
                writeResponse(output, "200 OK", "", "direct-target:$path")
            }
        }

        override fun close() {
            closed = true
            runCatching { server.close() }
            acceptor.join(1_000)
        }
    }

    private data class ParsedHttpRequest(
        val requestLine: String,
        val headers: Map<String, String>,
        val body: String,
    )

    private data class TestTls(
        val sslContext: SSLContext,
        val trustManager: X509TrustManager,
    ) {
        companion object {
            fun load(): TestTls {
                val ks = KeyStore.getInstance("PKCS12")
                val password = TEST_CERT_PASS.toCharArray()
                ks.load(ByteArrayInputStream(Base64.getDecoder().decode(TEST_CERT_P12_B64)), password)
                val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(ks, password) }
                val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(ks) }
                val tm = tmf.trustManagers.filterIsInstance<X509TrustManager>().first()
                val ctx = SSLContext.getInstance("TLS").apply { init(kmf.keyManagers, arrayOf(tm), null) }
                return TestTls(ctx, tm)
            }
        }
    }

    companion object {
        private const val FAKE_PUBLIC_HOST = "fake-proxy-only.example.invalid"
        private const val TEST_CERT_PASS = "testpass"
        // Self-signed test-only PKCS12 certificate for CN/SAN=fake-proxy-only.example.invalid (valid 10,000 days).
        private const val TEST_CERT_P12_B64 =
            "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"

        private fun mcpJsonReply(requestBody: String): String =
            if ("\"initialize\"" in requestBody) {
                """{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}"""
            } else {
                """{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"proxy_echo","description":"echo"}]}}"""
            }

        private fun readHttpRequest(input: InputStream): ParsedHttpRequest? {
            val headerBytes = ArrayList<Byte>(256)
            var matched = 0
            while (true) {
                val b = input.read()
                if (b < 0) return null
                headerBytes.add(b.toByte())
                matched = when {
                    matched == 0 && b == '\r'.code -> 1
                    matched == 1 && b == '\n'.code -> 2
                    matched == 2 && b == '\r'.code -> 3
                    matched == 3 && b == '\n'.code -> 4
                    b == '\r'.code -> 1
                    else -> 0
                }
                if (matched == 4) break
            }
            val text = String(headerBytes.toByteArray(), StandardCharsets.ISO_8859_1)
            val lines = text.split("\r\n").filter { it.isNotEmpty() }
            if (lines.isEmpty()) return null
            val headers = LinkedHashMap<String, String>()
            for (i in 1 until lines.size) {
                val colon = lines[i].indexOf(':')
                if (colon > 0) {
                    headers[lines[i].substring(0, colon).trim().lowercase()] = lines[i].substring(colon + 1).trim()
                }
            }
            val len = headers["content-length"]?.toIntOrNull() ?: 0
            val body = if (len > 0) {
                val buf = readExact(input, len) ?: ByteArray(0)
                String(buf, StandardCharsets.UTF_8)
            } else {
                ""
            }
            return ParsedHttpRequest(lines[0], headers, body)
        }

        private fun writeResponse(output: OutputStream, status: String, extraHeaders: String, body: String) {
            val bodyBytes = body.toByteArray(StandardCharsets.UTF_8)
            val head = "HTTP/1.1 $status\r\nContent-Length: ${bodyBytes.size}\r\nConnection: close\r\n$extraHeaders\r\n"
            output.write(head.toByteArray(StandardCharsets.US_ASCII))
            output.write(bodyBytes)
            output.flush()
        }

        /** RFC 6455 handshake + single text frame echo for test WebSocket verification. */
        private fun serveWebSocketEcho(req: ParsedHttpRequest, input: InputStream, output: OutputStream) {
            val key = req.headers["sec-websocket-key"] ?: return
            val accept = Base64.getEncoder().encodeToString(
                MessageDigest.getInstance("SHA-1").digest((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray(StandardCharsets.US_ASCII)),
            )
            val handshake = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: $accept\r\n\r\n"
            output.write(handshake.toByteArray(StandardCharsets.US_ASCII))
            output.flush()

            // Read one masked text frame from client and echo "echo:<text>" back unmasked.
            val b0 = input.read()
            val b1 = input.read()
            if (b0 < 0 || b1 < 0) return
            val opcode = b0 and 0x0F
            if (opcode != 0x01) return
            val masked = (b1 and 0x80) != 0
            val len = b1 and 0x7F
            val mask = if (masked) readExact(input, 4) ?: return else null
            val payload = readExact(input, len) ?: return
            if (mask != null) {
                for (i in payload.indices) payload[i] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
            }
            val reply = ("echo:" + String(payload, StandardCharsets.UTF_8)).toByteArray(StandardCharsets.UTF_8)
            output.write(byteArrayOf(0x81.toByte(), reply.size.toByte()))
            output.write(reply)
            output.flush()
            // Wait briefly for client close frame so socket doesn't RST mid-read.
            runCatching { input.read() }
        }

        private fun readExact(input: InputStream, length: Int): ByteArray? {
            val out = ByteArray(length)
            var off = 0
            while (off < length) {
                val n = input.read(out, off, length - off)
                if (n < 0) return null
                off += n
            }
            return out
        }
    }
}
